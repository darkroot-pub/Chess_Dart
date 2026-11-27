import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/theme/app_theme.dart';
import '../../services/multiplayer_service/firebase_service.dart';
import '../../services/tournament_service/tournament_service.dart';
import '../../widgets/cards/common.dart';
import 'create_tournament_screen.dart';
import 'tournament_detail_screen.dart';
import 'tournament_format.dart';

/// Lobby of tournaments: open ones to join, the user's own, and finished ones. Hosting starts here.
class TournamentsScreen extends StatefulWidget {
  const TournamentsScreen({super.key});
  @override
  State<TournamentsScreen> createState() => _TournamentsScreenState();
}

class _TournamentsScreenState extends State<TournamentsScreen> {
  final fb = FirebaseService.instance;
  final svc = TournamentService.instance;
  List<Tournament> _public = [], _hosted = [], _joined = [];
  String? _error;
  bool _loading = true;
  StreamSubscription<List<Tournament>>? _a, _b;

  @override
  void initState() {
    super.initState();
    final uid = fb.uid;
    if (!fb.available || uid == null) return;
    _a = svc.watchPublic().listen((l) {
      if (mounted) setState(() { _public = l; _loading = false; _error = null; });
    }, onError: (e) {
      if (mounted) setState(() { _loading = false; _error = FirebaseService.friendly(e); });
    });
    _b = svc.watchHosted(uid).listen((l) {
      if (mounted) setState(() => _hosted = l);
    }, onError: (e) {
      if (mounted) setState(() => _error = FirebaseService.friendly(e));
    });
    _loadJoined();
  }

  Future<void> _loadJoined() async {
    final uid = fb.uid;
    if (uid == null) return;
    try {
      final j = await svc.joined(uid);
      if (mounted) setState(() => _joined = j);
    } catch (_) {}
  }

  @override
  void dispose() {
    _a?.cancel();
    _b?.cancel();
    super.dispose();
  }

  Future<void> _open(Tournament t) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => TournamentDetailScreen(tournamentId: t.id)));
    _loadJoined();
  }

  Future<void> _joinByCode() async {
    final c = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Join with a code'),
        content: TextField(
          controller: c,
          autofocus: true,
          maxLength: 6,
          textCapitalization: TextCapitalization.characters,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]'))],
          decoration: const InputDecoration(labelText: 'Tournament code', border: OutlineInputBorder(), counterText: ''),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('Open'))],
      ),
    );
    if (code == null || code.length < 4) return;
    try {
      final t = await svc.find(code);
      if (!mounted) return;
      if (t == null) {
        snack(context, 'No tournament with code ${code.toUpperCase()}');
        return;
      }
      _open(t);
    } catch (e) {
      if (mounted) snack(context, FirebaseService.friendly(e));
    }
  }

  Future<void> _host() async {
    final id = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const CreateTournamentScreen()));
    if (id != null && mounted) {
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => TournamentDetailScreen(tournamentId: id)));
      _loadJoined();
    }
  }

  Widget _card(Tournament t) => AppCard(
        onTap: () => _open(t),
        child: Row(children: [
          IconBubble(formatIcon(t.format), color: statusColor(t)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5))),
                const SizedBox(width: 6),
                StatusChip(statusLabel(t), statusColor(t)),
              ]),
              const SizedBox(height: 3),
              Text('${t.format.label} · ${t.timeLabel} · ${t.playerCount}/${t.maxPlayers} players', style: const TextStyle(color: C.text2, fontSize: 12.5)),
              Text('${t.inRegistration || t.running ? 'Starts ${fmtWhen(t.startsAt)}' : (t.winnerName != null ? 'Winner: ${t.winnerName}' : fmtWhen(t.startsAt))} · by ${t.hostName}${t.isPublic ? '' : ' · private'}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text2, fontSize: 12.5)),
            ]),
          ),
        ]),
      );

  Widget _list(List<Tournament> l, String emptyTitle, String emptyMsg) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    return RefreshIndicator(
      onRefresh: _loadJoined,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 90), children: [
        if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error!, style: const TextStyle(color: C.error))),
        if (l.isEmpty) Padding(padding: const EdgeInsets.only(top: 40), child: EmptyState(icon: Icons.emoji_events_outlined, title: emptyTitle, message: emptyMsg)),
        for (final t in l) _card(t),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!fb.available || !fb.signedIn) {
      return Scaffold(
        appBar: AppBar(title: const Text('Tournaments')),
        body: const EmptyState(icon: Icons.lock_outline, title: 'Sign in to play tournaments', message: 'Open Play -> Online Multiplayer, sign in (a guest account works too), then come back here.'),
      );
    }
    final open = _public.where((t) => t.inRegistration || t.running).toList()
      ..sort((a, b) => (a.startsAt ?? DateTime(2100)).compareTo(b.startsAt ?? DateTime(2100)));
    final done = _public.where((t) => t.finished).toList();
    final mine = <String, Tournament>{for (final t in _joined) t.id: t, for (final t in _hosted) t.id: t}.values.toList()
      ..sort((a, b) => (b.createdAt ?? DateTime(2000)).compareTo(a.createdAt ?? DateTime(2000)));
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Tournaments'),
          actions: [IconButton(icon: const Icon(Icons.vpn_key_outlined), tooltip: 'Join with a code', onPressed: _joinByCode)],
          bottom: const TabBar(tabs: [Tab(text: 'Open'), Tab(text: 'Mine'), Tab(text: 'Finished')]),
        ),
        floatingActionButton: FloatingActionButton.extended(onPressed: _host, icon: const Icon(Icons.add), label: const Text('Host')),
        body: SafeArea(
          child: TabBarView(children: [
            _list(open, 'No open tournaments', 'Be the first: tap Host to create one, or join a private one with its code.'),
            _list(mine, 'Nothing yet', 'Tournaments you host or join appear here.'),
            _list(done, 'No finished tournaments', 'Finished public tournaments are listed here.'),
          ]),
        ),
      ),
    );
  }
}
