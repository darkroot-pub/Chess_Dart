import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/constants/constants.dart';
import '../../core/theme/app_theme.dart';
import '../../models/models.dart';
import '../../providers/app_state.dart';
import '../../services/audio_service.dart';
import '../../services/chess_service/chess_game.dart';
import '../../services/multiplayer_service/challenge_service.dart';
import '../../services/multiplayer_service/firebase_service.dart';
import '../../services/multiplayer_service/game_service.dart';
import '../../services/multiplayer_service/realtime_service.dart';
import '../../services/stockfish_service/engine_service.dart';
import '../../services/tournament_service/tournament_service.dart';
import '../../widgets/cards/common.dart';
import '../../widgets/chessboard/chess_board.dart';
import '../review/review_screen.dart';
import '../settings/settings_screen.dart';
import '../../widgets/chessboard/move_review_viewer.dart';

/// Live online game on the Realtime Database (`games/{id}`).
///
/// * Moves are written straight to the database; the SDK shows them instantly and rolls them back if the
///   security rules reject them (wrong turn, malformed move, inflated clock...).
/// * Chess legality cannot be expressed in rules, so every client replays the game and, when the opponent plays an
///   illegal move, raises a dispute flag (the game is then not rated).
/// * Spectators (e.g. from a tournament page) open the same screen read-only.
class OnlineGameScreen extends StatefulWidget {
  final String gameId;

  /// Set for the creator of a private room, to show the code and clean it up.
  final String? roomCode;
  const OnlineGameScreen({super.key, required this.gameId, this.roomCode});
  @override
  State<OnlineGameScreen> createState() => _OnlineGameScreenState();
}

class _OnlineGameScreenState extends State<OnlineGameScreen> {
  final fb = FirebaseService.instance;
  final gs = GameService.instance;
  final rt = RealtimeService.instance;
  late String gid = widget.gameId;
  OnlineGame? game;
  final Map<String, Map<String, dynamic>> profs = {};
  StreamSubscription<OnlineGame?>? _sub;
  StreamSubscription<bool>? _connSub;
  Timer? _tick, _waitTimer;
  bool connected = true, busy = false, flipped = false;
  int? selected;
  Set<int> targets = {};
  String? error, notice;
  List<int>? premove; // queued pre-move [from, to], played automatically when the opponent has moved
  List<int>? _hintArrow; // admin-only live hint arrow
  String? _hintText; // admin-only live hint/analysis result line

  void _openReview() {
    final app = context.read<AppState>();
    final san = cg.sanList.take(moves.length).toList();
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => _ReviewMovesScreen(
        title: 'All moves · ${san.length} plies',
        startFen: ChessGame.startFen,
        ucis: List<String>.of(moves),
        sans: san,
        pieceSet: app.settings.pieceSet,
        theme: app.boardTheme,
        flipped: flipped,
      ),
    ));
  }
  bool _finishedSeen = false, _sawLive = false, _recorded = false, _cleaned = false, _flagged = false, _resultShown = false;
  bool _indexed = false, _reportedAfterResume = false;
  int _seenResumes = 0;
  int _serverN = -1, _verifiedN = -1;
  DateTime _lastTimeoutTry = DateTime.fromMillisecondsSinceEpoch(0);
  String? _ratingText, _disputeText;
  GameRecord? _rec;
  final _scroll = ScrollController();

  // replayed position (full history => SAN list + captured pieces)
  ChessGame? _g;
  String _gKey = '';
  int _pieces = 32;

  String get uid => fb.uid ?? '';
  bool get spectator => game != null && !game!.waiting && !game!.isPlayer(uid);
  int get myColor => game != null && game!.white == uid ? kWhite : kBlack;
  String get status => game?.status ?? 'waiting';
  List<String> get moves => game?.moves ?? const [];
  String? get opponentId => game?.opponentOf(uid);

  ChessGame _replay(List<String> ucis) {
    final g = ChessGame.fromFen(ChessGame.startFen);
    for (final u in ucis) {
      final mv = g.findUci(u);
      if (mv == null) break;
      g.play(mv);
    }
    return g;
  }

  ChessGame get cg {
    final key = moves.join(',');
    if (_g == null || key != _gKey) {
      _g = _replay(moves);
      _gKey = key;
    }
    return _g!;
  }

  // --- Admin-only live-match assistance (developer account; see FirebaseService.isAdmin) ---

  String get _engineMissingText => EngineService.instance.packMissing ? 'Engine not downloaded — Settings ▸ Offline engine' : 'Engine not ready';

  Future<void> _adminHint() async {
    if (!fb.isAdmin || game == null || !game!.active || spectator) return;
    final startN = game!.n;
    setState(() => _hintText = 'Thinking…');
    final lines = await EngineService.instance.analyse(cg.fen, movetimeMs: 500);
    if (!mounted) return;
    if (game == null || game!.n != startN) {
      setState(() {
        _hintArrow = null;
        _hintText = 'Position changed — tap Hint again';
      });
      return;
    }
    final best = lines.isEmpty ? null : lines.first.best;
    final m = best == null ? null : cg.findUci(best);
    setState(() {
      if (m == null) {
        _hintArrow = null;
        _hintText = _engineMissingText;
      } else {
        _hintArrow = [m.from, m.to];
        _hintText = 'Hint: try ${cg.san(m)}';
      }
    });
  }

  Future<void> _adminAnalyse() async {
    if (!fb.isAdmin || game == null || !game!.active || spectator) return;
    final startN = game!.n;
    setState(() => _hintText = 'Analysing…');
    final lines = await EngineService.instance.analyse(cg.fen, movetimeMs: 700, multiPv: 2);
    if (!mounted) return;
    if (game == null || game!.n != startN) {
      setState(() {
        _hintArrow = null;
        _hintText = 'Position changed — tap Analyse again';
      });
      return;
    }
    final b = lines.isEmpty ? null : lines.first;
    final m = b?.best == null ? null : cg.findUci(b!.best!);
    setState(() {
      if (b == null || m == null) {
        _hintArrow = null;
        _hintText = _engineMissingText;
      } else {
        _hintArrow = [m.from, m.to];
        final ev = b.mate != null ? 'mate in ${b.mate!.abs()}' : '${b.whiteCp >= 0 ? '+' : ''}${(b.whiteCp / 100).toStringAsFixed(2)}';
        var text = 'Best ${cg.san(m)} ($ev)';
        if (lines.length > 1 && lines[1].best != null) {
          final m2 = cg.findUci(lines[1].best!);
          if (m2 != null) text += ' • Alt ${cg.san(m2)}';
        }
        _hintText = text;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    GameService.viewing.add(gid);
    _subscribe();
    _connSub = rt.connection.listen((c) { if (mounted) setState(() => connected = c); }, onError: (_) {});
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) { if (mounted) { setState(() {}); _checkTimeout(); } });
    _waitTimer = Timer.periodic(const Duration(seconds: 3), (_) => _waitTick());
  }

  void _subscribe() {
    _sub?.cancel();
    _sub = gs.watch(gid).listen((g) {
      if (!mounted) return;
      if (g == null) {
        setState(() => error = 'Game not found.');
      } else {
        _apply(g);
      }
    }, onError: (e) {
      if (mounted) setState(() => error = FirebaseService.friendly(e));
    });
  }

  @override
  void dispose() {
    GameService.viewing.remove(gid);
    _tick?.cancel();
    _waitTimer?.cancel();
    _sub?.cancel();
    _connSub?.cancel();
    _scroll.dispose();
    final g = game;
    if (g != null && g.waiting && g.creator == uid) gs.cancelWaiting(g, roomCode: widget.roomCode); // left before anyone joined
    super.dispose();
  }

  /// While a quick-match game is waiting: keep it visible in the queue and look for a partner.
  Future<void> _waitTick() async {
    final g = game;
    if (g == null || !g.waiting || g.creator != uid || widget.roomCode != null || busy) return;
    busy = true;
    try {
      final other = await gs.waitingTick(g);
      if (other != null && mounted) {
        gid = other;
        game = null;
        _serverN = -1;
        _verifiedN = -1;
        _subscribe();
      }
    } catch (_) {}
    busy = false;
  }

  void _apply(OnlineGame g) {
    final first = game == null;
    final grew = _serverN >= 0 && g.n > _serverN;
    final reverted = _serverN >= 0 && g.n < _serverN;
    setState(() {
      game = g;
      if (reverted) error = 'That move was rejected.';
      if (grew) {
        _hintArrow = null;
        _hintText = null;
      }
    });
    if (first) {
      flipped = !spectator && myColor == kBlack;
      _pieces = cg.board.where((p) => p != 0).length;
    }
    if (g.active) _sawLive = true;
    _serverN = g.n;
    if (grew) _moveSound();
    if (selected != null && !myTurn && !_canPremove) { selected = null; targets = {}; }
    if (g.over) premove = null;
    if (grew) _tryPremove();
    _scrollMoves();
    _verifyOpponent(g);
    if (!_cleaned && g.creator == uid && !g.waiting) {
      _cleaned = true;
      gs.leaveQueue(g);
      if (widget.roomCode != null) gs.closeRoom(widget.roomCode!);
    }
    if (g.finished && !_finishedSeen) {
      _finishedSeen = true;
      AudioService.instance.play('end');
    }
    if (g.isPlayer(uid) && !g.waiting && !_indexed) {
      _indexed = true;
      gs.indexGame(g); // so the game shows up under "Your games" for rejoining
    }
    if (g.active && g.resumes != _seenResumes) {
      // the game was continued after a timeout: let it be timed, finished and reported again
      _seenResumes = g.resumes;
      _recorded = false;
      _finishedSeen = false;
      _flagged = false;
      _resultShown = false;
      _reportedAfterResume = false;
    }
    _loadProfiles(g);
    _maybeRecord(g);
  }

  final Map<String, int> _profTries = {};

  Future<void> _loadProfiles(OnlineGame g) async {
    for (final id in [g.white, g.black ?? '']) {
      if (id.isEmpty || profs.containsKey(id)) continue;
      profs[id] = {}; // reserve: avoid duplicate fetches
      try {
        final p = await fb.profile(id);
        if (!mounted) return;
        // a missing profile must not block saving the game forever: use a default name instead
        setState(() => profs[id] = p ?? {'username': id == g.white ? 'White' : 'Black'});
        if (game != null) _maybeRecord(game!);
      } catch (_) {
        profs.remove(id);
        // retry a few times (offline / slow network), then save the game with default names
        final n = _profTries[id] = (_profTries[id] ?? 0) + 1;
        if (n >= 3) {
          if (mounted) {
            setState(() => profs[id] = {'username': id == g.white ? 'White' : 'Black'});
            if (game != null) _maybeRecord(game!);
          }
        } else {
          Future<void>.delayed(const Duration(seconds: 3), () {
            if (mounted && game != null) _loadProfiles(game!);
          });
        }
      }
    }
  }

  /// Replays the game; if the OPPONENT's move is illegal the game is flagged as disputed.
  void _verifyOpponent(OnlineGame g) {
    if (g.n == _verifiedN) return;
    _verifiedN = g.n;
    final v = ChessGame.fromFen(ChessGame.startFen);
    for (var i = 0; i < g.moves.length; i++) {
      final mv = v.findUci(g.moves[i]);
      if (mv == null) {
        final offender = i.isEven ? kWhite : kBlack;
        if (g.isPlayer(uid) && offender != myColor && !_flagged && g.flagReason == null) {
          _flagged = true;
          gs.flag(gid, 'Illegal move ${g.moves[i]} at ply ${i + 1}').catchError((_) {});
        }
        _disputeText = 'Your opponent played an illegal move. The game is disputed and will not be rated.';
        return;
      }
      v.play(mv);
    }
    // a claimed end must match the position
    if (g.finished && g.reason != null && const ['checkmate', 'stalemate', 'insufficient', 'repetition', 'fifty'].contains(g.reason)) {
      final r = v.result;
      final claimed = g.result == '1-0' ? GameResult.whiteWins : (g.result == '0-1' ? GameResult.blackWins : GameResult.draw);
      if (r != claimed) _disputeText = 'The recorded result does not match the position. The game is disputed and will not be rated.';
    }
  }

  bool get _disputed => _disputeText != null || game?.flagReason != null;

  /// Once per finished game: history entry, rating (casual games excluded), and the tournament result.
  void _maybeRecord(OnlineGame g) {
    if (g.resumes > 0) {
      // a game continued after a timeout was already recorded and rated once: only its tournament result counts again
      if (g.finished && g.result != null && g.isPlayer(uid) && !_reportedAfterResume) {
        _reportedAfterResume = true;
        _ratingText = 'Continued game: no extra rating change';
        if (g.tid != null && !_disputed) TournamentService.instance.reportFromGame(g).catchError((_) {});
      }
      return;
    }
    if (_recorded || !g.finished || g.result == null || !g.isPlayer(uid) || g.moves.isEmpty) return;
    final wp = profs[g.white], bp = profs[g.black ?? ''];
    if (wp == null || bp == null || wp.isEmpty || bp.isEmpty) return; // profiles still loading
    _recorded = true;
    final app = context.read<AppState>();
    final wn = '${wp['username'] ?? 'White'}', bn = '${bp['username'] ?? 'Black'}';
    final chess = _replay(g.moves);
    final r = g.result!;
    final reasonTxt = GameService.reasonText(g.reason);
    final opp = g.white == uid ? bp : wp;
    final rated = g.tid == null && !_disputed;
    final before = app.stats.rating;
    _rec = app.recordGame(
      id: g.id,
      white: wn, black: bn, result: r, reason: reasonTxt, mode: 'online',
      pgn: chess.pgn(white: wn, black: bn, resultStr: r, event: g.tid != null ? 'DarkChess tournament ${g.tid}' : 'DarkChess online game'),
      startFen: ChessGame.startFen, userColor: myColor, ucis: g.moves,
      opponentRating: rated ? ((opp['rating'] as num?)?.toInt() ?? 1200) : null,
    );
    if (rated) {
      // the record may already have been stored (and rated) by the background recorder: use its own rating change
      final d = _rec!.ratingDelta;
      final b = app.stats.rating - d;
      _ratingText = 'Rating $b → ${app.stats.rating} (${d >= 0 ? '+' : ''}$d)';
    } else if (g.tid != null) {
      _ratingText = 'Tournament game: casual, no rating change';
    }
    if (g.tid != null && !_disputed) TournamentService.instance.reportFromGame(g).catchError((_) {});
    if (_sawLive && mounted) _onFinished();
  }

  void _moveSound() {
    final g = cg;
    final count = g.board.where((p) => p != 0).length;
    final cap = count < _pieces;
    _pieces = count;
    AudioService.instance.play(g.inCheck ? 'check' : (cap ? 'capture' : 'move'));
    AudioService.instance.haptic();
  }

  void _scrollMoves() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Future<void> _onFinished() async {
    if (_resultShown || !mounted) return;
    _resultShown = true;
    await showDialog<void>(context: context, builder: (d) => AlertDialog(
      backgroundColor: C.surface,
      title: Text(_resultTitle(), textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w900)),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(GameService.reasonText(game?.reason), style: const TextStyle(color: C.text2)),
        if (_ratingText != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_ratingText!, style: const TextStyle(fontWeight: FontWeight.w700), textAlign: TextAlign.center)),
        if (_disputed) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_disputeText ?? 'This game was flagged as disputed and is not rated.', style: const TextStyle(color: C.error), textAlign: TextAlign.center)),
      ]),
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Close')),
        if (game?.tid == null && opponentId != null) FilledButton(onPressed: () { Navigator.pop(d); _rematch(); }, child: const Text('Rematch')),
      ],
    ));
  }

  String _resultTitle() {
    final r = game?.result;
    if (r == '1/2-1/2') return 'Draw';
    if (spectator) return r ?? '';
    final whiteWon = r == '1-0';
    return (whiteWon == (myColor == kWhite)) ? 'You won! 🎉' : 'You lost';
  }

  Future<void> _rematch() async {
    final o = opponentId, g = game;
    if (o == null || g == null) return;
    try {
      await ChallengeService.instance.send(o, g.minutes, g.incMs ~/ 1000);
      if (mounted) snack(context, 'Rematch request sent');
    } catch (e) {
      if (mounted) snack(context, FirebaseService.friendly(e));
    }
  }

  /// Remaining time of [color] in ms, using the Firebase server clock.
  int _remaining(int color) {
    final g = game!;
    var ms = color == kWhite ? g.wMs : g.bMs;
    if (g.active && g.n >= 1 && g.turn == (color == kWhite ? 'w' : 'b')) {
      ms -= max(0, rt.serverNow - g.lastMoveAt);
    }
    return ms;
  }

  void _checkTimeout() {
    final g = game;
    if (g == null || !g.active || g.n < 1 || spectator || !g.isPlayer(uid)) return;
    final turnColor = g.turn == 'w' ? kWhite : kBlack;
    if (_remaining(turnColor) > -700) return;
    final now = DateTime.now();
    if (now.difference(_lastTimeoutTry).inSeconds < 3) return;
    _lastTimeoutTry = now;
    gs.claimTimeout(g).catchError((_) {}); // the rules re-check the clock; a wrong claim is simply rejected
  }

  Future<void> _act(Future<void> Function() f, {String? ok}) async {
    setState(() { busy = true; error = null; notice = null; });
    try {
      await f();
      if (ok != null) notice = ok;
    } catch (e) {
      error = FirebaseService.friendly(e);
    }
    if (mounted) setState(() => busy = false);
    _tryPremove();
  }

  bool get myTurn => game != null && game!.active && !spectator && cg.turn == myColor;

  bool get _canPremove => game != null && !spectator && context.read<AppState>().settings.premoves && status == 'active' && cg.turn != myColor;

  void _premoveTap(int sq) {
    if (!_canPremove) return;
    final g = cg;
    if (selected != null && targets.contains(sq)) {
      _setPremove(selected!, sq);
      return;
    }
    final p = g.board[sq];
    if (p != 0 && pieceColor(p) == myColor) {
      selected = sq;
      targets = g.withTurn(myColor).legalMovesFrom(sq).map((m) => m.to).toSet();
      premove = null;
    } else {
      selected = null;
      targets = {};
      premove = null;
    }
    setState(() {});
  }

  void _setPremove(int from, int to) {
    if (!cg.withTurn(myColor).legalMovesFrom(from).any((m) => m.to == to)) {
      setState(() { selected = null; targets = {}; });
      return;
    }
    AudioService.instance.haptic();
    setState(() { premove = [from, to]; selected = null; targets = {}; });
  }

  void _tryPremove() {
    final pm = premove;
    if (pm == null || !mounted || !myTurn) return;
    premove = null;
    final g = cg;
    if (g.findMove(pm[0], pm[1]) == null) { setState(() {}); return; }
    _move(g, pm[0], pm[1], quiet: true);
  }

  void _tap(int sq) {
    if (spectator) return;
    if (!myTurn) { _premoveTap(sq); return; }
    final g = cg;
    if (selected != null && targets.contains(sq)) {
      _move(g, selected!, sq);
      return;
    }
    final p = g.board[sq];
    if (p != 0 && pieceColor(p) == myColor) {
      selected = sq;
      targets = g.legalMovesFrom(sq).map((m) => m.to).toSet();
      AudioService.instance.haptic();
    } else {
      selected = null;
      targets = {};
    }
    setState(() {});
  }

  Future<void> _move(ChessGame g, int from, int to, {bool quiet = false}) async {
    int promo = kQ;
    if (!quiet && g.needsPromotion(from, to) && !context.read<AppState>().settings.autoQueen) {
      final set = context.read<AppState>().settings.pieceSet;
      final c = await showDialog<int>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('Promote to'),
          content: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [for (final t in [kQ, kR, kB, kN]) InkWell(onTap: () => Navigator.pop(d, t), child: PieceImage(makePiece(t, myColor), set, 48))]),
        ),
      );
      if (c == null) return;
      promo = c;
    }
    final m = g.findMove(from, to, promo: promo);
    selected = null;
    targets = {};
    final cur = game;
    if (m == null || cur == null) { setState(() {}); return; }
    // does this move end the game? Then it is sent together with the result (the rules check reason vs result).
    final after = _replay([...cur.moves, m.uci]);
    String? reason, result;
    if (after.result != GameResult.ongoing) {
      reason = after.isCheckmate ? 'checkmate' : after.isStalemate ? 'stalemate' : after.insufficientMaterial ? 'insufficient' : after.threefold ? 'repetition' : 'fifty';
      result = after.result == GameResult.whiteWins ? '1-0' : (after.result == GameResult.blackWins ? '0-1' : '1/2-1/2');
    }
    // The SDK applies the write locally at once (instant feedback) and reverts it if the rules reject it.
    _act(() => gs.makeMove(cur, m.uci, finishReason: reason, result: result));
  }

  Future<void> _confirm(String title, String msg, Future<void> Function() action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: Text(msg),
        actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Yes'))],
      ),
    );
    if (ok == true) _act(action);
  }

  Widget _movesCard(ChessGame g) {
    final san = g.sanList;
    if (san.isEmpty) {
      return Center(child: Text(status == 'active' ? 'Game started. White to move.' : '', style: const TextStyle(color: C.text2)));
    }
    return Container(
      width: double.infinity,
      decoration: cardDeco(),
      padding: const EdgeInsets.all(10),
      child: SingleChildScrollView(
        controller: _scroll,
        child: Wrap(spacing: 10, runSpacing: 6, children: [
          for (int i = 0; i < san.length; i++)
            RichText(text: TextSpan(style: const TextStyle(color: C.text, fontSize: 14), children: [
              if (i % 2 == 0) TextSpan(text: '${i ~/ 2 + 1}. ', style: const TextStyle(color: C.text2)),
              TextSpan(text: san[i], style: TextStyle(fontWeight: i == san.length - 1 ? FontWeight.w900 : FontWeight.w600, color: i == san.length - 1 ? C.primary : C.text)),
            ])),
        ]),
      ),
    );
  }

  /// A game that ended on the clock can be played on if the opponent agrees.
  Widget _resumeBox(OnlineGame g) {
    final oppName = '${profs[opponentId ?? '']?['username'] ?? 'your opponent'}';
    Widget frame(List<Widget> kids) => Container(
          width: double.infinity,
          margin: const EdgeInsets.only(top: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: C.primary.withAlpha(18), borderRadius: BorderRadius.circular(14), border: Border.all(color: C.primary.withAlpha(70))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: kids),
        );
    Future<void> guarded(Future<void> Function() f) => _act(() async {
          final why = await TournamentService.instance.resumeBlocker(g);
          if (why != null) throw why;
          await f();
        });
    if (g.resumeBy == null) {
      if (!g.canBeResumed) {
        return const Padding(padding: EdgeInsets.only(top: 10), child: Text('This game was already continued 3 times.', style: TextStyle(color: C.text2)));
      }
      return frame([
        const Text('The time ran out. Want to play this game to the end?', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text('$oppName gets a request. If they accept, the game goes on from this exact position and both clocks get at least half of the starting time back.', style: const TextStyle(color: C.text2, fontSize: 12.5)),
        const SizedBox(height: 8),
        FilledButton.icon(onPressed: busy ? null : () => guarded(() => gs.requestResume(g)), icon: const Icon(Icons.restart_alt), label: Text('Ask $oppName to continue')),
      ]);
    }
    if (g.resumeBy == uid) {
      return frame([
        Text('Waiting for $oppName to accept…', style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        const Text('They see the request when they open the game or the Online tab.', style: TextStyle(color: C.text2, fontSize: 12.5)),
        TextButton(onPressed: busy ? null : () => _act(() => gs.clearResume(g)), child: const Text('Cancel the request')),
      ]);
    }
    return frame([
      Text('$oppName asks to continue this game', style: const TextStyle(fontWeight: FontWeight.w800)),
      const SizedBox(height: 4),
      const Text('It goes on from this position. Both clocks get at least half of the starting time back, and the result of the timeout is cancelled.', style: TextStyle(color: C.text2, fontSize: 12.5)),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(child: OutlinedButton(onPressed: busy ? null : () => _act(() => gs.clearResume(g)), child: const Text('Decline'))),
        const SizedBox(width: 10),
        Expanded(
          child: FilledButton(
            onPressed: busy ? null : () => guarded(() async {
                  await gs.acceptResume(g);
                  await TournamentService.instance.clearResultAfterResume(g);
                }),
            child: const Text('Accept'),
          ),
        ),
      ]),
    ]);
  }

  Widget _resultCard() => Container(
        width: double.infinity,
        decoration: cardDeco(),
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(_resultTitle(), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900)),
          const SizedBox(height: 4),
          Text('${game!.result ?? ''} · ${GameService.reasonText(game!.reason)}', style: const TextStyle(color: C.text2)),
          if (_ratingText != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_ratingText!, style: const TextStyle(fontWeight: FontWeight.w700), textAlign: TextAlign.center)),
          if (_disputed) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_disputeText ?? 'Disputed: not rated.', style: const TextStyle(color: C.error), textAlign: TextAlign.center)),
          if (game!.endedOnTime && game!.isPlayer(uid)) _resumeBox(game!),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: OutlinedButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Back'))),
            if (_rec != null) ...[
              const SizedBox(width: 10),
              Expanded(child: OutlinedButton(onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ReviewScreen(record: _rec!))), child: const Text('Review'))),
            ],
            if (game!.tid == null && opponentId != null) ...[
              const SizedBox(width: 10),
              Expanded(child: ElevatedButton(style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(46)), onPressed: _rematch, child: const Text('Rematch'))),
            ],
          ]),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final s = app.settings;
    final gm = game;
    if (gm == null) {
      return Scaffold(appBar: AppBar(), body: Center(child: error != null ? Text(error!, style: const TextStyle(color: C.error)) : const CircularProgressIndicator()));
    }
    final g = cg;
    final topColor = flipped ? kWhite : kBlack, botColor = 1 - topColor;
    String idOf(int color) => color == kWhite ? gm.white : (gm.black ?? '');
    String nameOf(int color) {
      final id = idOf(color);
      if (id.isEmpty) return gm.waiting && color == (flipped ? kBlack : kWhite) ? 'You' : 'Waiting…';
      return '${profs[id]?['username'] ?? '…'}';
    }
    String ratingOf(int color) {
      final r = profs[idOf(color)]?['rating'];
      return r == null ? '' : '($r)';
    }
    final turnColor = g.turn;
    PlayerBar bar(int color) => PlayerBar(
          name: nameOf(color), sub: ratingOf(color), clockMs: _remaining(color), avatarUrl: profs[idOf(color)]?['avatarUrl'] as String?,
          active: status == 'active' && turnColor == color && moves.isNotEmpty,
          captured: g.capturedBy(color), pieceSet: s.pieceSet,
        );
    int? lf, lt;
    if (moves.isNotEmpty) {
      lf = sqFromName(moves.last.substring(0, 2));
      lt = sqFromName(moves.last.substring(2, 4));
    }
    final waiting = gm.waiting;
    final finished = gm.over;
    final player = gm.isPlayer(uid);
    final drawOfferFromOpp = gm.drawOfferBy != null && gm.drawOfferBy != uid && gm.active && player;
    final drawSent = gm.drawOfferBy == uid && gm.active;
    final statusLine = error ??
        notice ??
        (_disputed ? 'Disputed game' : drawSent ? 'Draw offer sent' : finished ? '${gm.result ?? gm.status} · ${GameService.reasonText(gm.reason)}' : !connected ? 'Reconnecting…' : waiting ? '' : spectator ? (g.turn == kWhite ? 'White to move' : 'Black to move') : (g.turn == myColor ? 'Your move' : "Opponent's move"));
    final messenger = ScaffoldMessenger.of(context);
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && gm.active && gm.isPlayer(uid)) {
          messenger.showSnackBar(const SnackBar(duration: Duration(seconds: 5), content: Text('The game goes on and your clock keeps running. Come back any time from Online › Your games.')));
        }
      },
      child: Scaffold(
      appBar: AppBar(
        title: Text(waiting ? 'Waiting for opponent' : (spectator ? 'Watching' : (gm.tid != null ? 'Tournament game' : 'Online Game'))),
        actions: [
          IconButton(icon: const Icon(Icons.settings_outlined), onPressed: () => showSheet(context, const SettingsPanel())),
          Padding(padding: const EdgeInsets.only(right: 12), child: Icon(connected ? Icons.wifi : Icons.wifi_off, color: connected ? C.success : C.error, size: 20)),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(children: [
            bar(topColor),
            Stack(children: [
              ChessBoardView(
                pieces: g.board,
                pieceSet: s.pieceSet,
                theme: app.boardTheme,
                flipped: flipped,
                coords: s.coords,
                animate: s.animateMoves,
                highlightLast: s.highlightLast,
                selected: selected,
                targets: s.showLegal ? targets : const {},
                lastFrom: lf,
                lastTo: lt,
                checkSq: g.inCheck ? g.kingSquare(g.turn) : null,
                premove: premove,
                arrow: _hintArrow,
                canDrag: (sq) => !spectator && (myTurn || _canPremove) && g.board[sq] != 0 && pieceColor(g.board[sq]) == myColor,
                onTap: _tap,
                onDrop: (f, t) {
                  if (f == t || spectator) return;
                  if (myTurn) { if (g.legalMovesFrom(f).any((m) => m.to == t)) _move(g, f, t); } else if (_canPremove) { _setPremove(f, t); }
                },
              ),
              if (waiting)
                Positioned.fill(
                  child: Container(
                    color: const Color(0xCCFFFFFF),
                    alignment: Alignment.center,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 12),
                      Text(widget.roomCode != null ? 'Waiting for your friend…' : 'Searching for an opponent…', style: const TextStyle(fontWeight: FontWeight.w700)),
                      if (widget.roomCode != null) ...[
                        const SizedBox(height: 10),
                        const Text('Room code', style: TextStyle(color: C.text2)),
                        InkWell(
                          onTap: () { Clipboard.setData(ClipboardData(text: widget.roomCode!)); snack(context, 'Code copied'); },
                          child: Text(widget.roomCode!, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w900, letterSpacing: 4, color: C.primary)),
                        ),
                      ],
                      TextButton(onPressed: () async { await gs.cancelWaiting(gm, roomCode: widget.roomCode); if (context.mounted) Navigator.pop(context); }, child: const Text('Cancel')),
                    ]),
                  ),
                ),
            ]),
            bar(botColor),
            SizedBox(
              height: 30,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  statusLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: (error != null || _disputed) ? C.error : (myTurn ? C.primary : C.text2), fontWeight: FontWeight.w700),
                ),
              ),
            ),
            if (_hintText != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(_hintText!, style: const TextStyle(color: C.primary, fontWeight: FontWeight.w800, fontSize: 13)),
                ),
              ),
            if (drawOfferFromOpp)
              AppCard(
                padding: const EdgeInsets.all(8),
                child: Row(children: [
                  const Expanded(child: Text('Opponent offers a draw', style: TextStyle(fontWeight: FontWeight.w700))),
                  TextButton(onPressed: () => _act(() => gs.declineDraw(gm)), child: const Text('Decline')),
                  FilledButton(onPressed: () => _act(() => gs.acceptDraw(gm)), child: const Text('Accept')),
                ]),
              ),
            Expanded(child: Padding(padding: const EdgeInsets.only(bottom: 8), child: finished ? _resultCard() : _movesCard(g))),
            Container(
              decoration: cardDeco(),
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                  TextButton.icon(
                    onPressed: gm.active && player ? () => _confirm(gm.n < 2 ? 'Abort game?' : 'Resign?', gm.n < 2 ? 'No result and no rating change.' : 'You will lose this game.', () => gm.n < 2 ? gs.abort(gm) : gs.resign(gm)) : null,
                    icon: const Icon(Icons.flag_outlined),
                    label: Text(gm.n < 2 ? 'Abort' : 'Resign'),
                  ),
                  TextButton.icon(onPressed: gm.active && player && !drawSent && gm.n >= 2 ? () => _confirm('Offer a draw?', 'Your opponent can accept or decline.', () => gs.offerDraw(gm)) : null, icon: const Icon(Icons.handshake_outlined), label: const Text('Draw')),
                  TextButton.icon(onPressed: () => setState(() => flipped = !flipped), icon: const Icon(Icons.swap_vert), label: const Text('Flip')),
                ]),
                if (gm.n > 0)
              Row(children: [
                Expanded(child: TextButton.icon(onPressed: _openReview, icon: const Icon(Icons.history), label: const Text('Review moves'))),
              ]),
            if (gm.endedOnTime && player)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Timed out? Use "Ask to continue" below to resume from this position.', style: TextStyle(color: C.text2, fontSize: 12), textAlign: TextAlign.center),
              ),
                if (fb.isAdmin && gm.active && player && s.showAdminHints)
                  Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                    TextButton.icon(onPressed: _adminHint, icon: const Icon(Icons.lightbulb_outline, color: C.primary), label: const Text('Admin Hint')),
                    TextButton.icon(onPressed: _adminAnalyse, icon: const Icon(Icons.analytics_outlined, color: C.primary), label: const Text('Analyse')),
                  ]),
              ]),
            ),
            const SizedBox(height: 8),
          ]),
        ),
      ),
      ),
    );
  }
}

/// Chess.com-style move history for one match: rewind the real board, browse
/// every move. Used for live and finished games; anyone can open it.
class _ReviewMovesScreen extends StatelessWidget {
  final String title;
  final String startFen;
  final List<String> ucis;
  final List<String> sans;
  final String pieceSet;
  final BoardTheme theme;
  final bool flipped;
  const _ReviewMovesScreen({
    required this.title,
    required this.startFen,
    required this.ucis,
    required this.sans,
    required this.pieceSet,
    required this.theme,
    this.flipped = false,
  });

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Review moves')),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(title, textAlign: TextAlign.center, style: const TextStyle(color: C.text2, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              MoveReviewViewer(
                startFen: startFen,
                ucis: ucis,
                sans: sans,
                pieceSet: pieceSet,
                theme: theme,
                flipped: flipped,
              ),
            ]),
          ),
        ),
      );
}
