import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/app_state.dart';
import '../../services/multiplayer_service/game_service.dart';
import '../../services/tournament_service/tournament_service.dart';
import '../../widgets/cards/common.dart';
import '../../widgets/chessboard/mini_board.dart';
import 'tournament_format.dart';

/// "Round 3", or for knockouts "Quarter-finals" / "Semi-finals" / "Final".
String roundLabel(TFormat f, int round, int total) {
  if (f == TFormat.knockout && total > 0) {
    final left = total - round;
    if (left == 0) return 'Final';
    if (left == 1) return 'Semi-finals';
    if (left == 2) return 'Quarter-finals';
  }
  return 'Round $round';
}

String resultText(TPairing p) {
  if (p.isBye) return 'BYE';
  switch (p.result) {
    case kWhiteWin: return '1 - 0';
    case kBlackWin: return '0 - 1';
    case kDrawResult: return '½ - ½';
    default: return p.gameId != null ? 'Playing' : 'Desk game';
  }
}

/// Everything a player needs to follow a knockout at a glance: a bracket drawn from the first round to the final,
/// with the games still to come shown as "winner of ..." until they are drawn.
class BracketView extends StatelessWidget {
  final Tournament t;
  final List<TPairing> pairings;
  final List<TPlayer> players;
  final String uid;
  final void Function(TPairing p) onTap;
  const BracketView({super.key, required this.t, required this.pairings, required this.players, required this.uid, required this.onTap});

  static const double cardW = 158, cardH = 56, colGap = 34, unit = 78, head = 30;

  @override
  Widget build(BuildContext context) {
    final started = pairings.isNotEmpty;
    final rounds = started ? t.rounds : totalRounds(TFormat.knockout, players.length, 0);
    if (rounds < 1) {
      return const Padding(padding: EdgeInsets.all(16), child: Text('The bracket appears when at least 2 players have joined.', style: TextStyle(color: C.text2)));
    }
    final size = 1 << rounds;
    final names = {for (final p in players) p.id: p.name};

    // Round 1 before the start: a preview seeded by rating (what "Start" will create).
    List<TPairing> source = pairings;
    if (!started) {
      final recs = knockoutFirstRound(players.map((p) => p.ref).toList());
      source = [
        for (final r in recs) TPairing('preview_${r.board}', r, names[r.white] ?? '?', r.black == null ? null : (names[r.black!] ?? '?'), null, null, false),
      ];
    }
    TPairing? at(int round, int board) {
      for (final p in source) {
        if (p.round == round && p.board == board) return p;
      }
      return null;
    }

    double colX(int r) => (r - 1) * (cardW + colGap);
    double cy(int r, int i) => head + unit * (1 << (r - 1)) * (i + 0.5);
    final height = head + unit * (size / 2);
    final width = (rounds + 1) * (cardW + colGap) - colGap;

    final cards = <Widget>[];
    for (var r = 1; r <= rounds; r++) {
      final n = size >> r;
      cards.add(Positioned(
        left: colX(r), top: 0, width: cardW,
        child: Center(child: Text(roundLabel(TFormat.knockout, r, rounds), style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: r == rounds ? C.warning : C.text2))),
      ));
      for (var i = 0; i < n; i++) {
        cards.add(Positioned(
          left: colX(r), top: cy(r, i) - cardH / 2, width: cardW, height: cardH,
          child: _MatchCard(
            pairing: at(r, i + 1),
            round: r,
            isFinal: r == rounds,
            uid: uid,
            topHint: r == 1 ? 'TBD' : 'Winner of R${r - 1} #${2 * i + 1}',
            bottomHint: r == 1 ? 'TBD' : 'Winner of R${r - 1} #${2 * i + 2}',
            onTap: onTap,
          ),
        ));
      }
    }
    // champion
    final champion = t.finished ? t.winnerName : null;
    cards.add(Positioned(
      left: colX(rounds + 1), top: cy(rounds, 0) - cardH / 2, width: cardW, height: cardH,
      child: Container(
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [Color(0xFFFFF3C4), Color(0xFFFFE08A)]),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: C.warning, width: 1.5),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(children: [
          const Icon(Icons.emoji_events, color: C.warning, size: 26),
          const SizedBox(width: 8),
          Expanded(child: Text(champion ?? 'Champion', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w900, color: champion == null ? C.text2 : C.text))),
        ]),
      ),
    ));

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(children: [
          Positioned.fill(child: CustomPaint(painter: _BracketLines(rounds, colX, cy))),
          ...cards,
        ]),
      ),
    );
  }
}

class _BracketLines extends CustomPainter {
  final int rounds;
  final double Function(int) colX;
  final double Function(int, int) cy;
  _BracketLines(this.rounds, this.colX, this.cy);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = C.border
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (var r = 1; r <= rounds; r++) {
      final n = (1 << rounds) >> r;
      for (var i = 0; i < n; i++) {
        final x0 = colX(r) + BracketView.cardW, y0 = cy(r, i);
        final x1 = colX(r + 1), y1 = r == rounds ? cy(r, 0) : cy(r + 1, i ~/ 2);
        final mid = x0 + BracketView.colGap / 2;
        final path = Path()..moveTo(x0, y0)..lineTo(mid, y0)..lineTo(mid, y1)..lineTo(x1, y1);
        canvas.drawPath(path, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BracketLines o) => o.rounds != rounds;
}

class _MatchCard extends StatelessWidget {
  final TPairing? pairing;
  final int round;
  final bool isFinal;
  final String uid, topHint, bottomHint;
  final void Function(TPairing p) onTap;
  const _MatchCard({required this.pairing, required this.round, required this.isFinal, required this.uid, required this.topHint, required this.bottomHint, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = pairing;
    final live = p != null && p.gameId != null && p.result == null && !p.isBye;
    final border = isFinal ? C.warning : (live ? C.primary : C.border);
    Widget row(String? name, String? id, bool won, String mark) => Expanded(
          child: Row(children: [
            const SizedBox(width: 8),
            Expanded(child: Text(name ?? '-', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: won || id == uid ? FontWeight.w900 : FontWeight.w600, color: id == uid ? C.primary : (name == null ? C.text2 : C.text)))),
            if (mark.isNotEmpty) Container(width: 24, alignment: Alignment.center, child: Text(mark, style: TextStyle(fontWeight: FontWeight.w900, color: won ? C.success : C.text2, fontSize: 12.5))),
          ]),
        );
    String m(bool white) {
      if (p == null || p.isBye || p.result == null) return '';
      if (p.result == kDrawResult) return '½';
      return (p.result == kWhiteWin) == white ? '1' : '0';
    }
    final whiteWon = p != null && p.result == kWhiteWin || (p != null && p.isBye);
    final blackWon = p != null && p.result == kBlackWin;
    return Material(
      color: C.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: p == null || p.id.startsWith('preview_') ? null : () => onTap(p),
        child: Ink(
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: border, width: isFinal || live ? 1.8 : 1)),
          child: Column(children: [
            row(p?.whiteName ?? topHint, p?.white, whiteWon, p == null ? '' : (p.isBye ? '' : m(true))),
            const Divider(height: 1, color: C.border),
            row(p == null ? bottomHint : (p.isBye ? 'BYE' : p.blackName), p?.black, blackWon, p == null ? '' : m(false)),
          ]),
        ),
      ),
    );
  }
}

/// The three best players of a finished tournament on a podium.
class PodiumCard extends StatelessWidget {
  final Tournament t;
  final List<Standing> standings;
  final Map<String, String> avatars;
  const PodiumCard({super.key, required this.t, required this.standings, required this.avatars});

  String _score(Standing s) => t.format == TFormat.knockout ? '${s.wins} W' : (s.points == s.points.roundToDouble() ? '${s.points.toInt()} pts' : '${s.points.toStringAsFixed(1)} pts');

  @override
  Widget build(BuildContext context) {
    if (standings.isEmpty) return const SizedBox.shrink();
    // Order on the podium: 2nd, 1st, 3rd.
    final order = <int>[1, 0, 2];
    const heights = [96.0, 70.0, 52.0];
    const colors = [Color(0xFFF59E0B), Color(0xFF94A3B8), Color(0xFFB45309)];
    return AppCard(
      child: Column(children: [
        const Row(children: [Icon(Icons.emoji_events, color: C.warning), SizedBox(width: 8), Text('Final result', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16))]),
        const SizedBox(height: 14),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (final idx in order)
            Expanded(
              child: idx >= standings.length
                  ? const SizedBox.shrink()
                  : Column(children: [
                      Avatar(standings[idx].name, size: idx == 0 ? 52 : 42, url: avatars[standings[idx].id]),
                      const SizedBox(height: 4),
                      Text(standings[idx].name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                      Text(_score(standings[idx]), style: const TextStyle(color: C.text2, fontSize: 11.5)),
                      const SizedBox(height: 6),
                      Container(
                        height: heights[idx],
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        alignment: Alignment.topCenter,
                        padding: const EdgeInsets.only(top: 8),
                        decoration: BoxDecoration(color: colors[idx].withAlpha(idx == 0 ? 255 : 200), borderRadius: const BorderRadius.vertical(top: Radius.circular(12))),
                        child: Text('${idx + 1}', style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w900)),
                      ),
                    ]),
            ),
        ]),
      ]),
    );
  }
}

/// All games of one round as live mini boards (SVG pieces). Tap a board to watch or open the game.
class LiveMatchesView extends StatefulWidget {
  final Tournament t;
  final List<TPairing> pairings;
  final String uid;
  final void Function(TPairing p) onOpen;
  const LiveMatchesView({super.key, required this.t, required this.pairings, required this.uid, required this.onOpen});
  @override
  State<LiveMatchesView> createState() => _LiveMatchesViewState();
}

class _LiveMatchesViewState extends State<LiveMatchesView> {
  int? _round;

  @override
  Widget build(BuildContext context) {
    final t = widget.t;
    final rounds = (widget.pairings.map((p) => p.round).toSet().toList()..sort());
    if (rounds.isEmpty) {
      return const Padding(padding: EdgeInsets.all(16), child: Text('Boards appear here as soon as the host starts the tournament.', style: TextStyle(color: C.text2)));
    }
    final shown = rounds.contains(_round) ? _round! : (rounds.contains(t.currentRound) ? t.currentRound : rounds.last);
    final games = widget.pairings.where((p) => p.round == shown && !p.isBye).toList();
    final byes = widget.pairings.where((p) => p.round == shown && p.isBye).toList();
    final app = context.watch<AppState>();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final r in rounds)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(roundLabel(t.format, r, t.rounds)),
                selected: r == shown,
                onSelected: (_) => setState(() => _round = r),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 10),
      LayoutBuilder(builder: (ctx, c) {
        final w = (c.maxWidth - 10) / 2;
        return Wrap(spacing: 10, runSpacing: 10, children: [
          for (final p in games) _liveCard(p, w, app),
        ]);
      }),
      if (byes.isNotEmpty) ...[
        const SizedBox(height: 10),
        Text('Bye: ${byes.map((b) => b.whiteName).join(', ')}', style: const TextStyle(color: C.text2, fontWeight: FontWeight.w700)),
      ],
    ]);
  }

  Widget _liveCard(TPairing p, double w, AppState app) {
    final board = w - 20;
    final mine = p.white == widget.uid || p.black == widget.uid;
    Widget body(OnlineGame? g, MiniPosition pos) {
      final result = p.result ?? (g != null && g.finished ? g.result : null);
      final label = result == null ? (g == null ? 'Waiting' : (g.n == 0 ? 'Not started' : 'Move ${g.n}')) : resultText(TPairing(p.id, p.rec.withResult(result), p.whiteName, p.blackName, p.gameId, p.reportedBy, p.disputed));
      final turnWhite = g != null && g.active ? g.turn == 'w' : null;
      Widget nameRow(String name, bool white) => Row(children: [
            Icon(Icons.circle, size: 10, color: white ? Colors.white : C.text, shadows: const [Shadow(color: C.border, blurRadius: 2)]),
            const SizedBox(width: 5),
            Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: (white ? p.white : p.black) == widget.uid ? C.primary : C.text))),
            if (turnWhite != null && turnWhite == white) const Icon(Icons.play_arrow_rounded, size: 16, color: C.success),
          ]);
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        nameRow(p.blackName ?? '-', false),
        const SizedBox(height: 6),
        MiniBoard(position: pos, size: board, flipped: false, pieceSet: app.settings.pieceSet, theme: app.boardTheme),
        const SizedBox(height: 6),
        nameRow(p.whiteName, true),
        const SizedBox(height: 6),
        Row(children: [
          StatusChip(label, result != null ? C.success : (mine ? C.primary : C.warning)),
          if (p.disputed) const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.warning_amber_rounded, color: C.error, size: 18)),
        ]),
      ]);
    }
    return SizedBox(
      width: w,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => widget.onOpen(p),
          child: Ink(
            decoration: cardDeco(),
            padding: const EdgeInsets.all(10),
            child: p.gameId == null ? body(null, MiniPosition.start) : LiveMiniGame(gameId: p.gameId!, builder: (ctx, g, pos) => body(g, pos)),
          ),
        ),
      ),
    );
  }
}
