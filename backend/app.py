"""DarkChess Python backend - one FastAPI process, Wispbyte-friendly."""
from __future__ import annotations

import os
import secrets
from typing import Any

from dotenv import load_dotenv

# Wispbyte's panel injects Startup -> Environment vars into the process, but a
# .env file in the container is NOT loaded automatically. Load it before any
# module below reads os.environ; real environment vars still win over .env.
load_dotenv(os.path.join(os.path.dirname(__file__), ".env"))

from fastapi import Depends, FastAPI, Header, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field
from starlette.concurrency import run_in_threadpool

from services import (
    apply_action, apply_move, apply_result, daily_puzzle, engine, finish_tournament,
    matchmaker, pair_round, send_push, tournament_standings, validate_game,
    verify_finished_game, verify_token, write_tournament_result,
)

app = FastAPI(title="DarkChess backend", version="2.0.0")
security = HTTPBearer(auto_error=False)


class AnalyseRequest(BaseModel):
    fen: str
    movetimeMs: int = Field(default=400, ge=10, le=3000)
    multipv: int = Field(default=1, ge=1, le=5)
    depth: int | None = Field(default=None, ge=1, le=30)
    skill: int | None = Field(default=None, ge=0, le=20)
    uciElo: int | None = Field(default=None, ge=1320, le=3190)


class BestMoveRequest(AnalyseRequest):
    pass


class ValidateRequest(BaseModel):
    fen: str
    moves: list[str]
    claimedResult: str | None = None
    drawAgreed: bool = False


class MoveRequest(BaseModel):
    gameId: str
    uci: str
    finishReason: str | None = None
    result: str | None = None


class ActionRequest(BaseModel):
    gameId: str
    kind: str
    reason: str = ""


class ResultRequest(BaseModel):
    gameId: str
    rated: bool = True
    tournamentId: str | None = None


class PairRequest(BaseModel):
    roundNo: int = Field(ge=1)
    format: str = "swiss"
    minutes: int = 10
    incSec: int = 0
    totalRounds: int | None = None
    players: list[dict[str, Any]]
    history: list[dict[str, Any]] = []


class MatchRequest(BaseModel):
    rating: int = Field(default=1200, ge=0)
    timeControl: str = "10_0"
    tolerance: int = Field(default=100, ge=0, le=500)
    timeout: int = Field(default=45, ge=5, le=300)


class NotifyRequest(BaseModel):
    token: str
    title: str
    body: str


async def current_user(
    creds: HTTPAuthorizationCredentials | None = Depends(security),
    x_darkchess_app_key: str | None = Header(default=None),
    x_app_key: str | None = Header(default=None),
) -> dict[str, Any]:
    key = os.environ.get("DARKCHESS_APP_KEY")
    sent = x_darkchess_app_key or x_app_key
    if key and sent and secrets.compare_digest(key, sent):
        return {"uid": "app-key", "app": True}
    if creds is None or not creds.credentials:
        raise HTTPException(401, "Missing Firebase ID token")
    try:
        return await run_in_threadpool(verify_token, creds.credentials)
    except Exception as exc:
        raise HTTPException(401, f"Invalid Firebase ID token: {exc}") from exc


def _need_user(user: dict[str, Any]) -> str:
    if user.get("app"):
        raise HTTPException(403, "A signed-in Firebase user is required for this action")
    return str(user["uid"])


@app.on_event("startup")
def startup() -> None:
    from services import init_firebase
    init_firebase()


@app.get("/health")
def health() -> dict[str, Any]:
    return {"ok": True, "engine": engine.available, "maxEngineMs": engine.max_ms}


@app.post("/bestmove")
async def bestmove(body: BestMoveRequest, user: dict[str, Any] = Depends(current_user)):
    try:
        return await run_in_threadpool(
            engine.bestmove, body.fen, body.movetimeMs, body.skill, body.uciElo, body.depth
        )
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    except RuntimeError as exc:
        raise HTTPException(503, str(exc)) from exc


@app.post("/analyse")
async def analyse(body: AnalyseRequest, user: dict[str, Any] = Depends(current_user)):
    try:
        return await run_in_threadpool(
            engine.analyse, body.fen, body.movetimeMs, body.multipv, body.depth, body.skill, body.uciElo
        )
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    except RuntimeError as exc:
        raise HTTPException(503, str(exc)) from exc


@app.post("/validate")
async def validate(body: ValidateRequest, user: dict[str, Any] = Depends(current_user)):
    verdict = await run_in_threadpool(
        validate_game, body.fen, body.moves, body.claimedResult, body.drawAgreed
    )
    if not verdict.get("ok"):
        raise HTTPException(422, verdict)
    return verdict


@app.post("/games/move")
async def game_move(body: MoveRequest, user: dict[str, Any] = Depends(current_user)):
    uid = _need_user(user)
    try:
        return await run_in_threadpool(apply_move, body.gameId, uid, body.uci, body.finishReason, body.result)
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@app.post("/games/action")
async def game_action(body: ActionRequest, user: dict[str, Any] = Depends(current_user)):
    uid = _need_user(user)
    try:
        return await run_in_threadpool(apply_action, body.gameId, uid, body.kind, body.reason)
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@app.post("/games/result")
async def game_result(body: ResultRequest, user: dict[str, Any] = Depends(current_user)):
    uid = _need_user(user)
    try:
        game = await run_in_threadpool(verify_finished_game, body.gameId, uid)
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc

    verdict = await run_in_threadpool(
        validate_game,
        "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
        game["moves"], game["result"],
    )
    reason = game.get("reason")
    if not verdict.get("result_verified") and reason not in {"resignation", "timeout", "agreement"}:
        raise HTTPException(422, {"reason": "unverified-result", "detail": verdict})

    rating = {"applied": False, "reason": "not-rated"}
    if body.rated and not game.get("tid") and reason not in {"aborted"}:
        rating = await run_in_threadpool(apply_result, body.gameId, game["white"], game["black"], game["result"])
    if body.tournamentId or game.get("tid"):
        await run_in_threadpool(
            write_tournament_result,
            body.tournamentId or game["tid"], body.gameId,
            game["white"], game["black"], game["result"],
        )
    return {"verified": True, "result": game["result"], "rating": rating}


@app.post("/tournaments/{tid}/pair")
async def tournament_pair(tid: str, body: PairRequest, user: dict[str, Any] = Depends(current_user)):
    _need_user(user)
    try:
        return await run_in_threadpool(
            pair_round, tid, body.roundNo, body.format, body.minutes, body.incSec,
            body.players, body.history, body.totalRounds,
        )
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@app.get("/tournaments/{tid}/standings")
async def tournament_standings_route(tid: str, user: dict[str, Any] = Depends(current_user)):
    return await run_in_threadpool(tournament_standings, tid)


@app.post("/tournaments/{tid}/finish")
async def tournament_finish(tid: str, user: dict[str, Any] = Depends(current_user)):
    _need_user(user)
    return await run_in_threadpool(finish_tournament, tid)


@app.post("/matchmaking/join")
async def match_join(body: MatchRequest, user: dict[str, Any] = Depends(current_user)):
    uid = _need_user(user)
    return await run_in_threadpool(matchmaker.join, uid, body.rating, body.timeControl, body.tolerance, body.timeout)


@app.post("/matchmaking/leave")
async def match_leave(body: MatchRequest, user: dict[str, Any] = Depends(current_user)):
    uid = _need_user(user)
    await run_in_threadpool(matchmaker.leave, uid, body.timeControl)
    return {"ok": True}


@app.get("/puzzles/daily")
async def puzzle_daily(user: dict[str, Any] = Depends(current_user)):
    return daily_puzzle()


@app.post("/notify")
async def notify(body: NotifyRequest, user: dict[str, Any] = Depends(current_user)):
    _need_user(user)
    try:
        return await run_in_threadpool(send_push, body.token, body.title, body.body)
    except Exception as exc:
        raise HTTPException(502, f"Push failed: {exc}") from exc


if __name__ == "__main__":
    # Wispbyte's Python egg starts the file with `python app.py`; without this
    # guard uvicorn is never started and the process exits 0 immediately.
    import uvicorn

    uvicorn.run(app, host="0.0.0.0", port=int(os.environ.get("PORT", "8000")))
