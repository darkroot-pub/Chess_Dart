import 'dart:async';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import '../../core/constants/constants.dart';
import '../../firebase_options.dart';
import '../../models/models.dart';
import 'realtime_service.dart';

/// Authentication, profiles, cloud progress, friends and leaderboard.
///
/// * Firebase Authentication  -> accounts (e-mail/password, Google, guest)
/// * Cloud Firestore          -> durable, queryable data (profiles, progress, friends, tournaments)
/// * Realtime Database        -> live data (presence, games, matchmaking, challenges); see [RealtimeService] and [GameService]
///
/// When Firebase cannot start, [available] is false and the UI shows an "online unavailable" state;
/// offline play is unaffected.
class FirebaseService {
  static final FirebaseService instance = FirebaseService._();
  FirebaseService._();

  bool available = false;
  String? initError;

  /// Username the user typed on the sign-up form; used when the profile document is created.
  String? preferredName;

  Future<void> init() async {
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
      }
      available = true;
    } catch (e) {
      initError = '$e';
      if (kDebugMode) debugPrint('Firebase init failed: $e');
    }
  }

  FirebaseAuth get auth => FirebaseAuth.instance;
  FirebaseFirestore get db => FirebaseFirestore.instance;
  User? get user => available ? auth.currentUser : null;
  String? get uid => user?.uid;
  bool get signedIn => user != null;
  Stream<User?> get authChanges => auth.authStateChanges();

  CollectionReference<Map<String, dynamic>> get _users => db.collection('users');
  DocumentReference<Map<String, dynamic>> _progressRef(String uid) => _users.doc(uid).collection('private').doc('progress');

  // ------------------------------------------------------------------ errors
  /// Turns Firebase exceptions into short, readable messages for the UI.
  static String friendly(Object e) {
    if (e is FirebaseAuthException) {
      switch (e.code) {
        case 'invalid-email':
          return 'That e-mail address is not valid.';
        case 'user-not-found':
        case 'wrong-password':
        case 'invalid-credential':
          return 'Wrong e-mail or password.';
        case 'email-already-in-use':
          return 'An account with this e-mail already exists.';
        case 'weak-password':
          return 'Password is too weak (use 6+ characters).';
        case 'network-request-failed':
          return 'No internet connection.';
        case 'too-many-requests':
          return 'Too many attempts. Try again in a few minutes.';
        case 'user-disabled':
          return 'This account has been disabled.';
        case 'operation-not-allowed':
          return 'This sign-in method is not enabled in the Firebase console (Authentication -> Sign-in method).';
        default:
          return e.message ?? e.code;
      }
    }
    if (e is FirebaseException) {
      switch (e.code) {
        case 'permission-denied':
          return 'Not allowed. (If this keeps happening, make sure firestore.rules and database.rules.json are deployed.)';
        case 'unavailable':
        case 'network-error':
          return 'No connection to the server. Check your internet and try again.';
        case 'failed-precondition':
          return e.message ?? 'A required Firestore index is missing. Deploy firestore.indexes.json.';
        default:
          return e.message ?? e.code;
      }
    }
    return '$e'.replaceFirst('Exception: ', '');
  }

  // ------------------------------------------------------------------ auth
  Future<void> signUp(String email, String password, String username) async {
    preferredName = username;
    await auth.createUserWithEmailAndPassword(email: email, password: password);
    try { await auth.currentUser?.updateDisplayName(username); } catch (_) {}
  }

  Future<void> signIn(String email, String password) => auth.signInWithEmailAndPassword(email: email, password: password);

  /// Native Google account picker (no browser). Exchanges the Google ID token for a Firebase session.
  Future<void> signInGoogle() async {
    if (FirebaseConfig.googleWebClientId.isEmpty) {
      throw 'Google sign-in is not configured (missing GOOGLE_WEB_CLIENT_ID, see FIREBASE_SETUP.md).';
    }
    final g = GoogleSignIn(serverClientId: FirebaseConfig.googleWebClientId);
    await g.signOut(); // always show the account chooser
    final acct = await g.signIn();
    if (acct == null) return; // user cancelled
    final a = await acct.authentication;
    if (a.idToken == null) throw 'Google did not return an ID token.';
    final cred = GoogleAuthProvider.credential(idToken: a.idToken, accessToken: a.accessToken);
    await auth.signInWithCredential(cred);
  }

  Future<void> signInGuest() async {
    await auth.signInAnonymously();
  }

  Future<void> sendPasswordReset(String email) => auth.sendPasswordResetEmail(email: email);

  Future<void> signOut() async {
    await RealtimeService.instance.stopPresence(); // needs the user's credentials, so before signOut
    try { await GoogleSignIn().signOut(); } catch (_) {}
    await auth.signOut();
  }

  // ------------------------------------------------------------------ usernames & profile
  static final RegExp _nameOk = RegExp(r'^[A-Za-z0-9_.-]{3,20}$');
  static bool validName(String n) => _nameOk.hasMatch(n);

  /// Letters, digits, `_ . -` only (spaces become `_`), 3-20 characters.
  static String cleanName(String raw, {int maxLen = 20}) {
    var s = raw.trim().replaceAll(RegExp(r'\s+'), '_').replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '');
    if (s.length > maxLen) s = s.substring(0, maxLen);
    if (s.length < 3) s = (s + 'Player').substring(0, max(3, min(maxLen, s.length + 6)));
    return s;
  }

  static String _digits(int n) {
    final r = Random();
    return List.generate(n, (_) => r.nextInt(10)).join();
  }

  Future<Map<String, dynamic>>? _ensuring;

  /// Why the last attempt to create/load the profile failed (null when it worked). Shown in the UI.
  String? profileError;

  /// Last error of an action the user ran (e.g. creating a tournament); printed by [diagnose].
  String? lastActionError;

  static const String _rulesMsg =
      'Firestore refused to read/create your profile. The Firestore rules are not published yet: open Firebase console -> '
      'Firestore Database -> Rules, paste firebase/firestore.rules and press Publish (or run the "Deploy Firebase rules" '
      'GitHub workflow). Your login is fine; the profile is created automatically right after.';

  /// Returns the signed-in user's profile, creating it (and reserving the unique username) on first use.
  /// [baseline] carries stats earned offline before the first sign-in; it is only used when the profile is created.
  Future<Map<String, dynamic>> ensureProfile({PlayerStats? baseline}) {
    return _ensuring ??= _ensureTracked(baseline).whenComplete(() => _ensuring = null);
  }

  Future<Map<String, dynamic>> _ensureTracked(PlayerStats? b) async {
    try {
      final p = await _ensureProfile(b);
      profileError = null;
      return p;
    } catch (e) {
      profileError = friendly(e);
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _ensureProfile(PlayerStats? b) async {
    final u = user;
    if (u == null) throw 'Not signed in';
    final ref = _users.doc(u.uid);
    DocumentSnapshot<Map<String, dynamic>> snap;
    try {
      snap = await ref.get();
    } on FirebaseException catch (e) {
      // Reading your own profile is always allowed by the rules, so a denial here means they are not deployed.
      if (e.code == 'permission-denied') throw _rulesMsg;
      rethrow;
    }
    if (snap.exists) return snap.data()!;
    final base = preferredName ?? u.displayName ?? (u.isAnonymous ? 'Guest' : (u.email?.split('@').first ?? 'Player'));
    final photo = u.photoURL;
    String? lastErr;
    for (var i = 0; i < 6; i++) {
      final name = i == 0 ? cleanName(base) : '${cleanName(base, maxLen: 15)}${_digits(4)}';
      final lower = name.toLowerCase();
      final bb = i < 3 ? b : null; // if the offline baseline is rejected by the rules, fall back to a fresh profile
      try {
        if ((await db.collection('usernames').doc(lower).get()).exists) continue; // already taken, try another name
      } on FirebaseException catch (e) {
        if (e.code == 'permission-denied') throw _rulesMsg;
        rethrow;
      }
      final batch = db.batch();
      batch.set(ref, {
        'username': name,
        'usernameLower': lower,
        'avatarUrl': (photo != null && photo.startsWith('https://') && photo.length <= 500) ? photo : '',
        'rating': bb?.rating ?? 1200,
        'played': bb?.played ?? 0,
        'wins': bb?.wins ?? 0,
        'losses': bb?.losses ?? 0,
        'draws': bb?.draws ?? 0,
        'puzzlePoints': bb?.puzzlePoints ?? 0,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      batch.set(db.collection('usernames').doc(lower), {'uid': u.uid});
      try {
        await batch.commit().timeout(const Duration(seconds: 20), onTimeout: () => throw 'No connection to Firestore. Check your internet and try again.');
        preferredName = null;
        return (await ref.get()).data() ?? {'username': name, 'usernameLower': lower};
      } on FirebaseException catch (e) {
        lastErr = '${e.code}: ${e.message}';
        if (e.code != 'permission-denied') rethrow; // permission-denied == username already taken
      }
    }
    throw 'Could not create your profile (${lastErr ?? 'unknown'}). The deployed firestore.rules may be older than the app: publish firebase/firestore.rules again.';
  }

  /// Step-by-step check that tells exactly where Firestore access breaks (shown by the "Diagnose" button).
  Future<String> diagnose() async {
    final u = user;
    if (u == null) return 'Not signed in.';
    final out = StringBuffer('Project: ${Firebase.app().options.projectId}\nUser: ${u.uid}${u.isAnonymous ? ' (guest)' : ''}\n');
    String code(Object e) => e is FirebaseException ? '${e.code} (${e.message})' : '$e';
    Future<void> step(String label, Future<void> Function() f) async {
      try {
        await f().timeout(const Duration(seconds: 15));
        out.writeln('OK    $label');
      } catch (e) {
        out.writeln('FAIL  $label -> ${code(e)}');
      }
    }
    try { await u.getIdToken(true); out.writeln('OK    auth token'); } catch (e) { out.writeln('FAIL  auth token -> ${code(e)}'); }
    await step('read users/${u.uid}', () => _users.doc(u.uid).get());
    await step('read usernames/zzzz', () => db.collection('usernames').doc('zzzz').get());
    final diag = _users.doc(u.uid).collection('private').doc('diag');
    await step('write users/uid/private/diag (simple rule)', () => diag.set({
          'applied': <String>[], 'solved': <String>[], 'ach': <String>[], 'settings': <String, dynamic>{},
          'settingsTs': 0, 'history': <dynamic>[], 'updatedAt': FieldValue.serverTimestamp(),
        }));
    await step('delete users/uid/private/diag', () => diag.delete());
    await step('profile exists with a valid username', () async {
      final d = (await _users.doc(u.uid).get()).data();
      if (d == null) throw 'users/${u.uid} does not exist';
      if (!validName('${d['username']}')) throw 'invalid username ${d['username']}';
    });
    await step('firestore: public tournaments list (needs index)', () => db.collection('tournaments').where('visibility', isEqualTo: 'public').orderBy('createdAt', descending: true).limit(1).get());
    await step('firestore: my hosted tournaments (needs index)', () => db.collection('tournaments').where('hostId', isEqualTo: u.uid).orderBy('createdAt', descending: true).limit(1).get());
    await step('realtime db: read tournamentHosts', () => FirebaseDatabase.instance.ref('tournamentHosts/ZZZZZZ').get());
    await step('realtime db: online query (needs .indexOn online)', () => FirebaseDatabase.instance.ref('status').orderByChild('online').equalTo(true).limitToFirst(1).get());
    await step('realtime db: WRITE tournamentHosts (claims one unused code)', () async {
      final code = 'DG${(DateTime.now().millisecondsSinceEpoch % 10000).toString().padLeft(4, '0')}';
      final r = await FirebaseDatabase.instance.ref('tournamentHosts/$code').runTransaction((cur) => cur != null ? Transaction.abort() : Transaction.success(u.uid));
      if (!r.committed) throw 'transaction not committed';
    });
    out.writeln('\nLast tournament/action error: ${lastActionError ?? 'none'}');
    out.writeln('Last profile error: ${profileError ?? 'none'}');
    out.writeln('\nread FAIL permission-denied = rules not published to THIS project/database, or App Check enforcement is ON for Firestore.');
    out.writeln('read OK but profile fails = rule/data mismatch: send me this report.');
    return out.toString();
  }

  Future<Map<String, dynamic>?> myProfile() async {
    final id = uid;
    if (id == null) return null;
    return (await _users.doc(id).get()).data();
  }

  Future<Map<String, dynamic>?> profile(String id) async => (await _users.doc(id).get()).data();

  /// Several profiles at once (Firestore allows 30 ids per `whereIn`). Result: uid -> profile map (with `id`).
  Future<Map<String, Map<String, dynamic>>> profilesByIds(Iterable<String> ids) async {
    final list = ids.toSet().toList();
    final out = <String, Map<String, dynamic>>{};
    for (var i = 0; i < list.length; i += 30) {
      final chunk = list.sublist(i, min(i + 30, list.length));
      final q = await _users.where(FieldPath.documentId, whereIn: chunk).get();
      for (final d in q.docs) {
        out[d.id] = {'id': d.id, ...d.data()};
      }
    }
    return out;
  }

  Future<void> updateAvatar(String url) async {
    final id = uid;
    if (id == null) return;
    await _users.doc(id).update({'avatarUrl': url, 'updatedAt': FieldValue.serverTimestamp()});
  }

  /// Changes the username atomically (the old name is released, the new one reserved). Throws if taken/invalid.
  Future<String> changeUsername(String raw) async {
    final id = uid;
    if (id == null) throw 'Not signed in';
    final name = raw.trim().replaceAll(RegExp(r'\s+'), '_');
    if (!validName(name)) throw 'Username must be 3-20 characters: letters, numbers, _ . -';
    final lower = name.toLowerCase();
    final cur = await myProfile();
    final oldLower = cur?['usernameLower'] as String?;
    final batch = db.batch();
    if (oldLower != lower) {
      if (oldLower != null) batch.delete(db.collection('usernames').doc(oldLower));
      batch.set(db.collection('usernames').doc(lower), {'uid': id});
    }
    batch.update(_users.doc(id), {'username': name, 'usernameLower': lower, 'updatedAt': FieldValue.serverTimestamp()});
    try {
      await batch.commit();
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') throw 'That username is taken.';
      rethrow;
    }
    return name;
  }

  // ------------------------------------------------------------------ cloud progress
  /// Atomic, idempotent progress sync (one Firestore transaction).
  ///
  /// * [games] / [puzzles] are events the server has not counted yet; each has a unique id and is applied once.
  /// * [ach] / [solved] are merged as sets.
  /// * [settings] replace the cloud copy only when [settingsTs] is newer.
  /// * [history] is merged by game id (newest 50 kept in the cloud).
  /// Returns the authoritative copy in the shape AppState expects: {stats, settings, settings_ts, history}.
  Future<Map<String, dynamic>> syncProgress({
    required List<Map<String, dynamic>> games,
    required List<Map<String, dynamic>> puzzles,
    required List<String> ach,
    required List<String> solved,
    required Map<String, dynamic> settings,
    required int settingsTs,
    required List<Map<String, dynamic>> history,
  }) async {
    final id = uid;
    if (id == null) throw 'Not signed in';
    final uRef = _users.doc(id), pRef = _progressRef(id);
    return db.runTransaction<Map<String, dynamic>>((tx) async {
      final us = await tx.get(uRef);
      final ps = await tx.get(pRef);
      final u = Map<String, dynamic>.from(us.data() ?? {});
      final p = Map<String, dynamic>.from(ps.data() ?? {});
      int n(dynamic v, int d) => v is num ? v.toInt() : d;

      var rating = n(u['rating'], 1200), played = n(u['played'], 0), wins = n(u['wins'], 0);
      var losses = n(u['losses'], 0), draws = n(u['draws'], 0), pp = n(u['puzzlePoints'], 0);
      final applied = <String>{...List<String>.from(p['applied'] ?? const [])};
      final solvedSet = <String>{...List<String>.from(p['solved'] ?? const []), ...solved};
      final achSet = <String>{...List<String>.from(p['ach'] ?? const []), ...ach};

      for (final e in games) {
        final gid = '${e['id']}';
        if (!applied.add(gid)) continue;
        final o = n(e['o'], 0), d = n(e['d'], 0).clamp(-24, 24).toInt();
        played++;
        if (o == 1) { wins++; } else if (o == 0) { draws++; } else { losses++; }
        rating = max(100, rating + d);
      }
      for (final e in puzzles) {
        final pid = '${e['id']}';
        if (solvedSet.add(pid)) pp += n(e['p'], 0).clamp(0, 1000).toInt();
      }
      final appliedList = applied.toList();
      if (appliedList.length > 400) appliedList.removeRange(0, appliedList.length - 400);

      // settings: newest timestamp wins
      var cloudTs = n(p['settingsTs'], 0);
      var cloudSettings = Map<String, dynamic>.from((p['settings'] as Map?) ?? const {});
      if (settingsTs > cloudTs && settings.isNotEmpty) {
        cloudTs = settingsTs;
        cloudSettings = settings;
      }

      // history: merge by id, newest first, keep 50
      final byId = <String, Map<String, dynamic>>{};
      for (final h in List.from(p['history'] ?? const [])) {
        final m = Map<String, dynamic>.from(h as Map);
        byId['${m['id']}'] = m;
      }
      for (final m in history) {
        byId.putIfAbsent('${m['id']}', () => m);
      }
      final merged = byId.values.toList()..sort((a, b) => '${b['date']}'.compareTo('${a['date']}'));
      final hist = merged.take(50).toList();

      tx.update(uRef, {
        'rating': rating, 'played': played, 'wins': wins, 'losses': losses, 'draws': draws, 'puzzlePoints': pp,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      tx.set(pRef, {
        'applied': appliedList, 'solved': solvedSet.toList(), 'ach': achSet.toList(),
        'settings': cloudSettings, 'settingsTs': cloudTs, 'history': hist,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return {
        'stats': {
          'rating': rating, 'played': played, 'wins': wins, 'losses': losses, 'draws': draws, 'puzzlePoints': pp,
          'solved': solvedSet.toList(), 'ach': achSet.toList(),
        },
        'settings': cloudSettings,
        'settings_ts': cloudTs,
        'history': hist,
      };
    });
  }

  // ------------------------------------------------------------------ leaderboard & friends
  Map<String, dynamic> _row(DocumentSnapshot<Map<String, dynamic>> d) => {'id': d.id, ...?d.data()};

  Future<List<Map<String, dynamic>>> leaderboard({bool friends = false}) async {
    if (!friends) {
      final r = await _users.orderBy('rating', descending: true).limit(100).get();
      return r.docs.map(_row).toList();
    }
    final id = uid;
    if (id == null) return [];
    final ids = [id, ...await friendIds()];
    final byId = await profilesByIds(ids);
    final rows = byId.values.toList()..sort((a, b) => (b['rating'] as int).compareTo(a['rating'] as int));
    return rows;
  }

  Future<List<String>> friendIds() async {
    final id = uid;
    if (id == null) return [];
    final r = await _users.doc(id).collection('friends').get();
    return r.docs.map((d) => d.id).toList();
  }

  Future<void> addFriend(String username) async {
    final id = uid;
    if (id == null) throw 'Not signed in';
    final lower = username.trim().toLowerCase();
    final hit = await db.collection('usernames').doc(lower).get();
    final fid = hit.data()?['uid'] as String?;
    if (fid == null) throw 'No player called "$username"';
    if (fid == id) throw 'You cannot add yourself';
    await _users.doc(id).collection('friends').doc(fid).set({'addedAt': FieldValue.serverTimestamp()});
  }

  Future<void> removeFriend(String friendId) async {
    final id = uid;
    if (id == null) return;
    await _users.doc(id).collection('friends').doc(friendId).delete();
  }
}
