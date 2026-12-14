import 'package:flutter_test/flutter_test.dart';
import 'package:darkchess/services/reel/music_synth.dart';
import 'package:darkchess/services/reel/reel_models.dart';
import 'package:darkchess/services/reel/reel_timeline.dart';

void main() {
  const game = ['e2e4', 'e7e5', 'g1f3', 'b8c6', 'f1c4', 'g8f6', 'f3g5', 'd7d5', 'e4d5', 'c6a5'];
  const src = ReelSource(white: 'A', black: 'B', ucis: game, result: '1-0', reason: 'resign');

  test('moves are replayed and land on the beat grid', () {
    final o = ReelOptions.forTemplate(kReelTemplates.first);
    final tl = ReelTimeline.build(src, o);
    expect(tl.moves.length, game.length);
    expect(tl.boards.length, game.length + 1);
    expect(tl.moves[8].captured, isNot(0)); // exd5 captures
    final beat = 60 / o.music.bpm;
    for (final m in tl.moves) {
      expect(((m.start / (beat * 0.25)) - (m.start / (beat * 0.25)).round()).abs() < 1e-6, isTrue);
      expect(m.slide <= m.dur, isTrue);
    }
    expect(tl.total, greaterThan(tl.movesEnd));
  });

  test('a very long game is squeezed into the time budget', () {
    final long = <String>[];
    for (var i = 0; i < 60; i++) {
      long.addAll(['g1f3', 'g8f6', 'f3g1', 'f6g8']);
    }
    final o = ReelOptions.forTemplate(kReelTemplates.first);
    final tl = ReelTimeline.build(ReelSource(white: 'A', black: 'B', ucis: long), o);
    expect(tl.movesEnd - tl.movesStart, lessThanOrEqualTo(o.maxMoveSeconds + 0.5));
  });

  test('music has the right length for every style', () async {
    for (final m in ReelMusic.values) {
      final pcm = await MusicSynth.render(m, 3.0, 1.0, const [ReelSfx(0, 'hit'), ReelSfx(1.2, 'capture'), ReelSfx(2.0, 'mate')]);
      expect(pcm.length, greaterThanOrEqualTo(3 * kReelSampleRate * 2));
    }
  });

  test('quiz mode inserts a countdown before the last move', () {
    final o = ReelOptions.forTemplate(kReelTemplates.first)..quiz = true;
    final tl = ReelTimeline.build(src, o);
    expect(tl.quizStart, isNotNull);
    expect(tl.quizEnd! - tl.quizStart!, greaterThan(2.5));
    expect(tl.moves.last.start, tl.quizEnd);
    expect(tl.sfx.where((e) => e.kind == 'tick').length, 3);
    expect(tl.hook, contains('FIND'));
  });

  test('captions, hook and piece sounds are produced', () {
    final o = ReelOptions.forTemplate(kReelTemplates.first);
    final tl = ReelTimeline.build(src, o);
    expect(tl.hook, isNotEmpty);
    expect(tl.captions.any((c) => c.text == 'FIRST BLOOD'), isTrue);
    expect(tl.sfx.any((e) => e.kind.startsWith('move:n')), isTrue); // Nf3 / Nc6
    expect(tl.sfx.any((e) => e.kind.startsWith('capture:')), isTrue);
  });

  test('every template and sound pack renders audio', () async {
    for (final pack in ReelSfxPack.values) {
      final pcm = await MusicSynth.render(ReelMusic.none, 2.0, 0.5, const [ReelSfx(0.1, 'move:n'), ReelSfx(0.4, 'capture:q'), ReelSfx(0.8, 'castle'), ReelSfx(1.0, 'promo'), ReelSfx(1.3, 'check'), ReelSfx(1.5, 'cls:blunder'), ReelSfx(1.7, 'tick')], pack);
      expect(pcm.length, greaterThanOrEqualTo(2 * kReelSampleRate * 2));
    }
    expect(kReelTemplates.length, greaterThanOrEqualTo(11));
    expect(kReelTemplates.first.id, 'review');
    expect(ReelOptions.forTemplate(kReelTemplates.first).template.introSeconds, 6.0);
  });

  test('even pace gives every move the same time, however long the game', () {
    final long = <String>[];
    for (var i = 0; i < 40; i++) {
      long.addAll(['g1f3', 'g8f6', 'f3g1', 'f6g8']);
    }
    final o = ReelOptions.forTemplate(kReelTemplates.first); // even is the default
    expect(o.pace, ReelPace.even);
    final tl = ReelTimeline.build(ReelSource(white: 'A', black: 'B', ucis: long), o);
    expect(tl.moves.map((m) => m.dur.toStringAsFixed(4)).toSet().length, 1);
  });

  test('the tempo of a chosen song drives the move timing', () {
    final o = ReelOptions.forTemplate(kReelTemplates.first)
      ..customMusicPath = '/x/song.mp3'
      ..customBpm = 100;
    final tl = ReelTimeline.build(src, o);
    expect(tl.bpm, 100);
    expect(tl.beat, closeTo(0.6, 1e-9));
  });
}
