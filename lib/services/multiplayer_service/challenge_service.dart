import 'dart:async';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import '../../app/nav.dart';
import '../../screens/multiplayer/online_game_screen.dart';
import 'firebase_service.dart';
import 'game_service.dart';

/// Friend challenges over the Realtime Database (instant, no polling).
///
///   challenges/{toUid}/{id} = {from, minutes, incMs, status: pending|accepted|declined, gameId?, ts}
///
/// * The recipient listens to `challenges/{myUid}`; new pending ones appear as a banner on any screen.
/// * The sender listens to the challenge it sent; when it is accepted the game opens automatically.
/// * The accepting player creates the game (rules verify that a pending challenge from the opponent exists).
class ChallengeService {
  static final ChallengeService instance = ChallengeService._();
  ChallengeService._();

  /// Pending incoming challenges, each: {id, from (uid), minutes, inc (seconds), ts, fromProfile: {username, avatarUrl}}.
  final ValueNotifier<List<Map<String, dynamic>>> incoming = ValueNotifier([]);

  FirebaseService get fb => FirebaseService.instance;
  FirebaseDatabase get _db => FirebaseDatabase.instance;

  String? _uid;
  StreamSubscription<DatabaseEvent>? _sub;
  final Map<String, StreamSubscription<DatabaseEvent>> _sent = {};
  final Set<String> _handled = {};
  final Map<String, Map<String, dynamic>> _profiles = {};

  static const _ttl = Duration(minutes: 5);

  void start() {
    final u = fb.user?.uid;
    if (!fb.available || u == null) return;
    if (_uid == u && _sub != null) return;
    stop();
    _uid = u;
    _sub = _db.ref('challenges/$u').onValue.listen(_onIncoming, onError: (_) {});
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    for (final s in _sent.values) {
      s.cancel();
    }
    _sent.clear();
    _handled.clear();
    _profiles.clear();
    _uid = null;
    incoming.value = [];
  }

  void _toast(String msg) {
    final ctx = navKey.currentContext;
    if (ctx != null) ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
  }

  void _open(String gameId) => navKey.currentState?.push(MaterialPageRoute(builder: (_) => OnlineGameScreen(gameId: gameId)));

  Future<Map<String, dynamic>> _profile(String id) async {
    final c = _profiles[id];
    if (c != null) return c;
    Map<String, dynamic> p = {};
    try { p = await fb.profile(id) ?? {}; } catch (_) {}
    _profiles[id] = p;
    return p;
  }

  Future<void> _onIncoming(DatabaseEvent e) async {
    final v = e.snapshot.value;
    final now = DateTime.now().millisecondsSinceEpoch;
    final list = <Map<String, dynamic>>[];
    if (v is Map) {
      for (final entry in v.entries) {
        final id = '${entry.key}';
        final c = entry.value;
        if (c is! Map || c['status'] != 'pending') continue;
        final ts = c['ts'] is num ? (c['ts'] as num).toInt() : 0;
        if (ts != 0 && now - ts > _ttl.inMilliseconds) {
          _db.ref('challenges/$_uid/$id').remove().catchError((_) {}); // expired: clean up
          continue;
        }
        if (_handled.contains(id)) continue;
        final from = '${c['from']}';
        final prof = await _profile(from);
        list.add({
          'id': id,
          'from': from,
          'minutes': c['minutes'],
          'inc': ((c['incMs'] as num?) ?? 0).toInt() ~/ 1000,
          'ts': ts,
          'fromProfile': prof,
        });
      }
    }
    list.sort((a, b) => (a['ts'] as int).compareTo(b['ts'] as int));
    incoming.value = list;
  }

  /// Sends a challenge and watches it: when accepted the game opens, when declined a message is shown.
  Future<void> send(String toId, int minutes, int incSec) async {
    final me = fb.user?.uid;
    if (me == null) throw 'Not signed in';
    if (toId == me) throw 'You cannot challenge yourself';
    final ref = _db.ref('challenges/$toId').push();
    final id = ref.key!;
    await ref.set({'from': me, 'minutes': minutes, 'incMs': incSec * 1000, 'status': 'pending', 'ts': ServerValue.timestamp});
    final toName = (await _profile(toId))['username'] ?? 'Player';
    late StreamSubscription<DatabaseEvent> sub;
    sub = ref.onValue.listen((e) {
      final v = e.snapshot.value;
      if (v is! Map) { // deleted (expired / cleaned up)
        sub.cancel();
        _sent.remove(id);
        return;
      }
      final st = v['status'];
      if (st == 'accepted' && v['gameId'] != null) {
        _toast('$toName accepted your challenge!');
        _open('${v['gameId']}');
        sub.cancel();
        _sent.remove(id);
        ref.remove().catchError((_) {});
      } else if (st == 'declined') {
        _toast('$toName declined your challenge');
        sub.cancel();
        _sent.remove(id);
        ref.remove().catchError((_) {});
      }
    }, onError: (_) {});
    _sent[id] = sub;
    // stop watching after the challenge has expired
    Timer(_ttl, () {
      _sent.remove(id)?.cancel();
      ref.remove().catchError((_) {});
    });
  }

  Future<void> respond(Map<String, dynamic> c, bool accept) async {
    final id = c['id'] as String;
    final me = fb.user?.uid;
    if (me == null) return;
    _handled.add(id);
    incoming.value = incoming.value.where((e) => e['id'] != id).toList();
    final ref = _db.ref('challenges/$me/$id');
    try {
      if (!accept) {
        await ref.update({'status': 'declined'});
        return;
      }
      final gid = await GameService.instance.createChallengeGame(
        challengeId: id,
        fromUid: c['from'] as String,
        minutes: (c['minutes'] as num).toInt(),
        incMs: ((c['inc'] as num).toInt()) * 1000,
      );
      await ref.update({'status': 'accepted', 'gameId': gid});
      _open(gid);
    } catch (e) {
      _toast(FirebaseService.friendly(e));
    }
  }
}
