import 'dart:async';
import 'dart:math';
import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth;
import 'package:firebase_database/firebase_database.dart';
import 'realtime_service.dart';

/// Snapshot of a live game stored at `games/{id}` in the Realtime Database.
class OnlineGame {
  final String id, creator, white, status, turn;
  final String? black, result, reason, drawOfferBy, tid, flagReason, flagBy, decidedBy, rematchOf, rematchTo, resumeBy;
  final int minutes, incMs, n, wMs, bMs, lastMoveAt, createdAt, resumes;
  final List<String> moves;
  const OnlineGame({
    required this.id, required this.creator, required this.white, required this.status, required this.turn,
    required this.minutes, required this.incMs, required this.n, required this.wMs, required this.bMs,
    required this.lastMoveAt, required this.moves,
    this.black, this.result, this.reason, this.drawOfferBy, this.tid, this.flagReason, this.flagBy,
    this.decidedBy, this.rematchOf, this.rematchTo, this.createdAt = 0, this.resumeBy, this.resumes = 0,
  });

  bool get waiting => status == 'waiting';
  bool get active => status == 'active';
  bool get finished => status == 'finished';
  bool get over => status == 'finished' || status == 'cancelled' || status == 'aborted';
  /// Ended on the clock: the only kind of finished game that can be continued with the opponent's consent.
  bool get endedOnTime => finished && reason == 'timeout';
  bool get canBeResumed => endedOnTime && resumes < 3;
  bool isPlayer(String uid) => white == uid || black == uid;
  String? opponentOf(String uid) => white == uid ? black : (black == uid ? white : null);

  static OnlineGame? fromSnapshot(DataSnapshot s) {
    final v = s.value;
    if (v is! Map) return null;
    final m = Map<String, dynamic>.from(v);
    int i(String k, [int d = 0]) => m[k] is num ? (m[k] as num).toInt() : d;
    String? str(String k) => m[k] is String ? m[k] as String : null;
    final mv = (str('moves') ?? '').trim();
    final flag = m['flag'] is Map ? Map<String, dynamic>.from(m['flag'] as Map) : null;
    final resume = m['resume'] is Map ? Map<String, dynamic>.from(m['resume'] as Map) : null;
    return OnlineGame(
      id: s.key ?? '',
      creator: str('creator') ?? '',
      white: str('white') ?? '',
      black: str('black'),
      status: str('status') ?? 'waiting',
      turn: str('turn') ?? 'w',
      minutes: i('minutes'),
      incMs: i('incMs'),
      n: i('n'),
      wMs: i('wMs'),
      bMs: i('bMs'),
      lastMoveAt: i('lastMoveAt'),
      moves: mv.isEmpty ? <String>[] : mv.split(' '),
      result: str('result'),
      reason: str('reason'),
      drawOfferBy: str('drawOfferBy'),
      tid: str('tid'),
      flagReason: flag == null ? null : '${flag['reason'] ?? ''}',
      flagBy: flag == null ? null : '${flag['by'] ?? ''}',
      decidedBy: str('decidedBy'),
      rematchOf: str('rematchOf'),
      rematchTo: str('rematchTo'),
      createdAt: i('createdAt'),
      resumeBy: resume == null ? null : '${resume['by'] ?? ''}',
      resumes: i('resumes'),
    );
  }
}

/// Live multiplayer games on the Realtime Database.
///
/// There is no game server: `database.rules.json` makes every write safe by construction (only the player to move
/// may append exactly one well-formed move, clocks may not be inflated, only a loser may resign, ...). Chess legality
/// itself cannot be expressed in rules, so each client also verifies the opponent's moves (see OnlineGameScreen) and
/// raises a dispute flag on an illegal one.
class GameService {
  static final GameService instance = GameService._();
  GameService._();

  /// Called for every finished game of the signed-in player that this phone learns about (set by OnlineGameRecorder).
  static void Function(OnlineGame g)? onFinished;

  FirebaseDatabase get db => FirebaseDatabase.instance;
  String get uid {
    final u = FirebaseAuth.instance.currentUser?.uid;
    if (u == null) throw 'Not signed in';
    return u;
  }

  DatabaseReference _g(String id) => db.ref('games/$id');
  final _rng = Random();

  Stream<OnlineGame?> watch(String id) => _g(id).onValue.map((e) => OnlineGame.fromSnapshot(e.snapshot));
  Future<OnlineGame?> fetch(String id) async => OnlineGame.fromSnapshot(await _g(id).get());

  static String tcKey(int minutes, int inc) => '${minutes}_$inc';

  Map<String, Object?> _newGame({required int minutes, required int incSec}) {
    final ms = minutes * 60000;
    return {
      'creator': uid,
      'minutes': minutes,
      'incMs': incSec * 1000,
      'n': 0,
      'turn': 'w',
      'moves': '',
      'wMs': ms,
      'bMs': ms,
      'lastMoveAt': ServerValue.timestamp,
      'createdAt': ServerValue.timestamp,
    };
  }

  Future<String> _createWaiting(int minutes, int incSec) async {
    final ref = db.ref('games').push();
    await ref.set({..._newGame(minutes: minutes, incSec: incSec), 'status': 'waiting'});
    return ref.key!;
  }

  /// Joins a waiting game; colours are assigned at random. Returns false when it was taken/cancelled meanwhile.
  Future<bool> joinGame(String id) async {
    try {
      final g = await fetch(id);
      if (g == null || !g.waiting || g.creator == uid) return false;
      final meWhite = _rng.nextBool();
      await _g(id).update({
        'white': meWhite ? uid : g.creator,
        'black': meWhite ? g.creator : uid,
        'status': 'active',
        'lastMoveAt': ServerValue.timestamp,
        'startedAt': ServerValue.timestamp,
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------------ quick match
  /// Joins a compatible waiting game, or opens one and waits. Returns the game id either way.
  Future<String> quickMatch(int minutes, int incSec) async {
    final tc = tcKey(minutes, incSec);
    final joined = await _findAndJoin(tc, onlyLowerUid: false);
    if (joined != null) return joined;
    final id = await _createWaiting(minutes, incSec);
    final q = db.ref('queue/$tc/$id');
    await q.set({'uid': uid, 'ts': ServerValue.timestamp});
    unawaited(q.onDisconnect().remove());
    return id;
  }

  Future<String?> _findAndJoin(String tc, {required bool onlyLowerUid}) async {
    final me = uid;
    final since = RealtimeService.instance.serverNow - 30000;
    final snap = await db.ref('queue/$tc').orderByChild('ts').startAt(since).limitToLast(10).get();
    for (final c in snap.children) {
      final gid = c.key;
      final v = c.value;
      if (gid == null || v is! Map) continue;
      final owner = '${v['uid']}';
      if (owner == me) continue;
      // Tie-break between two people who are both waiting: only the larger uid joins the smaller one, so
      // they can never join each other at the same moment.
      if (onlyLowerUid && owner.compareTo(me) >= 0) continue;
      if (await joinGame(gid)) return gid;
    }
    return null;
  }

  /// While waiting: keeps the queue entry fresh and looks for a partner. Returns a new game id if we joined someone
  /// else's game (our own waiting game is then cancelled).
  Future<String?> waitingTick(OnlineGame mine) async {
    final tc = tcKey(mine.minutes, mine.incMs ~/ 1000);
    try {
      await db.ref('queue/$tc/${mine.id}/ts').set(ServerValue.timestamp);
    } catch (_) {}
    final other = await _findAndJoin(tc, onlyLowerUid: true);
    if (other == null) return null;
    try {
      await _g(mine.id).update({'status': 'cancelled'});
      await leaveQueue(mine);
    } catch (_) {
      // someone joined our game in the same instant: keep that one, drop the other
      try { await _g(other).update({'status': 'aborted'}); } catch (_) {}
      return null;
    }
    return other;
  }

  Future<void> leaveQueue(OnlineGame g) async {
    try { await db.ref('queue/${tcKey(g.minutes, g.incMs ~/ 1000)}/${g.id}').remove(); } catch (_) {}
  }

  // ------------------------------------------------------------------ private rooms
  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // no 0/O/1/I

  /// Creates a waiting game plus a 6-character room code. Returns (gameId, code).
  Future<(String, String)> createRoom(int minutes, int incSec) async {
    final id = await _createWaiting(minutes, incSec);
    for (var i = 0; i < 8; i++) {
      final code = List.generate(6, (_) => _alphabet[_rng.nextInt(_alphabet.length)]).join();
      final ref = db.ref('rooms/$code');
      final ok = await _claim(ref, {'gid': id, 'uid': uid, 'ts': DateTime.now().millisecondsSinceEpoch});
      if (ok) {
        unawaited(ref.onDisconnect().remove());
        return (id, code);
      }
    }
    await _g(id).update({'status': 'cancelled'});
    throw 'Could not allocate a room code. Try again.';
  }

  Future<String> joinRoom(String code) async {
    final c = code.trim().toUpperCase();
    final s = await db.ref('rooms/$c').get();
    final v = s.value;
    if (v is! Map || v['gid'] == null) throw 'Room not found, expired or already started.';
    final ts = v['ts'] is num ? (v['ts'] as num).toInt() : 0;
    if (DateTime.now().millisecondsSinceEpoch - ts > 60 * 60 * 1000) throw 'Room not found, expired or already started.';
    final gid = '${v['gid']}';
    if (!await joinGame(gid)) throw 'Room not found, expired or already started.';
    return gid;
  }

  Future<void> closeRoom(String code) async {
    try { await db.ref('rooms/$code').remove(); } catch (_) {}
  }

  // ------------------------------------------------------------------ games created for the other player
  /// Called by the player who ACCEPTS a challenge. The rules check that a pending challenge from [fromUid] exists.
  Future<String> createChallengeGame({required String challengeId, required String fromUid, required int minutes, required int incMs}) async {
    final meWhite = _rng.nextBool();
    final ref = db.ref('games').push();
    await ref.set({
      ..._newGame(minutes: minutes, incSec: incMs ~/ 1000),
      'status': 'active',
      'white': meWhite ? uid : fromUid,
      'black': meWhite ? fromUid : uid,
      'challengeId': challengeId,
      'startedAt': ServerValue.timestamp,
    });
    return ref.key!;
  }

  /// Called by a tournament host. The rules check that the caller hosts tournament [tid].
  Future<String> createTournamentGame({required String tid, required String white, required String black, required int minutes, required int incSec, String? rematchOf}) async {
    final ref = db.ref('games').push();
    await ref.set({
      ..._newGame(minutes: minutes, incSec: incSec),
      'status': 'active',
      'white': white,
      'black': black,
      'tid': tid,
      if (rematchOf != null) 'rematchOf': rematchOf,
      'startedAt': ServerValue.timestamp,
    });
    return ref.key!;
  }

  /// Makes sure tournamentHosts/[tid] exists and belongs to me (creates it if missing, which also repairs
  /// tournaments made before the rules were deployed). Returns a short status used in error messages.
  Future<String> ensureTournamentHost(String tid) async {
    final ref = db.ref('tournamentHosts/$tid');
    try {
      final s = await ref.get();
      if (s.exists) return s.value == uid ? 'ok' : 'owned by another account (${s.value})';
      await ref.set(uid);
      return 'created';
    } catch (e) {
      final code = e is FirebaseException ? e.code : '$e';
      return 'check failed ($code)';
    }
  }

  /// Reserves a tournament id in the Realtime Database so that only its host may create games for it.
  Future<bool> claimTournamentId(String tid) async {
    return _claim(db.ref('tournamentHosts/$tid'), uid);
  }

  /// Writes [value] to a node that must not exist yet. Returns false when somebody else already owns it.
  /// A plain `set` is used instead of `runTransaction` because a transaction can report "not committed" for a
  /// permission error, which looks exactly like "already taken". Here a denial is told apart by reading the node:
  /// readable and present = taken (false); anything else = the rules refused the write, so the error is rethrown
  /// (usually: database.rules.json has not been deployed).
  Future<bool> _claim(DatabaseReference ref, Object value) async {
    try {
      await ref.set(value);
      return true;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied' && e.code != 'permission_denied') rethrow;
      try {
        final snap = await ref.get();
        if (snap.exists) return false;
      } catch (_) {}
      rethrow;
    }
  }

  // ------------------------------------------------------------------ actions
  int _myColor(OnlineGame g) => g.white == uid ? 0 : 1;

  /// Plays [uci]. When the move ends the game pass [finishReason] (checkmate / stalemate / insufficient /
  /// repetition / fifty) and the matching [result].
  Future<void> makeMove(OnlineGame g, String uci, {String? finishReason, String? result}) async {
    final c = _myColor(g);
    final now = RealtimeService.instance.serverNow;
    final mine = c == 0 ? g.wMs : g.bMs;
    var newMs = mine;
    if (g.n >= 1) newMs = max<int>(0, mine - max<int>(0, now - g.lastMoveAt) + g.incMs);
    await _g(g.id).update({
      'moves': g.moves.isEmpty ? uci : '${g.moves.join(' ')} $uci',
      'n': g.n + 1,
      'turn': c == 0 ? 'b' : 'w',
      (c == 0 ? 'wMs' : 'bMs'): newMs,
      'lastMoveAt': ServerValue.timestamp,
      'drawOfferBy': null,
      if (finishReason != null) ...{'status': 'finished', 'reason': finishReason, 'result': result},
    });
  }

  Future<void> resign(OnlineGame g) => _g(g.id).update({
        'status': 'finished', 'reason': 'resignation', 'result': _myColor(g) == 0 ? '0-1' : '1-0', 'drawOfferBy': null,
      });

  Future<void> offerDraw(OnlineGame g) => _g(g.id).update({'drawOfferBy': uid});
  Future<void> declineDraw(OnlineGame g) => _g(g.id).update({'drawOfferBy': null});
  Future<void> acceptDraw(OnlineGame g) =>
      _g(g.id).update({'status': 'finished', 'reason': 'agreement', 'result': '1/2-1/2', 'drawOfferBy': null});

  /// The player to move ran out of time (the server rules re-check the clock before accepting this).
  Future<void> claimTimeout(OnlineGame g) =>
      _g(g.id).update({'status': 'finished', 'reason': 'timeout', 'result': g.turn == 'w' ? '0-1' : '1-0'});

  /// Before both players have moved a game can simply be aborted (no result, no rating).
  Future<void> abort(OnlineGame g) => _g(g.id).update({'status': 'aborted'});

  Future<void> cancelWaiting(OnlineGame g, {String? roomCode}) async {
    try { await _g(g.id).update({'status': 'cancelled'}); } catch (_) {}
    await leaveQueue(g);
    if (roomCode != null) await closeRoom(roomCode);
  }

  /// Marks the game as disputed (e.g. the opponent played an illegal move). Disputed games are not rated.
  Future<void> flag(String id, String reason) =>
      _g(id).child('flag').set({'by': uid, 'reason': reason.length > 200 ? reason.substring(0, 200) : reason});

  // ------------------------------------------------------------------ rejoin + continue after a timeout
  /// Remembers this game for both players (`userGames/{uid}/{game}`), so each of them can find it again after leaving.
  Future<void> indexGame(OnlineGame g) async {
    if (g.waiting || g.black == null || !g.isPlayer(uid)) return;
    for (final p in [g.white, g.black!]) {
      try {
        await db.ref('userGames/$p/${g.id}').set({'at': ServerValue.timestamp});
      } catch (_) {}
    }
  }

  /// Games of the signed-in player that are still going, or ended on time and can be continued. Newest first; your turn first.
  Future<List<OnlineGame>> myGames() async {
    final me = uid;
    final snap = await db.ref('userGames/$me').orderByChild('at').limitToLast(30).get();
    final ids = [for (final c in snap.children) if (c.key != null) c.key!];
    final games = await Future.wait(ids.map((id) async {
      try {
        return await fetch(id);
      } catch (_) {
        return null;
      }
    }));
    final out = <OnlineGame>[];
    final week = DateTime.now().millisecondsSinceEpoch - 7 * 24 * 3600 * 1000;
    for (var i = 0; i < ids.length; i++) {
      final g = games[i];
      final keep = g != null && g.isPlayer(me) && (g.active || (g.endedOnTime && g.lastMoveAt > week));
      if (g != null && g.finished && g.isPlayer(me)) onFinished?.call(g);
      if (keep) {
        out.add(g);
      } else if (g == null || g.over) {
        // keep the game in the history on this phone before forgetting it
        if (g != null && g.finished && g.isPlayer(me)) onFinished?.call(g);
        db.ref('userGames/$me/${ids[i]}').remove().catchError((_) {});
      }
    }
    int rank(OnlineGame g) {
      if (g.endedOnTime) return g.resumeBy != null && g.resumeBy != me ? 0 : 3;
      final mine = (g.turn == 'w') == (g.white == me);
      return mine ? 1 : 2;
    }
    out.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : b.lastMoveAt.compareTo(a.lastMoveAt);
    });
    return out;
  }

  /// Games being looked at right now (no "your move" notification for them).
  static final Set<String> viewing = <String>{};

  Future<void> requestResume(OnlineGame g) => _g(g.id).update({'resume': {'by': uid, 'at': ServerValue.timestamp}});

  /// Withdraws your request, or declines the opponent's.
  Future<void> clearResume(OnlineGame g) => _g(g.id).update({'resume': null});

  /// The opponent agreed: the game goes on from the same position. Both clocks get at least half of the starting time back.
  Future<void> acceptResume(OnlineGame g) {
    final base = g.minutes * 60000;
    final half = base ~/ 2;
    int restore(int ms) => ms >= half ? ms : half;
    return _g(g.id).update({
      'status': 'active',
      'result': null,
      'reason': null,
      'resume': null,
      'drawOfferBy': null,
      'wMs': restore(g.wMs),
      'bMs': restore(g.bMs),
      'lastMoveAt': ServerValue.timestamp,
      'resumes': g.resumes + 1,
    });
  }

  // ------------------------------------------------------------------ admin (rules allow only the admin account)
  /// Newest finished games of every kind (tournament, quick match, rooms, challenges). Admin only.
  Future<List<OnlineGame>> adminFinishedGames({int limit = 150}) async {
    final snap = await db.ref('games').orderByChild('status').equalTo('finished').limitToLast(limit).get();
    final out = <OnlineGame>[];
    for (final c in snap.children) {
      final g = OnlineGame.fromSnapshot(c);
      if (g != null) out.add(g);
    }
    out.sort((a, b) => b.lastMoveAt.compareTo(a.lastMoveAt));
    return out;
  }

  /// Admin: forces the outcome of a game ('1-0', '0-1' or '1/2-1/2'). The game becomes finished with reason "admin".
  Future<void> adminDecide(String gameId, String result) => _g(gameId).update({
        'status': 'finished', 'reason': 'admin', 'result': result, 'decidedBy': uid, 'drawOfferBy': null,
      });

  /// Admin: remembers which game replaced this one after a rematch.
  Future<void> adminLinkRematch(String oldId, String newId) => _g(oldId).update({'rematchTo': newId});

  static String reasonText(String? r) {
    switch (r) {
      case 'checkmate': return 'Checkmate';
      case 'stalemate': return 'Stalemate';
      case 'insufficient': return 'Insufficient material';
      case 'repetition': return 'Threefold repetition';
      case 'fifty': return 'Fifty-move rule';
      case 'resignation': return 'Resignation';
      case 'timeout': return 'Timeout';
      case 'agreement': return 'Draw agreed';
      case 'admin': return 'Decided by admin';
      default: return r ?? '';
    }
  }
}
