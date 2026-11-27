import 'package:flutter_test/flutter_test.dart';
import 'package:darkchess/services/tournament_service/tournament_logic.dart';

List<PlayerRef> field(int n) => [for (var i = 0; i < n; i++) PlayerRef('p$i', 'P$i', 1200 + i * 10)];

void main() {
  test('round robin: everybody meets everybody exactly once', () {
    for (final n in [4, 5, 6, 7, 8]) {
      final ids = [for (var i = 0; i < n; i++) 'p$i'];
      final seen = <String>{};
      final rounds = totalRounds(TFormat.roundRobin, n, 0);
      for (var r = 1; r <= rounds; r++) {
        final busy = <String>{};
        for (final g in roundRobinRound(ids, r)) {
          expect(busy.add(g.white), isTrue, reason: 'player twice in round $r');
          if (g.isBye) continue;
          expect(busy.add(g.black!), isTrue);
          final k = ([g.white, g.black!]..sort()).join('-');
          expect(seen.add(k), isTrue, reason: 'rematch $k');
        }
        expect(busy.length, n);
      }
      expect(seen.length, n * (n - 1) ~/ 2);
    }
  });

  test('swiss: no rematches and one bye for odd fields', () {
    final players = field(7);
    final history = <PairingRec>[];
    for (var r = 1; r <= 4; r++) {
      final round = swissPairings(players, history, r);
      expect(round.where((g) => g.isBye).length, 1);
      final ids = <String>{};
      for (final g in round) {
        expect(ids.add(g.white), isTrue);
        if (!g.isBye) {
          expect(ids.add(g.black!), isTrue);
          expect(history.any((h) => !h.isBye && h.involves(g.white) && h.involves(g.black!)), isFalse);
        }
      }
      expect(ids.length, 7);
      // white wins everywhere
      history.addAll(round.map((g) => g.isBye ? g : g.withResult(kWhiteWin)));
    }
  });

  test('knockout: 6 players -> byes for the top seeds, then 3 rounds', () {
    final players = field(6);
    expect(totalRounds(TFormat.knockout, 6, 0), 3);
    final r1 = knockoutFirstRound(players);
    expect(r1.where((g) => g.isBye).length, 2);
    final decided = r1.map((g) => g.isBye ? g : g.withResult(kWhiteWin)).toList();
    final r2 = knockoutNextRound(decided, 2)!;
    expect(r2.length, 2);
    final r3 = knockoutNextRound(r2.map((g) => g.withResult(kBlackWin)).toList(), 3)!;
    expect(r3.length, 1);
    expect(knockoutNextRound([r1.firstWhere((g) => !g.isBye)], 2), isNull); // undecided game blocks the next round
  });

  test('standings: points, draws and byes', () {
    final p = field(3);
    final s = computeStandings(p, [
      const PairingRec(round: 1, board: 1, white: 'p0', black: 'p1', result: kDrawResult),
      const PairingRec(round: 1, board: 2, white: 'p2', black: null, result: kWhiteWin),
    ]);
    expect(s.first.id, 'p2');
    expect(s.first.points, 1);
    expect(s.firstWhere((x) => x.id == 'p0').points, 0.5);
  });
}
