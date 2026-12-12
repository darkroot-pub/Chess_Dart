import 'package:flutter/material.dart';
import '../../models/models.dart';
import '../../services/chess_service/chess_game.dart';
import '../../services/multiplayer_service/game_service.dart';
import '../../services/reel/reel_models.dart';
import '../../widgets/cards/common.dart';
import 'reel_studio_screen.dart';

/// Opens the Reel Studio for an online game (tournament, quick match, room or challenge).
Future<void> openReelForOnlineGame(BuildContext context, String gameId, {required String white, required String black, String event = '', int? whiteRating, int? blackRating}) async {
  try {
    final g = await GameService.instance.watch(gameId).first;
    if (g == null || g.moves.isEmpty) {
      if (context.mounted) snack(context, 'This game has no moves to show.');
      return;
    }
    if (!context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ReelStudioScreen(
        source: ReelSource(
          white: white, black: black, ucis: g.moves, event: event, result: g.result ?? '', reason: g.reason ?? '',
          whiteRating: whiteRating, blackRating: blackRating,
        ),
      ),
    ));
  } catch (e) {
    if (context.mounted) snack(context, 'Could not open the game: $e');
  }
}

/// Opens the Reel Studio for a game saved on this phone (vs computer, pass and play, ...).
Future<void> openReelForRecord(BuildContext context, GameRecord r) {
  return Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => ReelStudioScreen(
      source: ReelSource(white: r.white, black: r.black, ucis: r.ucis, startFen: r.startFen == ChessGame.startFen ? null : r.startFen, result: r.result, reason: r.reason, event: 'DarkChess'),
    ),
  ));
}
