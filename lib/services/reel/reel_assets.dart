import 'dart:typed_data';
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
  final Map<String, ui.Image> _builtIn = {};
  ui.Image? operator [](String key) => _img[key];
  bool get ready => _img.length >= _files.length;

  /// True while the intro shows pictures chosen from the phone instead of the built-in scenes.
  bool customScenes = false, customEmblem = false;

  Future<ui.Image> _decode(Uint8List bytes, {int maxWidth = 1080}) async {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: maxWidth);
    return (await codec.getNextFrame()).image;
  }

  /// One to three pictures (or frames of a video) for the three intro shots; fewer than three are reused.
  Future<void> setCustomScenes(List<Uint8List> pictures) async {
    if (pictures.isEmpty) return;
    for (final k in const ['sceneA', 'sceneB', 'sceneC']) {
      if (!_builtIn.containsKey(k) && _img[k] != null) _builtIn[k] = _img[k]!;
    }
    final decoded = <ui.Image>[for (final b in pictures.take(3)) await _decode(b)];
    const keys = ['sceneA', 'sceneB', 'sceneC'];
    for (var i = 0; i < 3; i++) {
      final old = _img[keys[i]];
      _img[keys[i]] = decoded[i % decoded.length];
      if (old != null && !_builtIn.containsValue(old) && !decoded.contains(old)) old.dispose();
    }
    customScenes = true;
  }

  void resetScenes() {
    for (final k in const ['sceneA', 'sceneB', 'sceneC']) {
      final b = _builtIn[k];
      if (b != null) _img[k] = b;
    }
    customScenes = false;
  }

  Future<void> setCustomEmblem(Uint8List picture) async {
    if (!_builtIn.containsKey('emblem') && _img['emblem'] != null) _builtIn['emblem'] = _img['emblem']!;
    _img['emblem'] = await _decode(picture, maxWidth: 512);
    customEmblem = true;
  }

  void resetEmblem() {
    final b = _builtIn['emblem'];
    if (b != null) _img['emblem'] = b;
    customEmblem = false;
  }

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
