# Firebase setup (project `chess-19a30`)

Supabase has been removed completely. The app now uses:

| Firebase product | Used for |
|---|---|
| **Authentication** | E-mail/password, Google, guest (anonymous) accounts |
| **Realtime Database** | Everything live: presence (online/offline), quick-match queue, private rooms, friend challenges, **the games themselves** (moves, clocks, draw offers, resign) |
| **Cloud Firestore** | Everything durable/queryable: profiles + unique usernames, leaderboard, friends, cloud progress (settings, history, achievements), **tournaments** (players, pairings, results) |

Config is in `lib/firebase_options.dart` (copied from your `google-services.json`, also kept in `firebase/`). These
values are identifiers, not secrets; the **rules** protect the data.

## 1. One-time console steps

1. **Authentication -> Sign-in method**: enable **Email/Password**, **Anonymous** and (optional) **Google**.
2. **Firestore Database -> Create database** (production mode, any region).
3. **Realtime Database**: your instance `chess-19a30-default-rtdb` (Asia Southeast) already exists.
4. Deploy rules + indexes (needs the Firebase CLI: `npm i -g firebase-tools`, then `firebase login`):

   ```bash
   firebase deploy --only firestore:rules,firestore:indexes,database
   ```
   This deploys THREE things: Firestore rules, Firestore indexes and the Realtime Database rules
   (`firebase/database.rules.json`). Deploying only the Firestore rules is not enough: tournaments, quick match,
   rooms and challenges also need the Realtime Database rules.
   (`firebase.json` and `.firebaserc` are already in the repo root.) Without deploying, every online feature
   answers "permission denied". Indexes take a minute or two to build; the tournament lists show a
   "requires an index" error until they finish.
5. **Google sign-in only**: Project settings -> your Android app -> add your **SHA-1/SHA-256** fingerprints
   (debug and release; `./gradlew signingReport` or `apksigner verify --print-certs app.apk`). Download the new
   `google-services.json` into `firebase/`. The build reads the **Web client ID** (`client_type: 3`) directly
   from that file and passes it as `GOOGLE_WEB_CLIENT_ID`, so no GitHub secret is needed. Locally you can pass
   `--dart-define=GOOGLE_WEB_CLIENT_ID=...` if you build outside Actions. Without it the Google button shows a
   friendly error; everything else works.

## 2. Data model

**Firestore**
```
users/{uid}                    username, usernameLower, avatarUrl, rating, played, wins, draws, losses, puzzlePoints
users/{uid}/private/progress   settings, history (50), achievements, solved puzzles, applied event ids
users/{uid}/friends/{fid}
users/{uid}/joined/{tid}
usernames/{lowercase name}     {uid}   <- document id uniqueness = unique usernames
tournaments/{CODE}             name, format, time control, host, status, currentRound, playerCount ...
tournaments/{CODE}/players/{uid}
tournaments/{CODE}/pairings/r{round}_b{board}   white, black, gameId, result, reportedBy, disputed
```
**Realtime Database**
```
status/{uid}              {online, lastSeen}            (onDisconnect keeps it honest)
queue/{minutes_inc}/{gameId}   {uid, ts}                (quick match)
rooms/{CODE}              {gid, uid, ts}                (private rooms)
challenges/{toUid}/{id}   {from, minutes, incMs, status, gameId?}
games/{gameId}            creator, white, black, status, moves "e2e4 e7e5 ...", n, turn, wMs, bMs, lastMoveAt, result, reason, tid?
tournamentHosts/{CODE}    hostUid                       (lets a host create the games of their tournament)
```

## 3. Tournaments

* **Host**: Home or Online hub -> Tournaments -> **Host**. Pick Swiss / Round robin / Knockout, time control, size,
  public or private. The 6-character **code** is the document id: share it, others use "Join with a code".
* **Players** join during registration. The host presses **Start**; pairings are made and a live game is created for
  every board. Each player gets a **Play your game** button.
* Results are written automatically when a game ends (by either player, or by the host's **Sync**). Players can
  **dispute** a result, the host can set/correct any result (forfeits, drawn knockout games) and **Verify** compares
  every result with the actual game. When all games of a round are decided the host starts the next round; after the
  last round the tournament finishes and the winner is recorded.
* Tournament games are casual (no rating change).

## 4. What the rules guarantee (and what they cannot)

No Cloud Functions are used (they need the paid Blaze plan), so there is no trusted server. The rules enforce what
can be enforced:

* Only the player to move can append exactly one well-formed move; clocks cannot be inflated (checked against the
  server clock); only participants can resign, agree draws, or claim a real timeout; a game result must agree with
  its reason; usernames are unique; rating changes are bounded (+-24 per game added); tournament joins respect
  capacity; only the host manages a tournament.
* **Not enforceable in rules**: chess legality and that a claimed checkmate is real. Each client therefore replays the
  game and, on an illegal opponent move or a bogus claimed result, flags the game as *disputed* (not rated; tournament
  host decides). Ratings are reported by clients, so a determined cheater can still inflate their own rating within
  the per-game bound. For fully authoritative ratings/validation, move this logic into Cloud Functions later.

## 5. Notes

* Old Supabase accounts/data are **not migrated**; players register again. Offline stats on the device become the
  starting profile when the first account is created.
* Only Android is configured (`flutterfire configure` adds iOS/web).
* Please run `flutter pub get && flutter analyze && flutter test` once: this code was written without a Flutter SDK
  available, so it has not been compiled yet. Test a game on two devices/emulators after deploying the rules.


## 5. Tournament upgrade: notifications, rounds, live boards, admin tools

**Redeploy the rules** (both changed): `firebase deploy --only firestore:rules,database`

* **Admin** is the account in `FirebaseService.adminEmail` (it must be a verified Google account). The rules now trust
  that e-mail: the admin can manage any tournament, read the finished games list and force a result. Nothing to create
  in the console.
* **Rounds tab** shows every round (completed, live, upcoming). Round robin shows the whole schedule from the start;
  knockout has a **Bracket** tab (quarter-finals, semi-finals, final, champion); Swiss shows rounds as they are drawn.
* **Live boards tab**: mini boards (vector pieces) of every game of a round, updating in real time. Tap one to watch.
* **Host / admin**: tap any game to decide White / Black / Draw, or **rematch** it (new game, result cleared, both players
  notified). Knockout rounds that were already drawn from a result stay locked. A finished tournament can only be
  corrected by the admin (the winner is recalculated).
* **Admin > Profile > All matches**: every finished online game (tournament + quick match + rooms + challenges) with
  replay, decide and rematch. Games against the computer or on one device exist only on that phone.
* **Notifications** (local, no server): a reminder 10 minutes before and at the tournament start time (works when the
  app is closed), plus "tournament started", "round N started" and "your match is ready / replayed" while the app is
  running (also in the background). A fully closed app cannot be woken by the host's Start button without Firebase Cloud
  Functions (paid Blaze plan). Android 13+ asks for notification permission on first launch.

## 6. Reel Studio (admin video maker)

**Redeploy the database rules** (the `aiGames` node): `firebase deploy --only firestore:rules,database`

Profile > Admin > All matches > a game > **Make a video**, or the film icon in Game Review, or a tournament game's menu.
Inside the studio press **Analyse with Stockfish** once: it adds the eval bar, BEST / GOOD / MISTAKE labels, move badges,
green "better move" arrows and the evaluation graph, exactly like the in-app Game Review.

* **Default template "DarkChess Review"** is modelled on the reference video: a 6-second cinematic intro (fog, marble
  floor, light shafts, fallen pieces, your emblem, player names, hook line), then the clean cream review screen: board,
  eval bar, player names with captured pieces, "14... g5—g4 BEST" move line, class counters for both players, evaluation
  graph, DarkChess wordmark, result banner at the end.
* **11 templates** (live thumbnails in the gallery): DarkChess Review, Phonk Night (concrete texture, red light leaks, film
  grain, dust, Anton type), Royal Marble (black marble with gold veins, serif type), Pro Broadcast, Creator Green, Night
  Analysis, Cyber Glitch, Arcade Pixel, Anime Hype, Neon Night, Clean Light.
* **Real images instead of gradients**: `assets/reel/` holds generated cinematic scenes (3D-shaded pieces on marble in fog),
  concrete and marble textures, film grain, dust and light-leak overlays. They are regenerated by the same method with
  `tools/gen_reel_assets` if you want other scenes.
* **Fonts** (all SIL Open Font License, in `assets/fonts/`): Poppins, Anton, Archivo Black, Inter, Crimson Text, Anonymous Pro.
  Each template has its own pair, and the headline font can be changed per video.
* **Music**, all generated on the phone (free of copyright claims): four phonk styles (Drift, Aggressive, Memphis,
  Brazilian), Drill, Dark trap, Lo-fi, Cinematic, Synthwave, 8-bit, EDM. Every move lands on the beat.
* **Piece and board sounds** (5 packs) with a sound for every piece, capture, castling, promotion, check, mate, and the
  Game Review classes (brilliant chime, blunder "womp").
* **Creator features**: hook line, pop-up captions, "Find the move" quiz with a countdown, 23 piece sets + 6 colour looks,
  8 main colours, pace and length choices, 720p / 1080p export to Movies/DarkChess with a Share button.
* Native part: `tools/android/ReelBridge.kt` (MediaCodec H.264 + AAC, MediaMuxer), installed by `tools/patch_android.py`.

### Games against the computer are now saved in the database
When a player finishes a game against the AI, the app also writes it to `aiGames/` (Realtime Database). Older games are
uploaded once at the next app start (up to 60). Admin > All matches > **vs Computer** lists them: make a video or
delete the copy. Players can only create their own record; only the admin can read or delete.


## 7. Rejoin your games, and continue a game that ended on time

**Redeploy both rule files** (`firestore.rules` and `database.rules.json`).

* Every online game (quick match, rooms, challenges, tournaments) is saved move by move. Leaving a game does not end it:
  the clock keeps running. **Online > Your games** lists every game you can go back to ("Your move" / "Opponent's move"),
  and you get a notification when it is your turn while the app is running.
* A game that **ended on time** shows "Ask <opponent> to continue". The opponent gets a notification and an Accept /
  Decline box. If they accept, the game goes on from the same position and both clocks get at least half of the starting
  time back (a game can be continued up to 3 times). The continued game is not rated a second time (the timeout was
  already counted).
* **Tournament games** can be continued too while the tournament is running (for knockouts: only in the current round).
  The recorded result is cleared when the game restarts and recorded again when it finishes.
* New database nodes: `userGames/{uid}/{game}` (index of your games) and `games/{id}/resume`, `games/{id}/resumes`.

### Reel Studio: your own files
* **Music from your phone** (mp3, m4a, wav ...): the moves follow the song's tempo (detected automatically, adjustable
  with the tempo buttons), you choose where in the song to start. Sound effects are mixed on top (level: off / low /
  normal / loud). Use only music you are allowed to publish.
* **Intro from your phone**: up to 3 photos or a video (3 frames are taken) become the three cinematic intro shots, and
  you can choose the logo shown in the intro ring.
* **Pace "Normal · every move equal"** (now the default): every move gets the same time, however long the game is.
* The eval bar now glides smoothly to its new value during each move.
