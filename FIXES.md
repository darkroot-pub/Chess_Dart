# Fixes in this update

## History (offline / online matches)
- Online matches in history open from the copy saved on the phone (work offline) - profile_screen.dart
- Finished online games are saved to history even if you left the game screen or the app (new services/multiplayer_service/online_recorder.dart, hooks in game_service.dart, game_watcher.dart, app.dart)
- Game screen: missing/slow opponent profile no longer blocks saving the game (online_game_screen.dart)
- One damaged history record no longer hides all history (storage_service.dart, models.dart)
- Review screen shows board + moves even without engine analysis (review_screen.dart)

## Reel Studio loading
- Preview opens as soon as pieces/images load; bundled intro + music apply in the background in one pass
- Bundled music tempo and intro video frames are cached (bump _assetRev in reel_studio_screen.dart if you change those assets)
- Template / piece-set change reloads only the pieces
- "Making the music..." can no longer get stuck; no crash if the screen is closed while loading
- Opening a reel from an online game has a timeout, a message, and falls back to the saved local game (reel_launch.dart)

## Reel text / captions
- Text shrinks to fit instead of being cut with "..." (reel_painter.dart)
- Caption plate now fits its text; long captions shrink
- Captions and "Find the move" quiz now work in the default Review template
- Captions no longer overlap the quiz banner (reel_timeline.dart)
- Review class counters (blunder, mistake...) no longer overlap the graph
- Board file letters (a-h) are visible; eval-bar label fits its bar
- Outro: RESIGNED / WON ON TIME / DRAW AGREED now show correctly; no more "DRAW! DRAW"
- Emoji first letter in names; "CHECKMATE IN 1 MOVE"

Not compiled here (no Flutter SDK). Please run `flutter analyze` and test on a phone.
