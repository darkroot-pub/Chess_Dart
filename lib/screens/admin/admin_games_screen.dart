import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/app_state.dart';
import '../../services/multiplayer_service/ai_game_sync.dart';
import '../../services/multiplayer_service/firebase_service.dart';
import '../../services/multiplayer_service/game_service.dart';
import '../../services/tournament_service/tournament_service.dart';
import '../../widgets/cards/common.dart';
import '../../widgets/chessboard/mini_board.dart';
import '../multiplayer/online_game_screen.dart';
import '../tournament/tournament_detail_screen.dart';
import 'reel_launch.dart';
import '../tournament/tournament_format.dart';

/// Admin only: every finished online game (tournament games, quick matches, rooms, challenges). The admin can open
/// a game, decide its result (white / black / draw) and replay a tournament game. Games against the computer or on
/// one device are stored only on that phone, so they cannot appear here.
class AdminGamesScreen extends StatefulWidget {
  const AdminGamesScreen({super.key});
  @override
  State<AdminGamesScreen> createState() => _AdminGamesScreenState();
}

class _AdminGamesScreenState extends State<AdminGamesScreen> {
  final _games = GameService.instance;
  final _tsvc = TournamentService.instance;
  final _search = TextEditingController();
  List<OnlineGame> _all = [];
  List<AiGameItem> _ai = [];
  String? _aiError;
  Map<String, String> _names = {};
  final Map<String, int> _ratings = {};
  int _limit = 150;
  bool _loading = true, _busy = false;
  String? _error;
  String _filter = 'all'; // all | tournament | casual | ai

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final list = await _games.adminFinishedGames(limit: _limit);
      List<AiGameItem> ai = [];
      String? aiError;
      try {
        ai = await AiGameSync.instance.adminList(limit: _limit);
      } catch (e) {
        aiError = 'Games against the computer could not be loaded (deploy the new database rules): ${FirebaseService.friendly(e)}';
      }
      final ids = <String>{for (final g in list) ...[g.white, if (g.black != null) g.black!]};
      final names = <String, String>{..._names};
      try {
        final profs = await FirebaseService.instance.profilesByIds(ids.where((i) => !names.containsKey(i)));
        profs.forEach((id, p) {
          names[id] = '${p['username'] ?? 'Player'}';
          final r = p['rating'];
          if (r is num) _ratings[id] = r.round();
        });
      } catch (_) {}
      if (!mounted) return;
      setState(() { _all = list; _ai = ai; _aiError = aiError; _names = names; _loading = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() { _error = FirebaseService.friendly(e); _loading = false; });
    }
  }

  String _name(String? id) => id == null ? '-' : (_names[id] ?? 'Player');

  /// OnlineGame (tournament / quick match / room / challenge) and AiGameItem (against the computer), newest first.
  List<Object> get _shown {
    final q = _search.text.trim().toLowerCase();
    final out = <Object>[];
    for (final g in _all) {
      if (_filter == 'tournament' && g.tid == null) continue;
      if (_filter == 'casual' && g.tid != null) continue;
      if (_filter == 'ai') continue;
      if (q.isNotEmpty && !(_name(g.white).toLowerCase().contains(q) || _name(g.black).toLowerCase().contains(q) || (g.tid ?? '').toLowerCase().contains(q))) continue;
      out.add(g);
    }
    if (_filter == 'all' || _filter == 'ai') {
      for (final a in _ai) {
        if (q.isNotEmpty && !(a.white.toLowerCase().contains(q) || a.black.toLowerCase().contains(q))) continue;
        out.add(a);
      }
    }
    int when(Object o) => o is OnlineGame ? o.lastMoveAt : (o as AiGameItem).finishedAt;
    out.sort((x, y) => when(y).compareTo(when(x)));
    return out;
  }

  String _resultText(String? r) => r == kWhiteWin ? '1 - 0' : (r == kBlackWin ? '0 - 1' : (r == kDrawResult ? '½ - ½' : '?'));

  Future<void> _run(Future<void> Function() f, String ok) async {
    setState(() => _busy = true);
    try {
      await f();
      if (mounted) snack(context, ok);
      await _load();
    } catch (e) {
      if (mounted) snack(context, FirebaseService.friendly(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<bool> _confirm(String title, String msg, String yes) async {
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

  Future<void> _decide(OnlineGame g, String result, String label) async {
    final ok = await _confirm('Decide this game?', '${_name(g.white)} vs ${_name(g.black)}: $label. This replaces the recorded result. Ratings that were already paid out are not recalculated.', 'Decide');
    if (ok) _run(() => _tsvc.adminDecideGame(g, result), 'Result set: $label');
  }

  Future<void> _rematch(OnlineGame g) async {
    final tid = g.tid;
    if (tid == null) return;
    try {
      final t = await _tsvc.find(tid);
      final p = t == null ? null : await _tsvc.pairingOfGame(tid, g.id);
      if (t == null || p == null) {
        if (mounted) snack(context, 'This game is no longer the current game of its tournament pairing.');
        return;
      }
      if (!mounted) return;
      final ok = await _confirm('Replay this game?', 'A new game is created for ${p.whiteName} and ${p.blackName} with swapped colours. The result is cleared and both players are notified.', 'Rematch');
      if (ok) _run(() => _tsvc.rematch(t, p), 'Rematch created');
    } catch (e) {
      if (mounted) snack(context, FirebaseService.friendly(e));
    }
  }

  Future<void> _menu(OnlineGame g) async {
    await showSheet<void>(
      context,
      SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${_name(g.white)}  vs  ${_name(g.black)}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          Text('${_resultText(g.result)} · ${GameService.reasonText(g.reason)}${g.tid != null ? ' · tournament ${g.tid}' : ''}', style: const TextStyle(color: C.text2)),
          const SizedBox(height: 8),
          ListTile(
            leading: const Icon(Icons.movie_creation_outlined, color: C.primary),
            title: const Text('Make a video (Reel / Short)'),
            subtitle: const Text('Animated board, music, names'),
            onTap: () {
              Navigator.pop(context);
              openReelForOnlineGame(this.context, g.id, white: _name(g.white), black: _name(g.black), event: g.tid != null ? 'Tournament ${g.tid}' : 'DarkChess online', whiteRating: _ratings[g.white], blackRating: g.black == null ? null : _ratings[g.black!]);
            },
          ),
          ListTile(leading: const Icon(Icons.play_circle_outline), title: const Text('Replay the moves'), onTap: () { Navigator.pop(context); Navigator.of(context).push(MaterialPageRoute(builder: (_) => OnlineGameScreen(gameId: g.id))); }),
          if (g.tid != null) ...[
            ListTile(leading: const Icon(Icons.emoji_events_outlined), title: const Text('Open the tournament'), onTap: () { Navigator.pop(context); Navigator.of(context).push(MaterialPageRoute(builder: (_) => TournamentDetailScreen(tournamentId: g.tid!))); }),
            ListTile(leading: const Icon(Icons.replay, color: C.primary), title: const Text('Rematch (new game, swapped colours)'), onTap: () { Navigator.pop(context); _rematch(g); }),
          ],
          const Divider(),
          const Padding(padding: EdgeInsets.only(bottom: 4), child: Text('Decide the result', style: TextStyle(fontWeight: FontWeight.w800))),
          for (final r in [(kWhiteWin, '${_name(g.white)} (White) wins'), (kBlackWin, '${_name(g.black)} (Black) wins'), (kDrawResult, 'Draw')])
            ListTile(
              dense: true,
              leading: Icon(g.result == r.$1 ? Icons.radio_button_checked : Icons.radio_button_off, color: C.primary),
              title: Text(r.$2),
              onTap: () { Navigator.pop(context); _decide(g, r.$1, r.$2); },
            ),
        ]),
      ),
    );
  }

  Widget _card(OnlineGame g, AppState app) {
    final pos = MiniPosition.fromMoves(g.moves);
    final when = g.lastMoveAt > 0 ? fmtWhen(DateTime.fromMillisecondsSinceEpoch(g.lastMoveAt)) : '';
    return AppCard(
      onTap: _busy ? null : () => _menu(g),
      padding: const EdgeInsets.all(10),
      child: Row(children: [
        MiniBoard(position: pos, size: 84, pieceSet: app.settings.pieceSet, theme: app.boardTheme),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [const Icon(Icons.circle, size: 10, color: Colors.white, shadows: [Shadow(color: C.border, blurRadius: 2)]), const SizedBox(width: 5), Expanded(child: Text(_name(g.white), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: g.result == kWhiteWin ? FontWeight.w900 : FontWeight.w600)))]),
            const SizedBox(height: 2),
            Row(children: [const Icon(Icons.circle, size: 10, color: C.text), const SizedBox(width: 5), Expanded(child: Text(_name(g.black), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: g.result == kBlackWin ? FontWeight.w900 : FontWeight.w600)))]),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 4, children: [
              StatusChip(_resultText(g.result), C.success),
              StatusChip(g.tid != null ? 'Tournament ${g.tid}' : 'Casual', g.tid != null ? C.primary : C.text2),
              if (g.reason == 'admin') const StatusChip('Admin decision', C.warning),
              if (g.rematchTo != null) const StatusChip('Replayed', C.warning),
            ]),
            const SizedBox(height: 4),
            Text('${GameService.reasonText(g.reason)} · ${g.moves.length} moves · $when', style: const TextStyle(color: C.text2, fontSize: 11.5)),
          ]),
        ),
      ]),
    );
  }

  Future<void> _aiMenu(AiGameItem a) async {
    await showSheet<void>(
      context,
      SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${a.white}  vs  ${a.black}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          Text('${_resultText(a.result)} · ${GameService.reasonText(a.reason)} · against the computer', style: const TextStyle(color: C.text2)),
          const SizedBox(height: 8),
          ListTile(
            leading: const Icon(Icons.movie_creation_outlined, color: C.primary),
            title: const Text('Make a video (Reel / Short)'),
            onTap: () { Navigator.pop(context); openReelForAiGame(this.context, a); },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline, color: C.error),
            title: const Text('Delete this record'),
            onTap: () async {
              Navigator.pop(context);
              if (await _confirm('Delete record?', 'This only removes the copy in the database. The player keeps the game on their phone.', 'Delete')) {
                _run(() => AiGameSync.instance.adminDelete(a.id), 'Record deleted');
              }
            },
          ),
        ]),
      ),
    );
  }

  Widget _aiCard(AiGameItem a, AppState app) {
    final pos = MiniPosition.fromMoves(a.moves);
    final when = a.finishedAt > 0 ? fmtWhen(DateTime.fromMillisecondsSinceEpoch(a.finishedAt)) : '';
    return AppCard(
      onTap: _busy ? null : () => _aiMenu(a),
      padding: const EdgeInsets.all(10),
      child: Row(children: [
        MiniBoard(position: pos, size: 84, pieceSet: app.settings.pieceSet, theme: app.boardTheme),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [const Icon(Icons.circle, size: 10, color: Colors.white, shadows: [Shadow(color: C.border, blurRadius: 2)]), const SizedBox(width: 5), Expanded(child: Text(a.white, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: a.result == kWhiteWin ? FontWeight.w900 : FontWeight.w600)))]),
            const SizedBox(height: 2),
            Row(children: [const Icon(Icons.circle, size: 10, color: C.text), const SizedBox(width: 5), Expanded(child: Text(a.black, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: a.result == kBlackWin ? FontWeight.w900 : FontWeight.w600)))]),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 4, children: [
              StatusChip(_resultText(a.result), C.success),
              const StatusChip('vs Computer', C.warning),
            ]),
            const SizedBox(height: 4),
            Text('${GameService.reasonText(a.reason)} · ${a.moves.length} moves · $when', style: const TextStyle(color: C.text2, fontSize: 11.5)),
          ]),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final list = _shown;
    return Scaffold(
      appBar: AppBar(title: const Text('All matches'), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _loading ? null : _load)]),
      body: SafeArea(
        child: !FirebaseService.instance.isAdmin
            ? const EmptyState(icon: Icons.lock_outline, title: 'Admins only', message: 'Sign in with the admin account to see every match.')
            : ListView(padding: const EdgeInsets.fromLTRB(16, 6, 16, 24), children: [
                TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search a player or tournament code'),
                ),
                const SizedBox(height: 10),
                Row(children: [
                  for (final f in const [('all', 'All'), ('tournament', 'Tournament'), ('casual', 'Casual'), ('ai', 'vs Computer')])
                    Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: Text(f.$2), selected: _filter == f.$1, onSelected: (_) => setState(() => _filter = f.$1))),
                ]),
                const SizedBox(height: 10),
                if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error!, style: const TextStyle(color: C.error))),
                if (_loading) const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator())),
                if (!_loading && list.isEmpty && _error == null) const Padding(padding: EdgeInsets.all(20), child: Text('No finished games match.', style: TextStyle(color: C.text2))),
                if (_aiError != null && !_loading) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_aiError!, style: const TextStyle(color: C.warning, fontSize: 12))),
                if (!_loading) for (final it in list) it is OnlineGame ? _card(it, app) : _aiCard(it as AiGameItem, app),
                if (!_loading && (_all.length >= _limit || _ai.length >= _limit))
                  OutlinedButton.icon(onPressed: () { _limit += 150; _load(); }, icon: const Icon(Icons.expand_more), label: const Text('Load older games')),
                const SizedBox(height: 8),
                const Text('Games on one device (pass and play) stay on that phone. Games against the computer appear here once the player\'s app has uploaded them.', style: TextStyle(color: C.text2, fontSize: 12)),
              ]),
      ),
    );
  }
}
