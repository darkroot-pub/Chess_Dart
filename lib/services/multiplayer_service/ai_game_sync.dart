import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../models/models.dart';

/// A finished game of a player against the computer, as stored in the database (admin view).
class AiGameItem {
  final String id, uid, white, black, result, reason;
  final String? startFen;
  final List<String> moves;
  final int finishedAt, userColor;
  const AiGameItem({
    required this.id, required this.uid, required this.white, required this.black, required this.result,
    required this.reason, required this.moves, required this.finishedAt, required this.userColor, this.startFen,
  });
}

/// Saves every finished game against the computer to the Realtime Database (`aiGames/`), so the admin can see all of
/// them in "All matches" and film them. Players can only create their own record; the admin can read and delete.
class AiGameSync {
  static final AiGameSync instance = AiGameSync._();
  AiGameSync._();

  static String _key(String uid, String id) => '${uid}_$id'.replaceAll(RegExp(r'[.#$\[\]/]'), '_');

  /// Best effort: never throws, never blocks the game. Does nothing when signed out or already uploaded.
  Future<void> upload(GameRecord r) async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null || r.mode != 'ai' || r.ucis.isEmpty || r.result.isEmpty) return;
      final prefs = await SharedPreferences.getInstance();
      final flag = 'ai_synced_${r.id}';
      if (prefs.getBool(flag) == true) return;
      final human = r.userColor == 0 ? r.white : r.black;
      final opponent = r.userColor == 0 ? r.black : r.white;
      final moves = r.ucis.join(' ');
      if (moves.length >= 9000) return;
      await FirebaseDatabase.instance.ref('aiGames/${_key(user.uid, r.id)}').set({
        'uid': user.uid,
        'name': human.length > 55 ? human.substring(0, 55) : human,
        'opponent': opponent.length > 55 ? opponent.substring(0, 55) : opponent,
        'color': r.userColor,
        'result': r.result,
        'reason': r.reason.length > 23 ? r.reason.substring(0, 23) : r.reason,
        'moves': moves,
        if (r.startFen.isNotEmpty && r.startFen.length < 100) 'startFen': r.startFen,
        'ratingDelta': r.ratingDelta,
        'finishedAt': ServerValue.timestamp,
      });
      await prefs.setBool(flag, true);
    } catch (e) {
      debugPrint('AiGameSync.upload: $e');
    }
  }

  /// Uploads older games that were played before this feature (or while offline). Called once per app start.
  Future<void> syncPending(List<GameRecord> history) async {
    var done = 0;
    for (final r in history) {
      if (r.mode != 'ai') continue;
      await upload(r);
      if (++done >= 60) break;
    }
  }

  /// Admin: newest games against the computer.
  Future<List<AiGameItem>> adminList({int limit = 150}) async {
    final snap = await FirebaseDatabase.instance.ref('aiGames').orderByChild('finishedAt').limitToLast(limit).get();
    final out = <AiGameItem>[];
    for (final c in snap.children) {
      final v = c.value;
      if (v is! Map) continue;
      final color = (v['color'] as num?)?.toInt() ?? 0;
      final name = '${v['name'] ?? 'Player'}', opp = '${v['opponent'] ?? 'Dark Chess AI'}';
      final moves = '${v['moves'] ?? ''}'.split(' ').where((e) => e.isNotEmpty).toList();
      out.add(AiGameItem(
        id: c.key ?? '', uid: '${v['uid'] ?? ''}', white: color == 0 ? name : opp, black: color == 0 ? opp : name,
        result: '${v['result'] ?? ''}', reason: '${v['reason'] ?? ''}', moves: moves,
        finishedAt: (v['finishedAt'] as num?)?.toInt() ?? 0, userColor: color, startFen: v['startFen'] as String?,
      ));
    }
    out.sort((a, b) => b.finishedAt.compareTo(a.finishedAt));
    return out;
  }

  Future<void> adminDelete(String id) => FirebaseDatabase.instance.ref('aiGames/$id').remove();
}
