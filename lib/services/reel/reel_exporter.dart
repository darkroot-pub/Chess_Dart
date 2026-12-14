import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'music_synth.dart';
import 'reel_assets.dart';
import 'reel_device.dart';
import 'reel_models.dart';
import 'reel_painter.dart';
import 'reel_timeline.dart';

class ReelExportResult {
  /// content:// address in Movies/DarkChess (Android 10+), or a plain file path on older phones.
  final String location;
  final String fileName;
  final bool inGallery;
  const ReelExportResult(this.location, this.fileName, this.inGallery);
}

class ReelCancelled implements Exception {
  @override
  String toString() => 'Export cancelled';
}

/// Renders the reel frame by frame and hands the frames to the native encoder (MediaCodec H.264 + AAC, no ffmpeg).
class ReelExporter {
  static const MethodChannel _ch = MethodChannel('darkchess/reel');

  bool _cancel = false;
  void cancel() => _cancel = true;

  /// [width] x [height] must be even (1080x1920 or 720x1280). [progress] gets a 0..1 value and a short status line.
  Future<ReelExportResult> render({
    required ReelTimeline tl,
    required ReelSource src,
    required ReelOptions o,
    required PieceAtlas atlas,
    required ReelAssets assets,
    int width = 720,
    int height = 1280,
    int fps = 30,
    required void Function(double value, String status) progress,
  }) async {
    _cancel = false;
    final dir = await getTemporaryDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final videoPath = '${dir.path}/reel_$stamp.video.mp4';
    final audioPath = '${dir.path}/reel_$stamp.audio.m4a';
    final outPath = '${dir.path}/reel_$stamp.mp4';
    final total = tl.total;
    final frames = (total * fps).ceil();
    final painter = ReelPainter(tl: tl, src: src, o: o, atlas: atlas, assets: assets);
    final size = ui.Size(width.toDouble(), height.toDouble());

    try {
      progress(0, 'Making the music...');
      Uint8List? custom;
      if (o.customMusicPath != null) {
        progress(0, 'Reading your music...');
        custom = await ReelDevice.decodeAudio(o.customMusicPath!, o.customMusicStart, total);
      }
      final pcm = await MusicSynth.render(o.music, total, tl.movesStart, tl.sfx, o.sfx, custom, o.sfxLevel);

      progress(0.02, 'Starting the encoder...');
      final bitrate = width >= 1000 ? 9000000 : 5000000;
      await _ch.invokeMethod('videoStart', {'path': videoPath, 'width': width, 'height': height, 'fps': fps, 'bitrate': bitrate});

      for (var i = 0; i < frames; i++) {
        if (_cancel) throw ReelCancelled();
        final rec = ui.PictureRecorder();
        final canvas = ui.Canvas(rec);
        painter.paintAt(canvas, size, i / fps);
        final pic = rec.endRecording();
        final img = await pic.toImage(width, height);
        final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        img.dispose();
        pic.dispose();
        await _ch.invokeMethod('videoFrame', {'rgba': data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes)});
        if (i % 3 == 0) progress(0.03 + 0.8 * i / frames, 'Rendering frame ${i + 1} of $frames');
      }
      await _ch.invokeMethod('videoFinish');

      progress(0.85, 'Encoding the music...');
      await _ch.invokeMethod('audioEncode', {'path': audioPath, 'pcm': pcm, 'sampleRate': kReelSampleRate});
      progress(0.9, 'Putting video and music together...');
      await _ch.invokeMethod('mux', {'video': videoPath, 'audio': audioPath, 'out': outPath});

      progress(0.96, 'Saving to your gallery...');
      final name = 'DarkChess_${src.white}_vs_${src.black}_$stamp.mp4'.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
      final saved = await _ch.invokeMethod<String>('saveToGallery', {'path': outPath, 'name': name});
      progress(1, 'Done');
      final inGallery = saved != null && saved.startsWith('content://');
      return ReelExportResult(saved ?? outPath, name, inGallery);
    } on PlatformException catch (e) {
      throw 'Video export failed: ${e.message ?? e.code}';
    } catch (e) {
      try {
        await _ch.invokeMethod('videoAbort');
      } catch (_) {}
      rethrow;
    } finally {
      for (final p in [videoPath, audioPath]) {
        try {
          File(p).deleteSync();
        } catch (_) {}
      }
    }
  }

  static Future<void> share(String contentUri) => _ch.invokeMethod('share', {'uri': contentUri});

  /// Writes 16-bit mono PCM as a WAV file so the preview can play it with the audio player.
  static Future<String> writeWav(Uint8List pcm, {int sampleRate = kReelSampleRate}) async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/reel_preview.wav');
    final h = ByteData(44);
    void s(int o, String t) {
      for (var i = 0; i < t.length; i++) {
        h.setUint8(o + i, t.codeUnitAt(i));
      }
    }
    s(0, 'RIFF');
    h.setUint32(4, 36 + pcm.length, Endian.little);
    s(8, 'WAVE');
    s(12, 'fmt ');
    h.setUint32(16, 16, Endian.little);
    h.setUint16(20, 1, Endian.little);
    h.setUint16(22, 1, Endian.little);
    h.setUint32(24, sampleRate, Endian.little);
    h.setUint32(28, sampleRate * 2, Endian.little);
    h.setUint16(32, 2, Endian.little);
    h.setUint16(34, 16, Endian.little);
    s(36, 'data');
    h.setUint32(40, pcm.length, Endian.little);
    final b = BytesBuilder(copy: false)..add(h.buffer.asUint8List())..add(pcm);
    await f.writeAsBytes(b.takeBytes(), flush: true);
    return f.path;
  }
}
