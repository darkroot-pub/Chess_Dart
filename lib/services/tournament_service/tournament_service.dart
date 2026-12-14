import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import '../multiplayer_service/firebase_service.dart';
import '../multiplayer_service/game_service.dart';
import 'tournament_logic.dart';
import 'tournament_watcher.dart';

export 'tournament_logic.dart';

DateTime? _ts(dynamic v) => v is Timestamp ? v.toDate() : null;
int _int(dynamic v, [int d = 0]) => v is num ? v.toInt() : d;

/// `tournaments/{code}`. The document id is the 6-character join code people share.
class Tournament {
  final String id, name, description, hostId, hostName, status, visibility;
  final TFormat format;
  final int minutes, incSec, maxPlayers, playerCount, rounds, currentRound;
  final DateTime? startsAt, createdAt;
  final String? winnerId, winnerName;

  const Tournament({
    required this.id, required this.name, required this.description, required this.hostId, required this.hostName,
    required this.status, required this.visibility, required this.format, required this.minutes, required this.incSec,
    required this.maxPlayers, required this.playerCount, required this.rounds, required this.currentRound,
    this.startsAt, this.createdAt, this.winnerId, this.winnerName,
  });

  bool get inRegistration => status == 'registration';
  bool get running => status == 'running';
  bool get finished => status == 'finished';
  bool get cancelled => status == 'cancelled';
  bool get isPublic => visibility == 'public';
  String get timeLabel => '$minutes min${incSec > 0 ? ' + $incSec' : ''}';
  bool get full => playerCount >= maxPlayers;

  static Tournament fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final m = d.data() ?? {};
    return Tournament(
      id: d.id,
      name: '${m['name'] ?? 'Tournament'}',
      description: '${m['description'] ?? ''}',
      hostId: '${m['hostId'] ?? ''}',
      hostName: '${m['hostName'] ?? ''}',
      status: '${m['status'] ?? 'registration'}',
      visibility: '${m['visibility'] ?? 'public'}',
      format: TFormatX.parse(m['format'] as String?),
      minutes: _int(m['minutes'], 5),
      incSec: _int(m['incSec']),
      maxPlayers: _int(m['maxPlayers'], 16),
      playerCount: _int(m['playerCount']),
      rounds: _int(m['rounds'], 3),
      currentRound: _int(m['currentRound']),
      startsAt: _ts(m['startsAt']),
      createdAt: _ts(m['createdAt']),
      winnerId: m['winnerId'] as String?,
      winnerName: m['winnerName'] as String?,
    );
  }
}

/// `tournaments/{id}/players/{uid}`
class TPlayer {
  final String id, name, avatarUrl;
  final int rating;
  const TPlayer(this.id, this.name, this.rating, this.avatarUrl);
  PlayerRef get ref => PlayerRef(id, name, rating);
  static TPlayer fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final m = d.data() ?? {};
    return TPlayer(d.id, '${m['name'] ?? 'Player'}', _int(m['rating'], 1200), '${m['avatarUrl'] ?? ''}');
  }
}

/// `tournaments/{id}/pairings/r{round}_b{board}`
class TPairing {
  final String id, whiteName;
  final String? blackName, gameId, reportedBy;
  final bool disputed;
  final PairingRec rec;
  final List<String> prevGames;
  const TPairing(this.id, this.rec, this.whiteName, this.blackName, this.gameId, this.reportedBy, this.disputed, {this.prevGames = const []});

  int get round => rec.round;
  int get board => rec.board;
  String get white => rec.white;
  String? get black => rec.black;
  String? get result => rec.result;
  bool get isBye => rec.isBye;

  static TPairing fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final m = d.data() ?? {};
    final rec = PairingRec(
      round: _int(m['round']), board: _int(m['board']), white: '${m['white']}',
      black: m['black'] as String?, result: m['result'] as String?,
    );
    final prev = m['prevGames'];
    return TPairing(d.id, rec, '${m['whiteName'] ?? '?'}', m['blackName'] as String?, m['gameId'] as String?,
        m['reportedBy'] as String?, m['disputed'] == true,
        prevGames: prev is List ? prev.map((e) => '$e').toList() : const <String>[]);
  }
}

/// Tournament hosting: Cloud Firestore keeps the tournament, players, pairings and results; the games themselves are
/// ordinary Realtime Database games (see [GameService]) created by the host with a `tid` field.
class TournamentService {
  static final TournamentService instance = TournamentService._();
  TournamentService._();

  FirebaseFirestore get db => FirebaseFirestore.instance;
  FirebaseService get fb => FirebaseService.instance;
  GameService get _games => GameService.instance;
  CollectionReference<Map<String, dynamic>> get _col => db.collection('tournaments');
  String get _uid => fb.uid ?? (throw 'Not signed in');

  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  // ------------------------------------------------------------------ streams
  Stream<List<Tournament>> watchPublic() => _col
      .where('visibility', isEqualTo: 'public')
      .orderBy('createdAt', descending: true)
      .limit(60)
      .snapshots()
      .map((s) => s.docs.map(Tournament.fromDoc).toList());

  Stream<List<Tournament>> watchHosted(String uid) => _col
      .where('hostId', isEqualTo: uid)
      .orderBy('createdAt', descending: true)
      .limit(60)
      .snapshots()
      .map((s) => s.docs.map(Tournament.fromDoc).toList());

  /// Tournaments the user has joined (newest first, at most 30).
  Future<List<Tournament>> joined(String uid) async {
    final r = await db.collection('users').doc(uid).collection('joined').orderBy('joinedAt', descending: true).limit(30).get();
    final out = <Tournament>[];
    await Future.wait(r.docs.map((d) async {
      try {
        final t = await _col.doc(d.id).get();
        if (t.exists) out.add(Tournament.fromDoc(t));
      } catch (_) {}
    }));
    out.sort((a, b) => (b.createdAt ?? DateTime(2000)).compareTo(a.createdAt ?? DateTime(2000)));
    return out;
  }

  Stream<Tournament?> watch(String id) => _col.doc(id).snapshots().map((d) => d.exists ? Tournament.fromDoc(d) : null);

  Stream<List<TPlayer>> watchPlayers(String id) => _col.doc(id).collection('players').snapshots().map((s) {
        final l = s.docs.map(TPlayer.fromDoc).toList()..sort((a, b) => b.rating.compareTo(a.rating));
        return l;
      });

  Stream<List<TPairing>> watchPairings(String id) => _col.doc(id).collection('pairings').snapshots().map((s) {
        final l = s.docs.map(TPairing.fromDoc).toList()
          ..sort((a, b) {
            final c = a.round.compareTo(b.round);
            return c != 0 ? c : a.board.compareTo(b.board);
          });
        return l;
      });

  /// Pairings of a single round (used by the notification watcher: one cheap query per running tournament).
  Stream<List<TPairing>> watchRound(String id, int round) => _col
      .doc(id)
      .collection('pairings')
      .where('round', isEqualTo: round)
      .snapshots()
      .map((s) => s.docs.map(TPairing.fromDoc).toList());

  Future<Tournament?> find(String code) async {
    final d = await _col.doc(code.trim().toUpperCase()).get();
    return d.exists ? Tournament.fromDoc(d) : null;
  }

  // ------------------------------------------------------------------ create / join / leave
  Future<String> create({
    required String name,
    required String description,
    required TFormat format,
    required int minutes,
    required int incSec,
    required int rounds,
    required int maxPlayers,
    required DateTime startsAt,
    required bool isPublic,
  }) async {
    final prof = await fb.myProfile();
    final host = '${prof?['username'] ?? 'Host'}';
    final rnd = Random.secure();
    var lastDenied = false;
    for (var i = 0; i < 8; i++) {
      final code = List.generate(6, (_) => _alphabet[rnd.nextInt(_alphabet.length)]).join();
      bool claimed;
      try {
        claimed = await _games.claimTournamentId(code);
      } on FirebaseException catch (e) {
        if (e.code == 'permission-denied') {
          throw 'Realtime Database refused the tournament code (tournamentHosts). Deploy firebase/database.rules.json: firebase deploy --only database';
        }
        throw 'Realtime Database error (${e.code}): ${e.message}';
      }
      if (!claimed) continue; // id already used by another host
      try {
        await _col.doc(code).set({
          'name': name,
          'description': description,
          'hostId': _uid,
          'hostName': host,
          'format': format.key,
          'minutes': minutes,
          'incSec': incSec,
          'rounds': rounds,
          'maxPlayers': maxPlayers,
          'playerCount': 0,
          'currentRound': 0,
          'status': 'registration',
          'visibility': isPublic ? 'public' : 'private',
          'startsAt': Timestamp.fromDate(startsAt),
          'createdAt': FieldValue.serverTimestamp(),
        });
        return code;
      } on FirebaseException catch (e) {
        if (e.code != 'permission-denied') rethrow;
        lastDenied = true;
      }
    }
    if (lastDenied) {
      throw 'Firestore refused the tournament (permission denied). Deploy the latest firebase/firestore.rules and make sure you are signed in with a profile (not a fresh guest without a username).';
    }
    throw 'Could not get a free tournament code. Try again.';
  }

  Future<void> join(Tournament t) async {
    final uid = _uid;
    final prof = await fb.myProfile();
    if (prof == null) throw 'Create your profile first (sign in again).';
    final batch = db.batch();
    batch.set(_col.doc(t.id).collection('players').doc(uid), {
      'name': prof['username'],
      'rating': prof['rating'] ?? 1200,
      'avatarUrl': prof['avatarUrl'] ?? '',
      'joinedAt': FieldValue.serverTimestamp(),
    });
    batch.update(_col.doc(t.id), {'playerCount': FieldValue.increment(1)});
    batch.set(db.collection('users').doc(uid).collection('joined').doc(t.id), {'name': t.name, 'joinedAt': FieldValue.serverTimestamp()});
    try {
      await batch.commit();
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') throw 'Could not join (the tournament may be full, already started, or you already joined).';
      rethrow;
    }
    TournamentWatcher.instance.refresh();
  }

  /// Adds a named player seat (no account/device needed). Saved in DB so school/shared-device tournaments work.
  Future<void> addGuestPlayer(Tournament t, {required String name, int rating = 1200}) async {
    final clean = name.trim().replaceAll(RegExp(r'[\s]+'), ' ');
    if (clean.length < 2) throw 'Enter a player name (at least 2 characters).';
    if (clean.length > 30) throw 'Name is too long (max 30).';
    final safeRating = rating.clamp(100, 3500);
    final id = 'g_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}_${Random().nextInt(0x7fffffff).toRadixString(36)}';
    final batch = db.batch();
    batch.set(_col.doc(t.id).collection('players').doc(id), {
      'name': clean,
      'rating': safeRating,
      'avatarUrl': '',
      'joinedAt': FieldValue.serverTimestamp(),
      'guest': true,
      'ownerUid': _uid,
    });
    batch.update(_col.doc(t.id), {'playerCount': FieldValue.increment(1)});
    try {
      await batch.commit();
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') throw 'Could not add player (tournament may be full or already started).';
      rethrow;
    }
  }

  Future<void> leave(Tournament t) async {
    final uid = _uid;
    final batch = db.batch();
    batch.delete(_col.doc(t.id).collection('players').doc(uid));
    batch.update(_col.doc(t.id), {'playerCount': FieldValue.increment(-1)});
    batch.delete(db.collection('users').doc(uid).collection('joined').doc(t.id));
    await batch.commit();
    TournamentWatcher.instance.refresh();
  }

  /// Host removes a player before the start.
  Future<void> kick(Tournament t, String playerId) async {
    final batch = db.batch();
    batch.delete(_col.doc(t.id).collection('players').doc(playerId));
    batch.update(_col.doc(t.id), {'playerCount': FieldValue.increment(-1)});
    await batch.commit();
  }

  // ------------------------------------------------------------------ running a tournament (host)
  /// Runs one write and, if it is refused or fails, reports WHICH step failed (rules problems are otherwise
  /// all shown as the same generic "Not allowed").
  Future<T> _step<T>(String label, Future<T> Function() f) async {
    try {
      return await f();
    } on FirebaseException catch (e) {
      throw '$label failed (${e.code})';
    }
  }

  static String pairingId(int round, int board) => 'r${round}_b${board.toString().padLeft(2, '0')}';

  List<PairingRec> _recs(List<TPairing> l) => l.map((p) => p.rec).toList();

  bool _isGuestId(String id) => id.startsWith('g_');

  Future<void> _writeRound(Tournament t, List<PairingRec> pairs, List<TPlayer> players) async {
    final names = {for (final p in players) p.id: p.name};
    final hasOnlineGames = pairs.any((g) => !g.isBye && !_isGuestId(g.white) && !_isGuestId(g.black!));
    String hostState = 'not-needed';
    if (hasOnlineGames) {
      hostState = _isAdmin ? 'admin' : await _games.ensureTournamentHost(t.id);
      if (hostState.startsWith('owned') || hostState.startsWith('check')) throw 'Tournament host record: $hostState';
    }
    final docs = await Future.wait(pairs.map((g) async {
      String? gid;
      // Guest/desk players have no account to move online pieces: keep as table game (host enters result / plays on shared device).
      if (!g.isBye && !_isGuestId(g.white) && !_isGuestId(g.black!)) {
        gid = await _step('Create game (Realtime DB, host record: $hostState)', () => _games.createTournamentGame(tid: t.id, white: g.white, black: g.black!, minutes: t.minutes, incSec: t.incSec));
      }
      return {
        'round': g.round,
        'board': g.board,
        'white': g.white,
        'whiteName': names[g.white] ?? '?',
        'black': g.black,
        'blackName': g.black == null ? null : (names[g.black!] ?? '?'),
        'gameId': gid,
        'result': g.result,
        'reportedBy': g.isBye ? 'system' : null,
        'disputed': false,
        'createdAt': FieldValue.serverTimestamp(),
      };
    }));
    final batch = db.batch();
    for (final d in docs) {
      batch.set(_col.doc(t.id).collection('pairings').doc(pairingId(d['round'] as int, d['board'] as int)), d);
    }
    await _step('Save pairings (Firestore)', () => batch.commit());
  }

  Future<void> start(Tournament t, List<TPlayer> players) async {
    if (players.length < 2) throw 'You need at least 2 players to start.';
    final rounds = totalRounds(t.format, players.length, t.rounds);
    final pairs = pairingsFor(t.format, players.map((p) => p.ref).toList(), [], 1);
    if (pairs == null || pairs.isEmpty) throw 'Could not create pairings.';
    await _writeRound(t, pairs, players);
    await _step('Start tournament (Firestore)', () => _col.doc(t.id).update({'status': 'running', 'currentRound': 1, 'rounds': rounds, 'startedAt': FieldValue.serverTimestamp()}));
  }

  /// Pairs and starts the next round, or finishes the tournament after the last one.
  Future<void> nextRound(Tournament t, List<TPlayer> players, List<TPairing> all) async {
    final cur = t.currentRound;
    final recs = _recs(all);
    if (!roundComplete(t.format, recs.where((g) => g.round == cur).toList())) {
      throw t.format == TFormat.knockout
          ? 'Every game of round $cur needs a decisive result (settle drawn games by tapping them).'
          : 'Every game of round $cur needs a result first.';
    }
    if (cur >= t.rounds) return finish(t, players, all);
    final next = pairingsFor(t.format, players.map((p) => p.ref).toList(), recs, cur + 1);
    if (next == null || next.isEmpty) throw 'Could not create pairings for round ${cur + 1}.';
    await _writeRound(t, next, players);
    await _step('Advance round (Firestore)', () => _col.doc(t.id).update({'currentRound': cur + 1}));
  }

  Future<void> finish(Tournament t, List<TPlayer> players, List<TPairing> all) async {
    final st = computeStandings(players.map((p) => p.ref).toList(), _recs(all));
    final top = st.isEmpty ? null : st.first;
    await _col.doc(t.id).update({
      'status': 'finished',
      'winnerId': top?.id,
      'winnerName': top?.name,
      'finishedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> cancel(Tournament t) => _col.doc(t.id).update({'status': 'cancelled'});

  /// Host: sets or corrects the result of one game (forfeits, drawn knockout games, disputes). null clears it.
  Future<void> setResult(String tid, String pairingDocId, String? result) =>
      _col.doc(tid).collection('pairings').doc(pairingDocId).update({'result': result, 'reportedBy': result == null ? null : (_isAdmin ? 'admin' : 'host'), 'disputed': false});

  /// Host: copies the outcome of every finished game into its pairing (covers players whose app closed too early).
  Future<int> syncFromGames(String tid, List<TPairing> pairings) async {
    var n = 0;
    for (final p in pairings.where((p) => !p.isBye && p.result == null && p.gameId != null)) {
      try {
        final g = await _games.fetch(p.gameId!);
        if (g != null && g.finished && g.result != null) {
          await _col.doc(tid).collection('pairings').doc(p.id).update({'result': g.result, 'reportedBy': 'host', 'disputed': false});
          n++;
        }
      } catch (_) {}
    }
    return n;
  }

  /// Host: compares the recorded result of each game with what actually happened in the game.
  Future<List<String>> verify(List<TPairing> pairings) async {
    final out = <String>[];
    for (final p in pairings.where((p) => !p.isBye && p.result != null && p.gameId != null)) {
      try {
        final g = await _games.fetch(p.gameId!);
        if (g == null || !g.finished) {
          out.add('R${p.round} #${p.board} ${p.whiteName} - ${p.blackName}: recorded ${p.result}, but the game was not finished online (forfeit or host decision?)');
        } else if (g.result != p.result) {
          out.add('R${p.round} #${p.board} ${p.whiteName} - ${p.blackName}: recorded ${p.result}, game says ${g.result}');
        }
      } catch (_) {}
    }
    return out;
  }

  // ------------------------------------------------------------------ results (players)
  /// Called when a tournament game ends: stores the result in the pairing unless someone already did.
  Future<void> reportFromGame(OnlineGame g) async {
    final tid = g.tid;
    final r = g.result;
    if (tid == null || !g.finished || r == null) return;
    final q = await _col.doc(tid).collection('pairings').where('gameId', isEqualTo: g.id).limit(1).get();
    if (q.docs.isEmpty) return;
    final d = q.docs.first;
    if (d.data()['result'] != null) return;
    try {
      await d.reference.update({'result': r, 'reportedBy': _uid});
    } on FirebaseException catch (_) {
      // the opponent (or host) reported first: fine
    }
  }

  /// A player disagrees with the recorded result; the host will see the flag.
  Future<void> dispute(String tid, TPairing p) =>
      _col.doc(tid).collection('pairings').doc(p.id).update({'disputed': true});

  // ------------------------------------------------------------------ admin / host: decide, rematch
  bool get _isAdmin => fb.isAdmin;

  /// Whether the result of a game of [round] may still be changed or replayed without breaking the later rounds.
  /// Round robin pairings never depend on results; Swiss and knockout pairings do, so only the current round
  /// (or the last round of a finished tournament, admin only) can change there.
  String? editBlocker(Tournament t, int round) {
    if (t.cancelled) return 'This tournament was cancelled.';
    if (t.inRegistration) return 'The tournament has not started yet.';
    if (t.finished && !_isAdmin) return 'Only the admin can change a finished tournament.';
    // Only a knockout bracket is built from earlier winners; Swiss and round robin pairings stay as they are.
    if (t.format != TFormat.knockout) return null;
    final limit = t.finished ? t.rounds : t.currentRound;
    if (round != limit) {
      return 'Round $round is closed: the next round was already drawn from its winners. Only round $limit can be changed.';
    }
    return null;
  }

  /// Sets the result of the pairing that played [gameId] (admin decisions on a game also fix its tournament entry).
  Future<void> setResultForGame(String tid, String gameId, String? result) async {
    final q = await _col.doc(tid).collection('pairings').where('gameId', isEqualTo: gameId).limit(1).get();
    if (q.docs.isEmpty) return;
    await q.docs.first.reference.update({'result': result, 'reportedBy': result == null ? null : (_isAdmin ? 'admin' : 'host'), 'disputed': false});
  }

  /// Plays a decided (or disputed) game again: a brand-new game with the same two players is created and the
  /// pairing points at it with its result cleared. Colours are swapped by default. Players are notified by their app.
  Future<void> rematch(Tournament t, TPairing p, {bool swapColors = true}) async {
    if (p.isBye || p.black == null) throw 'A bye cannot be replayed.';
    final blocker = editBlocker(t, p.round);
    if (blocker != null) throw blocker;
    if (!_isAdmin) {
      final hostState = await _games.ensureTournamentHost(t.id);
      if (hostState.startsWith('owned') || hostState.startsWith('check')) throw 'Tournament host record: $hostState';
    }
    final white = swapColors ? p.black! : p.white;
    final black = swapColors ? p.white : p.black!;
    final whiteName = swapColors ? (p.blackName ?? '?') : p.whiteName;
    final blackName = swapColors ? p.whiteName : (p.blackName ?? '?');
    final gid = await _step('Create rematch game (Realtime DB)', () => _games.createTournamentGame(
        tid: t.id, white: white, black: black, minutes: t.minutes, incSec: t.incSec, rematchOf: p.gameId));
    await _step('Update pairing (Firestore)', () => _col.doc(t.id).collection('pairings').doc(p.id).update({
          'gameId': gid,
          'white': white,
          'black': black,
          'whiteName': whiteName,
          'blackName': blackName,
          'result': null,
          'reportedBy': null,
          'disputed': false,
          if (p.gameId != null) 'prevGames': FieldValue.arrayUnion([p.gameId]),
          'rematches': FieldValue.increment(1),
        }));
    if (_isAdmin && p.gameId != null) {
      try { await _games.adminLinkRematch(p.gameId!, gid); } catch (_) {}
    }
    if (t.finished) await recalcWinner(t);
  }

  /// Admin: after a result of a finished tournament changed, store the right winner again (reads fresh data).
  Future<void> recalcWinner(Tournament t) async {
    if (!_isAdmin || !t.finished) return;
    final players = await _playersOnce(t.id);
    final all = await _pairingsOnce(t.id);
    final st = computeStandings(players.map((p) => p.ref).toList(), _recs(all));
    final top = st.isEmpty ? null : st.first;
    await _col.doc(t.id).update({'winnerId': top?.id, 'winnerName': top?.name});
  }

  /// Host/admin decides the outcome of a pairing (null clears it). Knockout rounds that were already drawn stay locked.
  Future<void> decide(Tournament t, TPairing p, String? result) async {
    final blocker = editBlocker(t, p.round);
    if (blocker != null) throw blocker;
    await setResult(t.id, p.id, result);
    if (t.finished) await recalcWinner(t);
  }

  Future<List<TPlayer>> _playersOnce(String id) async => (await _col.doc(id).collection('players').get()).docs.map(TPlayer.fromDoc).toList();
  Future<List<TPairing>> _pairingsOnce(String id) async => (await _col.doc(id).collection('pairings').get()).docs.map(TPairing.fromDoc).toList();

  /// Every game a pairing has had (the current one last), for the "previous games" list after rematches.
  Future<List<String>> previousGames(String tid, String pairingId) async {
    final d = await _col.doc(tid).collection('pairings').doc(pairingId).get();
    final v = d.data()?['prevGames'];
    return v is List ? v.map((e) => '$e').toList() : <String>[];
  }

  /// The pairing that currently points at [gameId] (null when the game was replaced by a rematch or is not a tournament game).
  Future<TPairing?> pairingOfGame(String tid, String gameId) async {
    final q = await _col.doc(tid).collection('pairings').where('gameId', isEqualTo: gameId).limit(1).get();
    return q.docs.isEmpty ? null : TPairing.fromDoc(q.docs.first);
  }

  /// Admin: forces the result of a finished (or running) game. For a tournament game the tournament entry is updated
  /// too, and the winner is recalculated when the tournament already finished.
  Future<void> adminDecideGame(OnlineGame g, String result) async {
    final tid = g.tid;
    Tournament? t;
    TPairing? p;
    if (tid != null) {
      t = await find(tid);
      p = t == null ? null : await pairingOfGame(tid, g.id);
      if (t != null && p != null) {
        final blocker = editBlocker(t, p.round);
        if (blocker != null) throw blocker;
      }
    }
    await _games.adminDecide(g.id, result);
    if (t != null && p != null) {
      await setResult(t.id, p.id, result);
      if (t.finished) await recalcWinner(t);
    }
  }

  /// Why a tournament game that ended on time cannot be continued (null = it can).
  Future<String?> resumeBlocker(OnlineGame g) async {
    final tid = g.tid;
    if (tid == null) return null;
    final t = await find(tid);
    if (t == null || !t.running) return 'The tournament is not running any more. Ask the host to replay this game.';
    final p = await pairingOfGame(tid, g.id);
    if (p == null) return 'This game was already replaced by a rematch.';
    if (t.format == TFormat.knockout && p.round != t.currentRound) return 'The next round was already drawn from this result. Ask the host.';
    return null;
  }

  /// After a timeout game restarts: its tournament result is cleared again, so the final result of the continued game counts.
  Future<void> clearResultAfterResume(OnlineGame g) async {
    final tid = g.tid;
    if (tid == null) return;
    final p = await pairingOfGame(tid, g.id);
    if (p == null || p.result == null) return;
    await _col.doc(tid).collection('pairings').doc(p.id).update({'result': null, 'reportedBy': null, 'disputed': false});
  }
}
