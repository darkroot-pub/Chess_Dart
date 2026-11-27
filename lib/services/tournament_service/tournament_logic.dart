// Pure tournament logic (pairings, standings). No Firebase, no Flutter: unit-testable on its own.
import 'dart:math';

enum TFormat { swiss, roundRobin, knockout }

extension TFormatX on TFormat {
  String get key => name;
  String get label => switch (this) { TFormat.swiss => 'Swiss', TFormat.roundRobin => 'Round robin', TFormat.knockout => 'Knockout' };
  String get blurb => switch (this) {
        TFormat.swiss => 'Fixed number of rounds. Everyone plays every round, paired against players with a similar score.',
        TFormat.roundRobin => 'Everybody plays everybody once. Best for small groups.',
        TFormat.knockout => 'Lose and you are out. Drawn games must be settled by the host.',
      };
  static TFormat parse(String? s) => TFormat.values.firstWhere((f) => f.name == s, orElse: () => TFormat.swiss);
}

/// Results as stored in a pairing: '1-0', '0-1', '1/2-1/2'. null = not played yet.
const String kWhiteWin = '1-0', kBlackWin = '0-1', kDrawResult = '1/2-1/2';

class PlayerRef {
  final String id, name;
  final int rating;
  const PlayerRef(this.id, this.name, this.rating);
}

class PairingRec {
  final int round, board;
  final String white;
  final String? black; // null = bye
  final String? result;
  const PairingRec({required this.round, required this.board, required this.white, this.black, this.result});
  bool get isBye => black == null;
  bool involves(String id) => white == id || black == id;
  String? opponentOf(String id) => white == id ? black : (black == id ? white : null);
  PairingRec withResult(String? r) => PairingRec(round: round, board: board, white: white, black: black, result: r);

  /// Winner id for decisive results (byes count as a win for the player who had the bye); null for draws / unplayed.
  String? get winner {
    if (isBye) return white;
    if (result == kWhiteWin) return white;
    if (result == kBlackWin) return black;
    return null;
  }
}

class Standing {
  final String id, name;
  final int rating;
  double points = 0, buchholz = 0;
  int played = 0, wins = 0, draws = 0, losses = 0;
  int rank = 0;
  Standing(this.id, this.name, this.rating);
}

// ---------------------------------------------------------------------------------------------- rounds
/// Number of rounds a tournament will have for [n] players. [requested] only matters for Swiss.
int totalRounds(TFormat f, int n, int requested) {
  if (n < 2) return 0;
  switch (f) {
    case TFormat.swiss:
      return requested.clamp(1, max(1, n - 1)).toInt();
    case TFormat.roundRobin:
      return n.isEven ? n - 1 : n;
    case TFormat.knockout:
      var size = 1, r = 0;
      while (size < n) { size *= 2; r++; }
      return r;
  }
}

/// A sensible default for Swiss: ceil(log2(n)) but at least 3 (never more than n-1).
int suggestedSwissRounds(int n) {
  var r = 0, s = 1;
  while (s < n) { s *= 2; r++; }
  return max(3, r).clamp(1, max(1, n - 1)).toInt();
}

// ---------------------------------------------------------------------------------------------- standings
/// Ranks players: points, then Buchholz (sum of opponents' points), then wins, then rating.
/// Byes score a full point (so in a round robin with an odd field every player gets exactly one).
List<Standing> computeStandings(List<PlayerRef> players, List<PairingRec> pairings) {
  final m = <String, Standing>{for (final p in players) p.id: Standing(p.id, p.name, p.rating)};
  for (final g in pairings) {
    final w = m[g.white];
    if (g.isBye) {
      if (w != null) { w.points += 1; w.wins++; w.played++; }
      continue;
    }
    final b = m[g.black!];
    if (g.result == null || w == null || b == null) continue;
    if (g.result == kWhiteWin) {
      w.points += 1; w.wins++; b.losses++;
    } else if (g.result == kBlackWin) {
      b.points += 1; b.wins++; w.losses++;
    } else {
      w.points += 0.5; b.points += 0.5; w.draws++; b.draws++;
    }
    w.played++;
    b.played++;
  }
  for (final g in pairings) {
    if (g.isBye || g.result == null) continue;
    final w = m[g.white], b = m[g.black!];
    if (w != null && b != null) {
      w.buchholz += b.points;
      b.buchholz += w.points;
    }
  }
  final list = m.values.toList()
    ..sort((a, b) {
      var c = b.points.compareTo(a.points);
      if (c != 0) return c;
      c = b.buchholz.compareTo(a.buchholz);
      if (c != 0) return c;
      c = b.wins.compareTo(a.wins);
      if (c != 0) return c;
      c = b.rating.compareTo(a.rating);
      if (c != 0) return c;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  for (var i = 0; i < list.length; i++) {
    list[i].rank = i + 1;
  }
  return list;
}

// ---------------------------------------------------------------------------------------------- swiss
/// Pairs [round] of a Swiss tournament from the results so far.
///
/// * Players are ordered by score, then rating.
/// * With an odd field the lowest-ranked player who has not had a bye yet sits out (and scores 1).
/// * Nobody meets the same opponent twice when a complete pairing without rematches exists.
/// * Colours are balanced from each player's history.
List<PairingRec> swissPairings(List<PlayerRef> players, List<PairingRec> history, int round) {
  final st = computeStandings(players, history);
  final order = st.map((s) => s.id).toList();
  final rating = {for (final p in players) p.id: p.rating};

  final played = <String, Set<String>>{};
  final whites = <String, int>{}, blacks = <String, int>{}, byes = <String, int>{};
  for (final g in history) {
    if (g.isBye) {
      byes[g.white] = (byes[g.white] ?? 0) + 1;
      continue;
    }
    played.putIfAbsent(g.white, () => {}).add(g.black!);
    played.putIfAbsent(g.black!, () => {}).add(g.white);
    whites[g.white] = (whites[g.white] ?? 0) + 1;
    blacks[g.black!] = (blacks[g.black!] ?? 0) + 1;
  }

  final pool = List<String>.of(order);
  final out = <PairingRec>[];
  String? byePlayer;
  if (pool.length.isOdd) {
    for (final id in pool.reversed) {
      if ((byes[id] ?? 0) == 0) { byePlayer = id; break; }
    }
    byePlayer ??= pool.last;
    pool.remove(byePlayer);
  }

  List<List<String>>? solve(bool allowRematch) {
    var budget = 200000;
    final used = <String>{};
    final pairs = <List<String>>[];
    bool rec() {
      if (--budget < 0) return false;
      final first = pool.firstWhere((id) => !used.contains(id), orElse: () => '');
      if (first.isEmpty) return true;
      used.add(first);
      for (final cand in pool) {
        if (used.contains(cand)) continue;
        if (!allowRematch && (played[first]?.contains(cand) ?? false)) continue;
        used.add(cand);
        pairs.add([first, cand]);
        if (rec()) return true;
        pairs.removeLast();
        used.remove(cand);
      }
      used.remove(first);
      return false;
    }
    return rec() ? pairs : null;
  }

  final pairs = solve(false) ?? solve(true) ?? _naive(pool);

  var board = 1;
  for (final p in pairs) {
    final a = p[0], b = p[1];
    final needA = (blacks[a] ?? 0) - (whites[a] ?? 0); // > 0: a is owed white
    final needB = (blacks[b] ?? 0) - (whites[b] ?? 0);
    String w, bl;
    if (needA > needB) {
      w = a; bl = b;
    } else if (needB > needA) {
      w = b; bl = a;
    } else {
      // equal need: the higher-rated player takes white in odd rounds, black in even rounds
      final aHigher = (rating[a] ?? 0) >= (rating[b] ?? 0);
      final aWhite = round.isOdd ? aHigher : !aHigher;
      w = aWhite ? a : b;
      bl = aWhite ? b : a;
    }
    out.add(PairingRec(round: round, board: board++, white: w, black: bl));
  }
  if (byePlayer != null) {
    out.add(PairingRec(round: round, board: board++, white: byePlayer, black: null, result: kWhiteWin));
  }
  return out;
}

List<List<String>> _naive(List<String> pool) => [for (var i = 0; i + 1 < pool.length; i += 2) [pool[i], pool[i + 1]]];

// ---------------------------------------------------------------------------------------------- round robin
/// Pairings of [round] (1-based) of a single round robin. [playerIds] must be the same set every round.
List<PairingRec> roundRobinRound(List<String> playerIds, int round) {
  final ids = List<String>.of(playerIds)..sort();
  final List<String?> arr = [...ids];
  if (arr.length.isOdd) arr.add(null); // the player paired with null has a bye
  final n = arr.length;
  if (round < 1 || round > n - 1) return [];
  // circle method: arr[0] stays, the others rotate by (round - 1)
  final rest = arr.sublist(1);
  final k = (round - 1) % (n - 1);
  final rot = [...rest.sublist(rest.length - k), ...rest.sublist(0, rest.length - k)];
  final line = <String?>[arr[0], ...rot];
  final out = <PairingRec>[];
  var board = 1;
  for (var i = 0; i < n ~/ 2; i++) {
    final a = line[i], b = line[n - 1 - i];
    if (a == null || b == null) {
      final p = (a ?? b)!;
      out.add(PairingRec(round: round, board: 0, white: p, black: null, result: kWhiteWin));
      continue;
    }
    final aWhite = (round + i).isEven;
    out.add(PairingRec(round: round, board: board++, white: aWhite ? a : b, black: aWhite ? b : a));
  }
  // byes last
  final byes = out.where((p) => p.isBye).toList();
  final games = out.where((p) => !p.isBye).toList();
  var bd = games.length + 1;
  return [...games, for (final b in byes) PairingRec(round: round, board: bd++, white: b.white, black: null, result: kWhiteWin)];
}

// ---------------------------------------------------------------------------------------------- knockout
List<int> _bracketOrder(int size) {
  var s = <int>[0];
  while (s.length < size) {
    final m = s.length * 2;
    s = [for (final x in s) ...[x, m - 1 - x]];
  }
  return s;
}

/// Round 1 of a knockout: players are seeded by rating; the top seeds receive byes when the field is not a power of 2.
List<PairingRec> knockoutFirstRound(List<PlayerRef> players) {
  final seeds = List<PlayerRef>.of(players)
    ..sort((a, b) {
      final c = b.rating.compareTo(a.rating);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
  var size = 1;
  while (size < seeds.length) { size *= 2; }
  final order = _bracketOrder(size);
  final out = <PairingRec>[];
  var board = 1;
  for (var i = 0; i < size; i += 2) {
    final a = order[i], b = order[i + 1];
    final pa = a < seeds.length ? seeds[a] : null, pb = b < seeds.length ? seeds[b] : null;
    if (pa == null && pb == null) continue;
    if (pa == null || pb == null) {
      out.add(PairingRec(round: 1, board: board++, white: (pa ?? pb)!.id, black: null, result: kWhiteWin));
    } else {
      out.add(PairingRec(round: 1, board: board++, white: pa.id, black: pb.id));
    }
  }
  return out;
}

/// Next knockout round from the previous round's pairings (in board order). Returns null while a game in the previous
/// round has no decisive result yet.
List<PairingRec>? knockoutNextRound(List<PairingRec> previous, int round) {
  final prev = List<PairingRec>.of(previous)..sort((a, b) => a.board.compareTo(b.board));
  final winners = <String>[];
  for (final g in prev) {
    final w = g.winner;
    if (w == null) return null;
    winners.add(w);
  }
  final out = <PairingRec>[];
  var board = 1;
  for (var i = 0; i + 1 < winners.length; i += 2) {
    out.add(PairingRec(round: round, board: board++, white: winners[i], black: winners[i + 1]));
  }
  return out;
}

// ---------------------------------------------------------------------------------------------- dispatch
/// Whether every game of the round has been decided (and, in a knockout, decisively).
bool roundComplete(TFormat f, List<PairingRec> roundPairings) {
  if (roundPairings.isEmpty) return false;
  for (final g in roundPairings) {
    if (g.isBye) continue;
    if (g.result == null) return false;
    if (f == TFormat.knockout && g.result == kDrawResult) return false;
  }
  return true;
}

/// Pairings for [round] given everything played so far. Null if they cannot be made yet.
List<PairingRec>? pairingsFor(TFormat f, List<PlayerRef> players, List<PairingRec> history, int round) {
  switch (f) {
    case TFormat.swiss:
      return swissPairings(players, history, round);
    case TFormat.roundRobin:
      return roundRobinRound(players.map((p) => p.id).toList(), round);
    case TFormat.knockout:
      if (round == 1) return knockoutFirstRound(players);
      return knockoutNextRound(history.where((g) => g.round == round - 1).toList(), round);
  }
}
