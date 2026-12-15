import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/theme/app_theme.dart';
import '../../services/chess_service/chess_game.dart';
import '../../services/reel/music_synth.dart';
import '../../services/reel/reel_assets.dart';
import '../../services/reel/reel_device.dart';
import '../../services/reel/reel_exporter.dart';
import '../../services/reel/reel_models.dart';
import '../../services/reel/reel_painter.dart';
import '../../services/reel/reel_timeline.dart';
import '../../services/stockfish_service/analysis_service.dart';

/// Admin only. Turns a finished game into a vertical (9:16) video for Shorts / Reels / TikTok:
/// cinematic intro, animated board, engine review labels, beat-synced music and an MP4 saved to Movies/DarkChess.
class ReelStudioScreen extends StatefulWidget {
  final ReelSource source;
  const ReelStudioScreen({super.key, required this.source});
  @override
  State<ReelStudioScreen> createState() => _ReelStudioScreenState();
}

class _ReelStudioScreenState extends State<ReelStudioScreen> with SingleTickerProviderStateMixin {
  static const _bundledMusicAsset = 'assets/reel/intro_music.mp3';
  static const _bundledIntroVideoAsset = 'assets/reel/intro_video.mp4';

  late ReelSource src;
  late final ReelOptions o;
  late ReelTimeline tl;
  late final AnimationController ctrl;
  final atlas = PieceAtlas();
  final assets = ReelAssets();
  final player = AudioPlayer();
  final title = TextEditingController(), handle = TextEditingController(), hook = TextEditingController();
  final Map<String, ui.Image> thumbs = {};

  bool defaultsBusy = false;
  int _musicGen = 0;
  // Bump when assets/reel/intro_music.mp3 or intro_video.mp4 change: the copies / frames cached on the phone use it.
  static const _assetRev = 1;
  bool atlasReady = false, musicBusy = false, playing = false, exporting = false, analysing = false, cancelAnalysis = false;
  bool usingBundledMusic = false, usingBundledIntro = false;
  static const _kPrefMusicMode = 'music_mode'; // bundled | custom | template
  static const _kPrefMusicPath = 'music_path';
  static const _kPrefMusicName = 'music_name';
  static const _kPrefMusicStart = 'music_start';
  static const _kPrefMusicBpm = 'music_bpm';
  static const _kPrefIntroMode = 'intro_mode'; // bundled | custom_video | custom_images | builtin
  static const _kPrefIntroPath = 'intro_path';
  static const _kPrefIntroPaths = 'intro_paths'; // json list for images
  String? wavPath, _wavKey, error, status;
  double progress = 0, analysisProgress = 0;
  int quality = 0; // 0 = 720p (fast), 1 = 1080p
  ReelExporter? _exporter;
  ReelExportResult? done;

  @override
  void initState() {
    super.initState();
    src = widget.source;
    o = ReelOptions.forTemplate(kReelTemplates.first);
    _applyTemplateDefaults();
    title.text = o.title;
    handle.text = o.handle;
    tl = ReelTimeline.build(src, o);
    ctrl = AnimationController(vsync: this, duration: Duration(milliseconds: (tl.total * 1000).round()));
    ctrl.addStatusListener((s) {
      if (s == AnimationStatus.completed && mounted) {
        player.stop();
        setState(() => playing = false);
      }
    });
    _loadVisuals();
  }

  @override
  void dispose() {
    cancelAnalysis = true;
    ctrl.dispose();
    player.dispose();
    title.dispose();
    handle.dispose();
    hook.dispose();
    for (final i in thumbs.values) {
      i.dispose();
    }
    super.dispose();
  }

  void _applyTemplateDefaults() {
    o.captions = o.template.style != ReelStyle.review;
  }

  Future<SharedPreferences> get _prefs async => SharedPreferences.getInstance();

  Future<void> _saveReelPrefs() async {
    final p = await _prefs;
    final musicMode = usingBundledMusic ? 'bundled' : (o.customMusicPath != null ? 'custom' : 'template');
    await p.setString(_kPrefMusicMode, musicMode);
    if (o.customMusicPath != null && !usingBundledMusic) {
      await p.setString(_kPrefMusicPath, o.customMusicPath!);
      await p.setString(_kPrefMusicName, o.customMusicName ?? '');
      await p.setDouble(_kPrefMusicStart, o.customMusicStart);
      await p.setDouble(_kPrefMusicBpm, o.customBpm);
    } else {
      await p.remove(_kPrefMusicPath);
      await p.remove(_kPrefMusicName);
      await p.remove(_kPrefMusicStart);
      await p.remove(_kPrefMusicBpm);
    }
    final introMode = usingBundledIntro ? 'bundled' : (assets.customScenes ? (_lastIntroMode ?? 'builtin') : 'builtin');
    await p.setString(_kPrefIntroMode, introMode);
    if (introMode == 'custom_video' && _lastIntroVideoPath != null) {
      await p.setString(_kPrefIntroPath, _lastIntroVideoPath!);
      await p.remove(_kPrefIntroPaths);
    } else if (introMode == 'custom_images' && _lastIntroImagePaths != null) {
      await p.setString(_kPrefIntroPaths, _lastIntroImagePaths!.join('\n'));
      await p.remove(_kPrefIntroPath);
    } else {
      await p.remove(_kPrefIntroPath);
      await p.remove(_kPrefIntroPaths);
    }
  }

  String? _lastIntroMode; // custom_video | custom_images | null
  String? _lastIntroVideoPath;
  List<String>? _lastIntroImagePaths;

  Future<void> _restoreReelPrefs() async {
    final p = await _prefs;
    final musicMode = p.getString(_kPrefMusicMode);
    if (musicMode == 'custom') {
      final path = p.getString(_kPrefMusicPath);
      if (path != null && await File(path).exists()) {
        try {
          final len = await ReelDevice.audioSeconds(path);
          final probe = await ReelDevice.decodeAudio(path, 0, math.min(45.0, len > 10 ? len : 30.0));
          final bpm = await estimateTempo(probe);
          o.customMusicPath = path;
          o.customMusicName = p.getString(_kPrefMusicName);
          o.customMusicLength = len;
          o.customMusicStart = (p.getDouble(_kPrefMusicStart) ?? 0).clamp(0.0, len);
          o.customBpm = p.getDouble(_kPrefMusicBpm) ?? bpm;
          usingBundledMusic = false;
        } catch (_) {}
      }
    } else if (musicMode == 'template') {
      o.customMusicPath = null;
      o.customMusicName = null;
      usingBundledMusic = false;
    } // bundled/default handled by caller

    final introMode = p.getString(_kPrefIntroMode);
    if (introMode == 'custom_video') {
      final path = p.getString(_kPrefIntroPath);
      if (path != null && await File(path).exists()) {
        try {
          final frames = await ReelDevice.videoFrames(path, count: 3);
          if (frames.isNotEmpty) {
            await assets.setCustomScenes(frames);
            o.cinematic = true;
            usingBundledIntro = false;
            _lastIntroMode = 'custom_video';
            _lastIntroVideoPath = path;
          }
        } catch (_) {}
      }
    } else if (introMode == 'custom_images') {
      final raw = p.getString(_kPrefIntroPaths);
      final paths = raw == null ? <String>[] : raw.split('\n').where((e) => e.trim().isNotEmpty).toList();
      final existing = [for (final path in paths) if (await File(path).exists()) path];
      if (existing.isNotEmpty) {
        try {
          final bytes = [for (final path in existing.take(3)) await File(path).readAsBytes()];
          await assets.setCustomScenes(bytes);
          o.cinematic = true;
          usingBundledIntro = false;
          _lastIntroMode = 'custom_images';
          _lastIntroImagePaths = existing;
        } catch (_) {}
      }
    } else if (introMode == 'builtin') {
      assets.resetScenes();
      usingBundledIntro = false;
      _lastIntroMode = null;
    }
  }

  Future<String> _assetToFile(String asset, String fileName) async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$fileName');
    if (await f.exists() && await f.length() > 0) return f.path;
    final data = await rootBundle.load(asset);
    await f.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
    return f.path;
  }

  Future<void> _applyBundledMusic({bool rebuild = true, bool save = false}) async {
    try {
      final path = await _assetToFile(_bundledMusicAsset, 'darkchess_intro_music_r$_assetRev.mp3');
      // length and tempo of the bundled song never change: work them out once and remember them
      final p = await _prefs;
      var len = p.getDouble('bundled_music_len_r$_assetRev') ?? 0;
      var bpm = p.getDouble('bundled_music_bpm_r$_assetRev') ?? 0;
      if (len <= 0 || bpm <= 0) {
        len = await ReelDevice.audioSeconds(path);
        final probe = await ReelDevice.decodeAudio(path, 0, math.min(45.0, len > 10 ? len : 30.0));
        bpm = await estimateTempo(probe);
        await p.setDouble('bundled_music_len_r$_assetRev', len);
        await p.setDouble('bundled_music_bpm_r$_assetRev', bpm);
      }
      if (!mounted) return;
      o.customMusicPath = path;
      o.customMusicName = 'DarkChess Intro Music (bundled)';
      o.customMusicLength = len;
      o.customMusicStart = 0;
      o.customBpm = bpm;
      usingBundledMusic = true;
      if (mounted) setState(() {});
      if (save) await _saveReelPrefs();
      if (rebuild) _rebuild();
    } catch (e) {
      // Bundled music is optional; keep template music as fallback.
      if (mounted) setState(() => error = 'Could not load bundled music: $e');
    }
  }

  /// Three frames of the bundled intro video. Cut out once, then read back from the cache folder.
  Future<List<Uint8List>> _bundledIntroFrames() async {
    final dir = await getTemporaryDirectory();
    final files = [for (var i = 0; i < 3; i++) File('${dir.path}/darkchess_intro_frame_r${_assetRev}_$i.jpg')];
    var cached = true;
    for (final f in files) {
      if (!await f.exists() || await f.length() == 0) cached = false;
    }
    if (cached) return [for (final f in files) await f.readAsBytes()];
    final path = await _assetToFile(_bundledIntroVideoAsset, 'darkchess_intro_video_r$_assetRev.mp4');
    final frames = await ReelDevice.videoFrames(path, count: 3);
    if (frames.length == 3) {
      for (var i = 0; i < 3; i++) {
        try {
          await files[i].writeAsBytes(frames[i], flush: true);
        } catch (_) {}
      }
    }
    return frames;
  }

  Future<void> _applyBundledIntro({bool rebuild = true, bool save = false}) async {
    try {
      final frames = await _bundledIntroFrames();
      if (frames.isEmpty || !mounted) return;
      await assets.setCustomScenes(frames);
      o.cinematic = true;
      usingBundledIntro = true;
      _lastIntroMode = null;
      _lastIntroVideoPath = null;
      _lastIntroImagePaths = null;
      if (mounted) setState(() {});
      if (save) await _saveReelPrefs();
      if (rebuild) _rebuild();
    } catch (e) {
      // Optional bundled intro.
      if (mounted) setState(() => error = 'Could not load bundled intro video: $e');
    }
  }

  /// First load: pieces + images (fast), so the preview is usable at once. The saved / bundled intro and music are
  /// then applied in the background in ONE pass (a single new timeline and a single music render).
  Future<void> _loadVisuals() async {
    try {
      await Future.wait([atlas.load(o.pieceSet), assets.load()]);
      if (!mounted) return;
      setState(() => atlasReady = true);
      _renderThumbs();
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load the pictures: $e');
      return;
    }
    await _applyDefaults();
  }

  Future<void> _applyDefaults() async {
    if (mounted) setState(() => defaultsBusy = true);
    try {
      final p = await _prefs;
      final savedIntroMode = p.getString(_kPrefIntroMode);
      final savedMusicMode = p.getString(_kPrefMusicMode);
      await _restoreReelPrefs();
      if (!mounted) return;
      if (!assets.customScenes && savedIntroMode != 'builtin') await _applyBundledIntro(rebuild: false);
      if (!mounted) return;
      if (o.customMusicPath == null && savedMusicMode != 'template') await _applyBundledMusic(rebuild: false);
    } catch (_) {}
    if (!mounted) return;
    setState(() => defaultsBusy = false);
    _rebuild();
  }

  /// Only the pieces change (new template or piece set): nothing else is loaded again.
  Future<void> _reloadAtlas() async {
    try {
      await atlas.load(o.pieceSet);
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load the pieces: $e');
    }
    if (!mounted) return;
    setState(() => atlasReady = true);
    _renderThumbs();
  }

  /// Small live previews of every template, drawn with the real painter at a mid-game moment.
  Future<void> _renderThumbs() async {
    for (final t in kReelTemplates) {
      if (!mounted) return;
      try {
        final to = ReelOptions.forTemplate(t);
        final ttl = ReelTimeline.build(src, to);
        final at = ttl.movesStart + (ttl.movesEnd - ttl.movesStart) * 0.6;
        final painter = ReelPainter(tl: ttl, src: src, o: to, atlas: atlas, assets: assets);
        final rec = ui.PictureRecorder();
        painter.paintAt(ui.Canvas(rec), const ui.Size(216, 384), at);
        final img = await rec.endRecording().toImage(216, 384);
        if (!mounted) {
          img.dispose();
          return;
        }
        thumbs[t.id]?.dispose();
        setState(() => thumbs[t.id] = img);
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
  }

  /// New timeline (and music of the right length) after the template, music or pace changed.
  void _rebuild() {
    if (!mounted) return;
    if (playing) _pause();
    tl = ReelTimeline.build(src, o);
    ctrl.duration = Duration(milliseconds: (tl.total * 1000).round());
    setState(() {});
    _prepareMusic();
  }

  String _keyNow() => '${o.music.index}|${o.sfx.index}|${o.sfxLevel}|${o.customMusicPath}|${o.customMusicStart}|${tl.total.toStringAsFixed(3)}|${tl.moves.length}|${tl.movesStart.toStringAsFixed(3)}|${tl.captions.length}|${tl.quizStart}';

  Future<void> _prepareMusic() async {
    if (!mounted) return;
    final key = _keyNow();
    final gen = ++_musicGen; // only the newest run may change the state; older runs just stop
    if (key == _wavKey) {
      if (musicBusy) setState(() => musicBusy = false);
      return;
    }
    setState(() => musicBusy = true);
    try {
      Uint8List? custom;
      if (o.customMusicPath != null) custom = await ReelDevice.decodeAudio(o.customMusicPath!, o.customMusicStart, tl.total);
      if (!mounted || gen != _musicGen) return;
      final pcm = await MusicSynth.render(o.music, tl.total, tl.movesStart, tl.sfx, o.sfx, custom, o.sfxLevel);
      if (!mounted || gen != _musicGen) return;
      final path = await ReelExporter.writeWav(pcm);
      if (!mounted || gen != _musicGen) return;
      wavPath = path;
      _wavKey = key;
    } catch (e) {
      if (mounted && gen == _musicGen) error = 'Music preview failed: $e';
    }
    if (mounted && gen == _musicGen) setState(() => musicBusy = false);
  }

  Future<void> _play() async {
    if (!atlasReady || exporting) return;
    if (ctrl.value >= 0.999) ctrl.value = 0;
    final startMs = (ctrl.value * tl.total * 1000).round();
    setState(() => playing = true);
    ctrl.forward();
    if (wavPath != null) {
      try {
        await player.play(DeviceFileSource(wavPath!), position: Duration(milliseconds: startMs));
      } catch (_) {}
    }
  }

  void _pause() {
    ctrl.stop();
    player.pause();
    if (mounted) setState(() => playing = false);
  }

  // ------------------------------------------------------------------ Stockfish review for any game
  Future<void> _analyse() async {
    if (analysing || exporting || src.ucis.isEmpty) return;
    _pause();
    cancelAnalysis = false;
    setState(() { analysing = true; analysisProgress = 0; error = null; });
    try {
      final a = await AnalysisService.analyse(
        src.startFen ?? ChessGame.startFen,
        src.ucis,
        movetimeMs: 700,
        depth: 12,
        onProgress: (p) { if (mounted) setState(() => analysisProgress = p); },
        cancelled: () => cancelAnalysis || !mounted,
      );
      if (a != null && mounted) {
        src = ReelSource(
          white: src.white, black: src.black, ucis: src.ucis, event: src.event, result: src.result, reason: src.reason,
          whiteRating: src.whiteRating, blackRating: src.blackRating, startFen: src.startFen,
          evals: a.evals, classes: [for (final p in a.plies) p.cls.name], bests: [for (final p in a.plies) p.bestUci],
          accWhite: a.accWhite, accBlack: a.accBlack,
        );
        o.evalBar = true;
        _rebuild();
        _renderThumbs();
      }
    } catch (e) {
      if (mounted) error = 'Analysis failed: $e';
    }
    if (mounted) setState(() => analysing = false);
  }

  Future<void> _export() async {
    if (exporting || !atlasReady) return;
    _pause();
    setState(() { exporting = true; progress = 0; status = 'Preparing...'; error = null; done = null; });
    final ex = _exporter = ReelExporter();
    try {
      final r = await ex.render(
        tl: tl, src: src, o: o, atlas: atlas, assets: assets,
        width: quality == 0 ? 720 : 1080, height: quality == 0 ? 1280 : 1920,
        progress: (v, s) { if (mounted) setState(() { progress = v; status = s; }); },
      );
      if (mounted) setState(() => done = r);
    } on ReelCancelled {
      if (mounted) setState(() => status = 'Cancelled');
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
    if (mounted) setState(() => exporting = false);
  }

  // ------------------------------------------------------------------ files from the phone
  Future<void> _pickMusic() async {
    try {
      final files = await ReelDevice.pick('audio');
      if (files.isEmpty) return;
      final f = files.first;
      setState(() { musicBusy = true; error = null; });
      final len = await ReelDevice.audioSeconds(f.path);
      final probe = await ReelDevice.decodeAudio(f.path, 0, math.min(45.0, len > 10 ? len : 30.0));
      final bpm = await estimateTempo(probe);
      o.customMusicPath = f.path;
      o.customMusicName = f.name;
      o.customMusicLength = len;
      o.customMusicStart = 0;
      o.customBpm = bpm;
      usingBundledMusic = false;
      await _saveReelPrefs();
      _rebuild();
    } catch (e) {
      if (mounted) setState(() { error = 'Could not use that file: $e'; musicBusy = false; });
    }
  }

  void _clearMusic() {
    o.customMusicPath = null;
    o.customMusicName = null;
    usingBundledMusic = false;
    _wavKey = null;
    _saveReelPrefs();
    _rebuild();
  }

  void _setBpm(double v) {
    o.customBpm = v.clamp(50.0, 220.0);
    _rebuild();
  }

  Future<void> _pickIntroImages() async {
    try {
      final files = await ReelDevice.pick('image', multiple: true);
      if (files.isEmpty) return;
      final bytes = [for (final f in files.take(3)) await File(f.path).readAsBytes()];
      await assets.setCustomScenes(bytes);
      o.cinematic = true;
      usingBundledIntro = false;
      _lastIntroMode = 'custom_images';
      _lastIntroImagePaths = files.take(3).map((e) => e.path).toList();
      _lastIntroVideoPath = null;
      await _saveReelPrefs();
      _rebuild();
    } catch (e) {
      if (mounted) setState(() => error = 'Could not use those pictures: $e');
    }
  }

  Future<void> _pickIntroVideo() async {
    try {
      final files = await ReelDevice.pick('video');
      if (files.isEmpty) return;
      final frames = await ReelDevice.videoFrames(files.first.path, count: 3);
      if (frames.isEmpty) throw 'no frames could be read';
      await assets.setCustomScenes(frames);
      o.cinematic = true;
      usingBundledIntro = false;
      _lastIntroMode = 'custom_video';
      _lastIntroVideoPath = files.first.path;
      _lastIntroImagePaths = null;
      await _saveReelPrefs();
      _rebuild();
    } catch (e) {
      if (mounted) setState(() => error = 'Could not use that video: $e');
    }
  }

  Future<void> _pickLogo() async {
    try {
      final files = await ReelDevice.pick('image');
      if (files.isEmpty) return;
      await assets.setCustomEmblem(await File(files.first.path).readAsBytes());
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => error = 'Could not use that picture: $e');
    }
  }

  // ------------------------------------------------------------------ UI building blocks
  Widget _section(String name, IconData icon, List<Widget> children) => Container(
        margin: const EdgeInsets.only(top: 14),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        decoration: BoxDecoration(color: C.surface, borderRadius: BorderRadius.circular(20), border: Border.all(color: C.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [Icon(icon, size: 20, color: C.primary), const SizedBox(width: 8), Text(name, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16))]),
          const SizedBox(height: 12),
          ...children,
        ]),
      );

  Widget _label(String s) => Padding(padding: const EdgeInsets.fromLTRB(2, 10, 2, 6), child: Text(s, style: const TextStyle(color: C.text2, fontWeight: FontWeight.w700, fontSize: 12.5)));

  Widget _chips<T>(List<T> items, T selected, String Function(T) label, void Function(T) onPick) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final it in items)
            Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: Text(label(it)), selected: it == selected, onSelected: exporting ? null : (_) => onPick(it))),
        ]),
      );

  Widget _switch(String text, bool value, void Function(bool) on, {String? sub}) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(text, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: sub == null ? null : Text(sub, style: const TextStyle(fontSize: 12)),
        value: value,
        onChanged: exporting ? null : on,
      );

  String _mmss(double sec) {
    final s = sec.round();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  Widget _templateGallery() => SizedBox(
        height: 236,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: kReelTemplates.length,
          separatorBuilder: (_, __) => const SizedBox(width: 10),
          itemBuilder: (_, i) {
            final t = kReelTemplates[i];
            final sel = t.id == o.template.id;
            final th = thumbs[t.id];
            return GestureDetector(
              onTap: exporting
                  ? null
                  : () {
                      o.template = t;
                      o.music = t.music;
                      o.pieceSet = t.pieceSet;
                      o.sfx = ReelOptions.forTemplate(t).sfx;
                      o.look = PieceLook.original;
                      o.accent = null;
                      o.titleFont = null;
                      _applyTemplateDefaults();
                      atlasReady = false;
                      _rebuild();
                      _reloadAtlas();
                    },
              child: SizedBox(
                width: 112,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Container(
                    height: 199,
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: sel ? C.primary : C.border, width: sel ? 3 : 1), color: Colors.black),
                    clipBehavior: Clip.antiAlias,
                    child: th == null ? const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))) : RawImage(image: th, fit: BoxFit.cover),
                  ),
                  const SizedBox(height: 4),
                  Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: sel ? FontWeight.w900 : FontWeight.w600, fontSize: 12.5)),
                ]),
              ),
            );
          },
        ),
      );

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.of(context).size.height * 0.56;
    return Scaffold(
      appBar: AppBar(title: const Text('Reel Studio')),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          decoration: const BoxDecoration(color: C.surface, border: Border(top: BorderSide(color: C.border))),
          child: exporting
              ? Column(mainAxisSize: MainAxisSize.min, children: [
                  LinearProgressIndicator(value: progress > 0 ? progress : null, minHeight: 8, borderRadius: BorderRadius.circular(6)),
                  const SizedBox(height: 6),
                  Row(children: [Expanded(child: Text(status ?? '', style: const TextStyle(color: C.text2, fontSize: 12.5))), TextButton(onPressed: () => _exporter?.cancel(), child: const Text('Cancel'))]),
                ])
              : Row(children: [
                  Expanded(child: _chips<int>(const [0, 1], quality, (q) => q == 0 ? '720p' : '1080p', (q) => setState(() => quality = q))),
                  const SizedBox(width: 8),
                  FilledButton.icon(onPressed: atlasReady && !analysing && !defaultsBusy ? _export : null, icon: const Icon(Icons.movie_creation_outlined), label: const Text('Create video')),
                ]),
        ),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        Text('${src.white} vs ${src.black} · ${src.ucis.length} moves', style: const TextStyle(color: C.text2, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH),
            child: AspectRatio(
              aspectRatio: 9 / 16,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: !atlasReady
                    ? const ColoredBox(color: Colors.black, child: Center(child: CircularProgressIndicator()))
                    : Stack(fit: StackFit.expand, children: [
                        CustomPaint(painter: ReelPainter(tl: tl, src: src, o: o, atlas: atlas, assets: assets, repaint: ctrl, clock: () => ctrl.value * tl.total)),
                        Positioned(
                          right: 10, bottom: 10,
                          child: IconButton.filled(onPressed: exporting ? null : (playing ? _pause : _play), icon: Icon(playing ? Icons.pause : Icons.play_arrow)),
                        ),
                      ]),
              ),
            ),
          ),
        ),
        AnimatedBuilder(
          animation: ctrl,
          builder: (_, __) => Row(children: [
            Text(_mmss(ctrl.value * tl.total), style: const TextStyle(color: C.text2, fontSize: 12)),
            Expanded(
              child: Slider(
                value: ctrl.value.clamp(0.0, 1.0),
                onChangeStart: (_) { if (playing) _pause(); },
                onChanged: exporting ? null : (v) { ctrl.value = v; },
              ),
            ),
            Text(_mmss(tl.total), style: const TextStyle(color: C.text2, fontSize: 12)),
          ]),
        ),
        if (defaultsBusy) const Padding(padding: EdgeInsets.only(bottom: 4), child: Row(children: [SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 8), Text('Loading your intro and music...', style: TextStyle(color: C.text2, fontSize: 12.5))])),
        if (musicBusy) const Row(children: [SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 8), Text('Making the music...', style: TextStyle(color: C.text2, fontSize: 12.5))]),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: const TextStyle(color: C.error))),
        if (done != null)
          Container(
            margin: const EdgeInsets.only(top: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: C.success.withAlpha(24), borderRadius: BorderRadius.circular(16), border: Border.all(color: C.success.withAlpha(90))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [const Icon(Icons.check_circle, color: C.success), const SizedBox(width: 8), Text(done!.inGallery ? 'Saved to Movies / DarkChess' : 'Video ready', style: const TextStyle(fontWeight: FontWeight.w800))]),
              const SizedBox(height: 4),
              Text(done!.inGallery ? done!.fileName : 'Saved in the app folder: ${done!.location}', style: const TextStyle(color: C.text2, fontSize: 12.5)),
              if (done!.inGallery) ...[
                const SizedBox(height: 10),
                FilledButton.icon(onPressed: () => ReelExporter.share(done!.location), icon: const Icon(Icons.ios_share), label: const Text('Share / upload')),
              ],
            ]),
          ),

        _section('Template', Icons.dashboard_customize_outlined, [
          _templateGallery(),
          Padding(padding: const EdgeInsets.only(top: 6), child: Text(o.template.tagline, style: const TextStyle(color: C.text2, fontSize: 12.5))),
        ]),

        _section('Engine review (Stockfish)', Icons.insights_outlined, [
          if (src.hasAnalysis)
            Row(children: [
              const Icon(Icons.check_circle, color: C.success, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text(src.accWhite != null ? 'Analysed · accuracy ${src.white} ${src.accWhite!.toStringAsFixed(0)}% · ${src.black} ${src.accBlack!.toStringAsFixed(0)}%' : 'Analysed', style: const TextStyle(fontWeight: FontWeight.w600))),
            ])
          else
            const Text('Adds the eval bar, BEST / MISTAKE labels, move badges, green arrows and the evaluation graph, like the in-app Game Review.', style: TextStyle(color: C.text2, fontSize: 12.5)),
          const SizedBox(height: 10),
          if (analysing) ...[
            LinearProgressIndicator(value: analysisProgress > 0 ? analysisProgress : null, minHeight: 6, borderRadius: BorderRadius.circular(4)),
            const SizedBox(height: 6),
            Row(children: [Expanded(child: Text('Analysing ${(analysisProgress * 100).round()}%', style: const TextStyle(color: C.text2, fontSize: 12.5))), TextButton(onPressed: () => cancelAnalysis = true, child: const Text('Stop'))]),
          ] else
            OutlinedButton.icon(onPressed: exporting ? null : _analyse, icon: const Icon(Icons.psychology_alt_outlined), label: Text(src.hasAnalysis ? 'Analyse again' : 'Analyse with Stockfish')),
          if (src.hasAnalysis) _switch('Eval bar, labels and badges', o.evalBar, (v) => setState(() => o.evalBar = v)),
        ]),

        _section('Look', Icons.palette_outlined, [
          _label('Main colour'),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: const Text('Template'), selected: o.accent == null, onSelected: exporting ? null : (_) => setState(() => o.accent = null))),
              for (var i = 0; i < kReelAccents.length; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: GestureDetector(
                    onTap: exporting ? null : () => setState(() => o.accent = kReelAccents[i]),
                    child: Container(width: 36, height: 36, decoration: BoxDecoration(color: kReelAccents[i], shape: BoxShape.circle, border: Border.all(color: o.accent == kReelAccents[i] ? C.text : Colors.transparent, width: 3))),
                  ),
                ),
            ]),
          ),
          _label('Headline font'),
          _chips<String>(kReelFonts, o.titleFont ?? o.template.titleFont, (f) => kReelFontNames[f] ?? f, (f) => setState(() => o.titleFont = f)),
          _label('Pieces (${kReelPieceSets.length} sets)'),
          _chips<String>(kReelPieceSets, o.pieceSet, (s) => s, (s) { o.pieceSet = s; atlasReady = false; setState(() {}); _reloadAtlas(); }),
          _label('Piece colours'),
          _chips<PieceLook>(PieceLook.values, o.look, (l) => l.label, (l) => setState(() => o.look = l)),
          _switch('Black on top (flip the board)', o.flipped, (v) => setState(() => o.flipped = v)),
          _switch('Show captured pieces', o.showCaptured, (v) => setState(() => o.showCaptured = v)),
        ]),

        _section('Intro', Icons.movie_filter_outlined, [
          _switch('Cinematic intro (photo scenes, 6 s)', o.cinematicIntro, (v) { o.cinematic = v; _rebuild(); }, sub: 'Off = short graphic intro'),
          if (usingBundledIntro)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: C.primary.withAlpha(16), borderRadius: BorderRadius.circular(12), border: Border.all(color: C.primary.withAlpha(60))),
              child: Row(children: [
                const Icon(Icons.movie, color: C.primary, size: 18),
                const SizedBox(width: 8),
                const Expanded(child: Text('Bundled intro video is active (used as intro scenes).', style: TextStyle(color: C.text2, fontSize: 12.5))),
                TextButton(onPressed: exporting ? null : () { assets.resetScenes(); usingBundledIntro = false; _lastIntroMode = null; _lastIntroVideoPath = null; _lastIntroImagePaths = null; _saveReelPrefs(); setState(() {}); _rebuild(); }, child: const Text('Use built-in')),
              ]),
            )
          else
            Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: exporting ? null : () => _applyBundledIntro(save: true), icon: const Icon(Icons.movie_filter_outlined), label: const Text('Use bundled intro video'))),
          _label('Background from your phone'),
          Wrap(spacing: 8, runSpacing: 4, children: [
            OutlinedButton.icon(onPressed: exporting ? null : _pickIntroImages, icon: const Icon(Icons.photo_library_outlined), label: const Text('Photos (up to 3)')),
            OutlinedButton.icon(onPressed: exporting ? null : _pickIntroVideo, icon: const Icon(Icons.video_library_outlined), label: const Text('Video')),
            if (assets.customScenes) TextButton(onPressed: exporting ? null : () { assets.resetScenes(); usingBundledIntro = false; _lastIntroMode = null; _lastIntroVideoPath = null; _lastIntroImagePaths = null; _saveReelPrefs(); setState(() {}); _rebuild(); }, child: const Text('Use built-in scenes')),
          ]),
          if (assets.customScenes) const Padding(padding: EdgeInsets.only(top: 4), child: Text('Your pictures (or the bundled intro video frames) are used as the three intro shots.', style: TextStyle(color: C.text2, fontSize: 12))),
          _label('Logo in the intro ring'),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(onPressed: exporting ? null : _pickLogo, icon: const Icon(Icons.account_circle_outlined), label: const Text('Choose a picture')),
            if (assets.customEmblem) TextButton(onPressed: exporting ? null : () { assets.resetEmblem(); setState(() {}); }, child: const Text('Use the app icon')),
          ]),
        ]),

        _section('Sound', Icons.music_note_outlined, [
          _label('Music from your phone'),
          if (o.customMusicPath == null)
            OutlinedButton.icon(onPressed: exporting ? null : _pickMusic, icon: const Icon(Icons.library_music_outlined), label: const Text('Choose a song (mp3, m4a, wav ...)'))
          else ...[
            if (usingBundledMusic)
              Padding(padding: const EdgeInsets.only(bottom: 6), child: Text('Using bundled default music. You can replace it with your own song.', style: TextStyle(color: C.text2, fontSize: 12.5))),
            Row(children: [
              const Icon(Icons.audiotrack, color: C.primary, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text(o.customMusicName ?? 'My song', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700))),
              TextButton(onPressed: exporting ? null : _clearMusic, child: Text(usingBundledMusic ? 'Use template music' : 'Remove')),
            ]),
            Row(children: [
              const Text('Tempo', style: TextStyle(color: C.text2, fontSize: 12.5)),
              const SizedBox(width: 8),
              IconButton(visualDensity: VisualDensity.compact, onPressed: exporting ? null : () => _setBpm(o.customBpm - 1), icon: const Icon(Icons.remove_circle_outline)),
              Text('${o.customBpm.round()} BPM', style: const TextStyle(fontWeight: FontWeight.w800)),
              IconButton(visualDensity: VisualDensity.compact, onPressed: exporting ? null : () => _setBpm(o.customBpm + 1), icon: const Icon(Icons.add_circle_outline)),
              TextButton(onPressed: exporting ? null : () => _setBpm(o.customBpm / 2), child: const Text('÷2')),
              TextButton(onPressed: exporting ? null : () => _setBpm(o.customBpm * 2), child: const Text('×2')),
            ]),
            if (o.customMusicLength - tl.total > 2) ...[
              Text('Start at ${_mmss(o.customMusicStart)}', style: const TextStyle(color: C.text2, fontSize: 12.5)),
              Slider(
                value: o.customMusicStart.clamp(0.0, o.customMusicLength - tl.total),
                min: 0,
                max: o.customMusicLength - tl.total,
                onChanged: exporting ? null : (v) => setState(() => o.customMusicStart = v),
                onChangeEnd: exporting ? null : (v) { o.customMusicStart = v; _saveReelPrefs(); _rebuild(); },
              ),
            ],
            const Text('The moves follow the tempo of your song. If the beat feels off, use the tempo buttons (÷2 / ×2 fix half or double detection).', style: TextStyle(color: C.text2, fontSize: 12)),
          ],
          _label('Or generated music (original, copyright-free)'),
          _chips<ReelMusic>(ReelMusic.values, o.music, (m) => m.label, (m) { o.music = m; if (o.customMusicPath != null) _clearMusic(); else _rebuild(); }),
          _label('Piece & board sounds'),
          _chips<ReelSfxPack>(ReelSfxPack.values, o.sfx, (p) => p.label, (p) { o.sfx = p; _rebuild(); }),
          _label('Sound effect level'),
          _chips<double>(const [0.0, 0.5, 1.0, 1.6], o.sfxLevel, (v) => v == 0 ? 'Off' : (v < 1 ? 'Low' : (v == 1 ? 'Normal' : 'Loud')), (v) { o.sfxLevel = v; _rebuild(); }),
        ]),

        _section('Story', Icons.auto_stories_outlined, [
          TextField(controller: title, enabled: !exporting, onChanged: (v) => setState(() => o.title = v.isEmpty ? 'GAME OF THE DAY' : v), decoration: const InputDecoration(labelText: 'Intro title')),
          const SizedBox(height: 10),
          TextField(controller: hook, enabled: !exporting, onChanged: (v) { o.hook = v; _rebuild(); }, decoration: const InputDecoration(labelText: 'Hook line (empty = automatic)')),
          const SizedBox(height: 10),
          TextField(controller: handle, enabled: !exporting, onChanged: (v) => setState(() => o.handle = v), decoration: const InputDecoration(labelText: 'Channel / handle at the end')),
          const SizedBox(height: 6),
          _switch('Pop-up captions (QUEEN DOWN!, CHECK! ...)', o.captions, (v) => setState(() => o.captions = v)),
          _switch('"Find the move" quiz before the last move', o.quiz, (v) { o.quiz = v; _rebuild(); }, sub: 'Countdown, then the winning move is revealed'),
          _switch('Show each move (notation)', o.showMoveText, (v) => setState(() => o.showMoveText = v)),
        ]),

        _section('Pace & length', Icons.speed_outlined, [
          _label('Pace'),
          _chips<ReelPace>(ReelPace.values, o.pace, (p) => p.label, (p) { o.pace = p; _rebuild(); }),
          if (o.pace == ReelPace.even)
            const Padding(padding: EdgeInsets.only(top: 6), child: Text('Every move plays at the same comfortable speed, however long the game is.', style: TextStyle(color: C.text2, fontSize: 12)))
          else ...[
            _label('Video length'),
            _chips<double>(const [12.0, 26.0, 38.0], o.maxMoveSeconds, (v) => v <= 12 ? 'Quick' : (v <= 26 ? 'Standard' : 'Long'), (v) { o.maxMoveSeconds = v; _rebuild(); }),
          ],
          const SizedBox(height: 8),
          Row(children: [
            Icon(tl.total > 60 ? Icons.warning_amber_rounded : Icons.timer_outlined, size: 18, color: tl.total > 60 ? C.warning : C.text2),
            const SizedBox(width: 6),
            Expanded(child: Text('Video length ${_mmss(tl.total)}${tl.total > 60 ? ' · over 60 s, too long for a Short; pick Lively / Fast pace to shorten it' : ''}', style: TextStyle(color: tl.total > 60 ? C.warning : C.text2, fontSize: 12.5))),
          ]),
        ]),

        const SizedBox(height: 14),
        const Text('The music is generated on your phone, so it is free of copyright claims on YouTube, Instagram and TikTok. 9:16 videos under 60 seconds fit Shorts, Reels and TikTok.', style: TextStyle(color: C.text2, fontSize: 12)),
      ]),
    );
  }
}
