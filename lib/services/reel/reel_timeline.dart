import 'dart:math' as math;
import '../chess_service/chess_game.dart';
import 'reel_models.dart';

class ReelMove {
  final int from, to, piece, captured, promoTo, capSq, rookFrom, rookTo, number;
  final bool check, mate;
  final String san;
  final String? cls; // move class from Game Review: brilliant, great, best, miss, mistake, blunder ...
  final double start, dur, slide;
  const ReelMove({
    required this.from, required this.to, required this.piece, required this.captured, required this.promoTo,
    required this.capSq, required this.rookFrom, required this.rookTo, required this.number,
    required this.check, required this.mate, required this.san, this.cls,
    required this.start, required this.dur, required this.slide,
  });
  double get land => start + slide;
}

/// The whole video as data: positions, move timing (snapped to the music's beat), captions and sound effects.
class ReelTimeline {
  static const double outroLen = 3.6;

  final List<List<int>> boards; // boards[i] = position before move i
  final List<ReelMove> moves;
  final int startTurn;
  final double bpm, movesStart, movesEnd, total, introLen;
  final List<ReelSfx> sfx;
  final List<ReelCaption> captions;
  final List<int>? evals; // white centipawns per position (from Game Review), or null
  final double? quizStart, quizEnd; // "find the move" countdown before the last move
  final String hook;
  final List<String?>? bests;
  const ReelTimeline(this.boards, this.moves, this.startTurn, this.bpm, this.movesStart, this.movesEnd, this.total, this.introLen, this.sfx, this.captions, this.evals, this.bests, this.quizStart, this.quizEnd, this.hook);

  double get beat => 60 / bpm;

  static String _pc(int piece) {
    final t = pieceType(piece);
    if (t == kN) return 'n';
    if (t == kB) return 'b';
    if (t == kR) return 'r';
    if (t == kQ) return 'q';
    if (t == kK) return 'k';
    return 'p';
  }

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

    final bpm = o.bpm;
    final beat = 60 / bpm;
    final n = raw.length;
    // Length of every move slot in beats.
    final w = List<double>.filled(n, o.pace == ReelPace.fast ? 0.5 : 1.0);
    if (o.pace == ReelPace.even) {
      // every move gets the same, comfortably readable time (about 0.8 s, a whole number of beats), however long the game is
      final beats = math.max(1, (0.8 / beat).round()).toDouble();
      for (var i = 0; i < n; i++) {
        w[i] = beats;
      }
    } else {
      if (o.pace == ReelPace.dramatic) {
        for (var i = n - 4; i < n; i++) {
          if (i >= 0) w[i] = 2;
        }
        if (n > 0) w[n - 1] = 3;
      }
      final keep = o.maxMoveSeconds <= 14 ? 20 : 44; // long games: the opening flashes by, the last moves play normally
      for (var i = 0; i < n - keep; i++) {
        w[i] = 0.25;
      }
      const steps = [0.25, 0.5, 1.0, 2.0, 3.0];
      double sum() => w.fold(0.0, (a, b) => a + b) * beat;
      var guard = 0;
      while (sum() > o.maxMoveSeconds && guard++ < 4000) {
        var idx = -1;
        for (var i = 0; i < n; i++) {
          if (w[i] > 0.25) { idx = i; break; }
        }
        if (idx < 0) break;
        final at = steps.indexOf(w[idx]);
        w[idx] = at > 0 ? steps[at - 1] : 0.25;
      }
    }

    final intro = o.cinematicIntro ? 6.0 : 3.0;
    final movesStart = (intro / (beat * 2)).ceil() * beat * 2; // lands on a 2-beat boundary, where the music drops
    final classes = s.hasAnalysis ? s.classes : null;
    var t = movesStart;
    double? quizStart, quizEnd;
    final moves = <ReelMove>[];
    final sfx = <ReelSfx>[
      const ReelSfx(0.0, 'hit'),
      ReelSfx(intro > 4 ? intro * 0.36 : 1.55, 'hit'),
      if (intro > 4) ReelSfx(intro * 0.66, 'hit'),
      ReelSfx(movesStart - 0.05, 'whoosh'),
    ];
    for (var i = 0; i < n; i++) {
      final r = raw[i];
      final m = r.m;
      if (o.quiz && n >= 2 && i == n - 1) {
        quizStart = t;
        quizEnd = ((t + 3.2) / (beat * 2)).ceil() * beat * 2;
        for (var k = 0; k < 3; k++) {
          sfx.add(ReelSfx(quizStart + 0.45 + k, 'tick'));
        }
        sfx.add(ReelSfx(quizEnd - 0.02, 'go'));
        t = quizEnd;
      }
      final dur = w[i] * beat;
      final slide = ((dur * 0.72).clamp(0.08, 0.62).toDouble()).clamp(0.05, dur * 0.92).toDouble();
      final rank = m.from >> 3;
      var capSq = -1;
      if (m.ep) {
        capSq = rank * 8 + (m.to & 7);
      } else if (m.captured != 0) {
        capSq = m.to;
      }
      final cls = classes == null ? null : classes[i];
      moves.add(ReelMove(
        from: m.from, to: m.to, piece: m.piece, captured: m.captured,
        promoTo: m.promo != 0 ? makePiece(m.promo, pieceColor(m.piece)) : 0,
        capSq: capSq,
        rookFrom: m.castleK ? rank * 8 + 7 : (m.castleQ ? rank * 8 : -1),
        rookTo: m.castleK ? rank * 8 + 5 : (m.castleQ ? rank * 8 + 3 : -1),
        number: r.number, check: r.check, mate: r.mate, san: r.san, cls: cls,
        start: t, dur: dur, slide: slide,
      ));
      final land = t + slide;
      final isCapture = m.captured != 0 || m.ep;
      final isCastle = m.castleK || m.castleQ;
      final kind = r.mate
          ? 'mate'
          : (r.check
              ? 'check'
              : (m.promo != 0 ? 'promo' : (isCastle ? 'castle' : (isCapture ? 'capture:${_pc(m.piece)}' : 'move:${_pc(m.piece)}'))));
      if (dur >= 0.18 || kind.startsWith('capture') || kind == 'mate' || kind == 'check' || kind == 'promo') sfx.add(ReelSfx(land, kind));
      if (isCapture && (r.check || m.promo != 0)) sfx.add(ReelSfx(land + 0.01, 'capture:${_pc(m.piece)}'));
      if (cls != null && const ['brilliant', 'great', 'blunder', 'mistake', 'miss'].contains(cls) && dur >= 0.3) sfx.add(ReelSfx(land + 0.12, 'cls:$cls'));
      t += dur;
    }
    final movesEnd = t;
    sfx.add(ReelSfx(movesEnd + 0.15, 'boom'));

    // ---------------------------------------------------------------- captions
    final caps = <ReelCaption>[];
    bool free(double at) => caps.every((c) => (c.time - at).abs() >= 1.3);
    void add(double at, String text, String kind, [double dur = 1.2]) {
      var d = dur;
      final qs = quizStart, qe = quizEnd;
      if (qs != null && qe != null) {
        // the "find the move" banner uses the same place on screen: no caption during it, and none running into it
        if (at > qs - 0.9 && at < qe) return;
        if (at < qs) d = math.min(d, qs - at);
      }
      if (d < 0.5) return;
      if (caps.length < 12 && free(at)) caps.add(ReelCaption(at, d, text, kind));
    }
    for (final m in moves) {
      switch (m.cls) {
        case 'brilliant':
          add(m.land, 'BRILLIANT!!', 'good', 1.5);
        case 'great':
          add(m.land, 'GREAT MOVE!', 'good');
        case 'blunder':
          add(m.land, 'BLUNDER!', 'bad', 1.5);
        case 'mistake':
          add(m.land, 'MISTAKE', 'bad');
        case 'miss':
          add(m.land, 'MISSED IT!', 'bad');
      }
    }
    var firstCapture = true, firstCheck = true, castled = 0;
    for (final m in moves) {
      if (m.dur < 0.3) continue;
      if (m.promoTo != 0) {
        add(m.land, pieceType(m.promoTo) == kQ ? 'NEW QUEEN!' : 'PROMOTION!', 'good');
      } else if (m.captured != 0 && pieceType(m.captured) == kQ) {
        add(m.land, 'QUEEN DOWN!', 'bad');
      } else if (m.rookFrom >= 0 && castled < 1) {
        castled++;
        add(m.land, 'KING TUCKED AWAY', 'plain');
      } else if (m.check && !m.mate && firstCheck) {
        firstCheck = false;
        add(m.land, 'CHECK!', 'bad');
      } else if (m.captured != 0 && firstCapture) {
        firstCapture = false;
        add(m.land, 'FIRST BLOOD', 'plain');
      }
    }
    caps.sort((a, b) => a.time.compareTo(b.time));

    // ---------------------------------------------------------------- hook (intro sub-headline)
    var hook = o.hook.trim();
    if (hook.isEmpty) {
      if (o.quiz) {
        hook = 'CAN YOU FIND THE WINNING MOVE?';
      } else if (n > 0 && moves.last.mate) {
        hook = (n + 1) ~/ 2 == 1 ? 'CHECKMATE IN 1 MOVE' : 'CHECKMATE IN ${(n + 1) ~/ 2} MOVES';
      } else if (moves.any((m) => m.captured != 0 && pieceType(m.captured) == kQ && m.number <= 15)) {
        hook = 'THE QUEEN FALLS BY MOVE ${moves.firstWhere((m) => m.captured != 0 && pieceType(m.captured) == kQ).number}';
      } else if (s.result == '1/2-1/2') {
        hook = 'NOBODY WOULD GIVE IN';
      } else {
        hook = 'WATCH TILL THE END';
      }
    }

    return ReelTimeline(boards, moves, startTurn, bpm, movesStart, movesEnd, movesEnd + outroLen, intro, sfx, caps, s.hasAnalysis ? s.evals : null, s.hasAnalysis ? s.bests : null, quizStart, quizEnd, hook);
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
