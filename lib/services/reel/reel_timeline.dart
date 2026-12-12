import '../chess_service/chess_game.dart';
import 'reel_models.dart';

class ReelMove {
  final int from, to, piece, captured, promoTo, capSq, rookFrom, rookTo, number;
  final bool check, mate;
  final String san;
  final double start, dur, slide;
  const ReelMove({
    required this.from, required this.to, required this.piece, required this.captured, required this.promoTo,
    required this.capSq, required this.rookFrom, required this.rookTo, required this.number,
    required this.check, required this.mate, required this.san,
    required this.start, required this.dur, required this.slide,
  });
  double get land => start + slide;
}

/// The whole video as data: positions, move timing (snapped to the music's beat) and sound effects.
class ReelTimeline {
  static const double intro = 3.0, outroLen = 3.6, maxMoveSeconds = 38;

  final List<List<int>> boards; // boards[i] = position before move i
  final List<ReelMove> moves;
  final int startTurn;
  final double bpm, movesStart, movesEnd, total;
  final List<ReelSfx> sfx;
  const ReelTimeline(this.boards, this.moves, this.startTurn, this.bpm, this.movesStart, this.movesEnd, this.total, this.sfx);

  double get beat => 60 / bpm;

  static ReelTimeline build(ReelSource s, ReelOptions o) {
    final g = s.startFen != null ? ChessGame.fromFen(s.startFen!) : ChessGame();
    final startTurn = g.turn;
    final boards = <List<int>>[List<int>.of(g.board)];
    final raw = <_Raw>[];
    for (final u in s.ucis) {
      final m = g.findUci(u);
      if (m == null) break;
      final number = g.fullmove;
      final san = g.san(m);
      g.play(m);
      raw.add(_Raw(m, san, number, g.inCheck, g.isCheckmate));
      boards.add(List<int>.of(g.board));
    }

    final bpm = o.music.bpm;
    final beat = 60 / bpm;
    final n = raw.length;
    // Length of every move slot in beats.
    final w = List<double>.filled(n, o.pace == ReelPace.fast ? 0.5 : 1.0);
    if (o.pace == ReelPace.dramatic) {
      for (var i = n - 4; i < n; i++) {
        if (i >= 0) w[i] = 2;
      }
      if (n > 0) w[n - 1] = 3;
    }
    const keep = 44; // long games: the opening flashes by, the last moves play normally
    for (var i = 0; i < n - keep; i++) {
      w[i] = 0.25;
    }
    const steps = [0.25, 0.5, 1.0, 2.0, 3.0];
    double sum() => w.fold(0.0, (a, b) => a + b) * beat;
    var guard = 0;
    while (sum() > maxMoveSeconds && guard++ < 2000) {
      var idx = -1;
      for (var i = 0; i < n; i++) {
        if (w[i] > 0.25) { idx = i; break; }
      }
      if (idx < 0) break;
      final at = steps.indexOf(w[idx]);
      w[idx] = at > 0 ? steps[at - 1] : 0.25;
    }

    final movesStart = (intro / (beat * 2)).ceil() * beat * 2; // lands on a 2-beat boundary, where the music drops
    var t = movesStart;
    final moves = <ReelMove>[];
    final sfx = <ReelSfx>[const ReelSfx(0.0, 'hit'), const ReelSfx(1.55, 'hit'), ReelSfx(movesStart - 0.05, 'whoosh')];
    for (var i = 0; i < n; i++) {
      final r = raw[i];
      final m = r.m;
      final dur = w[i] * beat;
      final slide = ((dur * 0.72).clamp(0.08, 0.62).toDouble()).clamp(0.05, dur * 0.92).toDouble();
      final rank = m.from >> 3;
      var capSq = -1;
      if (m.ep) {
        capSq = rank * 8 + (m.to & 7);
      } else if (m.captured != 0) {
        capSq = m.to;
      }
      moves.add(ReelMove(
        from: m.from, to: m.to, piece: m.piece, captured: m.captured,
        promoTo: m.promo != 0 ? makePiece(m.promo, pieceColor(m.piece)) : 0,
        capSq: capSq,
        rookFrom: m.castleK ? rank * 8 + 7 : (m.castleQ ? rank * 8 : -1),
        rookTo: m.castleK ? rank * 8 + 5 : (m.castleQ ? rank * 8 + 3 : -1),
        number: r.number, check: r.check, mate: r.mate, san: r.san,
        start: t, dur: dur, slide: slide,
      ));
      final kind = r.mate ? 'mate' : (r.check ? 'check' : (m.captured != 0 || m.ep ? 'capture' : 'move'));
      if (dur >= 0.18 || kind != 'move') sfx.add(ReelSfx(t + slide, kind));
      t += dur;
    }
    final movesEnd = t;
    sfx.add(ReelSfx(movesEnd + 0.15, 'boom'));
    return ReelTimeline(boards, moves, startTurn, bpm, movesStart, movesEnd, movesEnd + outroLen, sfx);
  }

  /// Index of the move whose slot contains [t], or -1 before the first / n after the last.
  int moveIndexAt(double t) {
    if (moves.isEmpty || t < movesStart) return -1;
    for (var i = 0; i < moves.length; i++) {
      if (t < moves[i].start + moves[i].dur) return i;
    }
    return moves.length;
  }
}

class _Raw {
  final Move m;
  final String san;
  final int number;
  final bool check, mate;
  _Raw(this.m, this.san, this.number, this.check, this.mate);
}
