import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import '../../app/nav.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/app_state.dart';
import '../../services/multiplayer_service/firebase_service.dart';
import '../../widgets/cards/common.dart';
import '../../widgets/cards/ui_kit.dart';

/// First-run onboarding shown before [MainShell]: swipeable feature previews,
/// then sign in (Google / email-password / guest) or explore offline.
/// Finishing (or skipping) marks the app onboarded; it never forces an account.
class OnboardingScreen extends StatefulWidget {
  final VoidCallback? onContinue; // called when onboarding finishes; default: replace with MainShell
  final bool firstRun;
  const OnboardingScreen({super.key, this.onContinue, this.firstRun = true});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _page = PageController();
  final _fb = FirebaseService.instance;
  int _step = 0; // 0..3 previews, last page = sign in
  bool _busy = false;
  bool _signUp = false;
  String _error = '';
  final _email = TextEditingController(), _pass = TextEditingController(), _name = TextEditingController();

  static const _pages = <(String, String, String)>[
    ('assets/images/onboarding_learn.svg', 'Learn & play chess', 'Chess vs AI in four levels, puzzles, lessons, move review — all offline.'),
    ('assets/images/onboarding_ai.svg', 'A sharp offline opponent', 'The Stockfish engine downloads once; then Dark Chess AI works anywhere, no internet.'),
    ('assets/images/onboarding_tournament.svg', 'Online & tournaments', 'Play friends, join Swiss, round-robin and knockout tournaments, spectate live boards and chat.'),
    ('assets/images/onboarding_review.svg', 'Review every move', 'Step through every match like chess.com, analyse, track rating and achievements.'),
  ];

  int get _lastSignInStep => _pages.length; // index of the sign-in page
  int get _pageCount => _pages.length + 1;

  Future<void> _finish({bool skipped = false}) async {
    // Mark onboarded regardless of sign-in choice.
    try {
      await context.read<AppState>().storage.setOnboarded();
    } catch (_) {}
    if (!mounted) return;
    final go = widget.onContinue;
    if (go != null) {
      go();
    } else if (navKey.currentState != null) {
      navKey.currentState!.pushReplacementNamed('/');
    }
  }

  Future<void> _run(Future<void> Function() action, {bool finish = true}) async {
    if (_busy) return;
    setState(() { _busy = true; _error = ''; });
    try {
      await action();
      if (!mounted) return;
      if (finish) await _finish();
    } catch (e) {
      if (mounted) setState(() => _error = FirebaseService.friendly(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _next() {
    if (_step < _pageCount - 1) {
      _page.nextPage(duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
    }
  }

  @override
  void dispose() {
    _page.dispose();
    _email.dispose();
    _pass.dispose();
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onSignInStep = _step == _lastSignInStep;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, stops: [0, 0.35], colors: [Color(0xFFE8F0FF), C.bg])),
        child: SafeArea(
          child: Column(children: [
            // Skip
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                child: onSignInStep
                    ? const SizedBox(height: 40)
                    : TextButton(onPressed: _busy ? null : () => _finish(skipped: true), child: const Text('Skip')),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _page,
                itemCount: _pageCount,
                onPageChanged: (i) => setState(() { _step = i; _error = ''; }),
                itemBuilder: (_, i) => i < _pages.length ? _previewPage(_pages[i]) : _signInPage(),
              ),
            ),
            // Page dots
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                for (var i = 0; i < _pageCount; i++)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOutCubic,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    width: i == _step ? 24 : 8,
                    height: 8,
                    decoration: BoxDecoration(color: i == _step ? C.primary : C.border, borderRadius: BorderRadius.circular(4)),
                  ),
              ]),
            ),
            // Bottom CTA on preview pages
            if (!onSignInStep)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
                child: Column(children: [
                  SizedBox(width: double.infinity, child: ElevatedButton(onPressed: _busy ? null : _next, child: Text(_step == _pages.length - 1 ? 'Get started' : 'Next'))),
                  const SizedBox(height: 6),
                  TextButton(onPressed: _busy ? null : () => _finish(skipped: true), child: const Text('Continue without signing in')),
                ]),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _previewPage((String, String, String) p) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Container(
            width: 160,
            height: 134,
            decoration: const BoxDecoration(color: C.softBlue, shape: BoxShape.circle, boxShadow: [BoxShadow(color: Color(0x1F2563EB), blurRadius: 24, offset: Offset(0, 8))]),
            child: SvgPicture.asset(p.$1, width: 150, height: 125, fit: BoxFit.contain),
          ),
          const SizedBox(height: 26),
          Text(p.$2, textAlign: TextAlign.center, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900, letterSpacing: -0.4)),
          const SizedBox(height: 12),
          Text(p.$3, textAlign: TextAlign.center, style: const TextStyle(color: C.text2, fontSize: 15.5, height: 1.4)),
        ]),
      );

  Widget _signInPage() => ListView(padding: const EdgeInsets.fromLTRB(24, 8, 24, 24), shrinkWrap: true, children: [
        const SizedBox(height: 8),
        Center(child: SvgPicture.asset('assets/images/onboarding_signin.svg', width: 150, height: 125, fit: BoxFit.contain)),
        const SizedBox(height: 20),
        const Text('Save your progress', textAlign: TextAlign.center, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900, letterSpacing: -0.4)),
        const SizedBox(height: 10),
        const Text('Sign in to sync rating, history, friends and tournaments across devices. Or keep playing offline.', textAlign: TextAlign.center, style: TextStyle(color: C.text2, fontSize: 15, height: 1.4)),
        const SizedBox(height: 24),
        OutlinedButton.icon(
          icon: const Icon(Icons.g_mobiledata, size: 28),
          label: const Text('Continue with Google'),
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: _busy ? null : () => _run(() => _fb.signInGoogle()),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: _busy ? null : () => _run(() => _fb.signInGuest()),
            child: const Text('Continue as guest'),
          ),
        ),
        const SizedBox(height: 14),
        const Divider(),
        const SizedBox(height: 6),
        if (_signUp) TextField(controller: _name, decoration: const InputDecoration(labelText: 'Username', border: OutlineInputBorder())),
        if (_signUp) const SizedBox(height: 10),
        TextField(controller: _email, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder())),
        const SizedBox(height: 10),
        TextField(controller: _pass, obscureText: true, decoration: const InputDecoration(labelText: 'Password (6+ chars)', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        ElevatedButton(
          onPressed: _busy
              ? null
              : () => _run(() async {
                    if (_signUp) {
                      final n = _name.text.trim();
                      if (n.isNotEmpty && !FirebaseService.validName(n)) throw 'Username must be 3-20 characters: letters, numbers, _ . -';
                      await _fb.signUp(_email.text.trim(), _pass.text, n.isEmpty ? 'Player${DateTime.now().millisecond}' : n);
                    } else {
                      await _fb.signIn(_email.text.trim(), _pass.text);
                    }
                  }),
          child: Text(_signUp ? 'Create account' : 'Sign in'),
        ),
        TextButton(onPressed: _busy ? null : () => setState(() => _signUp = !_signUp), child: Text(_signUp ? 'I already have an account' : 'Create a new account')),
        if (!_signUp)
          TextButton(
            onPressed: _busy
                ? null
                : () => _run(() async {
                      if (_email.text.trim().isEmpty) throw 'Enter your e-mail first.';
                      await _fb.sendPasswordReset(_email.text.trim());
                    }, finish: false),
            child: const Text('Forgot password?'),
          ),
        if (_error.isNotEmpty) ...[
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: C.error.withAlpha(20), borderRadius: BorderRadius.circular(12), border: Border.all(color: C.error.withAlpha(60))),
            child: Text(_error, style: const TextStyle(color: C.error, fontWeight: FontWeight.w600), textAlign: TextAlign.center),
          ),
        ],
        const SizedBox(height: 14),
        Center(child: TextButton(onPressed: _busy ? null : () => _finish(skipped: true), child: const Text('Explore offline for now'))),
      ]);
}

