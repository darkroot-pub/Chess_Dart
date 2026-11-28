import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/constants/constants.dart';
import '../../core/theme/app_theme.dart';
import '../../services/multiplayer_service/firebase_service.dart';
import '../../services/multiplayer_service/game_service.dart';
import '../../services/multiplayer_service/realtime_service.dart';
import '../../widgets/cards/common.dart';
import '../../widgets/cards/ui_kit.dart';
import '../../providers/app_state.dart';
import '../tournament/tournaments_screen.dart';
import 'friends_screen.dart';
import 'online_game_screen.dart';

class OnlineHubScreen extends StatefulWidget {
  const OnlineHubScreen({super.key});
  @override
  State<OnlineHubScreen> createState() => _OnlineHubScreenState();
}

class _OnlineHubScreenState extends State<OnlineHubScreen> {
  final sb = FirebaseService.instance;
  final email = TextEditingController(), pass = TextEditingController(), name = TextEditingController(), code = TextEditingController();
  bool busy = false, signUp = false;
  int tc = 4; // index into kTimeControls
  String? error;
  List<Map<String, dynamic>> players = [];
  Timer? _t;

  StreamSubscription? _authSub;

  @override
  void initState() {
    super.initState();
    try { email.text = context.read<AppState>().storage.lastEmail; } catch (_) {}
    if (sb.available) {
      _authSub = sb.authChanges.listen((u) {
        if (mounted) { setState(() => error = null); if (u != null) { _checkProfile(); _refresh(); } }
      });
    }
    if (sb.available && sb.signedIn) { _checkProfile(); _refresh(); }
    _t = Timer.periodic(const Duration(seconds: 20), (_) { if (mounted && sb.signedIn) _refresh(); });
  }

  @override
  void dispose() {
    _t?.cancel();
    _authSub?.cancel();
    super.dispose();
  }

  /// Makes sure the Firestore profile (users/{uid} + usernames/{name}) exists; failures show up in a banner with Retry.
  Future<void> _checkProfile() async {
    if (!sb.signedIn) return;
    try { await sb.ensureProfile(); } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    if (!sb.signedIn) return;
    try {
      final me = sb.uid;
      final ids = (await RealtimeService.instance.onlineUids()).where((u) => u != me).toList();
      final profs = await sb.profilesByIds(ids);
      final p = profs.values.toList()..sort((a, b) => ((b['rating'] ?? 0) as num).compareTo((a['rating'] ?? 0) as num));
      if (mounted) setState(() => players = p);
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load players: ${FirebaseService.friendly(e)}');
    }
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() { busy = true; error = null; });
    String? err;
    try {
      await f();
    } catch (e) {
      err = FirebaseService.friendly(e);
    }
    if (mounted) setState(() { busy = false; if (err != null) error = err; });
  }

  void _openGame(String id, {String? code}) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => OnlineGameScreen(gameId: id, roomCode: code)));

  @override
  Widget build(BuildContext context) {
    if (!sb.available) {
      return Scaffold(
        appBar: AppBar(title: const Text('Online Multiplayer')),
        body: EmptyState(
          icon: Icons.cloud_off,
          title: 'Online play is not configured',
          message: sb.initError != null ? 'Could not connect to Firebase:\n${sb.initError}' : 'Firebase did not start. Offline games, puzzles and analysis still work.\n\nSee FIREBASE_SETUP.md to enable online play.',
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Online Multiplayer'), actions: [
        if (sb.signedIn) IconButton(icon: const Icon(Icons.logout), tooltip: 'Sign out', onPressed: () async { await sb.signOut(); if (mounted) setState(() {}); }),
      ]),
      body: SafeArea(child: sb.signedIn ? _lobby() : _auth()),
    );
  }

  Widget _auth() => ListView(padding: const EdgeInsets.all(16), children: [
        Reveal(
          child: Container(
            height: 190,
            margin: const EdgeInsets.only(bottom: 16),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(26), boxShadow: const [BoxShadow(color: Color(0x332563EB), blurRadius: 18, offset: Offset(0, 8))]),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(26),
              child: Stack(fit: StackFit.expand, children: [
                Image.asset('assets/images/banner_auth.jpg', fit: BoxFit.cover),
                const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x00000000), Color(0x99000000)]))),
                const Positioned(left: 18, bottom: 14, right: 18, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Play chess online', style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w900)),
                  Text('Challenge friends and climb the ranks', style: TextStyle(color: Color(0xE6FFFFFF), fontSize: 13.5)),
                ])),
              ]),
            ),
          ),
        ),
        Text(signUp ? 'Create your account' : 'Welcome back', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 12),
        if (signUp) TextField(controller: name, decoration: const InputDecoration(labelText: 'Username', border: OutlineInputBorder())),
        if (signUp) const SizedBox(height: 10),
        TextField(controller: email, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder())),
        const SizedBox(height: 10),
        TextField(controller: pass, obscureText: true, decoration: const InputDecoration(labelText: 'Password (6+ chars)', border: OutlineInputBorder())),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: const TextStyle(color: C.error))),
        const SizedBox(height: 12),
        ElevatedButton(
          onPressed: busy ? null : () => _run(() async {
            if (signUp) {
              final n = name.text.trim();
              if (n.isNotEmpty && !FirebaseService.validName(n.replaceAll(' ', '_'))) throw 'Username must be 3-20 characters: letters, numbers, _ . -';
              await sb.signUp(email.text.trim(), pass.text, n.isEmpty ? 'Player${DateTime.now().millisecond}' : n);
            } else {
              await sb.signIn(email.text.trim(), pass.text);
            }
            await sb.ensureProfile(); // creates the profile if missing; shows the real reason if it cannot
            try { context.read<AppState>().storage.setLastEmail(email.text.trim()); } catch (_) {}
            await _refresh();
          }),
          child: Text(signUp ? 'Create account' : 'Sign in'),
        ),
        TextButton(onPressed: () => setState(() => signUp = !signUp), child: Text(signUp ? 'I already have an account' : 'Create a new account')),
        if (!signUp) TextButton(onPressed: busy ? null : () => _run(() async {
          if (email.text.trim().isEmpty) throw 'Enter your e-mail first.';
          await sb.sendPasswordReset(email.text.trim());
          if (mounted) snack(context, 'Password reset e-mail sent');
        }), child: const Text('Forgot password?')),
        const Divider(),
        OutlinedButton.icon(icon: const Icon(Icons.g_mobiledata, size: 28), label: const Text('Continue with Google'), onPressed: busy ? null : () => _run(() async { await sb.signInGoogle(); })),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: busy ? null : () => _run(() async { await sb.signInGuest(); await sb.ensureProfile(); await _refresh(); }), child: const Text('Continue as guest')),
      ]);

  Widget _lobby() => RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(padding: const EdgeInsets.all(16), children: [
          if (sb.profileError != null)
            Card(
              color: const Color(0xFFFEF2F2),
              child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Your profile could not be created', style: TextStyle(fontWeight: FontWeight.w800, color: C.error)),
                const SizedBox(height: 4),
                Text(sb.profileError!, style: const TextStyle(fontSize: 13)),
                const SizedBox(height: 8),
                Wrap(spacing: 8, children: [
                  FilledButton(onPressed: busy ? null : () => _run(() async { await sb.ensureProfile(); await _refresh(); }), child: const Text('Retry')),
                  OutlinedButton(
                    onPressed: () async {
                      final r = await sb.diagnose();
                      if (!mounted) return;
                      showDialog<void>(context: context, builder: (c) => AlertDialog(
                        title: const Text('Diagnostics'),
                        content: SingleChildScrollView(child: SelectableText(r, style: const TextStyle(fontSize: 12, fontFamily: 'monospace'))),
                        actions: [
                          TextButton(onPressed: () { Clipboard.setData(ClipboardData(text: r)); Navigator.pop(c); }, child: const Text('Copy')),
                          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
                        ],
                      ));
                    },
                    child: const Text('Diagnose'),
                  ),
                ]),
              ])),
            ),
          if (error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(error!, style: const TextStyle(color: C.error))),
          const Text('Time control', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (int i = 0; i < kTimeControls.length - 1; i++) ChoicePill(kTimeControls[i].label, tc == i, () => setState(() => tc = i)),
          ]),
          const SizedBox(height: 14),
          BannerCard(
            image: 'assets/images/banner_online.jpg',
            title: 'Quick Match',
            subtitle: 'Find an opponent instantly',
            height: 132,
            cta: busy ? 'Searching…' : 'Play',
            onTap: () { if (!busy) _run(() async => _openGame(await GameService.instance.quickMatch(kTimeControls[tc].minutes, kTimeControls[tc].inc))); },
          ),
          NavTile(icon: Icons.emoji_events, color: C.warning, title: 'Tournaments', subtitle: 'Join or host Swiss, round-robin and knockout events', onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TournamentsScreen()))),
          NavTile(icon: Icons.group, color: C.success, title: 'Friends & Challenges', subtitle: 'Challenge friends, get invitations', onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FriendsScreen()))),
          AppCard(
            child: Column(children: [
              Row(children: [const IconBubble(Icons.group, color: C.secondary), const SizedBox(width: 12), const Expanded(child: Text('Play with Friends\nPrivate room with a code', style: TextStyle(fontWeight: FontWeight.w700)))]),
              const SizedBox(height: 10),
              OutlinedButton(onPressed: busy ? null : () => _run(() async { final (id, rc) = await GameService.instance.createRoom(kTimeControls[tc].minutes, kTimeControls[tc].inc); _openGame(id, code: rc); }), child: const Text('Create private room')),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: TextField(controller: code, maxLength: 12, inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]'))], textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'Room code', isDense: true, counterText: '', border: OutlineInputBorder()))),
                const SizedBox(width: 8),
                FilledButton(onPressed: busy ? null : () => _run(() async => _openGame(await GameService.instance.joinRoom(code.text))), child: const Text('Join')),
              ]),
            ]),
          ),
          Row(children: [
            const Expanded(child: Text('Online players', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
            IconButton(icon: const Icon(Icons.person_add_alt), tooltip: 'Add friend', onPressed: _addFriend),
          ]),
          if (players.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('Nobody else is online right now.', style: TextStyle(color: C.text2))),
          for (final p in players)
            AppCard(
              padding: const EdgeInsets.all(10),
              child: Row(children: [
                Avatar(p['username'] ?? '?', url: p['avatarUrl'] as String?),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(p['username'] ?? '?', style: const TextStyle(fontWeight: FontWeight.w700)), Text('(${p['rating']}) · ${p['played'] ?? 0} games', style: const TextStyle(color: C.text2, fontSize: 12))])),
                const Icon(Icons.circle, color: C.success, size: 10),
                const SizedBox(width: 4),
                const Text('Online', style: TextStyle(color: C.success, fontSize: 12)),
                const SizedBox(width: 6),
                FilledButton.tonal(style: FilledButton.styleFrom(visualDensity: VisualDensity.compact), onPressed: () => showChallengeSheet(context, p['id'] as String, '${p['username']}'), child: const Text('Challenge')),
              ]),
            ),
        ]),
      );

  Future<void> _addFriend() async {
    final c = TextEditingController();
    final n = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Add friend'),
        content: TextField(controller: c, decoration: const InputDecoration(labelText: 'Username')),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), TextButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('Add'))],
      ),
    );
    if (n == null || n.isEmpty) return;
    try {
      await sb.addFriend(n);
      if (mounted) snack(context, 'Friend added');
    } catch (e) {
      if (mounted) snack(context, FirebaseService.friendly(e));
    }
  }
}
