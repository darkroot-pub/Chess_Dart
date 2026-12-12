import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../../services/reel/music_synth.dart';
import '../../services/reel/reel_exporter.dart';
import '../../services/reel/reel_models.dart';
import '../../services/reel/reel_painter.dart';
import '../../services/reel/reel_timeline.dart';
import '../../widgets/cards/common.dart';

/// Admin only. Turns a finished game into a vertical (9:16) video for Shorts / Reels / TikTok:
/// animated board, player names, motion graphics, beat-synced music and an MP4 saved to Movies/DarkChess.
class ReelStudioScreen extends StatefulWidget {
  final ReelSource source;
  const ReelStudioScreen({super.key, required this.source});
  @override
  State<ReelStudioScreen> createState() => _ReelStudioScreenState();
}

class _ReelStudioScreenState extends State<ReelStudioScreen> with SingleTickerProviderStateMixin {
  late final ReelOptions o;
  late ReelTimeline tl;
  late final AnimationController ctrl;
  final atlas = PieceAtlas();
  final player = AudioPlayer();
  final title = TextEditingController(), handle = TextEditingController(), hook = TextEditingController();

  bool atlasReady = false, musicBusy = false, playing = false, exporting = false;
  String? wavPath, _wavKey, error, status;
  double progress = 0;
  int quality = 0; // 0 = 720p (fast), 1 = 1080p
  ReelExporter? _exporter;
  ReelExportResult? done;

  @override
  void initState() {
    super.initState();
    o = ReelOptions.forTemplate(kReelTemplates.first);
    title.text = o.title;
    handle.text = o.handle;
    tl = ReelTimeline.build(widget.source, o);
    ctrl = AnimationController(vsync: this, duration: Duration(milliseconds: (tl.total * 1000).round()));
    ctrl.addStatusListener((s) {
      if (s == AnimationStatus.completed && mounted) {
        player.stop();
        setState(() => playing = false);
      }
    });
    _loadPieces();
    _prepareMusic();
  }

  @override
  void dispose() {
    ctrl.dispose();
    player.dispose();
    title.dispose();
    handle.dispose();
    hook.dispose();
    super.dispose();
  }

  Future<void> _loadPieces() async {
    try {
      await atlas.load(o.pieceSet);
      if (mounted) setState(() => atlasReady = true);
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load the pieces: $e');
    }
  }

  /// New timeline (and music of the right length) after the template, music or pace changed.
  void _rebuild() {
    final wasPlaying = playing;
    if (wasPlaying) _pause();
    tl = ReelTimeline.build(widget.source, o);
    ctrl.duration = Duration(milliseconds: (tl.total * 1000).round());
    if (ctrl.value > 1) ctrl.value = 1;
    setState(() {});
    _prepareMusic();
  }

  Future<void> _prepareMusic() async {
    String keyNow() => '${o.music.index}|${o.sfx.index}|${tl.total.toStringAsFixed(3)}|${tl.moves.length}|${tl.movesStart.toStringAsFixed(3)}|${tl.captions.length}|${tl.quizStart}';
    final key = keyNow();
    if (key == _wavKey) return;
    setState(() => musicBusy = true);
    try {
      final pcm = await MusicSynth.render(o.music, tl.total, tl.movesStart, tl.sfx, o.sfx);
      final path = await ReelExporter.writeWav(pcm);
      final stillWanted = key == keyNow();
      if (!mounted || !stillWanted) return;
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

  Future<void> _export() async {
    if (exporting || !atlasReady) return;
    _pause();
    setState(() { exporting = true; progress = 0; status = 'Preparing...'; error = null; done = null; });
    final ex = _exporter = ReelExporter();
    try {
      final r = await ex.render(
        tl: tl, src: widget.source, o: o, atlas: atlas,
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

  // ------------------------------------------------------------------ UI helpers
  Widget _label(String s) => Padding(padding: const EdgeInsets.fromLTRB(2, 16, 2, 8), child: Text(s, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)));

  Widget _chips<T>(List<T> items, T selected, String Function(T) label, void Function(T) onPick) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final it in items)
            Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: Text(label(it)), selected: it == selected, onSelected: exporting ? null : (_) => onPick(it))),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final src = widget.source;
    final maxH = MediaQuery.of(context).size.height * 0.62;
    return Scaffold(
      appBar: AppBar(title: const Text('Reel Studio')),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 28), children: [
          Text('${src.white} vs ${src.black} · ${src.ucis.length} moves · ${tl.total.toStringAsFixed(0)} s video', style: const TextStyle(color: C.text2, fontWeight: FontWeight.w700)),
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
                          CustomPaint(painter: ReelPainter(tl: tl, src: src, o: o, atlas: atlas, repaint: ctrl, clock: () => ctrl.value * tl.total)),
                          Positioned(
                            right: 10, bottom: 10,
                            child: IconButton.filled(
                              onPressed: exporting ? null : (playing ? _pause : _play),
                              icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                            ),
                          ),
                        ]),
                ),
              ),
            ),
          ),
          AnimatedBuilder(
            animation: ctrl,
            builder: (_, __) => Slider(
              value: ctrl.value.clamp(0.0, 1.0),
              onChangeStart: (_) { if (playing) _pause(); },
              onChanged: exporting ? null : (v) { ctrl.value = v; },
            ),
          ),
          if (musicBusy) const Padding(padding: EdgeInsets.only(bottom: 4), child: Row(children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 8), Text('Making the music...', style: TextStyle(color: C.text2))])),

          _label('Template'),
          _chips<ReelTemplate>(kReelTemplates, o.template, (t) => t.name, (t) {
            o.template = t;
            o.music = t.music;
            o.pieceSet = t.pieceSet;
            o.sfx = ReelOptions.forTemplate(t).sfx;
            o.look = PieceLook.original;
            o.accent = null;
            atlasReady = false;
            _rebuild();
            _loadPieces();
          }),
          Padding(padding: const EdgeInsets.only(top: 6), child: Text(o.template.tagline, style: const TextStyle(color: C.text2, fontSize: 12.5))),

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
                    child: Container(
                      width: 38, height: 38,
                      decoration: BoxDecoration(color: kReelAccents[i], shape: BoxShape.circle, border: Border.all(color: o.accent == kReelAccents[i] ? C.text : Colors.transparent, width: 3)),
                    ),
                  ),
                ),
            ]),
          ),

          _label('Music (original, copyright-free)'),
          _chips<ReelMusic>(ReelMusic.values, o.music, (m) => m.label, (m) { o.music = m; _rebuild(); }),

          _label('Piece & board sounds'),
          _chips<ReelSfxPack>(ReelSfxPack.values, o.sfx, (p) => p.label, (p) { o.sfx = p; _rebuild(); }),

          _label('Video length'),
          _chips<double>(const [12.0, 26.0, 38.0], o.maxMoveSeconds, (v) => v <= 12 ? 'Quick (~20 s)' : (v <= 26 ? 'Standard (~35 s)' : 'Long (~50 s)'), (v) { o.maxMoveSeconds = v; _rebuild(); }),

          _label('Pace'),
          _chips<ReelPace>(ReelPace.values, o.pace, (p) => p.label, (p) { o.pace = p; _rebuild(); }),

          _label('Pieces (${kReelPieceSets.length} sets)'),
          _chips<String>(kReelPieceSets, o.pieceSet, (s) => s, (s) { o.pieceSet = s; atlasReady = false; setState(() {}); _loadPieces(); }),
          _label('Piece colours'),
          _chips<PieceLook>(PieceLook.values, o.look, (l) => l.label, (l) => setState(() => o.look = l)),

          _label('Text'),
          TextField(controller: title, enabled: !exporting, onChanged: (v) => setState(() => o.title = v.isEmpty ? 'GAME OF THE DAY' : v), decoration: const InputDecoration(labelText: 'Intro title')),
          const SizedBox(height: 10),
          TextField(controller: hook, enabled: !exporting, onChanged: (v) { o.hook = v; _rebuild(); }, decoration: const InputDecoration(labelText: 'Hook line under the title (empty = automatic)')),
          const SizedBox(height: 10),
          TextField(controller: handle, enabled: !exporting, onChanged: (v) => setState(() => o.handle = v), decoration: const InputDecoration(labelText: 'Channel / handle shown at the end')),
          const SizedBox(height: 6),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Black on top (flip the board)'), value: o.flipped, onChanged: exporting ? null : (v) => setState(() => o.flipped = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Show captured pieces'), value: o.showCaptured, onChanged: exporting ? null : (v) => setState(() => o.showCaptured = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Pop-up captions (QUEEN DOWN!, CHECK! ...)'), value: o.captions, onChanged: exporting ? null : (v) => setState(() => o.captions = v)),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('"Find the move" quiz before the last move'),
            subtitle: const Text('Countdown, then the winning move is revealed', style: TextStyle(fontSize: 12)),
            value: o.quiz,
            onChanged: exporting ? null : (v) { o.quiz = v; _rebuild(); },
          ),
          if (src.hasAnalysis)
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Engine eval bar + Brilliant / Blunder badges'), value: o.evalBar, onChanged: exporting ? null : (v) => setState(() => o.evalBar = v))
          else
            const Padding(padding: EdgeInsets.only(bottom: 6), child: Text('Tip: open Game Review first (Stockfish analysis), then press the film icon, to get the eval bar and Brilliant / Blunder badges.', style: TextStyle(color: C.text2, fontSize: 12))),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Show each move (notation)'), value: o.showMoveText, onChanged: exporting ? null : (v) => setState(() => o.showMoveText = v)),

          _label('Quality'),
          _chips<int>(const [0, 1], quality, (q) => q == 0 ? '720p · fast' : '1080p · HD', (q) => setState(() => quality = q)),
          const SizedBox(height: 16),

          if (exporting) ...[
            LinearProgressIndicator(value: progress > 0 ? progress : null, minHeight: 8, borderRadius: BorderRadius.circular(6)),
            const SizedBox(height: 8),
            Text(status ?? '', style: const TextStyle(color: C.text2)),
            const SizedBox(height: 8),
            OutlinedButton.icon(onPressed: () => _exporter?.cancel(), icon: const Icon(Icons.close), label: const Text('Cancel export')),
          ] else
            FilledButton.icon(onPressed: atlasReady ? _export : null, icon: const Icon(Icons.movie_creation_outlined), label: const Text('Create the video')),

          if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: const TextStyle(color: C.error))),
          if (done != null) ...[
            const SizedBox(height: 14),
            AppCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [const Icon(Icons.check_circle, color: C.success), const SizedBox(width: 8), Text(done!.inGallery ? 'Saved to Movies / DarkChess' : 'Video ready', style: const TextStyle(fontWeight: FontWeight.w800))]),
                const SizedBox(height: 6),
                Text(done!.inGallery ? done!.fileName : 'Saved in the app folder: ${done!.location}', style: const TextStyle(color: C.text2, fontSize: 12.5)),
                if (done!.inGallery) ...[
                  const SizedBox(height: 10),
                  FilledButton.icon(onPressed: () => ReelExporter.share(done!.location), icon: const Icon(Icons.ios_share), label: const Text('Share / upload')),
                ],
              ]),
            ),
          ],
          const SizedBox(height: 14),
          const Text('The music is generated on your phone, so it is free of copyright claims on YouTube, Instagram and TikTok. 9:16 videos under 60 seconds fit Shorts, Reels and TikTok.', style: TextStyle(color: C.text2, fontSize: 12)),
        ]),
      ),
    );
  }
}
