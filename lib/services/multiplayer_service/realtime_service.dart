import 'dart:async';
import 'package:firebase_database/firebase_database.dart';

/// Realtime Database helpers shared by the multiplayer features: server clock and online presence.
///
/// Presence lives at `status/{uid} = {online: bool, lastSeen: serverTimestamp}`. `onDisconnect()` flips it to
/// offline on the server, so a crashed or killed app never stays "online".
class RealtimeService {
  static final RealtimeService instance = RealtimeService._();
  RealtimeService._();

  FirebaseDatabase get db => FirebaseDatabase.instance;

  int _offset = 0;
  String? _uid;
  StreamSubscription<DatabaseEvent>? _connSub, _offsetSub;

  /// Current time on the Firebase server (ms since epoch), estimated from `.info/serverTimeOffset`.
  /// Game clocks use this so a phone with a wrong clock cannot gain or lose time.
  int get serverNow => DateTime.now().millisecondsSinceEpoch + _offset;

  /// True while the app is connected to the Realtime Database.
  Stream<bool> get connection => db.ref('.info/connected').onValue.map((e) => e.snapshot.value == true);

  void startPresence(String uid) {
    if (_uid == uid && _connSub != null) return;
    _cancelSubs();
    _uid = uid;
    final me = db.ref('status/$uid');
    _offsetSub = db.ref('.info/serverTimeOffset').onValue.listen((e) {
      final v = e.snapshot.value;
      if (v is num) _offset = v.toInt();
    }, onError: (_) {});
    _connSub = db.ref('.info/connected').onValue.listen((e) async {
      if (e.snapshot.value != true) return;
      try {
        await me.onDisconnect().set({'online': false, 'lastSeen': ServerValue.timestamp});
        await me.set({'online': true, 'lastSeen': ServerValue.timestamp});
      } catch (_) {}
    }, onError: (_) {});
  }

  void _cancelSubs() {
    _connSub?.cancel();
    _offsetSub?.cancel();
    _connSub = null;
    _offsetSub = null;
  }

  /// Marks the user offline. Call BEFORE signing out (the write needs the user's credentials).
  Future<void> stopPresence() async {
    final id = _uid;
    _cancelSubs();
    _uid = null;
    if (id == null) return;
    try {
      await db.ref('status/$id').set({'online': false, 'lastSeen': ServerValue.timestamp});
    } catch (_) {}
  }

  /// Uids that are online right now (at most [limit]).
  Future<List<String>> onlineUids({int limit = 60}) async {
    final out = <String>[];
    try {
      final snap = await db.ref('status').orderByChild('online').equalTo(true).limitToFirst(limit).get();
      for (final c in snap.children) {
        final k = c.key;
        if (k != null) out.add(k);
      }
    } catch (_) {
      // The published rules have no ".indexOn": "online" for /status (firebase/database.rules.json has it).
      // Fall back to reading the newest entries and filtering here, so the lobby still works.
      final snap = await db.ref('status').orderByKey().limitToLast(200).get();
      for (final c in snap.children) {
        final v = c.value;
        if (c.key != null && v is Map && v['online'] == true) out.add(c.key!);
        if (out.length >= limit) break;
      }
    }
    return out;
  }

  /// Live online flag for one user.
  Stream<bool> watchOnline(String uid) =>
      db.ref('status/$uid/online').onValue.map((e) => e.snapshot.value == true);

  /// One-shot map uid -> online for several users (used by the friends list).
  Future<Map<String, bool>> onlineMap(Iterable<String> uids) async {
    final out = <String, bool>{};
    await Future.wait(uids.map((u) async {
      try {
        final s = await db.ref('status/$u/online').get();
        out[u] = s.value == true;
      } catch (_) {
        out[u] = false;
      }
    }));
    return out;
  }
}
