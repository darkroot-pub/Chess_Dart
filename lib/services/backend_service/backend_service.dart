import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/constants/constants.dart';

/// Thin client for the Python backend. Every state-changing call carries the
/// signed-in user's Firebase ID token, so the server - not the phone - decides
/// whether a move, clock, result, pairing or rating is valid.
class BackendService {
  static final BackendService instance = BackendService._();
  BackendService._();

  bool get configured => BackendConfig.configured;

  Future<Map<String, String>> _headers() async {
    final h = <String, String>{'Content-Type': 'application/json'};
    try {
      final token = await FirebaseAuth.instance.currentUser?.getIdToken(false);
      if (token != null) h['Authorization'] = 'Bearer $token';
    } catch (_) {}
    if (BackendConfig.appKey.isNotEmpty) h['X-DarkChess-App-Key'] = BackendConfig.appKey;
    return h;
  }

  Future<Map<String, dynamic>> _call(String method, String path, [Map<String, dynamic>? body]) async {
    if (!BackendConfig.configured) throw StateError('Backend not configured');
    final uri = Uri.parse('${BackendConfig.baseUrl}$path');
    final r = method == 'GET'
        ? await http.get(uri, headers: await _headers()).timeout(const Duration(seconds: 20))
        : await http.post(uri, headers: await _headers(), body: jsonEncode(body ?? const {}))
            .timeout(const Duration(seconds: 20));
    final decoded = r.body.isEmpty ? <String, dynamic>{} : jsonDecode(r.body);
    if (r.statusCode >= 400) {
      final msg = decoded is Map ? (decoded['detail'] ?? decoded['reason'] ?? r.body) : r.body;
      throw StateError('Backend ${r.statusCode}: $msg');
    }
    return Map<String, dynamic>.from(decoded as Map);
  }

  Future<Map<String, dynamic>> move(String gameId, String uci, {String? finishReason, String? result}) =>
      _call('POST', '/games/move', {
        'gameId': gameId, 'uci': uci,
        if (finishReason != null) 'finishReason': finishReason,
        if (result != null) 'result': result,
      });

  Future<Map<String, dynamic>> action(String gameId, String kind, {String reason = ''}) =>
      _call('POST', '/games/action', {'gameId': gameId, 'kind': kind, 'reason': reason});

  Future<Map<String, dynamic>> finishGame(String gameId, {bool rated = true, String? tournamentId}) =>
      _call('POST', '/games/result', {
        'gameId': gameId, 'rated': rated,
        if (tournamentId != null) 'tournamentId': tournamentId,
      });

  Future<Map<String, dynamic>> pair(
    String tid, int roundNo, String format, int minutes, int incSec,
    List<Map<String, dynamic>> players, List<Map<String, dynamic>> history, int totalRounds,
  ) => _call('POST', '/tournaments/$tid/pair', {
    'roundNo': roundNo, 'format': format, 'minutes': minutes, 'incSec': incSec,
    'totalRounds': totalRounds, 'players': players, 'history': history,
  });

  Future<Map<String, dynamic>> finishTournament(String tid) => _call('POST', '/tournaments/$tid/finish');

  Future<Map<String, dynamic>> standings(String tid) => _call('GET', '/tournaments/$tid/standings');

  Future<Map<String, dynamic>> matchJoin(int rating, String timeControl, {int tolerance = 100, int timeout = 45}) =>
      _call('POST', '/matchmaking/join', {
        'rating': rating, 'timeControl': timeControl, 'tolerance': tolerance, 'timeout': timeout,
      });

  Future<Map<String, dynamic>> matchLeave(String timeControl) =>
      _call('POST', '/matchmaking/leave', {'timeControl': timeControl});

  Future<Map<String, dynamic>> dailyPuzzle() => _call('GET', '/puzzles/daily');

  /// Best-effort: online features degrade to the local path when the backend is unavailable.
  static Future<T?> soft<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      if (kDebugMode) debugPrint('Backend call skipped: $e');
      return null;
    }
  }
}
