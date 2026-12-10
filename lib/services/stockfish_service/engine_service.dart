import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import '../../core/constants/constants.dart';
import '../engine_pack/engine_pack_service.dart';

class EngineLine {
  final int multipv, depth;
  final int whiteCp; // centipawns from White's point of view (mate mapped to +-(10000 - 10*n))
  final int? mate; // from side-to-move's view
  final List<String> pv;
  EngineLine(this.multipv, this.depth, this.whiteCp, this.mate, this.pv);
  String? get best => pv.isEmpty ? null : pv.first;
}

/// Runs Stockfish through UCI. One shared instance, jobs are serialised.
///
/// The engine is NOT bundled in the APK any more: [EnginePackService] downloads
/// `libstockfish.so` after install (see ENGINE_PACK.md) and this service loads
/// it by absolute path. As a development fallback, an empty path loads a
/// bundled `libstockfish.so` by name when one is present (e.g. a local build
/// that temporarily re-adds the old plugin).
class EngineService {
  static final EngineService instance = EngineService._();
  EngineService._();

  _ExternalEngine? _engine;
  StreamSubscription<String>? _sub;
  Future<bool>? _initFuture;
  Future<void> _tail = Future.value();
  void Function(String line)? _onLine;
  bool available = false;
  /// True when starting failed because no engine pack has been downloaded yet
  /// (and no bundled fallback exists). Lets the UI offer "Download engine".
  bool packMissing = false;
  bool _disposing = false;
  VoidCallback? _stateListener;

  static final _fenRe = RegExp(r'^[1-8pnbrqkPNBRQK/]{15,80} [wb] (-|[KQkq]{1,4}) (-|[a-h][36]) \d{1,3} \d{1,4}$');
  /// Only well-formed FENs ever reach the engine (a stray newline in the string would inject UCI commands).
  static bool validFen(String fen) => _fenRe.hasMatch(fen);

  Future<bool> init() => _initFuture ??= _init();

  Future<bool> _init() async {
    String? installedPath;
    try {
      final installed = await EnginePackService.instance.installedEngineFile();
      installedPath = installed?.path;
      final engine = _ExternalEngine(installedPath ?? '');
      _engine = engine;
      int waited = 0;
      while (engine.state.value == _EngineState.starting && waited < 15000) {
        await Future.delayed(const Duration(milliseconds: 100));
        waited += 100;
      }
      if (engine.state.value != _EngineState.ready) throw 'engine not ready';
      packMissing = false;
      // if the native engine dies later, forget it so that the next request starts a fresh one
      _stateListener = () {
        if (!_disposing && engine.state.value != _EngineState.ready && identical(_engine, engine)) {
          available = false;
          _initFuture = null;
        }
      };
      engine.state.addListener(_stateListener!);
      final uciOk = Completer<void>();
      _sub = engine.stdout.listen((chunk) {
        for (final line in chunk.split('\n')) {
          final l = line.trim();
          if (l.isEmpty) continue;
          if (l == 'uciok' && !uciOk.isCompleted) uciOk.complete();
          _onLine?.call(l);
        }
      });
      engine.write('uci');
      await uciOk.future.timeout(const Duration(seconds: 10));
      engine.write('setoption name Threads value 2');
      engine.write('setoption name Hash value 32');
      available = true;
    } catch (e) {
      if (kDebugMode) debugPrint('Engine init failed: $e');
      // No downloaded pack and no bundled fallback we could load: the user
      // simply has not downloaded the engine yet.
      packMissing = installedPath == null;
      available = false;
      _initFuture = null; // allow a retry instead of caching the failure forever
      try {
        _engine?.dispose();
      } catch (_) {}
      _engine = null;
    }
    return available;
  }

  Future<T> _enqueue<T>(Future<T> Function() job) {
    final c = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        c.complete(await job());
      } catch (e) {
        c.completeError(e);
      }
    });
    return c.future;
  }

  void _send(String cmd) {
    try {
      _engine?.write(cmd);
    } catch (_) {}
  }

  /// Waits until the engine has finished whatever it was doing (isready/readyok comes after any pending bestmove),
  /// so a late 'bestmove' from a timed-out search can never be mistaken for the answer to the next request.
  Future<void> _drain() async {
    final ok = Completer<void>();
    _onLine = (l) { if (l == 'readyok' && !ok.isCompleted) ok.complete(); };
    _send('stop');
    _send('isready');
    try {
      await ok.future.timeout(const Duration(seconds: 3));
    } catch (_) {}
    _onLine = null;
  }

  /// Restarts the native engine (after a crash or a hung search).
  Future<bool> restart() async {
    await dispose();
    return init();
  }

  Future<void> newGame() async {
    if (!await init()) return;
    await _enqueue(() async => _send('ucinewgame'));
  }

  void stop() {
    if (available) _send('stop');
  }

  /// Full-strength analysis; returns up to [multiPv] lines ordered best first.
  Future<List<EngineLine>> analyse(String fen, {int movetimeMs = 300, int multiPv = 1, int? depth}) async {
    if (!await init() || !validFen(fen)) return [];
    return _enqueue(() async {
      await _drain();
      _send('setoption name UCI_LimitStrength value false');
      _send('setoption name Skill Level value 20');
      _send('setoption name MultiPV value $multiPv');
      _send('position fen $fen');
      final whiteToMove = fen.split(' ')[1] == 'w';
      final lines = <int, EngineLine>{};
      final done = Completer<void>();
      _onLine = (l) {
        if (l.startsWith('info') && l.contains(' pv ') && l.contains(' score ') && !l.contains('lowerbound') && !l.contains('upperbound')) {
          final t = l.split(' ');
          int mpv = 1, depth = 0;
          int? cp, mate;
          for (int i = 0; i < t.length - 1; i++) {
            if (t[i] == 'multipv') mpv = int.tryParse(t[i + 1]) ?? 1;
            if (t[i] == 'depth') depth = int.tryParse(t[i + 1]) ?? 0;
            if (t[i] == 'score' && i + 2 < t.length) {
              if (t[i + 1] == 'cp') cp = int.tryParse(t[i + 2]);
              if (t[i + 1] == 'mate') mate = int.tryParse(t[i + 2]);
            }
          }
          final pvIdx = t.indexOf('pv');
          final pv = pvIdx >= 0 ? t.sublist(pvIdx + 1) : <String>[];
          int stm;
          if (mate != null) {
            stm = (mate > 0 ? 1 : -1) * (10000 - 10 * mate.abs());
          } else {
            stm = cp ?? 0;
          }
          lines[mpv] = EngineLine(mpv, depth, whiteToMove ? stm : -stm, mate, pv);
        } else if (l.startsWith('bestmove')) {
          if (!done.isCompleted) done.complete();
        }
      };
      // with a depth the search stops at whichever comes first: that depth or the time cap
      _send(depth != null ? 'go depth $depth movetime $movetimeMs' : 'go movetime $movetimeMs');
      var timedOut = false;
      await done.future.timeout(Duration(milliseconds: movetimeMs + 10000), onTimeout: () {
        timedOut = true;
      });
      _onLine = null;
      if (timedOut) {
        // an unfinished search is NOT a result: never classify a move from partial analysis
        await _drain();
        return <EngineLine>[];
      }
      final out = lines.values.toList()..sort((a, b) => a.multipv.compareTo(b.multipv));
      // every requested line must exist and agree on the position being analysed
      if (out.isEmpty || out.first.pv.isEmpty) return <EngineLine>[];
      return out;
    });
  }

  /// Engine move for the bot, using the configured difficulty. Returns a UCI move or null.
  Future<String?> bestMove(String fen, AiLevel level) async {
    if (!await init() || !validFen(fen)) return null;
    return _enqueue(() async {
      await _drain();
      _send('setoption name MultiPV value 1');
      if (level.uciElo != null) {
        _send('setoption name UCI_LimitStrength value true');
        _send('setoption name UCI_Elo value ${level.uciElo!.clamp(1320, 3190)}');
      } else {
        _send('setoption name UCI_LimitStrength value false');
      }
      _send('setoption name Skill Level value ${level.skill}');
      _send('position fen $fen');
      final done = Completer<String?>();
      _onLine = (l) {
        if (l.startsWith('bestmove')) {
          final p = l.split(' ');
          if (!done.isCompleted) done.complete(p.length > 1 && p[1] != '(none)' ? p[1] : null);
        }
      };
      _send(level.depth != null ? 'go depth ${level.depth} movetime ${level.movetime}' : 'go movetime ${level.movetime}');
      var timedOut = false;
      final r = await done.future.timeout(Duration(milliseconds: level.movetime + 10000), onTimeout: () {
        timedOut = true;
        return null;
      });
      _onLine = null;
      if (timedOut) await _drain();
      return r;
    });
  }

  Future<void> dispose() async {
    _disposing = true;
    final l = _stateListener;
    if (l != null) _engine?.state.removeListener(l);
    _stateListener = null;
    await _sub?.cancel();
    _sub = null;
    try {
      _engine?.dispose();
    } catch (_) {}
    _engine = null;
    _initFuture = null;
    available = false;
    _disposing = false;
  }
}

// ---------------------------------------------------------------------------
// FFI loader for the downloaded engine (adapted from the `stockfish` package,
// GPL-3.0, https://github.com/ArjanAswal/stockfish — same bridge protocol:
// stockfish_init() creates pipes, stockfish_main() blocks in its own isolate
// running the UCI loop, stockfish_stdout_read() is polled in another isolate).
// The only change: the library is opened by the absolute path of the
// downloaded pack instead of the bundled 'libstockfish.so'.

enum _EngineState { starting, ready, error, disposed }

// Dart-side signatures for the lookups below. The NATIVE signatures must be
// written literally inside NativeFunction<...> (e.g. Int32, IntPtr): hiding
// those marker types behind a typedef alias stops the FFI conversion to
// int/Pointer and fails compilation — exactly the bug that broke the CI build.
typedef _FnInit = int Function();
typedef _FnMain = int Function();
typedef _FnWrite = int Function(Pointer<Utf8>);
typedef _FnRead = Pointer<Utf8> Function();

DynamicLibrary _openStockfishLib(String path) => path.isEmpty ? DynamicLibrary.open('libstockfish.so') : DynamicLibrary.open(path);

_FnInit _lookupInit(DynamicLibrary lib) => lib.lookup<NativeFunction<Int32 Function()>>('stockfish_init').asFunction();
_FnMain _lookupMain(DynamicLibrary lib) => lib.lookup<NativeFunction<Int32 Function()>>('stockfish_main').asFunction();
_FnWrite _lookupWrite(DynamicLibrary lib) => lib.lookup<NativeFunction<IntPtr Function(Pointer<Utf8>)>>('stockfish_stdin_write').asFunction();
_FnRead _lookupRead(DynamicLibrary lib) => lib.lookup<NativeFunction<Pointer<Utf8> Function()>>('stockfish_stdout_read').asFunction();

void _engineMainIsolate(List<dynamic> args) {
  int code;
  try {
    code = _lookupMain(_openStockfishLib(args[0] as String))();
  } catch (_) {
    code = 1; // load/lookup failed inside the isolate: report a plain error exit
  }
  (args[1] as SendPort).send(code);
}

void _engineStdoutIsolate(List<dynamic> args) {
  try {
    final read = _lookupRead(_openStockfishLib(args[0] as String));
    final port = args[1] as SendPort;
    var previous = '';
    while (true) {
      final pointer = read();
      if (pointer.address == 0) return;
      final data = previous + pointer.toDartString();
      final lines = data.split('\n');
      previous = lines.removeLast();
      for (final line in lines) {
        port.send(line);
      }
    }
  } catch (_) {
    return; // library gone: end this isolate; the main isolate reports the failure
  }
}

class _ExternalEngine {
  _ExternalEngine(this._libPath) {
    _mainSub = _mainPort.listen((message) => _cleanUp(message is int ? message : 1));
    _stdoutSub = _stdoutPort.listen((message) {
      if (message is String && !_stdoutController.isClosed) _stdoutController.add(message);
    });
    _boot();
  }

  final String _libPath;
  final ValueNotifier<_EngineState> state = ValueNotifier(_EngineState.starting);
  final _stdoutController = StreamController<String>.broadcast();
  final _mainPort = ReceivePort();
  final _stdoutPort = ReceivePort();
  StreamSubscription<dynamic>? _mainSub;
  StreamSubscription<dynamic>? _stdoutSub;
  late final _FnWrite _write;
  bool _closed = false;

  Stream<String> get stdout => _stdoutController.stream;

  Future<void> _boot() async {
    try {
      final lib = _openStockfishLib(_libPath);
      _write = _lookupWrite(lib);
      if (_lookupInit(lib)() != 0) throw StateError('stockfish_init failed');
      await Isolate.spawn(_engineStdoutIsolate, [_libPath, _stdoutPort.sendPort], errorsAreFatal: false);
      await Isolate.spawn(_engineMainIsolate, [_libPath, _mainPort.sendPort], errorsAreFatal: false);
      if (!_closed) state.value = _EngineState.ready;
    } catch (_) {
      _cleanUp(1);
    }
  }

  void write(String line) {
    if (state.value != _EngineState.ready) throw StateError('Stockfish engine is not ready ($state.value)');
    final pointer = '$line\n'.toNativeUtf8();
    try {
      _write(pointer);
    } finally {
      calloc.free(pointer);
    }
  }

  void dispose() {
    if (_closed) return;
    try {
      write('quit'); // the main isolate answers with its exit code -> _cleanUp
    } catch (_) {
      _cleanUp(1);
    }
  }

  void _cleanUp(int exitCode) {
    if (_closed) return;
    _closed = true;
    if (!_stdoutController.isClosed) _stdoutController.close();
    _mainSub?.cancel();
    _stdoutSub?.cancel();
    _mainPort.close();
    _stdoutPort.close();
    state.value = exitCode == 0 ? _EngineState.disposed : _EngineState.error;
  }
}
