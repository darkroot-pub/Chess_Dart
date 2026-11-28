"""DarkChess backend services.

One Python process. Outbound traffic is only to Firebase (token certs, RTDB,
Firestore, FCM); the chess engine is a local subprocess. No paid/third-party APIs.
All limits are hard-capped so a Wispbyte free server (512 MB / 1 GB) is safe.
"""
from __future__ import annotations

import json
import os
import random
import re
import subprocess
import threading
import time
import uuid
from collections import OrderedDict, defaultdict, deque
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import chess
import firebase_admin
from firebase_admin import auth, credentials, db, firestore, messaging

DEFAULT_DATABASE_URL = "https://chess-19a30-default-rtdb.asia-southeast1.firebasedatabase.app"
SV_TIME = {".sv": "timestamp"}
WHITE_WIN, BLACK_WIN, DRAW = "1-0", "0-1", "1/2-1/2"


# --------------------------------------------------------------------------- firebase
_firebase_lock = threading.Lock()


def init_firebase() -> None:
    with _firebase_lock:
        try:
            firebase_admin.get_app()
            return
        except ValueError:
            pass
        raw = os.environ.get("FIREBASE_SERVICE_ACCOUNT_JSON")
        cred = credentials.Certificate(json.loads(raw)) if raw else credentials.ApplicationDefault()
        firebase_admin.initialize_app(
            cred, {"databaseURL": os.environ.get("FIREBASE_DATABASE_URL", DEFAULT_DATABASE_URL)}
        )


def fs() -> firestore.Client:
    init_firebase()
    return firestore.client()


def rtdb():
    init_firebase()
    return db.reference()


def verify_token(token: str) -> dict[str, Any]:
    init_firebase()
    return auth.verify_id_token(token, check_revoked=False)


# --------------------------------------------------------------------------- engine
class Engine:
    """Serialized Stockfish subprocess. One process at a time, capped movetime."""

    def __init__(self) -> None:
        self.path = os.environ.get("STOCKFISH_PATH", "./stockfish")
        self.max_ms = int(os.environ.get("STOCKFISH_MAX_MS", "1500"))
        self.threads = max(1, min(4, int(os.environ.get("STOCKFISH_THREADS", "1"))))
        self._gate = threading.BoundedSemaphore(1)
        self._cache: OrderedDict[tuple, Any] = OrderedDict()
        self._lock = threading.Lock()

    @property
    def available(self) -> bool:
        return Path(self.path).is_file() and os.access(self.path, os.X_OK)

    def _search(
        self,
        fen: str,
        movetime_ms: int,
        multipv: int,
        depth: int | None,
        skill: int | None,
        uci_elo: int | None,
    ) -> tuple[str, list[dict[str, Any]]]:
        board = chess.Board(fen)
        if not board.is_valid():
            raise ValueError("Invalid FEN")
        ms = max(10, min(self.max_ms, int(movetime_ms)))
        key = (board.fen(en_passant="fen"), ms, multipv, depth, skill, uci_elo)
        with self._lock:
            hit = self._cache.get(key)
            if hit:
                self._cache.move_to_end(key)
                return hit
        with self._gate:
            with self._lock:
                hit = self._cache.get(key)
                if hit:
                    self._cache.move_to_end(key)
                    return hit
            if not self.available:
                raise RuntimeError("Stockfish binary is not installed on this server")
            # Wispbyte free plan enforces a CPU limit; Stockfish defaults to one
            # thread per available core, which trips it instantly.
            uci = ["uci", "isready", f"setoption name Threads value {self.threads}"]
            if uci_elo is not None:
                uci.append(f"setoption name UCI_LimitStrength value true")
                uci.append(f"setoption name UCI_Elo value {max(1320, min(3190, int(uci_elo)))}")
            else:
                uci.append("setoption name UCI_LimitStrength value false")
            if skill is not None:
                uci.append(f"setoption name Skill Level value {max(0, min(20, int(skill)))}")
            uci += [f"setoption name MultiPV value {max(1, min(5, int(multipv)))}", f"position fen {key[0]}"]
            uci.append(f"go {'depth ' + str(max(1, min(30, int(depth)))) + ' ' if depth else ''}movetime {ms}")
            uci.append("quit")
            proc = subprocess.run(
                [self.path], input="\n".join(uci) + "\n", text=True,
                capture_output=True, timeout=ms / 1000 + 15, check=False,
            )
        lines: dict[int, dict[str, Any]] = {}
        best: str | None = None
        for line in proc.stdout.splitlines():
            if line.startswith("bestmove "):
                best = line.split()[1]
                if best == "(none)":
                    best = None
            if not line.startswith("info ") or " pv " not in line or " score " not in line:
                continue
            if "lowerbound" in line or "upperbound" in line:
                continue
            t = line.split()
            mpv, d, cp, mate = 1, 0, None, None
            for i in range(len(t) - 1):
                if t[i] == "multipv":
                    mpv = int(t[i + 1] or 1)
                elif t[i] == "depth":
                    d = int(t[i + 1] or 0)
                elif t[i] == "score":
                    if t[i + 1] == "cp":
                        cp = int(t[i + 2])
                    elif t[i + 1] == "mate":
                        mate = int(t[i + 2])
            pv_idx = t.index("pv")
            lines[mpv] = {
                "multipv": mpv, "depth": d, "stmCp": cp, "mate": mate,
                "pv": t[pv_idx + 1:],
            }
        if not lines and best:
            lines[1] = {"multipv": 1, "depth": 0, "stmCp": None, "mate": None, "pv": [best]}
        if not best and lines:
            best = lines[min(lines)]["pv"][0] if lines[min(lines)]["pv"] else None
        if not best:
            raise RuntimeError("Stockfish returned no move")
        result = (best, [lines[k] for k in sorted(lines)])
        with self._lock:
            self._cache[key] = result
            self._cache.move_to_end(key)
            while len(self._cache) > 256:
                self._cache.popitem(last=False)
        return result

    def bestmove(self, fen: str, movetime_ms: int, skill: int | None, uci_elo: int | None, depth: int | None) -> dict[str, Any]:
        best, lines = self._search(fen, movetime_ms, 1, depth, skill, uci_elo)
        first = lines[0]
        return {
            "move": best,
            "score": first["stmCp"],
            "mate": first["mate"],
            "depth": first["depth"],
        }

    def analyse(self, fen: str, movetime_ms: int, multipv: int, depth: int | None, skill: int | None, uci_elo: int | None) -> dict[str, Any]:
        board = chess.Board(fen)
        white_to_move = board.turn == chess.WHITE
        _, lines = self._search(fen, movetime_ms, multipv, depth, skill, uci_elo)
        out = []
        for l in lines:
            stm = l["stmCp"]
            if stm is None and l["mate"] is not None:
                stm = (1 if l["mate"] > 0 else -1) * (10000 - 10 * abs(l["mate"]))
            out.append({
                "multipv": l["multipv"], "depth": l["depth"],
                "whiteCp": (stm if white_to_move else -stm) if stm is not None else 0,
                "mate": l["mate"], "pv": l["pv"],
            })
        return {"lines": out}


engine = Engine()


# --------------------------------------------------------------------------- validation
def validate_game(
    fen: str, moves: list[str], claimed_result: str | None = None, draw_agreed: bool = False
) -> dict[str, Any]:
    try:
        board = chess.Board(fen)
        if not board.is_valid():
            return {"ok": False, "reason": "invalid-fen"}
        for uci in moves:
            mv = chess.Move.from_uci(uci)
            if mv not in board.legal_moves:
                return {"ok": False, "reason": "illegal-move", "move": uci}
            board.push(mv)
    except (ValueError, TypeError):
        return {"ok": False, "reason": "invalid-move-format"}

    terminal = (
        board.is_checkmate() or board.is_stalemate() or board.is_insufficient_material()
        or board.is_fifty_moves() or board.is_seventyfive_moves() or board.is_repetition(3)
    )
    verdict: dict[str, Any] = {
        "ok": True,
        "fen": board.fen(en_passant="fen"),
        "terminal": terminal,
        "checkmate": board.is_checkmate(),
        "turn": "white" if board.turn == chess.WHITE else "black",
    }
    if claimed_result is None:
        return verdict
    if claimed_result == WHITE_WIN:
        expected = board.is_checkmate() and board.turn == chess.BLACK
    elif claimed_result == BLACK_WIN:
        expected = board.is_checkmate() and board.turn == chess.WHITE
    elif claimed_result == DRAW:
        expected = (
            board.is_stalemate() or board.is_insufficient_material() or board.is_fifty_moves()
            or board.is_seventyfive_moves() or board.is_repetition(3) or draw_agreed
        )
    else:
        expected = None
    if expected is None:
        verdict.update(ok=False, reason="invalid-result-format")
    elif expected:
        verdict["result_verified"] = True
    else:
        verdict.update(ok=False, reason="result-does-not-match-position")
    return verdict


def _outcome(board: chess.Board) -> tuple[str, str] | None:
    if board.is_checkmate():
        return ("checkmate", BLACK_WIN if board.turn == chess.WHITE else WHITE_WIN)
    if board.is_stalemate():
        return ("stalemate", DRAW)
    if board.is_insufficient_material():
        return ("insufficient", DRAW)
    if board.is_repetition(3):
        return ("repetition", DRAW)
    if board.is_fifty_moves():
        return ("fifty", DRAW)
    return None


_game_locks: dict[str, threading.Lock] = defaultdict(threading.Lock)


def apply_move(game_id: str, uid: str, uci: str, finish_reason: str | None = None, result: str | None = None) -> dict[str, Any]:
    """Validate a move against the whole game and write the authoritative clock/move."""
    with _game_locks[game_id]:
        root = rtdb()
        ref = root.child("games").child(game_id)
        g = ref.get()
        if not g or g.get("status") != "active":
            raise ValueError("game-not-active")
        white, black = g.get("white"), g.get("black")
        if uid not in {white, black}:
            raise ValueError("not-a-player")
        moves = [m for m in str(g.get("moves") or "").split(" ") if m]
        board = chess.Board()
        try:
            for m in moves:
                board.push_uci(m)
        except ValueError as exc:
            raise ValueError("stored-game-invalid") from exc
        turn = "w" if board.turn == chess.WHITE else "b"
        if int(g.get("n") or 0) != len(moves) or g.get("turn") != turn:
            raise ValueError("game-desync")
        color = "w" if uid == white else "b"
        if color != turn:
            raise ValueError("not-your-turn")
        try:
            mv = chess.Move.from_uci(uci)
        except ValueError as exc:
            raise ValueError("invalid-move-format") from exc
        if mv not in board.legal_moves:
            raise ValueError("illegal-move")
        board.push(mv)

        now = int(time.time() * 1000)
        last = int(g.get("lastMoveAt") or now)
        mine = int(g.get("wMs" if color == "w" else "bMs") or 0)
        inc = int(g.get("incMs") or 0)
        new_ms = max(0, mine - max(0, now - last) + inc) if moves else mine

        terminal = _outcome(board)
        if finish_reason or result:
            if not terminal:
                raise ValueError("result-does-not-match-position")
            if result != terminal[1]:
                raise ValueError("result-does-not-match-position")
            if finish_reason and finish_reason != terminal[0]:
                raise ValueError("result-does-not-match-position")
        update: dict[str, Any] = {
            "moves": (str(g.get("moves") or "") + " " + uci).strip(),
            "n": len(moves) + 1,
            "turn": "b" if color == "w" else "w",
            ("wMs" if color == "w" else "bMs"): new_ms,
            "lastMoveAt": SV_TIME,
            "drawOfferBy": None,
        }
        if terminal:
            update.update(status="finished", reason=terminal[0], result=terminal[1])
        ref.update(update)
        return {**update, "lastMoveAt": now}


# --------------------------------------------------------------------------- rating
def _n(value: Any, default: int = 0) -> int:
    return int(value) if isinstance(value, (int, float)) else default


def _expected(a: float, b: float) -> float:
    return 1.0 / (1.0 + 10.0 ** ((b - a) / 400.0))


def apply_result(game_id: str, white_uid: str, black_uid: str, result: str) -> dict[str, Any]:
    """Idempotent Elo + stats update matching the app's users/{uid} + private/progress schema."""
    score = {WHITE_WIN: 1.0, DRAW: 0.5, BLACK_WIN: 0.0}[result]
    client = fs()
    event = client.collection("ratingEvents").document(game_id)
    a_ref = client.collection("users").document(white_uid)
    b_ref = client.collection("users").document(black_uid)
    p_ref_a = a_ref.collection("private").document("progress")
    p_ref_b = b_ref.collection("private").document("progress")

    @firestore.transactional
    def tx(transaction: Any) -> dict[str, Any]:
        if transaction.get(event).exists:
            return {"applied": False, "reason": "already-applied"}
        a, b = transaction.get(a_ref), transaction.get(b_ref)
        pa, pb = transaction.get(p_ref_a), transaction.get(p_ref_b)
        if not a.exists or not b.exists:
            return {"applied": False, "reason": "missing-profile"}
        applied_a = set(pa.get("applied") or [])
        applied_b = set(pb.get("applied") or [])
        if game_id in applied_a or game_id in applied_b:
            return {"applied": False, "reason": "already-applied"}
        ra, rb = max(100, _n(a.get("rating"), 1200)), max(100, _n(b.get("rating"), 1200))
        da = max(-24, min(24, round(24 * (score - _expected(ra, rb)))))
        db_ = max(-24, min(24, round(24 * ((1 - score) - _expected(rb, ra)))))
        na, nb = max(100, ra + da), max(100, rb + db_)
        oa, ob = (_n(a.get("played")), _n(a.get("wins")), _n(a.get("draws")), _n(a.get("losses"))), (
            _n(b.get("played")), _n(b.get("wins")), _n(b.get("draws")), _n(b.get("losses")))

        def stats(row: tuple[int, int, int, int], outcome: float) -> dict[str, Any]:
            played, wins, draws, losses = row
            if outcome == 1:
                wins += 1
            elif outcome == 0.5:
                draws += 1
            else:
                losses += 1
            return {"played": played + 1, "wins": wins, "draws": draws, "losses": losses}

        transaction.update(a_ref, {"rating": na, **stats(oa, score), "updatedAt": firestore.SERVER_TIMESTAMP})
        transaction.update(b_ref, {"rating": nb, **stats(ob, 1 - score), "updatedAt": firestore.SERVER_TIMESTAMP})
        applied_a.add(game_id)
        applied_b.add(game_id)
        la, lb = list(applied_a), list(applied_b)
        if len(la) > 400:
            la = la[-400:]
        if len(lb) > 400:
            lb = lb[-400:]
        transaction.set(p_ref_a, {"applied": la}, merge=True)
        transaction.set(p_ref_b, {"applied": lb}, merge=True)
        transaction.set(event, {
            "white": white_uid, "black": black_uid, "result": result,
            "before": [ra, rb], "after": [na, nb], "createdAt": firestore.SERVER_TIMESTAMP,
        })
        return {"applied": True, "before": [ra, rb], "after": [na, nb]}

    return tx(client.transaction())


def write_tournament_result(tid: str, game_id: str, white: str, black: str, result: str) -> bool:
    col = fs().collection("tournaments").document(tid).collection("pairings")
    for doc in col.where("gameId", "==", game_id).limit(1).get():
        doc.reference.update({"result": result, "reportedBy": "backend"})
        return True
    return False


# --------------------------------------------------------------------------- tournaments
def compute_standings(players: list[dict[str, Any]], pairings: list[dict[str, Any]]) -> list[dict[str, Any]]:
    table = {
        p["id"]: {
            "id": p["id"], "name": p.get("name") or p["id"], "rating": _n(p.get("rating"), 1200),
            "points": 0.0, "buchholz": 0.0, "played": 0, "wins": 0, "draws": 0, "losses": 0, "rank": 0,
        }
        for p in players
    }
    for g in pairings:
        w, b = table.get(g.get("white")), table.get(g.get("black"))
        result = g.get("result")
        if w is None:
            continue
        if not g.get("black"):
            w["points"] += 1
            w["wins"] += 1
            w["played"] += 1
            continue
        if b is None or result is None:
            continue
        if result == WHITE_WIN:
            w["points"] += 1; w["wins"] += 1; b["losses"] += 1
        elif result == BLACK_WIN:
            b["points"] += 1; b["wins"] += 1; w["losses"] += 1
        elif result == DRAW:
            w["points"] += 0.5; b["points"] += 0.5; w["draws"] += 1; b["draws"] += 1
        w["played"] += 1; b["played"] += 1
    for g in pairings:
        if not g.get("black") or not g.get("result"):
            continue
        w, b = table.get(g.get("white")), table.get(g.get("black"))
        if w and b:
            w["buchholz"] += b["points"]
            b["buchholz"] += w["points"]
    rows = sorted(table.values(), key=lambda r: (
        -r["points"], -r["buchholz"], -r["wins"], -r["rating"], r["name"].lower()
    ))
    for i, row in enumerate(rows):
        row["rank"] = i + 1
    return rows


def _swiss(players: list[dict[str, Any]], history: list[dict[str, Any]], round_no: int) -> list[dict[str, Any]]:
    st = compute_standings(players, history)
    pool = [r["id"] for r in st]
    rating = {p["id"]: _n(p.get("rating"), 1200) for p in players}
    played: dict[str, set[str]] = defaultdict(set)
    whites: dict[str, int] = defaultdict(int)
    blacks: dict[str, int] = defaultdict(int)
    byes: dict[str, int] = defaultdict(int)
    for g in history:
        if not g.get("black"):
            byes[g["white"]] += 1
            continue
        played[g["white"]].add(g["black"])
        played[g["black"]].add(g["white"])
        whites[g["white"]] += 1
        blacks[g["black"]] += 1
    bye_player = None
    if len(pool) % 2:
        bye_player = next((i for i in reversed(pool) if byes[i] == 0), pool[-1])
        pool.remove(bye_player)

    def solve(allow_rematch: bool) -> list[list[str]] | None:
        budget = [200000]
        used: set[str] = set()
        pairs: list[list[str]] = []

        def rec() -> bool:
            budget[0] -= 1
            if budget[0] < 0:
                return False
            first = next((i for i in pool if i not in used), None)
            if first is None:
                return True
            used.add(first)
            for cand in pool:
                if cand in used or (not allow_rematch and cand in played[first]):
                    continue
                used.add(cand)
                pairs.append([first, cand])
                if rec():
                    return True
                pairs.pop()
                used.remove(cand)
            used.remove(first)
            return False

        return pairs if rec() else None

    pairs = solve(False) or solve(True) or [[pool[i], pool[i + 1]] for i in range(0, len(pool) - 1, 2)]
    out = []
    board = 1
    for a, b in pairs:
        need_a, need_b = blacks[a] - whites[a], blacks[b] - whites[b]
        if need_a > need_b:
            w, bl = a, b
        elif need_b > need_a:
            w, bl = b, a
        else:
            a_higher = rating[a] >= rating[b]
            a_white = a_higher if round_no % 2 else not a_higher
            w, bl = (a, b) if a_white else (b, a)
        out.append({"board": board, "white": w, "black": bl})
        board += 1
    if bye_player:
        out.append({"board": board, "white": bye_player, "black": None, "result": WHITE_WIN})
    return out


def _round_robin(players: list[dict[str, Any]], round_no: int) -> list[dict[str, Any]]:
    arr = sorted(p["id"] for p in players)
    if round_no < 1:
        return []
    if len(arr) % 2:
        arr.append(None)  # type: ignore[arg-type]
    n = len(arr)
    if round_no > n - 1:
        return []
    k = (round_no - 1) % (n - 1)
    rest = arr[1:]
    rot = rest[-k:] + rest[:-k] if k else list(rest)
    line = [arr[0], *rot]
    games, byes = [], []
    board = 1
    for i in range(n // 2):
        a, b = line[i], line[n - 1 - i]
        if a is None or b is None:
            p = a or b
            byes.append({"board": 0, "white": p, "black": None, "result": WHITE_WIN})
            continue
        a_white = (round_no + i) % 2 == 0
        games.append({"board": board, "white": a if a_white else b, "black": b if a_white else a})
        board += 1
    for i, bye in enumerate(byes):
        bye["board"] = len(games) + 1 + i
    return games + byes


def _knockout(players: list[dict[str, Any]], history: list[dict[str, Any]], round_no: int) -> list[dict[str, Any]]:
    alive = {p["id"] for p in players}
    for g in history:
        if g.get("black") and g.get("result") and g["result"] != DRAW:
            alive.discard(g["black"] if g["result"] == WHITE_WIN else g["white"])
    ids = [p["id"] for p in players if p["id"] in alive]
    out = []
    for i in range(0, len(ids) - 1, 2):
        out.append({"board": i // 2 + 1, "white": ids[i], "black": ids[i + 1]})
    if len(ids) % 2:
        out.append({"board": len(out) + 1, "white": ids[-1], "black": None, "result": WHITE_WIN})
    return out


def _create_rtdb_game(white: str, black: str, minutes: int, inc_sec: int, tid: str | None = None) -> str:
    ms = int(minutes) * 60000
    data: dict[str, Any] = {
        "creator": white, "white": white, "black": black, "status": "active",
        "minutes": int(minutes), "incMs": int(inc_sec) * 1000,
        "n": 0, "turn": "w", "moves": "", "wMs": ms, "bMs": ms,
        "lastMoveAt": SV_TIME, "createdAt": SV_TIME, "startedAt": SV_TIME,
    }
    if tid:
        data["tid"] = tid
    ref = rtdb().child("games").push()
    ref.set(data)
    return str(ref.key)


def pair_round(
    tid: str, round_no: int, fmt: str, minutes: int, inc_sec: int,
    players: list[dict[str, Any]], history: list[dict[str, Any]], total_rounds: int | None = None,
) -> dict[str, Any]:
    client = fs()
    t_ref = client.collection("tournaments").document(tid)
    if not t_ref.get().exists:
        raise ValueError("tournament-not-found")
    if fmt == "roundRobin":
        pairs = _round_robin(players, round_no)
    elif fmt == "knockout":
        pairs = _knockout(players, history, round_no)
    else:
        pairs = _swiss(players, history, round_no)
    if not pairs:
        raise ValueError("no-pairings")

    names = {p["id"]: p.get("name") or p["id"] for p in players}
    batch = client.batch()
    for p in pairs:
        gid = None if p["black"] is None else _create_rtdb_game(p["white"], p["black"], minutes, inc_sec, tid)
        doc = t_ref.collection("pairings").document(f"r{round_no}_b{int(p['board']):02d}")
        batch.set(doc, {
            "round": round_no, "board": int(p["board"]),
            "white": p["white"], "whiteName": names.get(p["white"], "?"),
            "black": p["black"], "blackName": None if p["black"] is None else names.get(p["black"], "?"),
            "gameId": gid, "result": p.get("result"),
            "reportedBy": "system" if p["black"] is None else None,
            "disputed": False, "createdAt": firestore.SERVER_TIMESTAMP,
        })
    batch.commit()
    update: dict[str, Any] = {"currentRound": round_no}
    if round_no == 1:
        update.update(status="running", startedAt=firestore.SERVER_TIMESTAMP)
        if total_rounds:
            update["rounds"] = int(total_rounds)
    t_ref.update(update)
    return {"round": round_no, "pairs": pairs}


def tournament_standings(tid: str) -> dict[str, Any]:
    client = fs()
    t_ref = client.collection("tournaments").document(tid)
    players = [
        {"id": d.id, "name": (d.get("name") or d.id), "rating": _n(d.get("rating"), 1200)}
        for d in t_ref.collection("players").get()
    ]
    pairs = [d.to_dict() or {} for d in t_ref.collection("pairings").get()]
    return {"tournamentId": tid, "standings": compute_standings(players, pairs)}


def finish_tournament(tid: str) -> dict[str, Any]:
    table = tournament_standings(tid)["standings"]
    top = table[0] if table else None
    fs().collection("tournaments").document(tid).update({
        "status": "finished", "winnerId": top["id"] if top else None,
        "winnerName": top["name"] if top else None, "finishedAt": firestore.SERVER_TIMESTAMP,
    })
    return {"winnerId": top["id"] if top else None}


# --------------------------------------------------------------------------- game actions
def apply_action(game_id: str, uid: str, kind: str, reason: str = "") -> dict[str, Any]:
    """Server-authoritative resign/draw/timeout/abort/flag/cancel."""
    with _game_locks[game_id]:
        ref = rtdb().child("games").child(game_id)
        g = ref.get()
        if not g:
            raise ValueError("game-not-found")
        white, black = g.get("white"), g.get("black")
        is_player = uid in {white, black}
        if kind == "cancelWaiting":
            if g.get("status") != "waiting" or g.get("creator") != uid:
                raise ValueError("not-allowed")
            ref.update({"status": "cancelled"})
            return {"ok": True}
        if not is_player:
            raise ValueError("not-a-player")
        color = "w" if uid == white else "b"
        if kind == "resign":
            result = BLACK_WIN if color == "w" else WHITE_WIN
            ref.update({"status": "finished", "reason": "resignation", "result": result, "drawOfferBy": None})
            return {"result": result}
        if kind == "drawOffer":
            if g.get("status") != "active":
                raise ValueError("game-not-active")
            ref.update({"drawOfferBy": uid})
            return {"ok": True}
        if kind == "drawDecline":
            ref.update({"drawOfferBy": None})
            return {"ok": True}
        if kind == "drawAccept":
            if not g.get("drawOfferBy") or g["drawOfferBy"] == uid:
                raise ValueError("no-draw-offer")
            ref.update({"status": "finished", "reason": "agreement", "result": DRAW, "drawOfferBy": None})
            return {"result": DRAW}
        if kind == "timeout":
            if g.get("status") != "active":
                raise ValueError("game-not-active")
            turn = g.get("turn")
            remaining = int(g.get("wMs" if turn == "w" else "bMs") or 0) - max(
                0, int(time.time() * 1000) - int(g.get("lastMoveAt") or 0)
            )
            if remaining > 0:
                raise ValueError("clock-not-expired")
            result = BLACK_WIN if turn == "w" else WHITE_WIN
            ref.update({"status": "finished", "reason": "timeout", "result": result})
            return {"result": result}
        if kind == "abort":
            if _n(g.get("n")) >= 2 or g.get("status") != "active":
                raise ValueError("not-allowed")
            ref.update({"status": "aborted"})
            return {"ok": True}
        if kind == "flag":
            ref.child("flag").set({"by": uid, "reason": reason[:200]})
            return {"ok": True}
        raise ValueError("unknown-action")


def verify_finished_game(game_id: str, uid: str) -> dict[str, Any]:
    """Returns the authoritative player/result data for an already finished game."""
    g = rtdb().child("games").child(game_id).get()
    if not g or g.get("status") != "finished" or not g.get("result"):
        raise ValueError("game-not-finished")
    if uid not in {g.get("white"), g.get("black")}:
        raise ValueError("not-a-player")
    return {
        "gameId": game_id, "white": g["white"], "black": g["black"],
        "result": g["result"], "reason": g.get("reason"), "tid": g.get("tid"),
        "moves": [m for m in str(g.get("moves") or "").split(" ") if m],
    }


# --------------------------------------------------------------------------- matchmaking
def _tc_minutes(time_control: str) -> int:
    try:
        return max(1, int(str(time_control).split("_")[0]))
    except (ValueError, IndexError):
        return 10


class Matchmaker:
    def __init__(self) -> None:
        self._q: dict[str, deque[dict[str, Any]]] = defaultdict(deque)
        self._lock = threading.Lock()

    def join(self, uid: str, rating: int, time_control: str, tolerance: int = 100, timeout: int = 45) -> dict[str, Any]:
        now = time.time()
        with self._lock:
            q = self._q[time_control]
            self._q[time_control] = deque(x for x in q if x["uid"] != uid)
            q = self._q[time_control]
            while q and now - q[0]["at"] > q[0]["timeout"]:
                q.popleft()
            for i, item in enumerate(q):
                if abs(int(item["rating"]) - int(rating)) <= tolerance:
                    del q[i]
                    a, b = (uid, item["uid"]) if random.random() < 0.5 else (item["uid"], uid)
                    gid = _create_rtdb_game(a, b, _tc_minutes(time_control), 0)
                    return {"matched": True, "opponent": item["uid"], "gameId": gid}
            q.append({"uid": uid, "rating": int(rating), "at": now, "timeout": timeout})
            return {"matched": False, "waiting": len(q)}

    def leave(self, uid: str, time_control: str) -> None:
        with self._lock:
            q = self._q.get(time_control)
            if q:
                self._q[time_control] = deque(x for x in q if x["uid"] != uid)


matchmaker = Matchmaker()


# --------------------------------------------------------------------------- puzzles / notify
_puzzle_path = Path(os.environ.get("PUZZLE_FILE", str(Path(__file__).parent / "data" / "puzzles.json")))


def daily_puzzle() -> dict[str, Any]:
    with _puzzle_path.open(encoding="utf-8") as f:
        puzzles = json.load(f)
    if not puzzles:
        return {}
    return puzzles[datetime.now(timezone.utc).timetuple().tm_yday % len(puzzles)]


def send_push(token: str, title: str, body: str) -> dict[str, Any]:
    init_firebase()
    message = messaging.Message(notification=messaging.Notification(title=title, body=body), token=token)
    return {"messageId": messaging.send(message)}
