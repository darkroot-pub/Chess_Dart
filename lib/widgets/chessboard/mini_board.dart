import 'package:flutter/material.dart';
import '../../core/constants/constants.dart';
import '../../services/chess_service/chess_game.dart';
import '../../services/multiplayer_service/game_service.dart';
import '../../core/theme/app_theme.dart';
import 'chess_board.dart' show PieceImage;

/// A position replayed from a game's move list (UCI), plus the last move for highlighting.
class MiniPosition {
  final List<int> board; // same layout as ChessGame.board: index = rank * 8 + file, a1 = 0
  final int? lastFrom, lastTo;
  final bool inCheck;
  const MiniPosition(this.board, this.lastFrom, this.lastTo, this.inCheck);

  static final MiniPosition start = MiniPosition(List<int>.of(ChessGame().board), null, null, false);

  /// Replays [moves]; stops quietly at the first move that does not fit (a broken game never crashes a list).
  static MiniPosition fromMoves(List<String> moves) {
    final g = ChessGame();
    for (final u in moves) {
      final m = g.findUci(u);
      if (m == null) break;
      g.play(m);
    }
    final last = g.lastMove;
    return MiniPosition(List<int>.of(g.board), last?.from, last?.to, g.inCheck);
  }
}

/// Small non-interactive board drawn from vector (SVG) pieces: for match lists, brackets, the live-games grid and
/// the admin view. Squares are painted in one pass; only the (at most 32) pieces are widgets.
class MiniBoard extends StatelessWidget {
  final MiniPosition position;
  final double size;
  final bool flipped;
  final String pieceSet;
  final BoardTheme theme;
  const MiniBoard({super.key, required this.position, required this.size, required this.pieceSet, required this.theme, this.flipped = false});

  @override
  Widget build(BuildContext context) {
    final sq = size / 8;
    final pieces = <Widget>[];
    for (var i = 0; i < 64; i++) {
      final p = position.board[i];
      if (p == 0) continue;
      final f = i & 7, r = i >> 3;
      final col = flipped ? 7 - f : f;
      final row = flipped ? r : 7 - r;
      pieces.add(Positioned(left: col * sq, top: row * sq, width: sq, height: sq, child: PieceImage(p, pieceSet, sq)));
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(children: [
          Positioned.fill(child: CustomPaint(painter: _SquaresPainter(theme, position.lastFrom, position.lastTo, flipped))),
          ...pieces,
        ]),
      ),
    );
  }
}

class _SquaresPainter extends CustomPainter {
  final BoardTheme theme;
  final int? from, to;
  final bool flipped;
  _SquaresPainter(this.theme, this.from, this.to, this.flipped);

  @override
  void paint(Canvas canvas, Size size) {
    final sq = size.width / 8;
    final paint = Paint();
    for (var row = 0; row < 8; row++) {
      for (var col = 0; col < 8; col++) {
        paint.color = (row + col).isEven ? theme.light : theme.dark;
        canvas.drawRect(Rect.fromLTWH(col * sq, row * sq, sq, sq), paint);
      }
    }
    void mark(int? s) {
      if (s == null) return;
      final f = s & 7, r = s >> 3;
      final col = flipped ? 7 - f : f;
      final row = flipped ? r : 7 - r;
      paint.color = const Color(0x66F6E05E);
      canvas.drawRect(Rect.fromLTWH(col * sq, row * sq, sq, sq), paint);
    }
    mark(from);
    mark(to);
  }

  @override
  bool shouldRepaint(covariant _SquaresPainter o) => o.theme != theme || o.from != from || o.to != to || o.flipped != flipped;
}

/// A live game as a mini board that follows the game in real time (Realtime Database stream).
/// Used by the tournament "Live" tab: [builder] receives the latest game and the position.
class LiveMiniGame extends StatefulWidget {
  final String gameId;
  final Widget Function(BuildContext context, OnlineGame? game, MiniPosition position) builder;
  const LiveMiniGame({super.key, required this.gameId, required this.builder});
  @override
  State<LiveMiniGame> createState() => _LiveMiniGameState();
}

class _LiveMiniGameState extends State<LiveMiniGame> {
  MiniPosition _pos = MiniPosition.start;
  int _movesSeen = -1;

  @override
  Widget build(BuildContext context) => StreamBuilder<OnlineGame?>(
        stream: GameService.instance.watch(widget.gameId),
        builder: (ctx, snap) {
          final g = snap.data;
          if (g != null && g.moves.length != _movesSeen) {
            _movesSeen = g.moves.length;
            _pos = MiniPosition.fromMoves(g.moves);
          }
          return widget.builder(ctx, g, _pos);
        },
      );
}

/// Colours used by game status chips in lists.
Color gameStatusColor(OnlineGame? g) {
  if (g == null) return C.text2;
  if (g.active) return C.warning;
  if (g.finished) return C.success;
  return C.text2;
}
