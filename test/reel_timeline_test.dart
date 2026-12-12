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
    expect(tl.movesEnd - tl.movesStart, lessThanOrEqualTo(ReelTimeline.maxMoveSeconds + 0.5));
  });

  test('music has the right length for every style', () async {
    for (final m in ReelMusic.values) {
      final pcm = await MusicSynth.render(m, 3.0, 1.0, const [ReelSfx(0, 'hit'), ReelSfx(1.2, 'capture'), ReelSfx(2.0, 'mate')]);
      expect(pcm.length, greaterThanOrEqualTo(3 * kReelSampleRate * 2));
    }
  });
}
