import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../app/app.dart';
import '../../app/nav.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/app_state.dart';
import '../../services/chess_service/chess_game.dart';
import '../../services/engine_pack/engine_pack_service.dart';
import '../../services/multiplayer_service/firebase_service.dart';
import '../../services/stockfish_service/engine_service.dart';
import '../download/engine_download_screen.dart';
import '../onboarding/onboarding_screen.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});
  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with SingleTickerProviderStateMixin {
  late final AnimationController ac = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..forward();

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    final app = context.read<AppState>();
    final t0 = DateTime.now();
    try {
      await app.init();
      await FirebaseService.instance.init();
      app.attachFirebase();
    } catch (_) {}
    EngineService.instance.init(); // warm up the AI engine in the background (no-op until the pack is downloaded)
    // The engine is downloaded after install now: on a supported device with
    // no pack yet, show the download screen. The user can skip it there; it
    // reappears next launch until the pack is installed.
    var needsPack = false;
    try {
      needsPack = EnginePackService.instance.isSupported && !await EnginePackService.instance.isInstalled();
    } catch (_) {}
    // First run: onboarding previews + optional sign-in (or skip) come first.
    final firstRun = !app.storage.onboarded;
    final left = 1800 - DateTime.now().difference(t0).inMilliseconds;
    if (left > 0) await Future.delayed(Duration(milliseconds: left));
    if (!mounted) return;

    void fadeReplace(Widget page) => navKey.currentState?.pushReplacement(PageRouteBuilder(
          pageBuilder: (_, __, ___) => page,
          transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
        ));

    void homeReplace() => fadeReplace(const MainShell());
    void afterOnboarding() {
      if (needsPack) {
        fadeReplace(EngineDownloadScreen(firstRun: true, onContinue: homeReplace));
      } else {
        homeReplace();
      }
    }

    if (firstRun) {
      // Ask for sign-in inside onboarding; never force an account. Onboarding
      // marks `onboarded`; then engine-pack download; then the app shell.
      fadeReplace(OnboardingScreen(onContinue: afterOnboarding));
    } else if (needsPack) {
      fadeReplace(EngineDownloadScreen(firstRun: true, onContinue: homeReplace));
    } else {
      homeReplace();
    }
  }

  @override
  void dispose() {
    ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Container(
          width: double.infinity,
          decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFFE8F0FF), C.bg])),
          child: SafeArea(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              FadeTransition(
                opacity: CurvedAnimation(parent: ac, curve: Curves.easeOut),
                child: Column(children: [
                  Container(
                    width: 124,
                    height: 124,
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(28), boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 26, offset: Offset(0, 10))]),
                    child: ClipRRect(borderRadius: BorderRadius.circular(28), child: Image.asset('assets/images/app_icon.png', fit: BoxFit.cover)),
                  ),
                  const SizedBox(height: 22),
                  RichText(text: const TextSpan(children: [TextSpan(text: 'Dark', style: TextStyle(color: C.text, fontSize: 40, fontWeight: FontWeight.w800)), TextSpan(text: 'Chess', style: TextStyle(color: C.primary, fontSize: 40, fontWeight: FontWeight.w800))])),
                  const SizedBox(height: 6),
                  const Text('Think  •  Plan  •  Win', style: TextStyle(color: C.text2, fontSize: 16, letterSpacing: 1)),
                ]),
              ),
              const SizedBox(height: 70),
              SizedBox(
                width: 180,
                child: AnimatedBuilder(
                  animation: ac,
                  builder: (_, __) => LinearProgressIndicator(value: ac.value, minHeight: 5, borderRadius: BorderRadius.circular(5), backgroundColor: C.border, color: C.primary),
                ),
              ),
              const SizedBox(height: 8),
              const Text('Loading...', style: TextStyle(color: C.text2, fontSize: 12)),
            ]),
          ),
        ),
      );
}
