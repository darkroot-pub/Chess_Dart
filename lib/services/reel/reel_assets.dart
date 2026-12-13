import 'dart:ui' as ui;
import 'package:flutter/services.dart';

/// The image assets the templates use (generated cinematic scenes, textures, the app emblem), decoded once.
class ReelAssets {
  static const _files = {
    'sceneA': 'assets/reel/intro_a.jpg',
    'sceneB': 'assets/reel/intro_b.jpg',
    'sceneC': 'assets/reel/intro_c.jpg',
    'concrete': 'assets/reel/concrete.jpg',
    'marble': 'assets/reel/marble_dark.jpg',
    'grain': 'assets/reel/grain.png',
    'dust': 'assets/reel/dust.png',
    'leak': 'assets/reel/leak.png',
    'emblem': 'assets/images/app_icon.png',
  };

  final Map<String, ui.Image> _img = {};
  ui.Image? operator [](String key) => _img[key];
  bool get ready => _img.length == _files.length;

  Future<void> load() async {
    if (ready) return;
    for (final e in _files.entries) {
      if (_img.containsKey(e.key)) continue;
      try {
        final data = await rootBundle.load(e.value);
        final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
        final frame = await codec.getNextFrame();
        _img[e.key] = frame.image;
      } catch (_) {
        // a missing asset only removes that decoration
      }
    }
  }
}
