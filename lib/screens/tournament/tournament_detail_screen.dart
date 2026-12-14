import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/theme/app_theme.dart';
import '../../services/multiplayer_service/firebase_service.dart';
import '../../services/multiplayer_service/game_service.dart';
import '../../services/tournament_service/tournament_service.dart';
import '../../widgets/cards/common.dart';
import '../../widgets/cards/ui_kit.dart';
import '../multiplayer/online_game_screen.dart';
import 'match_chat_screen.dart';
import 'tournament_format.dart';
import 'tournament_views.dart';
import '../admin/reel_launch.dart';

/// One tournament: registration, live standings, pairings, and the host's controls.
class TournamentDetailScreen extends StatefulWidget {
  final String tournamentId;
  const TournamentDetailScreen({super.key, required this.tournamentId});
  @override
  State<TournamentDetailScreen> createState() => _TournamentDetailScreenState();
}

class _TournamentDetailScreenState extends State<TournamentDetailScreen> {
  final svc = TournamentService.instance;
  final fb = FirebaseService.instance;
  Tournament? t;
  List<TPlayer> players = [];
  List<TPairing> pairings = [];
  bool loaded = false, notFound = false, busy = false, _ticking = false;
  String? error;
  String tab = 'standings'; // standings | rounds | live | bracket | players
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _timer;

  String get uid => fb.uid ?? '';
  bool get isHost => t != null && t!.hostId == uid;
  /// The host of this tournament, or the app admin (can manage every tournament).
  bool get canManage => isHost || fb.isAdmin;
  bool get joinedMe => players.any((p) => p.id == uid);

  @override
  void initState() {
    super.initState();
    final id = widget.tournamentId;
    _subs.add(svc.watch(id).listen((x) {
      if (!mounted) return;
      setState(() { t = x; loaded = true; notFound = x == null; });
    }, onError: (e) {
      if (mounted) setState(() { loaded = true; error = FirebaseService.friendly(e); });
    }));
    _subs.add(svc.watchPlayers(id).listen((x) { if (mounted) setState(() => players = x); }, onError: (_) {}));
    _subs.add(svc.watchPairings(id).listen((x) { if (mounted) setState(() => pairings = x); }, onError: (_) {}));
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _syncTick());
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _timer?.cancel();
    super.dispose();
  }

  /// Keeps results flowing even when a player closed the app before their result was written.
  Future<void> _syncTick() async {
    final tt = t;
    if (_ticking || tt == null || !tt.running || uid.isEmpty) return;
    _ticking = true;
    try {
      if (canManage) {
        await svc.syncFromGames(tt.id, pairings);
      } else {
        for (final p in pairings.where((p) => p.round == tt.currentRound && p.result == null && p.gameId != null && (p.white == uid || p.black == uid))) {
          final g = await GameService.instance.fetch(p.gameId!);
          if (g != null && g.finished) await svc.reportFromGame(g);
        }
      }
    } catch (_) {
    } finally {
      _ticking = false;
    }
  }

  Future<void> _run(Future<void> Function() f, {String? ok}) async {
    setState(() { busy = true; error = null; });
    try {
      await f();
      if (ok != null && mounted) snack(context, ok);
    } catch (e) {
      if (mounted) setState(() => error = FirebaseService.friendly(e));
    }
    if (mounted) setState(() => busy = false);
  }

  Future<bool> _confirm(String title, String msg, {String yes = 'Yes'}) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: Text(msg),
        actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(yes))],
      ),
    );
    return r == true;
  }

  void _openGame(String gameId) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => OnlineGameScreen(gameId: gameId)));

  List<PairingRec> get _recs => pairings.map((p) => p.rec).toList();
  List<PairingRec> get _currentRound => _recs.where((g) => g.round == (t?.currentRound ?? 0)).toList();

  // ------------------------------------------------------------------ actions
  Future<void> _start() async {
    final tt = t!;
    final n = players.length;
    final r = totalRounds(tt.format, n, tt.rounds);
    final ok = await _confirm('Start tournament?', '$n players, ${tt.format.label}, $r round${r == 1 ? '' : 's'}. Nobody can join or leave afterwards.', yes: 'Start');
    if (ok) _run(() => svc.start(tt, players));
  }

  Future<void> _next() async {
    final tt = t!;
    final last = tt.currentRound >= tt.rounds;
    final ok = await _confirm(last ? 'Finish tournament?' : 'Start round ${tt.currentRound + 1}?', last ? 'Final standings are locked in.' : 'New pairings are created and every player gets their game.', yes: last ? 'Finish' : 'Start');
    if (ok) _run(() => svc.nextRound(tt, players, pairings));
  }

  Future<void> _cancelTournament() async {
    final ok = await _confirm('Cancel tournament?', 'It will be closed for everybody. This cannot be undone.');
    if (ok) _run(() => svc.cancel(t!));
  }

  Future<void> _verify() async {
    setState(() => busy = true);
    List<String> issues = [];
    try {
      issues = await svc.verify(pairings);
    } catch (e) {
      error = FirebaseService.friendly(e);
    }
    if (!mounted) return;
    setState(() => busy = false);
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(issues.isEmpty ? 'All results match' : 'Check these results'),
        content: SingleChildScrollView(child: Text(issues.isEmpty ? 'Every recorded result agrees with the finished online game.' : issues.join('\n\n'))),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
      ),
    );
  }

  Future<void> _replayDraws() async {
    final tt = t!;
    final draws = pairings.where((p) => p.round == tt.currentRound && p.result == kDrawResult && !p.isBye).toList();
    if (draws.isEmpty) return;
    final ok = await _confirm('Replay drawn games?', '${draws.length} drawn game${draws.length == 1 ? '' : 's'} get a fresh game with swapped colours. The players are notified.', yes: 'Replay');
    if (ok) {
      _run(() async {
        for (final p in draws) {
          await svc.rematch(tt, p);
        }
      }, ok: 'Rematches created');
    }
  }

  Future<void> _rematch(TPairing p, {required bool swap}) async {
    final tt = t!;
    final ok = await _confirm('Replay this game?', 'A new game is created for ${p.whiteName} and ${p.blackName}${swap ? ' with the colours swapped' : ''}. The current result is cleared and both players get a notification.', yes: 'Rematch');
    if (ok) _run(() => svc.rematch(tt, p, swapColors: swap), ok: 'Rematch created');
  }

  void _onBoardTap(TPairing p) {
    if (canManage) {
      _pairingMenu(p);
    } else if (p.gameId != null) {
      _openGame(p.gameId!);
    } else if (!p.isBye) {
      snack(context, 'This is a desk game. Host will enter the result.');
    }
  }

  Future<void> _pairingMenu(TPairing p) async {
    final tt = t!;
    final mine = p.white == uid || p.black == uid;
    final manage = canManage && !p.isBye && !tt.inRegistration;
    final blocker = manage ? svc.editBlocker(tt, p.round) : null;
    await showSheet<void>(
      context,
      SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(p.isBye ? '${p.whiteName} (bye)' : '${p.whiteName}  vs  ${p.blackName}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          Text('${roundLabel(tt.format, p.round, tt.rounds)} · board ${p.board}${p.result != null ? ' · ${p.result}' : ''}', style: const TextStyle(color: C.text2)),
          const SizedBox(height: 8),
          if (p.gameId != null)
            ListTile(
              leading: const Icon(Icons.visibility_outlined),
              title: Text(mine && p.result == null ? 'Open my game' : 'Watch the game'),
              onTap: () { Navigator.pop(context); _openGame(p.gameId!); },
            ),
          if (p.gameId != null && !p.isBye)
            ListTile(
              leading: const Icon(Icons.movie_creation_outlined, color: C.primary),
              title: const Text('Make a video (Reel / Short)'),
              onTap: () { Navigator.pop(context); openReelForOnlineGame(this.context, p.gameId!, white: p.whiteName, black: p.blackName ?? '?', event: tt.name); },
            ),
          for (var i = 0; i < p.prevGames.length; i++)
            ListTile(
              dense: true,
              leading: const Icon(Icons.history),
              title: Text('Earlier game ${i + 1} (replayed)'),
              onTap: () { Navigator.pop(context); _openGame(p.prevGames[i]); },
            ),
          if (manage) ...[
            const Divider(),
            const Padding(padding: EdgeInsets.only(bottom: 4), child: Text('Enter / fix result (host / admin)', style: TextStyle(fontWeight: FontWeight.w800))),
            if (p.gameId == null)
              const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('Desk game (shared device/no account): play on a board and enter the result here.', style: TextStyle(color: C.text2, fontSize: 12.5))),
            if (blocker != null)
              Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(blocker, style: const TextStyle(color: C.warning, fontWeight: FontWeight.w700, fontSize: 12.5)))
            else ...[
              for (final r in const [(kWhiteWin, 'White wins'), (kBlackWin, 'Black wins'), (kDrawResult, 'Draw')])
                ListTile(
                  dense: true,
                  leading: Icon(p.result == r.$1 ? Icons.radio_button_checked : Icons.radio_button_off, color: C.primary),
                  title: Text('${r.$2}  (${r.$1})'),
                  onTap: () { Navigator.pop(context); _run(() => svc.decide(tt, p, r.$1)); },
                ),
              if (p.result != null)
                ListTile(dense: true, leading: const Icon(Icons.backspace_outlined, color: C.error), title: const Text('Clear result'), onTap: () { Navigator.pop(context); _run(() => svc.decide(tt, p, null)); }),
              const Divider(),
              ListTile(dense: true, leading: const Icon(Icons.replay, color: C.primary), title: const Text('Rematch (swap colours)'), subtitle: const Text('New game, result cleared, players notified'), onTap: () { Navigator.pop(context); _rematch(p, swap: true); }),
              ListTile(dense: true, leading: const Icon(Icons.replay, color: C.primary), title: const Text('Rematch (same colours)'), onTap: () { Navigator.pop(context); _rematch(p, swap: false); }),
            ],
          ],
          if (!canManage && mine && !p.isBye && p.result != null && !p.disputed && p.reportedBy != uid)
            ListTile(
              leading: const Icon(Icons.flag_outlined, color: C.error),
              title: const Text('Dispute this result'),
              subtitle: const Text('The host will see a warning and can correct it.'),
              onTap: () { Navigator.pop(context); _run(() => svc.dispute(tt.id, p), ok: 'Dispute sent to the host'); },
            ),
        ]),
      ),
    );
  }

  // ------------------------------------------------------------------ widgets
  Widget _header(Tournament tt) => Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF0B1B4A), Color(0xFF2563EB)]),
          boxShadow: const [BoxShadow(color: Color(0x442563EB), blurRadius: 20, offset: Offset(0, 8))],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(formatIcon(tt.format), color: Colors.white70, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text('${tt.format.label} · ${tt.timeLabel}', style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.w700))),
            StatusChip(statusLabel(tt), Colors.white),
          ]),
          const SizedBox(height: 8),
          Text(tt.name, style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w900)),
          if (tt.description.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(tt.description, style: const TextStyle(color: Color(0xE6FFFFFF)))),
          const SizedBox(height: 12),
          Text('Hosted by ${tt.hostName} · ${tt.playerCount}/${tt.maxPlayers} players', style: const TextStyle(color: Colors.white70, fontSize: 13)),
          Text('Starts ${fmtWhen(tt.startsAt)}', style: const TextStyle(color: Colors.white70, fontSize: 13)),
          const SizedBox(height: 12),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () { Clipboard.setData(ClipboardData(text: tt.id)); snack(context, 'Code copied. Share it with your players'); },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(color: Colors.white.withAlpha(36), borderRadius: BorderRadius.circular(12)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.vpn_key_outlined, color: Colors.white, size: 18),
                const SizedBox(width: 8),
                Text(tt.id, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, letterSpacing: 3, fontSize: 18)),
                const SizedBox(width: 10),
                const Icon(Icons.copy, color: Colors.white70, size: 16),
              ]),
            ),
          ),
        ]),
      );

  Widget _banner(IconData icon, Color color, String title, String sub, {Widget? action}) => AppCard(
        child: Row(children: [
          IconBubble(icon, color: color),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            if (sub.isNotEmpty) Text(sub, style: const TextStyle(color: C.text2, fontSize: 12.5)),
          ])),
          if (action != null) action,
        ]),
      );

  Widget _myAction(Tournament tt) {
    if (tt.cancelled) return _banner(Icons.cancel_outlined, C.error, 'Tournament cancelled', 'The host closed this tournament.');
    if (tt.finished) {
      return _banner(Icons.emoji_events, C.warning, tt.winnerName != null ? 'Winner: ${tt.winnerName}' : 'Tournament finished', 'See the final standings below.');
    }
    if (tt.inRegistration) {
      if (joinedMe) {
        return _banner(Icons.check_circle, C.success, 'You are in!', 'Waiting for the host to start.',
            action: TextButton(onPressed: busy ? null : () => _run(() => svc.leave(tt)), child: const Text('Leave')));
      }
      if (tt.full) return _banner(Icons.group_off, C.text2, 'Tournament is full', '');
      return AppCard(child: ElevatedButton.icon(onPressed: busy ? null : () => _run(() => svc.join(tt), ok: 'You joined ${tt.name}'), icon: const Icon(Icons.login), label: const Text('Join tournament')));
    }
    // running
    if (!joinedMe) return _banner(Icons.visibility_outlined, C.text2, 'Spectating', 'Tap any pairing to watch a game.');
    final mine = pairings.where((p) => p.round == tt.currentRound && (p.white == uid || p.black == uid)).toList();
    if (mine.isEmpty) return _banner(Icons.hourglass_empty, C.text2, 'No game this round', 'Wait for the next round.');
    final p = mine.first;
    if (p.isBye) return _banner(Icons.free_breakfast_outlined, C.success, 'Bye this round', 'You score 1 point without playing.');
    final opp = p.white == uid ? p.blackName : p.whiteName;
    if (p.result == null && p.gameId != null) {
      return AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Round ${p.round}: you vs $opp', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5)),
          Text('You play ${p.white == uid ? 'White' : 'Black'}. The clock starts after White\'s first move.', style: const TextStyle(color: C.text2, fontSize: 12.5)),
          const SizedBox(height: 10),
          ElevatedButton.icon(onPressed: () => _openGame(p.gameId!), icon: const Icon(Icons.play_arrow_rounded), label: const Text('Play your game')),
        ]),
      );
    }
    return _banner(Icons.flag_circle_outlined, C.primary, 'Round ${p.round}: ${p.result ?? 'waiting'} vs $opp', p.disputed ? 'Disputed: the host will decide.' : 'Waiting for the next round.');
  }

  Widget _hostPanel(Tournament tt) {
    if (tt.finished || tt.cancelled) return const SizedBox.shrink();
    final cur = _currentRound;
    final done = cur.where((g) => g.isBye || g.result != null).length;
    final complete = tt.running && roundComplete(tt.format, cur);
    final last = tt.currentRound >= tt.rounds;
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Row(children: [Icon(Icons.admin_panel_settings_outlined, color: C.primary), SizedBox(width: 8), Text('Host controls', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16))]),
        const SizedBox(height: 10),
        if (tt.inRegistration) ...[
          Text('${players.length} player${players.length == 1 ? '' : 's'} registered. You need at least 2.', style: const TextStyle(color: C.text2)),
          const SizedBox(height: 8),
          ElevatedButton.icon(onPressed: busy || players.length < 2 ? null : _start, icon: const Icon(Icons.flag), label: const Text('Start tournament')),
        ],
        if (tt.running) ...[
          Text('Round ${tt.currentRound} of ${tt.rounds}: $done/${cur.length} games decided', style: const TextStyle(color: C.text2)),
          if (tt.format == TFormat.knockout && cur.any((g) => g.result == kDrawResult))
            const Padding(padding: EdgeInsets.only(top: 4), child: Text('A knockout game ended in a draw: tap it and set the winner.', style: TextStyle(color: C.warning, fontWeight: FontWeight.w700, fontSize: 12.5))),
          if (tt.format == TFormat.knockout && cur.any((g) => g.result == kDrawResult))
            Padding(padding: const EdgeInsets.only(top: 6), child: OutlinedButton.icon(onPressed: busy ? null : _replayDraws, icon: const Icon(Icons.replay), label: const Text('Replay drawn games (new colours)'))),
          if (pairings.any((p) => p.disputed))
            const Padding(padding: EdgeInsets.only(top: 4), child: Text('A player disputed a result. Tap the flagged game to correct it.', style: TextStyle(color: C.error, fontWeight: FontWeight.w700, fontSize: 12.5))),
          const SizedBox(height: 8),
          ElevatedButton.icon(
            onPressed: busy || !complete ? null : _next,
            icon: Icon(last ? Icons.emoji_events : Icons.skip_next_rounded),
            label: Text(last ? 'Finish tournament' : 'Start round ${tt.currentRound + 1}'),
          ),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(child: OutlinedButton.icon(onPressed: busy ? null : () => _run(() async { final n = await svc.syncFromGames(tt.id, pairings); if (mounted) snack(context, n == 0 ? 'Nothing new to sync' : 'Synced $n result${n == 1 ? '' : 's'}'); }), icon: const Icon(Icons.sync), label: const Text('Sync'))),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(onPressed: busy ? null : _verify, icon: const Icon(Icons.fact_check_outlined), label: const Text('Verify'))),
          ]),
        ],
        TextButton.icon(onPressed: busy ? null : _cancelTournament, icon: const Icon(Icons.cancel_outlined, color: C.error), label: const Text('Cancel tournament', style: TextStyle(color: C.error))),
      ]),
    );
  }

  String _pts(double v) => v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(1);

  Widget _standings(Tournament tt) {
    final st = computeStandings(players.map((p) => p.ref).toList(), _recs);
    final avatar = {for (final p in players) p.id: p.avatarUrl};
    if (st.isEmpty) return const Padding(padding: EdgeInsets.all(16), child: Text('No players yet.', style: TextStyle(color: C.text2)));
    return Column(children: [
      for (final s in st)
        AppCard(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(children: [
            SizedBox(width: 26, child: Text('${s.rank}', style: TextStyle(fontWeight: FontWeight.w900, color: s.rank <= 3 && !tt.inRegistration ? C.warning : C.text2))),
            Avatar(s.name, size: 34, url: avatar[s.id]),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${s.name}${s.id == uid ? ' (you)' : ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: s.id == uid ? FontWeight.w900 : FontWeight.w700, color: s.id == uid ? C.primary : C.text)),
              Text('${s.rating} · ${s.wins}W ${s.draws}D ${s.losses}L', style: const TextStyle(color: C.text2, fontSize: 11.5)),
            ])),
            Text(tt.format == TFormat.knockout ? '${s.wins} W' : _pts(s.points), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 17)),
          ]),
        ),
    ]);
  }

  Widget _pairingTile(TPairing p, {bool projected = false}) {
    final res = projected && !p.isBye ? 'Upcoming' : resultText(p);
    final mine = p.white == uid || p.black == uid;
    return AppCard(
      onTap: projected ? null : () => _pairingMenu(p),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(children: [
        SizedBox(width: 26, child: Text('${p.board}', style: const TextStyle(color: C.text2, fontWeight: FontWeight.w800))),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [const Icon(Icons.circle, size: 11, color: Colors.white, shadows: [Shadow(color: C.border, blurRadius: 2)]), const SizedBox(width: 6), Flexible(child: Text(p.whiteName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: p.white == uid ? FontWeight.w900 : FontWeight.w700)))]),
          const SizedBox(height: 2),
          Row(children: [const Icon(Icons.circle, size: 11, color: C.text), const SizedBox(width: 6), Flexible(child: Text(p.blackName ?? '-', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: p.black == uid ? FontWeight.w900 : FontWeight.w700)))]),
        ])),
        if (p.disputed) const Padding(padding: EdgeInsets.only(right: 6), child: Icon(Icons.warning_amber_rounded, color: C.error, size: 20)),
        StatusChip(res, p.result == null && !p.isBye ? (mine ? C.primary : C.text2) : C.success),
      ]),
    );
  }

  Widget _roundHeader(Tournament tt, int r, int total, List<TPairing>? list) {
    final decided = list == null ? 0 : list.where((g) => g.isBye || g.result != null).length;
    final all = list?.length ?? 0;
    final done = list != null && roundComplete(tt.format, list.map((g) => g.rec).toList());
    final live = tt.running && r == tt.currentRound && !done;
    final chip = list == null ? StatusChip('Upcoming', C.text2) : (done ? StatusChip('Completed', C.success) : (live ? StatusChip('Live · $decided/$all', C.warning) : StatusChip('$decided/$all decided', C.text2)));
    return SectionTitle(roundLabel(tt.format, r, total), trailing: chip);
  }

  List<Widget> _roundBody(Tournament tt, int r, List<TPairing>? list) {
    if (list != null) return [for (final p in list) _pairingTile(p)];
    final refs = players.map((p) => p.ref).toList();
    if (tt.format == TFormat.roundRobin && refs.length >= 2) {
      final names = {for (final p in players) p.id: p.name};
      final recs = pairingsFor(TFormat.roundRobin, refs, const [], r) ?? const <PairingRec>[];
      return [for (final g in recs) _pairingTile(TPairing('proj_${g.round}_${g.board}', g, names[g.white] ?? '?', g.black == null ? null : (names[g.black!] ?? '?'), null, null, false), projected: true)];
    }
    final text = tt.format == TFormat.knockout
        ? 'The winners of the previous round play here. See the Bracket tab.'
        : 'Pairings are made from the standings when round ${r - 1} is complete.';
    return [Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 12), child: Text(text, style: const TextStyle(color: C.text2)))];
  }

  Widget _rounds(Tournament tt) {
    final total = (tt.running || tt.finished) ? tt.rounds : totalRounds(tt.format, players.length, tt.rounds);
    if (total < 1) return const Padding(padding: EdgeInsets.all(16), child: Text('The rounds appear when at least 2 players have joined.', style: TextStyle(color: C.text2)));
    final byRound = <int, List<TPairing>>{};
    for (final p in pairings) {
      byRound.putIfAbsent(p.round, () => []).add(p);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (var r = 1; r <= total; r++) ...[
        _roundHeader(tt, r, total, byRound[r]),
        ..._roundBody(tt, r, byRound[r]),
      ],
    ]);
  }

  Future<void> _addGuestPlayer(Tournament tt) async {
    final nameCtl = TextEditingController();
    final ratingCtl = TextEditingController(text: '1200');
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: C.surface,
        title: const Text('Add player (no device needed)'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('For school/shared-device play: add a name now, then enter their result from this screen after the board game.', style: TextStyle(color: C.text2, fontSize: 12.5)),
          const SizedBox(height: 10),
          TextField(controller: nameCtl, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Player name', hintText: 'e.g. Ramesh')),
          const SizedBox(height: 10),
          TextField(controller: ratingCtl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Rating (optional)', hintText: '1200')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Add player')),
        ],
      ),
    );
    if (ok != true) return;
    final rating = int.tryParse(ratingCtl.text.trim()) ?? 1200;
    await _run(() => svc.addGuestPlayer(tt, name: nameCtl.text, rating: rating), ok: 'Player added');
  }

  Widget _players(Tournament tt) {
    final canAdd = tt.inRegistration && (canManage || joinedMe);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (canAdd)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: OutlinedButton.icon(onPressed: busy ? null : () => _addGuestPlayer(tt), icon: const Icon(Icons.person_add_alt_1), label: const Text('Add player by name (shared device)')),
        ),
      if (players.isEmpty)
        const Padding(padding: EdgeInsets.all(16), child: Text('No players yet. Add names or share the code.', style: TextStyle(color: C.text2)))
      else
        for (final p in players)
          AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(children: [
              Avatar(p.name, size: 34, url: p.avatarUrl),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${p.name}${p.id == tt.hostId ? ' · host' : ''}${p.id.startsWith('g_') ? ' · desk' : ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
                if (p.id.startsWith('g_')) const Text('No device needed (host enters result)', style: TextStyle(color: C.text2, fontSize: 11.5)),
              ])),
              Text('${p.rating}', style: const TextStyle(fontWeight: FontWeight.w800)),
              if (canManage && tt.inRegistration && p.id != uid)
                IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.person_remove_outlined, color: C.error), tooltip: 'Remove', onPressed: busy ? null : () => _run(() => svc.kick(tt, p.id))),
            ]),
          ),
    ]);
  }

  List<(String, String)> _tabList(Tournament tt) => [
        ('standings', 'Standings'),
        ('rounds', 'Rounds'),
        ('live', 'Live boards'),
        if (tt.format == TFormat.knockout) ('bracket', 'Bracket'),
        ('players', 'Players'),
      ];

  @override
  Widget build(BuildContext context) {
    final tt = t;
    if (!loaded) return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    if (tt == null) {
      return Scaffold(appBar: AppBar(), body: EmptyState(icon: Icons.search_off, title: 'Tournament not found', message: notFound ? 'It may have been removed, or the code is wrong.' : (error ?? 'Could not load.')));
    }
    return Scaffold(
      appBar: AppBar(title: Text(tt.name, overflow: TextOverflow.ellipsis)),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 6, 16, 24), children: [
          _header(tt),
          const SizedBox(height: 12),
          if (error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(error!, style: const TextStyle(color: C.error))),
          _myAction(tt),
          if (canManage) _hostPanel(tt),
          const SizedBox(height: 4),
          if (tt.inRegistration)
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: C.primary.withAlpha(14), borderRadius: BorderRadius.circular(14), border: Border.all(color: C.primary.withAlpha(40))),
          child: const Text('School/shared-device mode: add players by name in Players tab (no device/account needed). For desk games, host enters result after the match.', style: TextStyle(color: C.text2, fontSize: 12.5)),
        ),
      ),
    if (tt.finished) PodiumCard(t: tt, standings: computeStandings(players.map((p) => p.ref).toList(), _recs).take(3).toList(), avatars: {for (final p in players) p.id: p.avatarUrl}),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final x in _tabList(tt))
                Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: Text(x.$2), selected: tab == x.$1, onSelected: (_) => setState(() => tab = x.$1))),
            ]),
          ),
          const SizedBox(height: 10),
          if (tab == 'standings') _standings(tt),
          if (tab == 'rounds') _rounds(tt),
          if (tab == 'live') LiveMatchesView(t: tt, pairings: pairings, uid: uid, onOpen: _onBoardTap),
          if (tab == 'bracket' && tt.format == TFormat.knockout) BracketView(t: tt, pairings: pairings, players: players, uid: uid, onTap: _onBoardTap),
          if (tab == 'players') _players(tt),
          // Chat for everyone: participants and viewers (signed-in only).
          const SizedBox(height: 14),
          ChatPanel(collectionPath: 'tournaments/${widget.tournamentId}', isParticipant: joinedMe || isHost),
        ]),
      ),
    );
  }
}
