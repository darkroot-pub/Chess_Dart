import 'dart:typed_data';
import 'package:flutter/services.dart';

class PickedFile {
  final String path, name;
  const PickedFile(this.path, this.name);
}

/// Files from the phone for the Reel Studio: the system picker, music decoding and video frames (all native).
class ReelDevice {
  static const MethodChannel _ch = MethodChannel('darkchess/reel');

  /// [kind] is 'audio', 'image' or 'video'. An empty list means the picker was closed without choosing.
  static Future<List<PickedFile>> pick(String kind, {bool multiple = false}) async {
    final r = await _ch.invokeMethod<List<dynamic>>('pickFile', {'kind': kind, 'multiple': multiple});
    return [
      for (final e in (r ?? const []))
        if (e is Map) PickedFile('${e['path']}', '${e['name']}'),
    ];
  }

  static Future<double> audioSeconds(String path) async {
    final r = await _ch.invokeMethod<Map<dynamic, dynamic>>('audioInfo', {'path': path});
    final v = r?['seconds'];
    return v is num ? v.toDouble() : 0;
  }

  /// 16-bit mono PCM at 44.1 kHz, [seconds] long, starting [start] seconds into the song (zero padded at its end).
  static Future<Uint8List> decodeAudio(String path, double start, double seconds) async {
    final r = await _ch.invokeMethod<Uint8List>('decodeAudio', {'path': path, 'start': start, 'seconds': seconds});
    return r ?? Uint8List(0);
  }

  static Future<List<Uint8List>> videoFrames(String path, {int count = 3}) async {
    final r = await _ch.invokeMethod<List<dynamic>>('videoFrames', {'path': path, 'count': count});
    return [for (final e in (r ?? const [])) if (e is Uint8List) e];
  }
}
