import 'dart:ui' as ui;
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../../services/chess_service/chess_game.dart';
import '../../services/reel/music_synth.dart';
import '../../services/reel/reel_assets.dart';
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
  late ReelSource src;
  late final ReelOptions o;
  late ReelTimeline tl;
  late final AnimationController ctrl;
  final atlas = PieceAtlas();
  final assets = ReelAssets();
  final player = AudioPlayer();
  final title = TextEditingController(), handle = TextEditingController(), hook = TextEditingController();
  final Map<String, ui.Image> thumbs = {};

  bool atlasReady = false, musicBusy = false, playing = false, exporting = false, analysing = false, cancelAnalysis = false;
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
    _prepareMusic();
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

  Future<void> _loadVisuals() async {
    try {
      await Future.wait([atlas.load(o.pieceSet), assets.load()]);
      if (mounted) setState(() => atlasReady = true);
      _renderThumbs();
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load the pictures: $e');
    }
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
    if (playing) _pause();
    tl = ReelTimeline.build(src, o);
    ctrl.duration = Duration(milliseconds: (tl.total * 1000).round());
    setState(() {});
    _prepareMusic();
  }

  String _keyNow() => '${o.music.index}|${o.sfx.index}|${tl.total.toStringAsFixed(3)}|${tl.moves.length}|${tl.movesStart.toStringAsFixed(3)}|${tl.captions.length}|${tl.quizStart}';

  Future<void> _prepareMusic() async {
    final key = _keyNow();
    if (key == _wavKey) return;
    setState(() => musicBusy = true);
    try {
      final pcm = await MusicSynth.render(o.music, tl.total, tl.movesStart, tl.sfx, o.sfx);
      final path = await ReelExporter.writeWav(pcm);
      if (!mounted || key != _keyNow()) return;
      wavPath = path;
      _wavKey = key;
    } catch (e) {
      if (mounted) error = 'Music preview failed: $e';
    }
    if (mounted) setState(() => musicBusy = false);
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
                      _loadVisuals();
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
                  FilledButton.icon(onPressed: atlasReady && !analysing ? _export : null, icon: const Icon(Icons.movie_creation_outlined), label: const Text('Create video')),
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
          _chips<String>(kReelPieceSets, o.pieceSet, (s) => s, (s) { o.pieceSet = s; atlasReady = false; setState(() {}); _loadVisuals(); }),
          _label('Piece colours'),
          _chips<PieceLook>(PieceLook.values, o.look, (l) => l.label, (l) => setState(() => o.look = l)),
          _switch('Black on top (flip the board)', o.flipped, (v) => setState(() => o.flipped = v)),
          _switch('Show captured pieces', o.showCaptured, (v) => setState(() => o.showCaptured = v)),
        ]),

        _section('Sound', Icons.music_note_outlined, [
          _label('Music (original, copyright-free)'),
          _chips<ReelMusic>(ReelMusic.values, o.music, (m) => m.label, (m) { o.music = m; _rebuild(); }),
          _label('Piece & board sounds'),
          _chips<ReelSfxPack>(ReelSfxPack.values, o.sfx, (p) => p.label, (p) { o.sfx = p; _rebuild(); }),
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
          _label('Video length'),
          _chips<double>(const [12.0, 26.0, 38.0], o.maxMoveSeconds, (v) => v <= 12 ? 'Quick' : (v <= 26 ? 'Standard' : 'Long'), (v) { o.maxMoveSeconds = v; _rebuild(); }),
        ]),

        const SizedBox(height: 14),
        const Text('The music is generated on your phone, so it is free of copyright claims on YouTube, Instagram and TikTok. 9:16 videos under 60 seconds fit Shorts, Reels and TikTok.', style: TextStyle(color: C.text2, fontSize: 12)),
      ]),
    );
  }
}
