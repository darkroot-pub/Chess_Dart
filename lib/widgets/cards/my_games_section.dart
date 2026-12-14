import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../../screens/multiplayer/online_game_screen.dart';
import '../../services/multiplayer_service/firebase_service.dart';
import '../../services/multiplayer_service/game_service.dart';
import 'common.dart';

/// "Your games": every game of yours that is still going (rejoin it any time, the moves are saved and the clock keeps
/// running) and games that ended on time and can be continued if the opponent agrees.
class MyGamesSection extends StatefulWidget {
  const MyGamesSection({super.key});
  @override
  State<MyGamesSection> createState() => _MyGamesSectionState();
}

class _MyGamesSectionState extends State<MyGamesSection> {
  final _gs = GameService.instance;
  List<OnlineGame> _games = const [];
  Map<String, Map<String, dynamic>> _profs = {};
  Timer? _timer;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final list = await _gs.myGames();
      final ids = <String>{for (final g in list) ...[g.white, if (g.black != null) g.black!]};
      final profs = await FirebaseService.instance.profilesByIds(ids.where((i) => !_profs.containsKey(i)));
      if (!mounted) return;
      setState(() {
        _games = list;
        _profs = {..._profs, ...profs};
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  String _opp(OnlineGame g) {
    final me = _gs.uid;
    final id = g.white == me ? (g.black ?? '') : g.white;
    return '${_profs[id]?['username'] ?? 'Opponent'}';
  }

  Widget _tile(OnlineGame g) {
    final me = _gs.uid;
    final myColor = g.white == me ? 'w' : 'b';
    final myTurn = g.active && g.turn == myColor;
    String sub;
    Color col;
    String chip;
    if (g.endedOnTime) {
      if (g.resumeBy != null && g.resumeBy != me) {
        chip = 'Wants to continue';
        col = C.warning;
        sub = '${_opp(g)} asks to play on after the time ran out';
      } else if (g.resumeBy == me) {
        chip = 'Request sent';
        col = C.text2;
        sub = 'Waiting for ${_opp(g)} to accept';
      } else {
        chip = 'Ended on time';
        col = C.text2;
        sub = 'Ask ${_opp(g)} to continue the game';
      }
    } else if (myTurn) {
      chip = 'Your move';
      col = C.primary;
      sub = '${g.minutes}+${g.incMs ~/ 1000} · ${g.n} moves played';
    } else {
      chip = "Opponent's move";
      col = C.text2;
      sub = '${g.minutes}+${g.incMs ~/ 1000} · ${g.n} moves played';
    }
    return AppCard(
      onTap: () async {
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => OnlineGameScreen(gameId: g.id)));
        _load();
      },
      padding: const EdgeInsets.all(12),
      child: Row(children: [
        IconBubble(g.endedOnTime ? Icons.timer_off_outlined : Icons.sports_esports_outlined, color: col),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('vs ${_opp(g)}${g.tid != null ? ' · tournament' : ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800))),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(color: col.withAlpha(28), borderRadius: BorderRadius.circular(10)),
                child: Text(chip, style: TextStyle(color: col, fontWeight: FontWeight.w800, fontSize: 11.5)),
              ),
            ]),
            const SizedBox(height: 2),
            Text(sub, style: const TextStyle(color: C.text2, fontSize: 12.5)),
          ]),
        ),
        const Icon(Icons.chevron_right, color: C.text2),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded || _games.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('Your games', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18))),
      const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('Leave and come back any time: the moves are saved and the clock keeps running.', style: TextStyle(color: C.text2, fontSize: 12.5))),
      for (final g in _games) _tile(g),
      const SizedBox(height: 14),
    ]);
  }
}
