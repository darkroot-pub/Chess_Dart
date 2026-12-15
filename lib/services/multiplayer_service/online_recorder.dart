import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth;
import '../../providers/app_state.dart';
import '../chess_service/chess_game.dart';
import 'firebase_service.dart';
import 'game_service.dart';

/// Saves every finished online game of this player into the history on the phone, even when the player was NOT on the
/// game screen when it ended (opponent resigned, time ran out, app closed ...). The history entry is keyed by the game
/// id, so a game that is also recorded by the game screen is stored only once (and rated only once).
class OnlineGameRecorder {
  static final OnlineGameRecorder instance = OnlineGameRecorder._();
  OnlineGameRecorder._();

  AppState? _app;
  final Set<String> _busy = {};

  void attach(AppState app) {
    _app = app;
    GameService.onFinished = (g) => unawaited(record(g));
  }

  Future<void> record(OnlineGame g) async {
    final app = _app;
    final me = FirebaseAuth.instance.currentUser?.uid;
    if (app == null || me == null) return;
    if (!g.finished || g.result == null || g.moves.isEmpty || g.black == null || !g.isPlayer(me)) return;
    if (g.resumes > 0) return; // continued games were recorded and rated once already
    if (app.history.any((r) => r.id == g.id)) return;
    if (!_busy.add(g.id)) return;
    try {
      Map<String, Map<String, dynamic>> profs = {};
      try {
        profs = await FirebaseService.instance.profilesByIds([g.white, g.black!]);
      } catch (_) {} // no profile: the game is still saved, with default names
      final wp = profs[g.white] ?? const <String, dynamic>{}, bp = profs[g.black!] ?? const <String, dynamic>{};
      final wn = '${wp['username'] ?? 'White'}', bn = '${bp['username'] ?? 'Black'}';

      // replay: an illegal move or a result that does not match the position makes the game "disputed" (not rated)
      final chess = ChessGame.fromFen(ChessGame.startFen);
      var disputed = g.flagReason != null;
      for (final u in g.moves) {
        final mv = chess.findUci(u);
        if (mv == null) {
          disputed = true;
          break;
        }
        chess.play(mv);
      }
      if (!disputed && const ['checkmate', 'stalemate', 'insufficient', 'repetition', 'fifty'].contains(g.reason)) {
        final claimed = g.result == '1-0' ? GameResult.whiteWins : (g.result == '0-1' ? GameResult.blackWins : GameResult.draw);
        if (chess.result != claimed) disputed = true;
      }
      final myColor = g.white == me ? kWhite : kBlack;
      final opp = g.white == me ? bp : wp;
      final rated = g.tid == null && !disputed && opp.isNotEmpty;
      final r = g.result!;
      app.recordGame(
        id: g.id,
        white: wn, black: bn, result: r, reason: GameService.reasonText(g.reason), mode: 'online',
        pgn: chess.pgn(white: wn, black: bn, resultStr: r, event: g.tid != null ? 'DarkChess tournament ${g.tid}' : 'DarkChess online game'),
        startFen: ChessGame.startFen, userColor: myColor, ucis: g.moves,
        opponentRating: rated ? ((opp['rating'] as num?)?.toInt() ?? 1200) : null,
      );
    } catch (_) {
      // best effort: it is tried again the next time the game list is refreshed
    } finally {
      _busy.remove(g.id);
    }
  }
}
