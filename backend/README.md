# DarkChess Python backend

One small FastAPI process for a Wispbyte Python server (512 MB RAM / 1 GB disk).

## What it owns now

| Endpoint | Authority |
|---|---|
| `POST /bestmove`, `POST /analyse` | Local Stockfish; replaces the 326 MB of Android `.so` files |
| `POST /validate` | `python-chess` legality / result-claim check |
| `POST /games/move` | Replays the whole game, validates the move, computes the clock from server time, writes RTDB |
| `POST /games/action` | Server-side resign / draw offer / draw accept / timeout / abort / flag |
| `POST /games/result` | Verifies the finished game, applies idempotent ELO + stats, records tournament result |
| `POST /tournaments/{id}/pair` | Swiss / round-robin / knockout pairings, creates RTDB games, writes Firestore pairings |
| `GET /tournaments/{id}/standings`, `POST /tournaments/{id}/finish` | Points, Buchholz, wins, rating tie-break; winner chosen server-side |
| `POST /matchmaking/join`, `leave` | In-memory rating-banded queue with timeouts; creates the game on match |
| `GET /puzzles/daily` | Small precomputed puzzle set |
| `POST /notify` | Firebase Cloud Messaging push |

State-changing calls require `Authorization: Bearer <Firebase ID token>`. Engine and puzzle reads also accept `X-DarkChess-App-Key`.

## Egress / quota policy

- No external AI, email, or paid APIs. Outbound traffic is only Firebase (token certs, RTDB, Firestore, FCM).
- One Stockfish subprocess at a time; `movetime` capped at 3000 ms; 256-entry LRU cache.
- No Firestore writes per move - only on game end, pairing, and matchmaking.
- Matchmaking is in memory: run **one** Wispbyte server instance.
- SMTP is intentionally not enabled. Use FCM push to avoid extra egress.

## Wispbyte setup

1. Create a **Python** server on the free plan (512 MB / 1 GB).
2. Upload this `backend/` folder.
3. Upload a **Linux x86_64 Stockfish binary** as `backend/stockfish` and `chmod +x stockfish`.
   The Android `libstockfish.so` cannot run there. A current binary with its NNUE net is ~110 MB, well inside 1 GB.
4. Install packages once in the console: `pip install -r requirements.txt`.
5. Configure the variables. **Two ways — pick one:**

   **A. `.env` file (recommended).** Create a file named exactly `.env` in the same
   folder as `app.py` (`/home/container/.env`) via Files → New File, or upload the
   prepared `.env`. The app calls `python-dotenv`'s `load_dotenv()` before importing
   anything that reads `os.environ`, because Wispbyte does **not** load `.env` by
   itself. Copy `.env.example` and fill in:

   - `PORT` = the number after the colon in Console → Server info → Address (e.g. `10853`)
   - `DARKCHESS_APP_KEY` = the same value as the GitHub secret `BACKEND_APP_KEY`
   - `FIREBASE_DATABASE_URL` = `https://chess-19a30-default-rtdb.asia-southeast1.firebasedatabase.app`
   - `FIREBASE_SERVICE_ACCOUNT_JSON` = the **entire** service-account JSON on **one line**.
     Generate that line with:
     ```bash
     python3 -c "import json;print(json.dumps(json.load(open('key.json')),separators=(',',':')))"
     ```
     No quotes around it in `.env`; a multi-line JSON value will not parse.
   - Optional: `STOCKFISH_PATH`, `STOCKFISH_MAX_MS` (default 1500),
     `STOCKFISH_THREADS` (default 1), `PUZZLE_FILE`. Keep threads at 1 on the free
     plan: Stockfish otherwise uses every core and trips Wispbyte’s CPU limit.

   **B. Startup → Environment fields.** The panel injects these as real process
   variables, and they take precedence over `.env`. Use the same keys/values above.
   Either way, leave `PY_PACKAGES` **empty**: if it contains `fastapi`, Wispbyte
   installs the newest version every boot and `requirements.txt` downgrades it
   again, wasting ~90 seconds per restart.
6. Startup: either mode works, because `app.py` has a `__main__` block.
   - Wispbyte Python egg: set `PY_FILE=app.py` (default startup is fine).
   - Custom startup command field:

```bash
python -m uvicorn app:app --host 0.0.0.0 --port ${PORT:-8000}
```

7. Check `GET /health` → `{"ok":true,"engine":true,...}`.
   If the log ends with `Exit code: 0` right after the startup command, the file
   was loaded but no server was started — re-upload `app.py` (the old copy has no
   `__main__` block).
8. Set the GitHub repository variable `BACKEND_URL` to the full HTTPS URL (no trailing slash), and the secret `BACKEND_APP_KEY` to the same key. The APK build injects both with `--dart-define`.

## Local test

```bash
pip install -r requirements.txt
FIREBASE_SERVICE_ACCOUNT_JSON='...' DARKCHESS_APP_KEY=test STOCKFISH_PATH=./stockfish uvicorn app:app --reload
```

Without a Firebase token or app key all endpoints except `/health` return 401.
