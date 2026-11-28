import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/constants/constants.dart';

class EngineLine {
  final int multipv, depth;
  final int whiteCp; // centipawns from White's point of view (mate mapped to +-(10000 - 10*n))
  final int? mate; // from side-to-move's view
  final List<String> pv;
  EngineLine(this.multipv, this.depth, this.whiteCp, this.mate, this.pv);
  String? get best => pv.isEmpty ? null : pv.first;
}

/// The engine now lives on the Python backend. The app keeps the old UCI-shaped
/// API so screens and analysis jobs do not change; every call is a small HTTPS
/// request. No native engine binary is bundled into the APK any more.
class EngineService {
  static final EngineService instance = EngineService._();
  EngineService._();

  bool available = false;
  Future<bool>? _initFuture;
  Future<void> _tail = Future.value();

  static final _fenRe = RegExp(r'^[1-8pnbrqkPNBRQK/]{15,80} [wb] (-|[KQkq]{1,4}) (-|[a-h][36]) \d{1,3} \d{1,4}$');
  /// Only well-formed FENs ever leave the app (no UCI injection into the backend).
  static bool validFen(String fen) => _fenRe.hasMatch(fen);

  Future<bool> init() => _initFuture ??= _probe();

  Future<bool> _probe() async {
    available = BackendConfig.configured;
    if (!available && kDebugMode) debugPrint('Engine backend URL is not configured.');
    return available;
  }

  Future<Map<String, String>> _headers() async {
    final h = <String, String>{'Content-Type': 'application/json'};
    try {
      final token = await FirebaseAuth.instance.currentUser?.getIdToken(false);
      if (token != null) h['Authorization'] = 'Bearer $token';
    } catch (_) {/* offline engine access uses the app key */}
    if (BackendConfig.appKey.isNotEmpty) h['X-DarkChess-App-Key'] = BackendConfig.appKey;
    return h;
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

  Future<http.Response> _post(String path, Map<String, dynamic> body) async {
    if (!BackendConfig.configured) throw StateError('Backend not configured');
    final uri = Uri.parse('${BackendConfig.baseUrl}$path');
    return http.post(uri, headers: await _headers(), body: jsonEncode(body)).timeout(const Duration(seconds: 20));
  }

  Future<bool> restart() async {
    await dispose();
    return init();
  }

  Future<void> newGame() async {}
  void stop() {}

  /// Full-strength analysis; returns up to [multiPv] lines ordered best first.
  Future<List<EngineLine>> analyse(String fen, {int movetimeMs = 300, int multiPv = 1, int? depth}) async {
    if (!await init() || !validFen(fen)) return [];
    return _enqueue(() async {
      try {
        final r = await _post('/analyse', <String, dynamic>{
          'fen': fen,
          'movetimeMs': movetimeMs.clamp(10, 3000),
          'multipv': multiPv.clamp(1, 5),
          if (depth != null) 'depth': depth.clamp(1, 30),
          'skill': 20,
        });
        if (r.statusCode != 200) return <EngineLine>[];
        final data = jsonDecode(r.body) as Map<String, dynamic>;
        final lines = (data['lines'] as List? ?? const [])
            .map((e) {
              final m = Map<String, dynamic>.from(e as Map);
              return EngineLine(
                (m['multipv'] as num?)?.toInt() ?? 1,
                (m['depth'] as num?)?.toInt() ?? 0,
                (m['whiteCp'] as num?)?.toInt() ?? 0,
                (m['mate'] as num?)?.toInt(),
                List<String>.from(m['pv'] as List? ?? const []),
              );
            })
            .toList();
        lines.sort((a, b) => a.multipv.compareTo(b.multipv));
        return lines;
      } catch (e) {
        if (kDebugMode) debugPrint('Remote analysis failed: $e');
        return <EngineLine>[];
      }
    });
  }

  /// Engine move for the bot, using the configured difficulty. Returns a UCI move or null.
  Future<String?> bestMove(String fen, AiLevel level) async {
    if (!await init() || !validFen(fen)) return null;
    return _enqueue(() async {
      try {
        final body = <String, dynamic>{
          'fen': fen,
          'movetimeMs': level.movetime.clamp(10, 3000),
          'skill': level.skill,
        };
        if (level.uciElo != null) body['uciElo'] = level.uciElo;
        if (level.depth != null) body['depth'] = level.depth;
        final r = await _post('/bestmove', body);
        if (r.statusCode != 200) return null;
        final move = (jsonDecode(r.body) as Map<String, dynamic>)['move'] as String?;
        return (move == null || move == '(none)') ? null : move;
      } catch (e) {
        if (kDebugMode) debugPrint('Remote engine move failed: $e');
        return null;
      }
    });
  }

  Future<void> dispose() async {
    available = false;
    _initFuture = null;
  }
}
