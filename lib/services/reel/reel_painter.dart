import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:vector_graphics/vector_graphics.dart';
import '../chess_service/chess_game.dart';
import 'reel_models.dart';
import 'reel_timeline.dart';

/// The 12 pieces of one set rasterised once (from the app's SVG piece sets) so a frame can draw them on a canvas.
class PieceAtlas {
  final Map<int, ui.Image> _img = {};
  String _set = '';
  String get set => _set;
  bool get ready => _img.length == 12;

  Future<void> load(String set) async {
    if (set == _set && ready) return;
    final next = <int, ui.Image>{};
    const px = 256;
    for (final color in const [kWhite, kBlack]) {
      for (var type = kP; type <= kK; type++) {
        final piece = makePiece(type, color);
        final info = await vg.loadPicture(SvgAssetLoader('assets/pieces/$set/${pieceKey(piece)}.svg'), null);
        final rec = ui.PictureRecorder();
        final cv = Canvas(rec);
        cv.scale(px / info.size.width, px / info.size.height);
        cv.drawPicture(info.picture);
        next[piece] = await rec.endRecording().toImage(px, px);
        info.picture.dispose();
      }
    }
    for (final i in _img.values) {
      i.dispose();
    }
    _img
      ..clear()
      ..addAll(next);
    _set = set;
  }

  PieceLook look = PieceLook.original;
  Color tintA = const Color(0xFFFF2A3D), tintB = const Color(0xFFFFB02E); // accent colours used by the neon look

  static List<double> _m(double r, double g, double b, [double or = 0, double og = 0, double ob = 0]) =>
      [r, 0, 0, 0, or, 0, g, 0, 0, og, 0, 0, b, 0, ob, 0, 0, 0, 1, 0];

  ColorFilter? _filter(int piece) {
    final white = pieceColor(piece) == kWhite;
    switch (look) {
      case PieceLook.original:
        return null;
      case PieceLook.gold:
        return ColorFilter.matrix(white ? _m(1.0, 0.78, 0.30, 20, 8, 0) : _m(0.55, 0.60, 0.70, 38, 40, 48));
      case PieceLook.neon:
        final c = white ? tintA : tintB;
        return ColorFilter.matrix(white ? _m(c.r * 0.9 + 0.1, c.g * 0.9 + 0.1, c.b * 0.9 + 0.1, 30, 30, 30) : _m(c.r * 0.55, c.g * 0.55, c.b * 0.55, 14, 14, 14));
      case PieceLook.blood:
        return ColorFilter.matrix(white ? _m(1.0, 0.45, 0.45, 20, 0, 0) : _m(0.5, 0.05, 0.08, 35, 0, 5));
      case PieceLook.ice:
        return ColorFilter.matrix(white ? _m(0.72, 0.9, 1.0, 0, 10, 20) : _m(0.25, 0.42, 0.7, 0, 15, 40));
      case PieceLook.emerald:
        return ColorFilter.matrix(white ? _m(0.65, 1.0, 0.78, 0, 10, 0) : _m(0.05, 0.34, 0.2, 0, 25, 10));
    }
  }

  void draw(Canvas c, int piece, Rect dst, [double alpha = 1]) {
    final im = _img[piece];
    if (im == null) return;
    final paint = Paint()
      ..filterQuality = FilterQuality.high
      ..colorFilter = _filter(piece)
      ..color = Color.fromARGB((255 * alpha.clamp(0.0, 1.0)).round(), 255, 255, 255);
    c.drawImageRect(im, Rect.fromLTWH(0, 0, im.width.toDouble(), im.height.toDouble()), dst, paint);
  }
}

double _c01(double x) => x < 0 ? 0 : (x > 1 ? 1 : x);
double _inOut(double x) {
  x = _c01(x);
  return x < 0.5 ? 4 * x * x * x : 1 - math.pow(-2 * x + 2, 3).toDouble() / 2;
}

double _outCubic(double x) => 1 - math.pow(1 - _c01(x), 3).toDouble();
double _outBack(double x) {
  x = _c01(x);
  const c1 = 1.70158, c3 = c1 + 1;
  return 1 + c3 * math.pow(x - 1, 3).toDouble() + c1 * math.pow(x - 1, 2).toDouble();
}

double _h(int n) {
  final x = math.sin(n * 12.9898 + 78.233) * 43758.5453;
  return x - x.floorToDouble();
}

Color _a(Color c, double o) => c.withAlpha((255 * _c01(o)).round());

/// Draws one frame of the reel at any time [t]. The same code runs in the live preview and, frame by frame, in the
/// MP4 export, so what you preview is exactly what you get.
class ReelPainter extends CustomPainter {
  static const double W = 1080, H = 1920, bx = 60, by = 470, bs = 960, sq = 120;

  final ReelTimeline tl;
  final ReelSource src;
  final ReelOptions o;
  final PieceAtlas atlas;
  final double Function()? clock;

  ReelPainter({required this.tl, required this.src, required this.o, required this.atlas, this.clock, Listenable? repaint}) : super(repaint: repaint);

  ReelTemplate get T => o.template;
  Color get _acc => o.accent ?? o.template.accent;
  bool get _light => T.style == ReelStyle.clean;
  Color get _fg => T.text;

  @override
  bool shouldRepaint(covariant ReelPainter old) => true;

  @override
  void paint(Canvas canvas, Size size) => paintAt(canvas, size, clock?.call() ?? 0);

  // ------------------------------------------------------------------ helpers
  Rect _sqRect(int s) {
    final f = s & 7, r = s >> 3;
    final col = o.flipped ? 7 - f : f;
    final row = o.flipped ? r : 7 - r;
    return Rect.fromLTWH(bx + col * sq, by + row * sq, sq, sq);
  }

  void _text(Canvas c, String s, Offset p,
      {double size = 40, Color? color, FontWeight w = FontWeight.w800, double ls = 0, double maxW = 980, double ax = 0, double ay = 0, double alpha = 1, double scale = 1, List<Shadow>? shadows}) {
    if (alpha <= 0.003 || s.isEmpty) return;
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(fontSize: size, color: _a(color ?? _fg, alpha), fontWeight: w, letterSpacing: ls, height: 1.0, shadows: shadows)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxW);
    c.save();
    c.translate(p.dx, p.dy);
    if (scale != 1) c.scale(scale);
    tp.paint(c, Offset(-tp.width * (ax + 1) / 2, -tp.height * (ay + 1) / 2));
    c.restore();
  }

  List<Shadow> _glow(Color col, [double r = 24]) => [Shadow(color: _a(col, 0.9), blurRadius: r)];

  // ------------------------------------------------------------------ frame
  void paintAt(Canvas canvas, Size size, double t) {
    atlas.look = o.look;
    atlas.tintA = _acc;
    atlas.tintB = T.accent2;
    canvas.save();
    canvas.scale(size.width / W, size.height / H);
    canvas.clipRect(const Rect.fromLTWH(0, 0, W, H));

    final n = tl.moves.length;
    final beat = tl.beat;
    final inMoves = t >= tl.movesStart - beat && t <= tl.movesEnd + 0.5;
    final pulse = inMoves ? math.exp(-((t % beat) / beat) * 5.5) : 0.0;
    final k = tl.moveIndexAt(t);
    ReelMove? m = (k >= 0 && k < n) ? tl.moves[k] : null;
    final local = m == null ? 0.0 : t - m.start;
    final slideP = m == null ? 0.0 : _c01(local / m.slide);

    final List<int> board;
    final skip = <int>{};
    if (k < 0) {
      board = tl.boards[0];
    } else if (k >= n) {
      board = tl.boards[n];
    } else if (slideP >= 1) {
      board = tl.boards[k + 1];
    } else {
      board = tl.boards[k];
      skip.addAll([m!.from, m.to]);
      if (m.capSq >= 0) skip.add(m.capSq);
      if (m.rookFrom >= 0) skip..add(m.rookFrom)..add(m.rookTo);
    }
    final doneCount = k < 0 ? 0 : (k >= n ? n : (slideP >= 1 ? k + 1 : k));
    final turn = (tl.startTurn + doneCount) % 2;
    final lastDone = doneCount - 1;

    _background(canvas, t, pulse);

    final appear = _c01((t - 2.2) / 0.7);
    final shake = (n > 0 && tl.moves.last.mate && t > tl.movesEnd) ? 14 * math.exp(-(t - tl.movesEnd) * 5) * math.sin((t - tl.movesEnd) * 60) : 0.0;

    // header
    _text(canvas, 'DARKCHESS', const Offset(W / 2, 110), size: 44, ls: 12, ax: 0, ay: 0, alpha: appear * 0.95, color: _acc);
    if (src.event.isNotEmpty) _text(canvas, src.event.toUpperCase(), const Offset(W / 2, 172), size: 32, ls: 4, alpha: appear * 0.7, maxW: 900);

    // players
    final topWhite = o.flipped;
    final top = Rect.fromLTWH(bx, 285 + (1 - _outCubic(appear)) * -60, bs, 150);
    final bottom = Rect.fromLTWH(bx, by + bs + 36 + (1 - _outCubic(appear)) * 60, bs, 150);
    _playerCard(canvas, top, topWhite ? kWhite : kBlack, board, turn == (topWhite ? kWhite : kBlack) && appear > 0.9, appear, t);
    _playerCard(canvas, bottom, topWhite ? kBlack : kWhite, board, turn == (topWhite ? kBlack : kWhite) && appear > 0.9, appear, t);

    // board
    if (appear > 0) {
      canvas.save();
      canvas.translate(shake, 0);
      final sc = (0.86 + 0.14 * _outCubic(appear)) * (1 + 0.009 * pulse);
      canvas.translate(bx + bs / 2, by + bs / 2);
      canvas.scale(sc);
      canvas.translate(-(bx + bs / 2), -(by + bs / 2));
      _board(canvas, t, appear, pulse, board, skip, m, slideP, lastDone, turn, k);
      canvas.restore();
    }

    // engine eval bar (when Game Review data is available)
    final evs = tl.evals;
    if (o.evalBar && evs != null && appear > 0) {
      final cp = k < 0 ? evs[0] : (k >= n ? evs[n] : evs[k] + (evs[k + 1] - evs[k]) * _inOut(slideP));
      _evalBar(canvas, cp.toDouble(), appear);
    }

    // bottom information
    _bottom(canvas, t, k, m, local, doneCount);
    if (o.captions) _captions(canvas, t);
    _quiz(canvas, t, turn);

    // overlays
    if (t < 2.95) _intro(canvas, t);
    if (t >= tl.movesEnd) _outro(canvas, t - tl.movesEnd);

    // glitch bars, scanlines, vignette, flashes
    _finish(canvas, t, pulse, m, local);
    canvas.restore();
  }

  // ------------------------------------------------------------------ background
  void _background(Canvas c, double t, double pulse) {
    c.drawRect(const Rect.fromLTWH(0, 0, W, H), Paint()..shader = ui.Gradient.linear(const Offset(0, 0), const Offset(0, H), [T.bg1, T.bg2]));
    switch (T.style) {
      case ReelStyle.phonk:
        final stripe = Paint()..color = _a(_acc, 0.07 + 0.05 * pulse);
        for (var i = -2; i < 12; i++) {
          final x = ((i * 240 + t * (80 + 160 * pulse)) % 2880) - 500;
          c.drawPath(Path()..moveTo(x, 0)..lineTo(x + 70, 0)..lineTo(x - 430, H)..lineTo(x - 500, H)..close(), stripe);
        }
        c.drawRect(const Rect.fromLTWH(0, 0, W, H),
            Paint()..shader = ui.Gradient.radial(const Offset(W / 2, H), 1000 * (1 + 0.06 * pulse), [_a(_acc, 0.38), _a(_acc, 0)]));
        _embers(c, t, T.accent2, 46);
      case ReelStyle.neon:
        c.drawCircle(const Offset(W / 2, 360), 250, Paint()..shader = ui.Gradient.linear(const Offset(0, 110), const Offset(0, 610), [T.accent2, const Color(0xFFFF9A3D)]));
        final bar = Paint()..color = T.bg1;
        for (var i = 0; i < 7; i++) {
          final y = 360 + i * 34.0;
          c.drawRect(Rect.fromLTWH(W / 2 - 260, y, 520, 3.0 + i * 3.2), bar);
        }
        final line = Paint()
          ..color = _a(_acc, 0.5)
          ..strokeWidth = 3;
        const horizon = 1500.0;
        for (var i = -10; i <= 10; i++) {
          c.drawLine(const Offset(W / 2, horizon - 120), Offset(W / 2 + i * 260.0, H), line);
        }
        final off = (t * 0.7) % 1.0;
        for (var j = 0; j < 8; j++) {
          final f = (j + off) / 8;
          final y = horizon - 120 + (H - horizon + 120) * f * f;
          c.drawLine(Offset(0, y), Offset(W, y), line);
        }
        c.drawRect(const Rect.fromLTWH(0, 0, W, H), Paint()..shader = ui.Gradient.radial(const Offset(W / 2, 360), 700, [_a(T.accent2, 0.22 + 0.1 * pulse), _a(T.accent2, 0)]));
        _embers(c, t, _acc, 22);
      case ReelStyle.gold:
        c.drawRect(const Rect.fromLTWH(0, 0, W, H), Paint()..shader = ui.Gradient.radial(const Offset(W / 2, H / 2), 1100, [_a(_acc, 0.26 + 0.08 * pulse), _a(_acc, 0)]));
        final ray = Paint()..color = _a(T.accent2, 0.05);
        for (var i = 0; i < 14; i++) {
          final a = i * math.pi / 7 + t * 0.05;
          final a2 = a + 0.12;
          c.drawPath(Path()..moveTo(W / 2, H / 2)..lineTo(W / 2 + 1700 * math.cos(a), H / 2 + 1700 * math.sin(a))..lineTo(W / 2 + 1700 * math.cos(a2), H / 2 + 1700 * math.sin(a2))..close(), ray);
        }
        _embers(c, t, T.accent2, 36);
      case ReelStyle.broadcast:
        for (var i = 0; i < 6; i++) {
          final y = ((i * 400 + t * 70) % 2400) - 300;
          c.drawRect(Rect.fromLTWH(0, y, W, 90), Paint()..shader = ui.Gradient.linear(Offset(0, y), Offset(0, y + 90), [_a(T.accent2, 0), _a(T.accent2, 0.09), _a(T.accent2, 0)]));
        }
        final grid = Paint()
          ..color = _a(Colors.white, 0.035)
          ..strokeWidth = 2;
        for (var x = 0.0; x <= W; x += 90) {
          c.drawLine(Offset(x, 0), Offset(x, H), grid);
        }
        for (var y = 0.0; y <= H; y += 90) {
          c.drawLine(Offset(0, y), Offset(W, y), grid);
        }
        final br = Paint()
          ..color = _a(_acc, 0.95)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6;
        const pad = 30.0, ln = 70.0;
        for (final cx in const [bx - pad, bx + bs + pad]) {
          for (final cy in const [by - pad, by + bs + pad]) {
            final dx = cx < W / 2 ? ln : -ln, dy = cy < H / 2 ? ln : -ln;
            c.drawPath(Path()..moveTo(cx + dx, cy)..lineTo(cx, cy)..lineTo(cx, cy + dy), br);
          }
        }
        c.drawCircle(const Offset(70, 70), 11, Paint()..color = _a(const Color(0xFFFF2A2A), 0.5 + 0.5 * math.sin(t * 5).abs()));
        _text(c, 'LIVE', const Offset(96, 70), size: 30, ls: 4, ax: -1, ay: 0, color: Colors.white, alpha: 0.9);
      case ReelStyle.creator:
        for (var i = 0; i < 6; i++) {
          final cx = _h(i + 70) * W + math.sin(t * 0.3 + i) * 70;
          final cy = _h(i + 80) * H + math.cos(t * 0.25 + i) * 70;
          c.drawCircle(Offset(cx, cy), 160 + _h(i + 90) * 220, Paint()..color = _a(_acc, 0.06));
        }
        final dots = Paint()..color = _a(Colors.white, 0.05);
        for (var gx = 0; gx < 14; gx++) {
          for (var gy = 0; gy < 24; gy++) {
            c.drawCircle(Offset(40 + gx * 78.0, 40 + gy * 80.0), 3, dots);
          }
        }
      case ReelStyle.night:
        c.drawRect(const Rect.fromLTWH(0, 0, W, H), Paint()..shader = ui.Gradient.radial(const Offset(W / 2, 0), 1100, [_a(_acc, 0.2 + 0.05 * pulse), _a(_acc, 0)]));
        _embers(c, t, T.accent2, 18);
      case ReelStyle.cyber:
        final gl = Paint()
          ..color = _a(_acc, 0.16)
          ..strokeWidth = 2;
        for (var x = 0.0; x <= W; x += 108) {
          c.drawLine(Offset(x, 0), Offset(x, H), gl);
        }
        for (var y = ((t * 90) % 108) - 108; y <= H; y += 108) {
          c.drawLine(Offset(0, y), Offset(W, y), gl);
        }
        for (var i = 0; i < 30; i++) {
          final x = _h(i + 400) * W;
          final y = (t * (260 + _h(i + 410) * 420) + _h(i + 420) * H) % (H + 200) - 100;
          c.drawRect(Rect.fromLTWH(x, y, 4, 40 + _h(i + 430) * 90), Paint()..color = _a(i.isEven ? _acc : T.accent2, 0.35));
        }
      case ReelStyle.arcade:
        for (var i = 0; i < 70; i++) {
          final x = ((_h(i + 500) * W - t * (30 + _h(i + 510) * 110)) % W + W) % W;
          final y = _h(i + 520) * H;
          final sz = 4.0 + (i % 3) * 3;
          c.drawRect(Rect.fromLTWH(x, y, sz, sz), Paint()..color = _a(i % 4 == 0 ? _acc : (i % 4 == 1 ? T.accent2 : Colors.white), 0.45 + 0.4 * math.sin(t * 4 + i).abs()));
        }
        final fl = Paint()..color = _a(_acc, 0.12);
        for (var i = 0; i < 8; i++) {
          c.drawRect(Rect.fromLTWH(((i * 150 + t * 60) % 1280) - 200, H - 150, 70, 150), fl);
        }
      case ReelStyle.anime:
        final rx = W / 2, ry = by + bs / 2;
        for (var i = 0; i < 48; i++) {
          final a0 = i * math.pi * 2 / 48 + t * 0.15;
          final a1 = a0 + 0.07;
          c.drawPath(
              Path()
                ..moveTo(rx + 520 * math.cos(a0), ry + 520 * math.sin(a0))
                ..lineTo(rx + 1700 * math.cos(a0), ry + 1700 * math.sin(a0))
                ..lineTo(rx + 1700 * math.cos(a1), ry + 1700 * math.sin(a1))
                ..close(),
              Paint()..color = _a(Colors.white, (i.isEven ? 0.12 : 0.05) + 0.1 * pulse));
        }
        _embers(c, t, T.accent2, 30);
      case ReelStyle.clean:
        for (var i = 0; i < 7; i++) {
          final cx = _h(i) * W + math.sin(t * 0.4 + i) * 60;
          final cy = _h(i + 40) * H + math.cos(t * 0.35 + i) * 60;
          c.drawCircle(Offset(cx, cy), 120 + _h(i + 9) * 220, Paint()..color = _a(_acc, 0.07));
        }
    }
  }

  void _embers(Canvas c, double t, Color col, int count) {
    for (var i = 0; i < count; i++) {
      final speed = 50 + _h(i + 3) * 130;
      final y = H - ((t * speed + _h(i + 7) * H) % H);
      final x = _h(i) * W + math.sin(t * 1.3 + i) * 30;
      final r = 2 + _h(i + 11) * 5;
      final fl = 0.4 + 0.6 * math.sin(t * 6 + i).abs();
      c.drawCircle(Offset(x, y), r, Paint()..color = _a(col, 0.55 * fl));
    }
  }

  // ------------------------------------------------------------------ players
  void _playerCard(Canvas c, Rect r, int color, List<int> board, bool active, double appear, double t) {
    if (appear <= 0) return;
    final name = (color == kWhite ? src.white : src.black).toUpperCase();
    final rating = color == kWhite ? src.whiteRating : src.blackRating;
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(34));
    c.drawRRect(rr, Paint()..color = _light ? _a(Colors.white, 0.75 * appear) : _a(Colors.white, 0.08 * appear));
    if (active) {
      c.drawRRect(rr, Paint()
        ..color = _a(_acc, 0.55 + 0.35 * math.sin(t * 7).abs())
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..maskFilter = const MaskFilter.blur(BlurStyle.solid, 8));
    }
    c.drawRRect(rr, Paint()
      ..color = _a(active ? _acc : _fg, (active ? 0.95 : 0.18) * appear)
      ..style = PaintingStyle.stroke
      ..strokeWidth = active ? 4 : 2);
    final cy = r.center.dy;
    final av = Offset(r.left + 84, cy);
    c.drawCircle(av, 52, Paint()..color = color == kWhite ? const Color(0xFFF4F4F4) : const Color(0xFF16161A));
    c.drawCircle(av, 52, Paint()
      ..color = _a(_acc, 0.9 * appear)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4);
    _text(c, name.isEmpty ? '?' : name.substring(0, 1), av, size: 56, color: color == kWhite ? const Color(0xFF111111) : Colors.white, ax: 0, ay: 0, alpha: appear);
    _text(c, name, Offset(r.left + 160, cy - 34), size: 54, ls: 1, maxW: 430, alpha: appear, ax: -1, ay: -1, w: FontWeight.w900);
    _text(c, rating != null ? 'RATING $rating' : (color == kWhite ? 'WHITE' : 'BLACK'), Offset(r.left + 162, cy + 28), size: 30, ls: 2, alpha: appear * 0.65, ax: -1, ay: -1);

    if (!o.showCaptured) return;
    // pieces this player has captured = the opponent's missing pieces
    final start = tl.boards[0];
    int count(List<int> b, int p) => b.where((x) => x == p).length;
    final taken = <int>[];
    var gain = 0, loss = 0;
    for (var type = kQ; type >= kP; type--) {
      final opp = makePiece(type, 1 - color), own = makePiece(type, color);
      final missingOpp = math.max(0, count(start, opp) - count(board, opp));
      final missingOwn = math.max(0, count(start, own) - count(board, own));
      for (var i = 0; i < missingOpp; i++) {
        taken.add(opp);
      }
      gain += missingOpp * (kPieceValue[type] ?? 0);
      loss += missingOwn * (kPieceValue[type] ?? 0);
    }
    final adv = gain - loss;
    var x = r.right - 30 - (adv > 0 ? 80.0 : 0.0);
    final shown = taken.length > 9 ? taken.sublist(0, 9) : taken;
    for (var i = shown.length - 1; i >= 0; i--) {
      x -= 30;
      atlas.draw(c, shown[i], Rect.fromLTWH(x - 20, cy - 30, 60, 60), appear);
    }
    if (adv > 0) _text(c, '+$adv', Offset(r.right - 28, cy), size: 44, color: T.accent2, ax: 1, ay: 0, alpha: appear);
  }

  // ------------------------------------------------------------------ board
  void _board(Canvas c, double t, double appear, double pulse, List<int> board, Set<int> skip, ReelMove? m, double slideP, int lastDone, int turn, int k) {
    final frame = RRect.fromRectAndRadius(const Rect.fromLTWH(bx - 14, by - 14, bs + 28, bs + 28), const Radius.circular(30));
    c.drawRRect(frame, Paint()
      ..color = _a(_acc, (0.35 + 0.3 * pulse) * appear)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 26));
    c.drawRRect(frame, Paint()..color = _a(Colors.black, 0.55 * appear));
    c.save();
    c.clipRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(bx, by, bs, bs), const Radius.circular(18)));
    final light = Paint()..color = _a(T.boardLight, appear), dark = Paint()..color = _a(T.boardDark, appear);
    for (var s = 0; s < 64; s++) {
      c.drawRect(_sqRect(s), ((s & 7) + (s >> 3)).isOdd ? light : dark);
    }
    // last move
    if (lastDone >= 0 && lastDone < tl.moves.length) {
      final lm = tl.moves[lastDone];
      final hp = Paint()..color = _a(T.accent2, 0.45);
      c.drawRect(_sqRect(lm.from), hp);
      c.drawRect(_sqRect(lm.to), hp);
    }
    // coordinates
    for (var i = 0; i < 8; i++) {
      final file = o.flipped ? 7 - i : i;
      final rank = o.flipped ? i : 7 - i;
      _text(c, String.fromCharCode(97 + file), Offset(bx + i * sq + sq - 8, by + bs - 6), size: 20, w: FontWeight.w700, alpha: 0.55, ax: 1, ay: 1, color: (i + 7).isOdd ? T.boardDark : T.boardLight);
      _text(c, '${rank + 1}', Offset(bx + 8, by + i * sq + 6), size: 20, w: FontWeight.w700, alpha: 0.55, ax: -1, ay: -1, color: i.isEven ? T.boardDark : T.boardLight);
    }
    c.restore();

    // check glow
    final inCheck = lastDone >= 0 && lastDone < tl.moves.length && tl.moves[lastDone].check && (m == null || slideP < 0.01 || slideP >= 1);
    if (inCheck) {
      final ks = board.indexOf(makePiece(kK, turn));
      if (ks >= 0) {
        final rc = _sqRect(ks).center;
        c.drawCircle(rc, 80 + 14 * math.sin(t * 12), Paint()
          ..shader = ui.Gradient.radial(rc, 90, [_a(const Color(0xFFFF2A2A), 0.8), _a(const Color(0xFFFF2A2A), 0)]));
      }
    }

    // pieces at rest
    final ps = sq * 0.88;
    for (var s = 0; s < 64; s++) {
      final p = board[s];
      if (p == 0 || skip.contains(s)) continue;
      final rc = _sqRect(s).center;
      final col = o.flipped ? 7 - (s & 7) : (s & 7);
      final pop = _outBack((appear - col * 0.035) / 0.6);
      _pieceAt(c, p, rc, ps * pop, 1);
    }

    // moving pieces
    if (m != null && slideP < 1) {
      final capPiece = m.capSq >= 0 ? tl.boards[k][m.capSq] : 0;
      if (capPiece != 0) {
        final fade = slideP < 0.78 ? 1.0 : 1 - (slideP - 0.78) / 0.22;
        _pieceAt(c, capPiece, _sqRect(m.capSq).center, ps * (0.7 + 0.3 * fade), fade);
      }
      if (m.rookFrom >= 0) {
        final rook = tl.boards[k][m.rookFrom];
        final rp = Offset.lerp(_sqRect(m.rookFrom).center, _sqRect(m.rookTo).center, _inOut(slideP))!;
        _pieceAt(c, rook, rp, ps, 1);
      }
      final a = _sqRect(m.from).center, b = _sqRect(m.to).center;
      final e = _inOut(slideP);
      var pos = Offset.lerp(a, b, e)!;
      if (pieceType(m.piece) == kN) pos = pos.translate(0, -math.sin(math.pi * slideP) * 46);
      final lift = math.sin(math.pi * slideP);
      final piece = (slideP > 0.97 && m.promoTo != 0) ? m.promoTo : m.piece;
      _pieceAt(c, piece, pos, ps * (1 + 0.22 * lift), 1, shadowShift: 10 + 24 * lift);
    }

    // Game Review badge on the destination square of the last completed move
    if (lastDone >= 0 && lastDone < tl.moves.length && tl.moves[lastDone].cls != null) {
      final lm = tl.moves[lastDone];
      final since = (m != null && identical(m, lm)) ? t - lm.land : 1.0;
      if (since >= 0) _badgeAt(c, lm, since);
    }

    // landing effects
    if (m != null && t >= m.land) {
      final e = (t - m.land) / 0.5;
      if (e < 1) {
        final rc = _sqRect(m.to).center;
        c.drawCircle(rc, 36 + 130 * _outCubic(e), Paint()
          ..color = _a(_acc, 0.85 * (1 - e))
          ..style = PaintingStyle.stroke
          ..strokeWidth = 8 * (1 - e) + 1);
        if (m.captured != 0) {
          for (var i = 0; i < 16; i++) {
            final ang = i * math.pi * 2 / 16 + _h(i + m.to) * 0.6;
            final dist = (50 + 150 * _h(i + 5)) * _outCubic(e);
            c.drawCircle(rc + Offset(math.cos(ang) * dist, math.sin(ang) * dist), 11 * (1 - e) + 1, Paint()..color = _a(i.isEven ? T.accent2 : _acc, 1 - e));
          }
        }
      }
    }
  }

  static const Map<String, (Color, String)> _badge = {
    'brilliant': (Color(0xFF1BACA6), '!!'),
    'great': (Color(0xFF5B8BB9), '!'),
    'inaccuracy': (Color(0xFFF2B01E), '?!'),
    'mistake': (Color(0xFFE58F2A), '?'),
    'miss': (Color(0xFFDB7B7B), '?'),
    'blunder': (Color(0xFFEF4444), '??'),
  };

  void _evalBar(Canvas c, double cp, double appear) {
    const x = 14.0, w = 30.0;
    final prob = 1 / (1 + math.exp(-cp / 350));
    final rr = RRect.fromRectAndRadius(const Rect.fromLTWH(x, by, w, bs), const Radius.circular(10));
    c.save();
    c.clipRRect(rr);
    c.drawRect(const Rect.fromLTWH(x, by, w, bs), Paint()..color = _a(const Color(0xFF2B2B2B), 0.95 * appear));
    final wh = bs * prob;
    final whiteRect = o.flipped ? Rect.fromLTWH(x, by, w, wh) : Rect.fromLTWH(x, by + bs - wh, w, wh);
    c.drawRect(whiteRect, Paint()..color = _a(const Color(0xFFF2F2F2), appear));
    c.drawLine(const Offset(x, by + bs / 2), const Offset(x + w, by + bs / 2), Paint()
      ..color = _a(_acc, 0.9 * appear)
      ..strokeWidth = 2);
    c.restore();
    final big = cp.abs() >= 9000;
    final label = big ? 'M' : (cp.abs() / 100).toStringAsFixed(1);
    final whiteAhead = cp >= 0;
    final atTop = o.flipped ? whiteAhead : !whiteAhead;
    _text(c, label, Offset(x + w / 2, atTop ? by + 18 : by + bs - 18), size: 17, w: FontWeight.w900, color: whiteAhead ? const Color(0xFF222222) : const Color(0xFFEEEEEE), ax: 0, ay: 0, alpha: appear);
  }

  void _badgeAt(Canvas c, ReelMove lm, double since) {
    final b = _badge[lm.cls];
    if (b == null) return;
    final r = _sqRect(lm.to);
    final pop = _outBack(since / 0.22);
    final ctr = Offset(r.right - 8, r.top + 8);
    c.drawCircle(ctr, 27 * pop, Paint()..color = _a(Colors.black, 0.35));
    c.drawCircle(ctr, 24 * pop, Paint()..color = b.$1);
    _text(c, b.$2, ctr, size: 26 * pop, w: FontWeight.w900, color: Colors.white, ax: 0, ay: 0);
  }

  double _measure(String s, double size) {
    final tp = TextPainter(text: TextSpan(text: s, style: TextStyle(fontSize: size, fontWeight: FontWeight.w900, letterSpacing: 2)), textDirection: TextDirection.ltr)..layout();
    return tp.width;
  }

  void _captions(Canvas c, double t) {
    for (final cap in tl.captions) {
      final e = t - cap.time;
      if (e < 0 || e > cap.dur) continue;
      final pop = _outBack(e / 0.2);
      final fade = e > cap.dur - 0.25 ? (cap.dur - e) / 0.25 : 1.0;
      final plate = cap.kind == 'good' ? const Color(0xFF16A34A) : (cap.kind == 'bad' ? const Color(0xFFDC2626) : const Color(0xFF111111));
      final yellow = cap.kind == 'plain';
      const size = 50.0;
      final tw = _measure(cap.text, size) + 70;
      c.save();
      c.translate(W / 2, 238);
      c.scale(0.6 + 0.4 * pop);
      final rr = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: math.min(tw, 960), height: 82), const Radius.circular(22));
      c.drawRRect(rr, Paint()..color = _a(plate, 0.92 * fade));
      c.drawRRect(rr, Paint()
        ..color = _a(Colors.white, 0.9 * fade)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4);
      c.restore();
      _text(c, cap.text, const Offset(W / 2, 238), size: size, ls: 2, ax: 0, ay: 0, alpha: fade, scale: 0.6 + 0.4 * pop, color: yellow ? T.accent2 : Colors.white, maxW: 900, w: FontWeight.w900);
    }
  }

  void _quiz(Canvas c, double t, int turn) {
    final qs = tl.quizStart, qe = tl.quizEnd;
    if (qs == null || qe == null || t < qs || t >= qe) return;
    final e = t - qs;
    final blink = 0.75 + 0.25 * math.sin(e * 9);
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: const Offset(W / 2, 238), width: 900, height: 96), const Radius.circular(24)), Paint()..color = _a(_acc, 0.92));
    _text(c, 'FIND THE MOVE!', const Offset(W / 2, 224), size: 60, ls: 4, ax: 0, ay: 0, alpha: blink, color: Colors.white, w: FontWeight.w900);
    _text(c, turn == kWhite ? 'WHITE TO MOVE' : 'BLACK TO MOVE', const Offset(W / 2, 266), size: 26, ls: 6, ax: 0, ay: 0, color: Colors.white, alpha: 0.9);
    final left = qe - t;
    final digit = left.ceil().clamp(1, 3);
    final frac = left - left.floorToDouble();
    final pop = 0.85 + 0.35 * math.exp(-(1 - frac) * 6);
    _text(c, '$digit', const Offset(W / 2, by + bs / 2), size: 420, ax: 0, ay: 0, alpha: 0.5, scale: pop, color: Colors.white, w: FontWeight.w900, shadows: _glow(_acc, 40));
  }

  void _pieceAt(Canvas c, int piece, Offset center, double size, double alpha, {double shadowShift = 6}) {
    if (size <= 1) return;
    c.drawOval(Rect.fromCenter(center: center.translate(0, size * 0.36 + shadowShift * 0.2), width: size * 0.78, height: size * 0.2), Paint()..color = _a(Colors.black, 0.28 * alpha));
    atlas.draw(c, piece, Rect.fromCenter(center: center, width: size, height: size), alpha);
  }

  // ------------------------------------------------------------------ bottom text
  void _bottom(Canvas c, double t, int k, ReelMove? m, double local, int doneCount) {
    final n = tl.moves.length;
    if (n == 0 || t < tl.movesStart - 0.1) return;
    final idx = (k >= n) ? n - 1 : (k < 0 ? 0 : k);
    final mv = tl.moves[idx];
    if (o.showMoveText) {
      final started = k >= n || (m != null && local >= 0);
      final pop = k >= n ? 1.0 : _outBack(local / 0.22);
      final col = mv.mate ? _acc : (mv.check ? const Color(0xFFFF5252) : (mv.captured != 0 ? T.accent2 : _fg));
      if (started) {
        final side = pieceColor(mv.piece) == kWhite ? 'WHITE' : 'BLACK';
        _text(c, 'MOVE ${mv.number} · $side', const Offset(W / 2, 1690), size: 34, ls: 5, alpha: 0.7);
        _text(c, mv.san, const Offset(W / 2, 1768), size: 118, ax: 0, ay: 0, scale: 0.7 + 0.3 * pop, color: col, shadows: _glow(col, 30));
      }
    }
    final frac = k >= n ? 1.0 : _c01((doneCount + (m == null ? 0 : _c01(local / m.dur))) / n);
    c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(bx, 1858, bs, 10), const Radius.circular(5)), Paint()..color = _a(_fg, 0.15));
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(bx, 1858, bs * frac, 10), const Radius.circular(5)), Paint()..color = _acc);
  }

  // ------------------------------------------------------------------ intro
  void _intro(Canvas c, double t) {
    final alpha = 1 - _inOut((t - 2.25) / 0.6);
    if (alpha <= 0) return;
    final shakeX = (t > 1.55 && t < 1.8) ? math.sin(t * 90) * 10 * (1.8 - t) / 0.25 : 0.0;
    final glitch = T.style == ReelStyle.phonk && (t < 0.8 || (t > 1.5 && t < 1.7));
    c.drawRect(const Rect.fromLTWH(0, 0, W, H), Paint()..color = _a(_light ? Colors.white : Colors.black, 0.55 * alpha));

    void big(String s, Offset p, double size, Color col, double a, {double ls = 0, double scale = 1, double maxW = 980}) {
      if (glitch) {
        _text(c, s, p.translate(-7, 0), size: size, color: const Color(0xFF00E5FF), alpha: a * 0.7 * alpha, ax: 0, ay: 0, ls: ls, scale: scale, maxW: maxW);
        _text(c, s, p.translate(7, 0), size: size, color: _acc, alpha: a * 0.7 * alpha, ax: 0, ay: 0, ls: ls, scale: scale, maxW: maxW);
      }
      _text(c, s, p, size: size, color: col, alpha: a * alpha, ax: 0, ay: 0, ls: ls, scale: scale, maxW: maxW, shadows: _glow(col, 26));
    }

    final brand = _outBack(t / 0.55);
    big('DARKCHESS', const Offset(W / 2, 360), 118, _fg, 1, ls: 12, scale: 0.6 + 0.4 * brand);
    final e = _outCubic((t - 0.3) / 0.5);
    big(o.title.toUpperCase(), Offset(W / 2, 470 - (1 - e) * 70), 62, _acc, e, ls: 8);
    if (src.event.isNotEmpty) big(src.event.toUpperCase(), const Offset(W / 2, 560), 38, _fg, _outCubic((t - 0.5) / 0.5) * 0.8, ls: 4, maxW: 900);
    if (tl.hook.isNotEmpty) big(tl.hook, const Offset(W / 2, 650), 46, T.accent2, _outCubic((t - 0.7) / 0.5), ls: 3, maxW: 940);

    final e1 = _outCubic((t - 0.9) / 0.55);
    final wx = ui.lerpDouble(-700, W / 2, e1)! + shakeX;
    big(src.white.toUpperCase(), Offset(wx, 880), 108, _fg, 1, maxW: 960);
    if (src.whiteRating != null) _text(c, 'RATING ${src.whiteRating}', Offset(wx, 960), size: 36, ls: 4, ax: 0, ay: 0, alpha: 0.7 * alpha * e1);
    final vs = _outBack((t - 1.45) / 0.3);
    if (t > 1.45) big('VS', const Offset(W / 2, 1090), 140, T.accent2, 1, ls: 10, scale: ui.lerpDouble(3.2, 1, _c01((t - 1.45) / 0.3))! * (vs > 0 ? 1 : 0));
    final bxp = ui.lerpDouble(W + 700, W / 2, e1)! - shakeX;
    big(src.black.toUpperCase(), Offset(bxp, 1290), 108, T.accent2, 1, maxW: 960);
    if (src.blackRating != null) _text(c, 'RATING ${src.blackRating}', Offset(bxp, 1370), size: 36, ls: 4, ax: 0, ay: 0, alpha: 0.7 * alpha * e1);
  }

  // ------------------------------------------------------------------ outro
  String _headline() {
    if (tl.moves.isNotEmpty && tl.moves.last.mate) return 'CHECKMATE';
    switch (src.reason) {
      case 'resign':
        return 'RESIGNED';
      case 'timeout':
        return 'TIMEOUT';
      case 'stalemate':
        return 'STALEMATE';
      case 'agreement':
        return 'DRAW AGREED';
      case 'abandon':
        return 'ABANDONED';
    }
    if (src.result == '1/2-1/2') return 'DRAW';
    return 'FINAL RESULT';
  }

  void _outro(Canvas c, double tt) {
    final dim = _inOut(tt / 0.5);
    c.drawRect(const Rect.fromLTWH(0, 0, W, H), Paint()..color = _a(_light ? Colors.white : Colors.black, 0.74 * dim));
    final draw = src.result == '1/2-1/2';
    final winner = src.result == '1-0' ? src.white : (src.result == '0-1' ? src.black : '');
    final e = _outBack((tt - 0.15) / 0.55);
    final glitch = T.style == ReelStyle.phonk && tt < 0.9;
    final head = _headline();
    if (glitch) {
      _text(c, head, Offset(W / 2 - 8, 700), size: 142, ls: 6, color: const Color(0xFF00E5FF), alpha: 0.7, ax: 0, ay: 0, scale: e);
    }
    _text(c, head, const Offset(W / 2, 700), size: 142, ls: 6, color: _acc, ax: 0, ay: 0, scale: e, shadows: _glow(_acc, 40));
    final e2 = _outCubic((tt - 0.55) / 0.5);
    if (winner.isNotEmpty) {
      _text(c, winner.toUpperCase(), Offset(W / 2, 880 + (1 - e2) * 60), size: 96, ax: 0, ay: 0, alpha: e2, maxW: 960, w: FontWeight.w900);
      _text(c, 'WINS', Offset(W / 2, 985 + (1 - e2) * 60), size: 64, ls: 14, color: T.accent2, ax: 0, ay: 0, alpha: e2);
    } else if (draw) {
      _text(c, 'HALF A POINT EACH', Offset(W / 2, 900), size: 54, ls: 6, ax: 0, ay: 0, alpha: e2);
    }
    final score = src.result == '1-0' ? '1 - 0' : (src.result == '0-1' ? '0 - 1' : (draw ? '½ - ½' : ''));
    _text(c, score, Offset(W / 2, 1120), size: 110, ax: 0, ay: 0, alpha: e2, color: T.accent2, shadows: _glow(T.accent2, 30));
    if (src.reason == 'timeout' || src.reason == 'resign') {
      _text(c, src.reason == 'timeout' ? 'WON ON TIME' : 'OPPONENT RESIGNED', const Offset(W / 2, 1210), size: 38, ls: 5, ax: 0, ay: 0, alpha: e2 * 0.7);
    }
    if (src.accWhite != null && src.accBlack != null) {
      _text(c, 'ACCURACY  ${src.white.toUpperCase()} ${src.accWhite!.toStringAsFixed(0)}%   ·   ${src.black.toUpperCase()} ${src.accBlack!.toStringAsFixed(0)}%', const Offset(W / 2, 1290), size: 34, ls: 2, ax: 0, ay: 0, alpha: e2 * 0.85, maxW: 980);
    }
    final e3 = _outCubic((tt - 1.3) / 0.5);
    if (e3 > 0) {
      _text(c, 'FOLLOW FOR MORE CHESS', Offset(W / 2, 1420), size: 46, ls: 6, ax: 0, ay: 0, alpha: e3);
      _text(c, o.handle, Offset(W / 2, 1510), size: 74, ax: 0, ay: 0, alpha: e3, color: T.accent2, scale: 1 + 0.04 * math.sin(tt * 8), shadows: _glow(T.accent2, 24), maxW: 960);
    }
    if (!draw && tt > 0.3) {
      for (var i = 0; i < 70; i++) {
        final life = tt - 0.3 - _h(i) * 0.8;
        if (life < 0) continue;
        final x = _h(i + 100) * W + math.sin(life * 3 + i) * 40;
        final y = -40 + life * (420 + _h(i + 200) * 420);
        if (y > H + 40) continue;
        c.save();
        c.translate(x, y);
        c.rotate(life * (3 + _h(i + 300) * 6));
        c.drawRect(const Rect.fromLTWH(-9, -5, 18, 10), Paint()..color = _a([_acc, T.accent2, Colors.white][i % 3], 0.95));
        c.restore();
      }
    }
  }

  // ------------------------------------------------------------------ finishing touches
  void _finish(Canvas c, double t, double pulse, ReelMove? m, double local) {
    if (T.style == ReelStyle.phonk) {
      final sl = Paint()..color = _a(Colors.black, 0.09);
      for (var y = 0.0; y < H; y += 8) {
        c.drawRect(Rect.fromLTWH(0, y, W, 2.5), sl);
      }
      if (m != null && m.captured != 0 && local >= m.slide && local < m.slide + 0.18) {
        for (var i = 0; i < 6; i++) {
          final y = _h(i + (t * 30).floor()) * H;
          c.drawRect(Rect.fromLTWH(0, y, W, 6 + _h(i + 50) * 22), Paint()..color = _a(i.isEven ? _acc : const Color(0xFF00E5FF), 0.28));
        }
      }
    }
    if (T.style == ReelStyle.cyber) {
      final seed = (t * 14).floor();
      for (var i = 0; i < 4; i++) {
        final y = _h(i + seed * 7) * H;
        final dx = (_h(i + seed * 3 + 50) - 0.5) * 60;
        c.drawRect(Rect.fromLTWH(dx, y, W, 4 + _h(i + seed) * 26), Paint()..color = _a(i.isEven ? _acc : T.accent2, 0.14));
      }
    }
    if (T.style == ReelStyle.arcade) {
      final sl = Paint()..color = _a(Colors.black, 0.16);
      for (var y = 0.0; y < H; y += 6) {
        c.drawRect(Rect.fromLTWH(0, y, W, 2), sl);
      }
    }
    if (!_light) {
      c.drawRect(const Rect.fromLTWH(0, 0, W, H), Paint()..shader = ui.Gradient.radial(const Offset(W / 2, H / 2), 1250, [_a(Colors.black, 0), _a(Colors.black, 0.55)], [0.55, 1.0]));
    }
    if (m != null && m.captured != 0 && local >= m.slide && local < m.slide + 0.12) {
      c.drawRect(const Rect.fromLTWH(0, 0, W, H), Paint()..color = _a(Colors.white, 0.16 * (1 - (local - m.slide) / 0.12)));
    }
    if (t < 0.12) c.drawRect(const Rect.fromLTWH(0, 0, W, H), Paint()..color = _a(Colors.white, 0.7 * (1 - t / 0.12)));
    if (tl.moves.isNotEmpty && tl.moves.last.mate && t >= tl.movesEnd && t < tl.movesEnd + 0.35) {
      c.drawRect(const Rect.fromLTWH(0, 0, W, H), Paint()..color = _a(const Color(0xFFFF2A2A), 0.35 * (1 - (t - tl.movesEnd) / 0.35)));
    }
    if (pulse > 0.85 && t > tl.movesStart) c.drawRect(const Rect.fromLTWH(0, 0, W, H), Paint()..color = _a(Colors.white, 0.025));
  }
}
