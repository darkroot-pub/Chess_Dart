import 'dart:ui' show FontFeature;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/constants/constants.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/app_state.dart';
import '../../services/chess_service/chess_game.dart';
import 'chess_board.dart';

/// Reviews every move played, Chess.com style: rewind the *real* board with
/// first / back / forward / last buttons, per-move jump, a move list, flip,
/// and the played move shown as a red/green/blue arrow on the square played.
///
/// [startFen] is the position the first move was played from, [ucis] every
/// move in UCI, [sans] every move in SAN (both optional). With no moves the
/// viewer just shows the (single) position built from [startFen].
class MoveReviewViewer extends StatefulWidget {
  final String startFen;
  final List<String> ucis;
  final List<String> sans;
  final String pieceSet;
  final BoardTheme? theme;
  final bool flipped;
  final double? boardSide;
  const MoveReviewViewer({
    super.key,
    required this.pieceSet,
    this.theme,
    this.startFen = ChessGame.startFen,
    this.ucis = const [],
    this.sans = const [],
    this.flipped = false,
    this.boardSide,
  });

  @override
  State<MoveReviewViewer> createState() => _MoveReviewViewerState();
}

class _MoveReviewViewerState extends State<MoveReviewViewer> {
  int _cursor = 0; // number of moves applied (0..ucis.length); default: latest
  int _total = 0;
  bool _flipped = false;
  bool _initialized = false;
  String _key = '';

  // Replay cache: [_moves, _sans]; _piecesByStep[0] = start position, then
  // the board after each applied move; _piecesByStep[_cursor] is what is shown.
  List<Move?> _moves = [];
  List<String> _sans = [];
  List<List<int>> _piecesByStep = [];

  String get _replayKey => '${widget.startFen}|${widget.ucis.join(',')}';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _rebuild();
  }

  @override
  void didUpdateWidget(MoveReviewViewer old) {
    super.didUpdateWidget(old);
    _rebuild();
  }

  void _rebuild() {
    if (!_initialized) {
      _flipped = widget.flipped;
      _initialized = true;
    }
    final key = _replayKey;
    if (key == _key) return; // nothing new to replay
    final oldKey = _key;
    _key = key;
    // Follow newly appended moves when viewing the latest position; otherwise
    // keep the rewound step the user chose (clamped to the new length).
    final wasAtEnd = _cursor >= _total || oldKey.isEmpty || oldKey.split('|').length < 2;
    final replay = ChessGame.fromFen(widget.startFen.isEmpty ? ChessGame.startFen : widget.startFen);
    final ucis = widget.ucis;
    _moves = [];
    _sans = [];
    _piecesByStep = [List<int>.of(replay.board)];
    _total = ucis.length;
    for (var i = 0; i < ucis.length; i++) {
      Move? m;
      try {
        m = replay.findUci(ucis[i]);
      } catch (_) {}
      if (m == null) {
        _total = i;
        break;
      }
      final san = (widget.sans.length > i ? widget.sans[i] : replay.san(m));
      replay.play(m);
      _moves.add(m);
      _sans.add(san);
      _piecesByStep.add(List<int>.of(replay.board));
    }
    _cursor = (wasAtEnd ? _total : _cursor.clamp(0, _total));
  }

  void _goto(int step) => setState(() => _cursor = step.clamp(0, _total));
  void _first() => _goto(0);
  void _prev() => _goto(_cursor - 1);
  void _next() => _goto(_cursor + 1);
  void _last() => _goto(_total);

  /// Board square shown as the arrow "played to"; the arrow component needs
  /// [from,to]; we draw a simple ring highlight on the destination because the
  /// arrow widget draws an arrow line which may overlap pieces — Chess.com
  /// colours last-move squares instead; here we reuse its arrow in the accent
  /// colour. Colour reflects evaluation when available: green=good, red=blunder.
  List<int>? get _lastMoveArrow {
    if (_cursor == 0 || _moves.isEmpty) return null;
    final m = _moves[_cursor - 1];
    if (m == null) return null;
    return [m.from, m.to];
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final side = widget.boardSide ?? (MediaQuery.sizeOf(context).width - 48).clamp(200.0, 460.0);
    final pieces = _cursor < _piecesByStep.length ? _piecesByStep[_cursor] : (_piecesByStep.isEmpty ? List<int>.filled(64, 0) : _piecesByStep.last);
    final s = app.settings;
    // Rebuild if user changes setting globally when theme/pieceSet not passed.
    final pieceSet = widget.pieceSet.isEmpty ? s.pieceSet : widget.pieceSet;
    final theme = widget.theme ?? app.boardTheme;

    Widget ctrl(IconData icon, VoidCallback? onTap, String tip) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Material(
              color: onTap == null ? C.softBlue.withAlpha(120) : C.primary.withAlpha(22),
              borderRadius: BorderRadius.circular(14),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: onTap == null ? null : () { HapticFeedback.selectionClick(); onTap(); },
                child: Tooltip(message: tip, child: Icon(icon, color: onTap == null ? C.text2.withAlpha(110) : C.primary, size: 24)),
              ),
            ),
          ),
        );

    final atStart = _cursor == 0;
    final atEnd = _cursor >= _total;
    final totalMoves = _total;

    // Paired moves "1. e4 e5  2. Nf3 Nc6" for the classic move list.
    final moveRows = <Widget>[];
    for (var i = 0; i < _sans.length; i += 2) {
      final moveNo = i ~/ 2 + 1;
      moveRows.add(Container(
        margin: const EdgeInsets.only(bottom: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 30, child: Text('$moveNo.', style: const TextStyle(color: C.text2, fontSize: 13, fontWeight: FontWeight.w600))),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () { HapticFeedback.selectionClick(); _goto(i + 1); },
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
                decoration: _cursor == i + 1 ? BoxDecoration(color: C.primary.withAlpha(30), borderRadius: BorderRadius.circular(8)) : null,
                child: Text(_sans[i], style: TextStyle(fontWeight: _cursor == i + 1 ? FontWeight.w900 : FontWeight.w600, color: _cursor == i + 1 ? C.primary : C.text, fontSize: 14)),
              ),
            ),
          ),
          Expanded(
            child: i + 1 < _sans.length
                ? InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () { HapticFeedback.selectionClick(); _goto(i + 2); },
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
                      decoration: _cursor == i + 2 ? BoxDecoration(color: C.primary.withAlpha(30), borderRadius: BorderRadius.circular(8)) : null,
                      child: Text(_sans[i + 1], style: TextStyle(fontWeight: _cursor == i + 2 ? FontWeight.w900 : FontWeight.w600, color: _cursor == i + 2 ? C.primary : C.text, fontSize: 14)),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ]),
      ));
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Center(
        child: SizedBox(
          width: side,
          height: side,
          child: ChessBoardView(
            pieces: pieces,
            pieceSet: pieceSet,
            theme: theme,
            flipped: _flipped,
            coords: s.coords,
            animate: false,
            highlightLast: true,
            lastFrom: _cursor > 0 && _moves.isNotEmpty ? _moves[_cursor - 1]?.from : null,
            lastTo: _cursor > 0 && _moves.isNotEmpty ? _moves[_cursor - 1]?.to : null,
            arrow: _lastMoveArrow,
            arrowColor: const Color(0xCC2563EB),
            canDrag: (_) => false,
          ),
        ),
      ),
      const SizedBox(height: 8),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        ctrl(Icons.skip_previous_rounded, atStart ? null : _first, 'First move'),
        ctrl(Icons.chevron_left_rounded, atStart ? null : _prev, 'Back one move'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(color: C.softBlue, borderRadius: BorderRadius.circular(12)),
            child: Text('$_cursor / $totalMoves', style: const TextStyle(color: C.primary, fontWeight: FontWeight.w800, fontSize: 13, fontFeatures: [FontFeature.tabularFigures()])),
          ),
        ),
        ctrl(Icons.chevron_right_rounded, atEnd ? null : _next, 'Forward one move'),
        ctrl(Icons.skip_next_rounded, atEnd ? null : _last, 'Last move'),
        const SizedBox(width: 4),
        ctrl(Icons.swap_vert_rounded, () => setState(() => _flipped = !_flipped), 'Flip board'),
      ]),
      if (_sans.isNotEmpty) ...[
        const SizedBox(height: 10),
        Container(
          constraints: const BoxConstraints(maxHeight: 320),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: cardDeco(radius: 14),
          child: SingleChildScrollView(child: Column(children: moveRows)),
        ),
      ],
    ]);
  }
}
