import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../notification_service.dart';
import 'tournament_service.dart';

/// Watches the tournaments the signed-in user joined and raises notifications:
///  * a planned reminder for the start time (also when the app is closed),
///  * "tournament started" / "round N started" the moment the host starts them,
///  * "your match is ready" when a game of yours is created, and "rematch" when it is replayed.
class TournamentWatcher {
  static final TournamentWatcher instance = TournamentWatcher._();
  TournamentWatcher._();

  final Map<String, StreamSubscription<Tournament?>> _tSubs = {};
  final Map<String, StreamSubscription<List<TPairing>>> _pSubs = {};
  final Map<String, int> _pRound = {}; // round whose pairings are being watched
  StreamSubscription<User?>? _auth;
  Timer? _timer;
  String? _uid;
  SharedPreferences? _prefs;
  bool _started = false;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      _prefs = await SharedPreferences.getInstance();
      _auth = FirebaseAuth.instance.authStateChanges().listen((u) {
        if (u?.uid == _uid) return;
        _stopAll();
        _uid = u?.uid;
        if (_uid != null) refresh();
      });
      _timer = Timer.periodic(const Duration(minutes: 2), (_) => refresh());
    } catch (e) {
      debugPrint('TournamentWatcher not started: $e');
      _started = false;
    }
  }

  void _stopAll() {
    for (final s in _tSubs.values) { s.cancel(); }
    for (final s in _pSubs.values) { s.cancel(); }
    _tSubs.clear();
    _pSubs.clear();
    _pRound.clear();
  }

  /// Re-reads which tournaments the user is in and (un)subscribes accordingly.
  Future<void> refresh() async {
    final uid = _uid;
    if (uid == null) return;
    try {
      final list = await TournamentService.instance.joined(uid);
      final live = list.where((t) => !t.finished && !t.cancelled).map((t) => t.id).toSet();
      for (final id in _tSubs.keys.toList()) {
        if (!live.contains(id)) {
          _tSubs.remove(id)?.cancel();
          _pSubs.remove(id)?.cancel();
          _pRound.remove(id);
          await _cancelReminders(id);
        }
      }
      for (final id in live) {
        if (_tSubs.containsKey(id)) continue;
        _tSubs[id] = TournamentService.instance.watch(id).listen((t) => _onTournament(t), onError: (_) {});
      }
    } catch (e) {
      debugPrint('TournamentWatcher.refresh: $e');
    }
  }

  // ------------------------------------------------------------------ reminders
  static int _remId(String tid, int n) => NotificationService.idFor(tid, n);

  Future<void> _cancelReminders(String tid) async {
    await NotificationService.instance.cancel(_remId(tid, 1));
    await NotificationService.instance.cancel(_remId(tid, 2));
  }

  Future<void> _scheduleReminders(Tournament t) async {
    final at = t.startsAt;
    await _cancelReminders(t.id);
    if (at == null) return;
    final n = NotificationService.instance;
    await n.schedule(id: _remId(t.id, 1), title: 'Tournament starts in 10 minutes', body: '${t.name} - get ready!', when: at.subtract(const Duration(minutes: 10)), payload: 't:${t.id}');
    await n.schedule(id: _remId(t.id, 2), title: 'Tournament time!', body: '${t.name} is scheduled to start now. Open it and wait for the host.', when: at, payload: 't:${t.id}');
  }

  // ------------------------------------------------------------------ tournament changes
  bool _seen(String key) => _prefs?.getBool('tw_$key') ?? false;
  void _mark(String key) => _prefs?.setBool('tw_$key', true);

  Future<void> _onTournament(Tournament? t) async {
    if (t == null) return;
    final n = NotificationService.instance;
    if (t.inRegistration) {
      await _scheduleReminders(t);
      return;
    }
    await _cancelReminders(t.id);
    if (t.cancelled) {
      if (!_seen('${t.id}:cancelled')) {
        _mark('${t.id}:cancelled');
        await n.show(id: NotificationService.idFor('${t.id}:c'), title: 'Tournament cancelled', body: '${t.name} was cancelled by the host.', payload: 't:${t.id}');
      }
      return;
    }
    if (t.finished) {
      if (!_seen('${t.id}:finished')) {
        _mark('${t.id}:finished');
        await n.show(id: NotificationService.idFor('${t.id}:f'), title: 'Tournament finished', body: t.winnerName == null ? '${t.name} is over.' : '${t.name}: ${t.winnerName} wins!', payload: 't:${t.id}');
      }
      return;
    }
    if (t.running && t.currentRound >= 1) {
      final key = '${t.id}:round${t.currentRound}';
      if (!_seen(key)) {
        _mark(key);
        await n.show(
          id: NotificationService.idFor(key),
          title: t.currentRound == 1 ? 'Tournament started!' : 'Round ${t.currentRound} started',
          body: t.currentRound == 1 ? '${t.name} has begun. Good luck!' : '${t.name}: round ${t.currentRound} of ${t.rounds} is on.',
          payload: 't:${t.id}',
        );
      }
      _watchRound(t);
    }
  }

  void _watchRound(Tournament t) {
    if (_pRound[t.id] == t.currentRound && _pSubs.containsKey(t.id)) return;
    _pSubs.remove(t.id)?.cancel();
    _pRound[t.id] = t.currentRound;
    _pSubs[t.id] = TournamentService.instance.watchRound(t.id, t.currentRound).listen((list) => _onPairings(t, list), onError: (_) {});
  }

  // ------------------------------------------------------------------ my match
  Future<void> _onPairings(Tournament t, List<TPairing> list) async {
    final uid = _uid;
    if (uid == null) return;
    for (final p in list) {
      if (p.isBye || p.gameId == null || p.result != null) continue;
      if (p.white != uid && p.black != uid) continue;
      final key = 'm_${t.id}_${p.round}_${p.board}';
      final last = _prefs?.getString(key);
      if (last == p.gameId) continue;
      _prefs?.setString(key, p.gameId!);
      final opp = p.white == uid ? p.blackName : p.whiteName;
      final colour = p.white == uid ? 'White' : 'Black';
      await NotificationService.instance.show(
        id: NotificationService.idFor(key),
        title: last == null ? 'Your match is ready' : 'Your match was replayed',
        body: '${t.name} - round ${p.round}: you play $colour against $opp.',
        payload: 'g:${p.gameId}',
      );
    }
  }
}
