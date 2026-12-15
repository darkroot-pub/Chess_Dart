import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import '../notification_service.dart';
import 'firebase_service.dart';
import 'game_service.dart';

class _Seen {
  int n;
  int resumes;
  String? resumeBy;
  _Seen(this.n, this.resumes, this.resumeBy);
}

/// Notifications for your online games while the app is running (also in the background): "your move" when you are not
/// looking at the game, and "your opponent asks to continue the game" after a timeout.
class GameWatcher {
  static final GameWatcher instance = GameWatcher._();
  GameWatcher._();

  final Map<String, StreamSubscription<OnlineGame?>> _subs = {};
  final Map<String, _Seen> _seen = {};
  final Map<String, String> _names = {};
  StreamSubscription<User?>? _auth;
  Timer? _timer;
  String? _uid;
  bool _started = false;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      _auth = FirebaseAuth.instance.authStateChanges().listen((u) {
        if (u?.uid == _uid) return;
        _stopAll();
        _uid = u?.uid;
        if (_uid != null) refresh();
      });
      _timer = Timer.periodic(const Duration(minutes: 1), (_) => refresh());
    } catch (e) {
      debugPrint('GameWatcher not started: $e');
      _started = false;
    }
  }

  void _stopAll() {
    for (final s in _subs.values) {
      s.cancel();
    }
    _subs.clear();
    _seen.clear();
  }

  Future<void> refresh() async {
    final me = _uid;
    if (me == null) return;
    try {
      final list = await GameService.instance.myGames();
      final ids = {for (final g in list) g.id};
      for (final id in _subs.keys.toList()) {
        if (!ids.contains(id)) {
          _subs.remove(id)?.cancel();
          _seen.remove(id);
        }
      }
      for (final id in ids) {
        if (_subs.containsKey(id)) continue;
        _subs[id] = GameService.instance.watch(id).listen((g) => _on(g), onError: (_) {});
      }
    } catch (e) {
      debugPrint('GameWatcher.refresh: $e');
    }
  }

  Future<String> _opponentName(OnlineGame g) async {
    final me = _uid;
    final id = g.white == me ? (g.black ?? '') : g.white;
    final cached = _names[id];
    if (cached != null) return cached;
    try {
      final p = await FirebaseService.instance.profilesByIds([id]);
      final n = '${p[id]?['username'] ?? 'Your opponent'}';
      _names[id] = n;
      return n;
    } catch (_) {
      return 'Your opponent';
    }
  }

  Future<void> _on(OnlineGame? g) async {
    final me = _uid;
    if (g == null || me == null || !g.isPlayer(me)) return;
    final prev = _seen[g.id];
    _seen[g.id] = _Seen(g.n, g.resumes, g.resumeBy);
    final ns = NotificationService.instance;
    final myColor = g.white == me ? 'w' : 'b';
    if (g.finished) GameService.onFinished?.call(g); // saved to the history on this phone (once per game id)

    // your move
    if (prev != null && g.active && g.n > prev.n && g.turn == myColor && !GameService.viewing.contains(g.id)) {
      final opp = await _opponentName(g);
      await ns.show(id: NotificationService.idFor('game:${g.id}:move'), title: 'Your move', body: 'vs $opp - tap to play.', payload: 'g:${g.id}');
    }
    // the opponent wants to continue a game that ended on time
    if (g.endedOnTime && g.resumeBy != null && g.resumeBy != me && g.resumeBy != prev?.resumeBy && !GameService.viewing.contains(g.id)) {
      final opp = await _opponentName(g);
      await ns.show(id: NotificationService.idFor('game:${g.id}:resume'), title: 'Continue the game?', body: '$opp asks to play on after the time ran out.', payload: 'g:${g.id}');
    }
    // the game was resumed
    if (prev != null && g.active && g.resumes > prev.resumes && !GameService.viewing.contains(g.id)) {
      final opp = await _opponentName(g);
      await ns.show(id: NotificationService.idFor('game:${g.id}:resumed'), title: 'Game resumed', body: g.turn == myColor ? 'vs $opp - it is your move.' : 'vs $opp - waiting for their move.', payload: 'g:${g.id}');
    }
  }
}
