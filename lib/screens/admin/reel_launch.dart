import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../providers/app_state.dart';
import '../../models/models.dart';
import '../../services/chess_service/chess_game.dart';
import '../../services/multiplayer_service/ai_game_sync.dart';
import '../../services/multiplayer_service/game_service.dart';
import '../../services/reel/reel_models.dart';
import '../../services/stockfish_service/analysis_service.dart';
import '../../widgets/cards/common.dart';
import 'reel_studio_screen.dart';

/// Opens the Reel Studio for an online game (tournament, quick match, room or challenge).
Future<void> openReelForOnlineGame(BuildContext context, String gameId, {required String white, required String black, String event = '', int? whiteRating, int? blackRating}) async {
  List<String>? moves;
  String result = '', reason = '';
  snack(context, 'Opening the game...');
  try {
    // never wait forever: offline the realtime stream may not answer at all
    final g = await GameService.instance.fetch(gameId).timeout(const Duration(seconds: 8));
    if (g != null && g.moves.isNotEmpty) {
      moves = g.moves;
      result = g.result ?? '';
      reason = g.reason ?? '';
    }
  } catch (_) {}
  if (moves == null && context.mounted) {
    // offline / not reachable: use the copy saved on this phone (every finished online game is stored there)
    for (final r in context.read<AppState>().history) {
      if (r.id == gameId && r.ucis.isNotEmpty) {
        moves = r.ucis;
        result = r.result;
        reason = r.reason;
        break;
      }
    }
  }
  if (!context.mounted) return;
  if (moves == null || moves.isEmpty) {
    snack(context, 'This game has no moves to show, or it could not be loaded (check your internet).');
    return;
  }
  await Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => ReelStudioScreen(
      source: ReelSource(
        white: white, black: black, ucis: moves!, event: event, result: result, reason: reason,
        whiteRating: whiteRating, blackRating: blackRating,
      ),
    ),
  ));
}

/// Opens the Reel Studio for a game saved on this phone (vs computer, pass and play, ...). When the game was analysed in
/// Game Review, the engine data gives the video an eval bar and Brilliant / Blunder badges.
Future<void> openReelForRecord(BuildContext context, GameRecord r, {GameAnalysis? analysis}) {
  final ok = analysis != null && analysis.plies.length == r.ucis.length;
  return Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => ReelStudioScreen(
      source: ReelSource(
        white: r.white, black: r.black, ucis: r.ucis, startFen: r.startFen == ChessGame.startFen ? null : r.startFen,
        result: r.result, reason: r.reason, event: r.mode == 'ai' ? 'Human vs Computer' : 'DarkChess',
        evals: ok ? analysis.evals : null,
        classes: ok ? [for (final p in analysis.plies) p.cls.name] : null,
        bests: ok ? [for (final p in analysis.plies) p.bestUci] : null,
        accWhite: ok ? analysis.accWhite : null,
        accBlack: ok ? analysis.accBlack : null,
      ),
    ),
  ));
}

/// Opens the Reel Studio for a game of a player against the computer that was saved in the database.
Future<void> openReelForAiGame(BuildContext context, AiGameItem g) {
  return Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => ReelStudioScreen(
      source: ReelSource(
        white: g.white, black: g.black, ucis: g.moves, startFen: g.startFen, result: g.result, reason: g.reason, event: 'Human vs Computer',
      ),
    ),
  ));
}
