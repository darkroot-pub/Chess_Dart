import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show compute;
import 'reel_models.dart';

const int kReelSampleRate = 44100;

/// Original, copyright-free music made on the phone: no audio files, no licensing, safe to upload anywhere.
/// The tempo equals [ReelMusic.bpm], so every chess move lands on the beat of the video.
class MusicSynth {
  /// 16-bit mono little-endian PCM of [seconds] length, with the effects of the video mixed in.
  /// [custom] is 16-bit mono 44.1 kHz PCM of the user's own song (already cut to [seconds]); it replaces the generated music.
  static Future<Uint8List> render(ReelMusic music, double seconds, double drop, List<ReelSfx> sfx,
      [ReelSfxPack pack = ReelSfxPack.wood, Uint8List? custom, double sfxLevel = 1.0]) {
    return compute(_renderEntry, <String, Object>{
      if (custom != null) 'custom': custom,
      'level': sfxLevel,
      'm': music.index,
      'sec': seconds,
      'drop': drop,
      'pack': pack.index,
      'sfx': [for (final e in sfx) [e.time, e.kind]],
    });
  }
}

Uint8List _renderEntry(Map<String, Object> a) {
  final music = ReelMusic.values[a['m'] as int];
  final seconds = a['sec'] as double;
  final pack = ReelSfxPack.values[a['pack'] as int];
  final s = _Synth(seconds);
  final custom = a['custom'] as Uint8List?;
  final level = (a['level'] as num).toDouble();
  if (custom != null) {
    s.mixCustom(custom);
  } else if (music != ReelMusic.none) {
    s.song(music, a['drop'] as double);
  }
  final base = (custom != null || music == ReelMusic.none) ? 1.25 : 1.0;
  if (level > 0.01) {
    for (final e in (a['sfx'] as List)) {
      final l = e as List;
      s.effect((l[0] as num).toDouble(), l[1] as String, base * level, pack);
    }
  }
  return s.master();
}

double _mtof(int m) => 440.0 * math.pow(2, (m - 69) / 12).toDouble();
double _tanh(double x) {
  if (x > 8) return 1;
  if (x < -8) return -1;
  final e = math.exp(2 * x);
  return (e - 1) / (e + 1);
}

class _Synth {
  static const double sr = 44100;
  final int n;
  final Float32List b;
  int _seed = 0x2545F491;

  _Synth(double seconds)
      : n = (seconds * sr).ceil() + 22050,
        b = Float32List((seconds * sr).ceil() + 22050);

  double _noise() {
    _seed ^= (_seed << 13) & 0xFFFFFFFF;
    _seed ^= _seed >> 17;
    _seed ^= (_seed << 5) & 0xFFFFFFFF;
    return (_seed & 0xFFFF) / 32768.0 - 1.0;
  }

  /// Noise through a one-pole high-pass (smaller [a] = lower cut-off).
  double Function() _hp(double a) {
    var lp = 0.0;
    return () {
      final x = _noise();
      lp += a * (x - lp);
      return x - lp;
    };
  }

  void _put(double at, double len, double Function(double t) f, double gain) {
    final start = (at * sr).round();
    final count = (len * sr).round();
    for (var i = 0; i < count; i++) {
      final idx = start + i;
      if (idx < 0) continue;
      if (idx >= n) break;
      b[idx] += f(i / sr) * gain;
    }
  }

  // ------------------------------------------------------------------ voices
  void kick(double at, double g) {
    var ph = 0.0;
    _put(at, 0.32, (t) {
      ph += 2 * math.pi * (42 + 130 * math.exp(-t * 34)) / sr;
      return math.sin(ph) * math.exp(-t * 8.0) * (t < 0.002 ? t / 0.002 : 1.0);
    }, g);
  }

  void snare(double at, double g) {
    final nz = _hp(0.07);
    _put(at, 0.25, (t) => nz() * math.exp(-t * 20) * 0.8 + math.sin(2 * math.pi * 190 * t) * math.exp(-t * 26) * 0.6, g);
  }

  void clap(double at, double g) {
    final nz = _hp(0.09);
    _put(at, 0.3, (t) {
      var burst = 0.0;
      for (final o in const [0.0, 0.011, 0.022]) {
        if (t >= o) burst += math.exp(-(t - o) * 90);
      }
      return nz() * (burst * 0.5 + math.exp(-t * 16) * 0.55);
    }, g);
  }

  void hat(double at, double g, {bool open = false}) {
    final nz = _hp(0.35);
    _put(at, open ? 0.22 : 0.06, (t) => nz() * math.exp(-t * (open ? 22 : 85)), g);
  }

  void cowbell(double at, int midi, double g) {
    final f = _mtof(midi);
    var p1 = 0.0, p2 = 0.0, lp = 0.0;
    _put(at, 0.26, (t) {
      p1 += 2 * math.pi * f / sr;
      p2 += 2 * math.pi * f * 1.5046 / sr;
      final sq = (math.sin(p1) > 0 ? 1.0 : -1.0) + (math.sin(p2) > 0 ? 1.0 : -1.0);
      lp += 0.3 * (sq - lp);
      return lp * math.exp(-t * 15) * 0.5;
    }, g);
  }

  void bass808(double at, int midi, double len, double g, {double drive = 1.8, double glide = 1.4}) {
    final f = _mtof(midi);
    var ph = 0.0;
    _put(at, len, (t) {
      ph += 2 * math.pi * f * (1 + glide * math.exp(-t * 45)) / sr;
      final env = (t < 0.004 ? t / 0.004 : 1.0) * math.exp(-3.2 * t / len) * math.min(1.0, (len - t) / 0.03);
      return _tanh(drive * math.sin(ph)) * env * 0.85;
    }, g);
  }

  void pluck(double at, int midi, double len, double g, {double decay = 6}) {
    final f = _mtof(midi);
    var ph = 0.0;
    _put(at, len, (t) {
      ph += 2 * math.pi * f / sr;
      var s = 0.0;
      for (var k = 1; k <= 5; k++) {
        s += math.sin(ph * k) / k;
      }
      return s * math.exp(-t * decay) * 0.5;
    }, g);
  }

  void bell(double at, int midi, double len, double g) {
    final f = _mtof(midi);
    _put(at, len, (t) {
      final w = 2 * math.pi * f * t;
      return (math.sin(w) + 0.5 * math.sin(w * 2.76) * math.exp(-t * 4) + 0.25 * math.sin(w * 5.4) * math.exp(-t * 8)) * math.exp(-t * (3.5 / len * 2)) * 0.5;
    }, g);
  }

  void rhodes(double at, List<int> midis, double len, double g) {
    final fs = midis.map(_mtof).toList();
    _put(at, len, (t) {
      var s = 0.0;
      for (final f in fs) {
        final w = 2 * math.pi * f * t;
        s += math.sin(w) + 0.35 * math.sin(2 * w) * math.exp(-t * 6) + 0.12 * math.sin(3 * w) * math.exp(-t * 9);
      }
      return s / fs.length * math.exp(-t * 1.6) * (1 + 0.06 * math.sin(t * 38)) * math.min(1.0, (len - t) / 0.08) * 0.6;
    }, g);
  }

  void pad(double at, double len, List<int> midis, double g, {double cutoff = 0.045, double attack = 0.5}) {
    final fs = midis.map(_mtof).toList();
    final ph = List<double>.filled(fs.length * 2, 0.0);
    var lp = 0.0;
    _put(at, len, (t) {
      var s = 0.0;
      for (var i = 0; i < fs.length; i++) {
        ph[2 * i] += fs[i] * 0.997 / sr;
        ph[2 * i + 1] += fs[i] * 1.003 / sr;
        s += (ph[2 * i] % 1.0) * 2 - 1 + (ph[2 * i + 1] % 1.0) * 2 - 1;
      }
      lp += cutoff * (s / (fs.length * 2) - lp);
      return lp * math.min(1.0, t / attack) * math.min(1.0, (len - t) / 0.6);
    }, g);
  }

  void sawBass(double at, int midi, double len, double g) {
    final f = _mtof(midi);
    var ph = 0.0, lp = 0.0;
    _put(at, len, (t) {
      ph += f / sr;
      lp += 0.09 * (((ph % 1.0) * 2 - 1) - lp);
      return lp * math.exp(-t * 5) * math.min(1.0, (len - t) / 0.01) * 1.4;
    }, g);
  }

  void timpani(double at, double g) {
    var ph = 0.0;
    final nz = _hp(0.05);
    _put(at, 1.0, (t) {
      ph += 2 * math.pi * (58 + 40 * math.exp(-t * 18)) / sr;
      return math.sin(ph) * math.exp(-t * 3.2) * 0.9 + nz() * math.exp(-t * 40) * 0.3;
    }, g);
  }

  void riser(double at, double len, double g) {
    final nz = _hp(0.12);
    _put(at, len, (t) {
      final x = t / len;
      return nz() * x * x;
    }, g);
  }

  void blip(double at, double f0, double f1, double len, double g, {double decay = 7}) {
    var ph = 0.0;
    _put(at, len, (t) {
      final f = f0 + (f1 - f0) * (t / len);
      ph += f / sr;
      return ((ph % 1.0) < 0.5 ? 1.0 : -1.0) * 0.45 * math.exp(-t * decay) * math.min(1.0, (len - t) / 0.004);
    }, g);
  }

  void womp(double at, double f0, double f1, double len, double g) {
    var ph = 0.0;
    _put(at, len, (t) {
      final f = f0 + (f1 - f0) * (t / len);
      ph += 2 * math.pi * f / sr;
      return math.sin(ph) * math.exp(-t * 4) * math.min(1.0, (len - t) / 0.02);
    }, g);
  }

  void woodTick(double at, double freq, double len, double g) {
    final nz = _hp(0.2);
    _put(at, len, (x) => nz() * math.exp(-x * 110) * 0.6 + math.sin(2 * math.pi * freq * x) * math.exp(-x * 55) * 0.4, g);
  }

  void thud(double at, double g, {double f = 60}) {
    var ph = 0.0;
    final nz = _hp(0.15);
    _put(at, 0.26, (x) {
      ph += 2 * math.pi * (f + 90 * math.exp(-x * 30)) / sr;
      return math.sin(ph) * math.exp(-x * 13) * 0.9 + nz() * math.exp(-x * 45) * 0.5;
    }, g);
  }

  // ------------------------------------------------------------------ piece sounds, per pack
  static int _pitch(String c) => switch (c) { 'n' => 74, 'b' => 71, 'r' => 62, 'q' => 79, 'k' => 59, _ => 78 };
  static int _low(String c) => switch (c) { 'n' => 48, 'b' => 50, 'r' => 41, 'q' => 52, 'k' => 38, _ => 45 };

  void _move(double t, String c, double g, ReelSfxPack pack) {
    switch (pack) {
      case ReelSfxPack.wood:
        {
          final f = switch (c) { 'n' => 400.0, 'b' => 450.0, 'r' => 300.0, 'q' => 480.0, 'k' => 360.0, _ => 520.0 };
          woodTick(t, f, c == 'r' ? 0.1 : 0.07, 0.6 * g * (c == 'r' ? 1.2 : 1.0));
          if (c == 'n') woodTick(t + 0.075, 330, 0.07, 0.5 * g);
          if (c == 'q') bell(t + 0.02, 94, 0.5, 0.22 * g);
          if (c == 'k') _put(t, 0.35, (x) => math.sin(2 * math.pi * 196 * x) * math.exp(-x * 9) * 0.35, g);
        }
      case ReelSfxPack.glass:
        bell(t, _pitch(c) + 12, 0.4, 0.5 * g);
        woodTick(t, 1800, 0.03, 0.25 * g);
      case ReelSfxPack.arcade:
        {
          final f = _mtof(_pitch(c));
          blip(t, f, f * 1.35, 0.08, 0.55 * g);
          if (c == 'n') blip(t + 0.07, f * 0.8, f * 1.1, 0.07, 0.45 * g);
          if (c == 'q') blip(t + 0.06, f * 1.5, f * 2, 0.08, 0.4 * g);
        }
      case ReelSfxPack.epic:
        {
          var ph = 0.0;
          _put(t, 0.22, (x) {
            ph += 2 * math.pi * (95 + 40 * math.exp(-x * 25)) / sr;
            return math.sin(ph) * math.exp(-x * 14) * 0.9;
          }, 0.7 * g);
          if (c == 'q') bell(t, 91, 0.8, 0.25 * g);
          if (c == 'k') sawBass(t, 38, 0.35, 0.5 * g);
        }
      case ReelSfxPack.bass:
        bass808(t, _low(c), 0.24, 0.9 * g, drive: 2.0, glide: 0.5);
    }
  }

  void _capture(double t, String c, double g, ReelSfxPack pack) {
    switch (pack) {
      case ReelSfxPack.wood:
        thud(t, 0.85 * g);
        woodTick(t, 300, 0.09, 0.5 * g);
        if (c == 'q') bass808(t, 33, 0.5, 0.4 * g);
      case ReelSfxPack.glass:
        {
          final nz = _hp(0.12);
          _put(t, 0.35, (x) => nz() * math.exp(-x * 14) * 0.8, 0.7 * g);
          for (var i = 0; i < 4; i++) {
            bell(t + 0.02 * i, 84 + (i * 5) % 12, 0.4, 0.3 * g);
          }
        }
      case ReelSfxPack.arcade:
        {
          final nz = _hp(0.25);
          _put(t, 0.22, (x) => nz() * math.exp(-x * 12) * 0.9, 0.7 * g);
          blip(t, 300, 60, 0.18, 0.7 * g, decay: 5);
        }
      case ReelSfxPack.epic:
        timpani(t, 0.9 * g);
        thud(t, 0.5 * g, f: 50);
      case ReelSfxPack.bass:
        bass808(t, _low(c) - 5, 0.38, 1.0 * g, drive: 2.4, glide: 1.2);
        cowbell(t, 80, 0.55 * g);
    }
  }

  void _promo(double t, double g, ReelSfxPack pack) {
    const notes = [72, 76, 79, 84];
    for (var i = 0; i < notes.length; i++) {
      final at = t + i * 0.075;
      switch (pack) {
        case ReelSfxPack.arcade:
          {
            final f = _mtof(notes[i]);
            blip(at, f, f, 0.09, 0.55 * g);
          }
        case ReelSfxPack.bass:
          cowbell(at, notes[i] + 7, 0.5 * g);
        case ReelSfxPack.epic:
          pluck(at, notes[i] - 12, 0.5, 0.45 * g, decay: 3);
        default:
          bell(at, notes[i] + 12, 0.5, 0.45 * g);
      }
    }
  }

  void _check(double t, double g, ReelSfxPack pack) {
    switch (pack) {
      case ReelSfxPack.arcade:
        blip(t, 880, 880, 0.08, 0.6 * g);
        blip(t + 0.1, 660, 660, 0.08, 0.6 * g);
        blip(t + 0.2, 880, 880, 0.1, 0.6 * g);
      case ReelSfxPack.epic:
        sawBass(t, 36, 0.5, 0.7 * g);
        bell(t, 88, 0.7, 0.3 * g);
      case ReelSfxPack.bass:
        cowbell(t, 81, 0.7 * g);
        cowbell(t + 0.11, 78, 0.6 * g);
      default:
        _put(t, 0.45, (x) => (math.sin(2 * math.pi * 1318 * x) + math.sin(2 * math.pi * 1760 * x)) * math.exp(-x * 9) * 0.5, 0.4 * g);
    }
  }

  void _mate(double t, double g, ReelSfxPack pack) {
    if (pack == ReelSfxPack.arcade) {
      for (var i = 0; i < 6; i++) {
        final f = 880 - i * 110.0;
        blip(t + i * 0.09, f, f * 0.9, 0.1, 0.6 * g);
      }
      blip(t + 0.6, 120, 40, 0.5, 0.8 * g, decay: 4);
      return;
    }
    bass808(t, 28, 1.6, 1.2 * g, drive: 2.6, glide: 2.2);
    final nz = _hp(0.1);
    _put(t, 0.9, (x) => nz() * math.exp(-x * 7) * 0.6, 0.6 * g);
    if (pack == ReelSfxPack.bass) {
      for (var i = 0; i < 8; i++) {
        hat(t + 0.3 + i * 0.05, 0.4 + i * 0.05);
      }
    }
    if (pack == ReelSfxPack.epic) timpani(t, 1.0 * g);
  }

  void _tick(double t, double g, ReelSfxPack pack) {
    switch (pack) {
      case ReelSfxPack.arcade:
        blip(t, 1000, 1000, 0.07, 0.6 * g);
      case ReelSfxPack.glass:
        bell(t, 91, 0.3, 0.5 * g);
      case ReelSfxPack.epic:
        timpani(t, 0.45 * g);
      case ReelSfxPack.bass:
        hat(t, 0.8 * g);
        woodTick(t, 1200, 0.04, 0.4 * g);
      case ReelSfxPack.wood:
        woodTick(t, 900, 0.06, 0.8 * g);
    }
  }

  void _cls(double t, String c, double g, ReelSfxPack pack) {
    switch (c) {
      case 'brilliant':
        {
          const notes = [79, 83, 86, 91];
          for (var i = 0; i < notes.length; i++) {
            if (pack == ReelSfxPack.arcade) {
              final f = _mtof(notes[i]);
              blip(t + i * 0.06, f, f, 0.12, 0.5 * g);
            } else {
              bell(t + i * 0.06, notes[i] + 12, 0.8, 0.4 * g);
            }
          }
        }
      case 'great':
        bell(t, 91, 0.7, 0.5 * g);
      case 'blunder':
        womp(t, 330, 70, 0.6, 0.8 * g);
        thud(t + 0.05, 0.5 * g, f: 45);
      case 'mistake':
        womp(t, 190, 110, 0.35, 0.7 * g);
      case 'miss':
        blip(t, 520, 400, 0.1, 0.5 * g);
        blip(t + 0.11, 380, 260, 0.14, 0.5 * g);
    }
  }

  // ------------------------------------------------------------------ video effects
  void effect(double t, String kind, double gain, ReelSfxPack pack) {
    final parts = kind.split(':');
    final base = parts[0];
    final arg = parts.length > 1 ? parts[1] : '';
    switch (base) {
      case 'move':
        _move(t, arg, gain, pack);
      case 'capture':
        _capture(t, arg, gain, pack);
      case 'castle':
        {
          _move(t, 'r', gain * 0.9, pack);
          _move(t + 0.11, 'k', gain * 0.9, pack);
        }
      case 'promo':
        _promo(t, gain, pack);
      case 'check':
        _check(t, gain, pack);
      case 'mate':
        _mate(t, gain, pack);
      case 'tick':
        _tick(t, gain, pack);
      case 'cls':
        _cls(t, arg, gain, pack);
      case 'go':
        {
          final nz = _hp(0.1);
          _put(t, 0.35, (x) => nz() * math.exp(-x * 10) * 0.5 + math.sin(2 * math.pi * (300 + 900 * x) * x) * math.exp(-x * 8) * 0.5, 0.8 * gain);
        }
      case 'boom':
        bass808(t, 31, 1.2, 0.9 * gain, drive: 2.2);
      case 'hit':
        {
          var ph = 0.0;
          final nz = _hp(0.08);
          _put(t, 0.9, (x) {
            ph += 2 * math.pi * (48 + 60 * math.exp(-x * 20)) / sr;
            return math.sin(ph) * math.exp(-x * 4.5) * 0.9 + nz() * math.exp(-x * 16) * 0.5;
          }, 0.9 * gain);
        }
      case 'whoosh':
        {
          final nz = _hp(0.1);
          _put(t - 0.5, 0.55, (x) {
            final k = x / 0.55;
            return nz() * k * k * k;
          }, 0.7 * gain);
        }
    }
  }

  // ------------------------------------------------------------------ songs
  void song(ReelMusic m, double drop) {
    final total = n / sr;
    switch (m) {
      case ReelMusic.phonk:
        _phonk(total, drop, 0);
      case ReelMusic.phonkAggro:
        _phonk(total, drop, 1);
      case ReelMusic.phonkMemphis:
        _phonk(total, drop, 2);
      case ReelMusic.phonkBrazil:
        _phonk(total, drop, 3);
      case ReelMusic.darkTrap:
        _trap(total, drop);
      case ReelMusic.lofi:
        _lofi(total, drop);
      case ReelMusic.cinematic:
        _cinematic(total, drop);
      case ReelMusic.synthwave:
        _synthwave(total, drop);
      case ReelMusic.drill:
        _drill(total, drop);
      case ReelMusic.chiptune:
        _chiptune(total, drop);
      case ReelMusic.edm:
        _edm(total, drop);
      case ReelMusic.none:
        break;
    }
  }

  void siren(double at, double len, double g) {
    var ph = 0.0;
    _put(at, len, (t) {
      final f = 640 + 260 * math.sin(2 * math.pi * 1.2 * t) + 120 * math.sin(2 * math.pi * 6 * t);
      ph += f / sr;
      final env = math.min(1.0, t / 0.05) * math.min(1.0, (len - t) / 0.15);
      return ((ph % 1.0) * 2 - 1) * 0.3 * env;
    }, g);
  }

  /// Phonk in four flavours: 0 drift, 1 aggressive, 2 memphis (slow and dusty), 3 brazilian (funk drums).
  void _phonk(double total, double drop, int v) {
    final bpm = const [140.0, 150.0, 128.0, 132.0][v];
    final step = 60 / bpm / 4, bar = step * 16;
    const roots = [33, 29, 31, 28];
    const melA = [(0, 81), (3, 81), (6, 79), (8, 76), (10, 79), (12, 81), (14, 79)];
    const melB = [(0, 76), (3, 76), (6, 74), (8, 72), (10, 74), (12, 76), (14, 72)];
    const melFast = [(0, 84), (2, 84), (3, 81), (5, 79), (6, 81), (8, 84), (10, 84), (11, 88), (13, 86), (14, 84)];
    const melSlow = [(0, 76), (6, 79), (10, 76), (13, 74)];
    const melFunk = [(0, 81), (3, 84), (6, 81), (7, 79), (10, 76), (12, 79), (14, 81)];
    final kicks = const [
      [0, 6, 10],
      [0, 4, 6, 8, 12, 14],
      [0, 10],
      [0, 3, 6, 10, 12]
    ][v];
    final claps = const [
      [4, 12],
      [4, 12],
      [8],
      [4, 7, 12]
    ][v];
    final bassHits = const [
      [0, 3, 6, 10, 14],
      [0, 2, 6, 8, 10, 14],
      [0, 6, 10],
      [0, 3, 6, 10, 12]
    ][v];
    final drive = const [1.8, 3.4, 1.5, 2.4][v];
    riser(math.max(0.0, drop - 1.6), 1.6, v == 1 ? 0.7 : 0.5);
    for (var i = 0; i * bar < total; i++) {
      final t0 = i * bar;
      final full = t0 + 1e-6 >= drop;
      final root = roots[i % 4];
      if (i % 2 == 0) pad(t0, bar * 2, [57, 60, 64, 67], v == 2 ? 0.2 : 0.16, cutoff: 0.03, attack: 0.6);
      if (v == 2 && i % 2 == 0) rhodes(t0, [57, 60, 64, 67], bar * 1.9, 0.22);
      if (v == 1 && full && i % 2 == 1) siren(t0 + bar * 0.5, bar * 1.3, 0.5);
      for (var s = 0; s < 16; s++) {
        final swing = v == 2 && s % 2 == 1 ? step * 0.3 : 0.0;
        final at = t0 + s * step + swing;
        final hv = (s % 2 == 0 ? 0.5 : 0.22) * (full ? 1.0 : 0.6) * (v == 2 ? 0.7 : 1.0);
        hat(at, hv, open: s == 14 && full);
        if (full && (i % 4 == 3 || v == 1) && s >= 12) hat(at + step / 2, 0.3);
        if (v == 3 && full && s % 4 == 1) hat(at, 0.45, open: true);
        if (!full) continue;
        if (kicks.contains(s)) kick(at, 1.0);
        if (claps.contains(s)) {
          clap(at, 0.8);
          snare(at, v == 1 ? 0.6 : 0.35);
        }
        if (bassHits.contains(s)) bass808(at, s == 14 || (v == 1 && s == 10) ? root + 12 : root, s == 0 ? step * (v == 2 ? 8 : 6) : step * 3, 0.95, drive: drive, glide: v == 2 ? 0.7 : 1.4);
      }
      if (full) {
        final mel = switch (v) { 1 => melFast, 2 => melSlow, 3 => melFunk, _ => (i % 2 == 0 ? melA : melB) };
        for (final (st, midi) in mel) {
          cowbell(t0 + st * step, midi + (v == 1 && i % 2 == 1 ? -5 : 0), v == 2 ? 0.6 : 0.8);
        }
      }
    }
    if (v == 2) {
      final nz = _hp(0.5);
      for (var i = 0; i < n; i++) {
        final pop = (_noise() > 0.9995) ? _noise() * 0.5 : 0.0;
        b[i] += pop + nz() * 0.005;
      }
    }
  }

  void _trap(double total, double drop) {
    const bpm = 140.0;
    final step = 60 / bpm / 4, bar = step * 16;
    const roots = [33, 29, 36, 31];
    const arp = [69, 72, 76, 72, 69, 72, 79, 76];
    riser(math.max(0.0, drop - 1.6), 1.6, 0.4);
    for (var i = 0; i * bar < total; i++) {
      final t0 = i * bar;
      final full = t0 + 1e-6 >= drop;
      pad(t0, bar, [57, 60, 64], 0.13, cutoff: 0.03, attack: 0.4);
      for (var s = 0; s < 16; s++) {
        final at = t0 + s * step;
        if (s % 2 == 0 || (full && s % 4 == 3)) hat(at, full ? (s % 4 == 0 ? 0.5 : 0.28) : 0.2);
        if (s % 2 == 0) bell(at, arp[(s ~/ 2) % 8] + (i % 4 == 3 ? 5 : 0), 0.6, 0.34);
        if (!full) continue;
        if (s == 0 || s == 10) kick(at, 1.0);
        if (s == 8) {
          clap(at, 0.9);
          snare(at, 0.4);
        }
        if (s == 0) bass808(at, roots[i % 4], bar * 0.62, 1.0, drive: 2.0);
        if (s == 10) bass808(at, roots[i % 4] + 7, step * 5, 0.9, drive: 2.0);
      }
    }
  }

  void _lofi(double total, double drop) {
    const bpm = 84.0;
    final step = 60 / bpm / 4, bar = step * 16;
    const chords = [
      [57, 60, 64, 67],
      [50, 57, 60, 65],
      [55, 59, 62, 65],
      [48, 55, 59, 64]
    ];
    const roots = [33, 38, 31, 36];
    for (var i = 0; i * bar < total; i++) {
      final t0 = i * bar;
      final full = t0 + 1e-6 >= drop;
      rhodes(t0, chords[i % 4], bar * 0.95, 0.5);
      for (var s = 0; s < 16; s++) {
        final at = t0 + s * step + (s % 2 == 1 ? step * 0.25 : 0.0);
        if (s % 2 == 0) hat(at, 0.16);
        if (!full) continue;
        if (s == 0 || s == 10) kick(at, 0.75);
        if (s == 8) snare(at, 0.45);
        if (s == 0 || s == 6 || s == 11) bass808(at, roots[i % 4], step * 4, 0.55, drive: 1.1, glide: 0.2);
      }
    }
    // vinyl crackle + hiss
    final nz = _hp(0.5);
    for (var i = 0; i < n; i++) {
      final pop = (_noise() > 0.9996) ? _noise() * 0.5 : 0.0;
      b[i] += pop + nz() * 0.006;
    }
  }

  void _cinematic(double total, double drop) {
    const bpm = 96.0;
    final beat = 60 / bpm, bar = beat * 4;
    const chords = [
      [45, 52, 57, 60, 64],
      [41, 48, 53, 57, 60],
      [43, 50, 55, 59, 62],
      [40, 47, 52, 55, 59]
    ];
    riser(math.max(0.0, drop - 2.4), 2.4, 0.7);
    for (var i = 0; i * bar < total; i++) {
      final t0 = i * bar;
      final full = t0 + 1e-6 >= drop;
      pad(t0, bar * 1.15, chords[i % 4], full ? 0.3 : 0.22, cutoff: 0.06, attack: 1.2);
      if (!full) continue;
      timpani(t0, 0.9);
      timpani(t0 + beat * 2.5, 0.5);
      if (i % 2 == 1) timpani(t0 + beat * 3.5, 0.6);
      for (var k = 0; k < 4; k++) {
        pluck(t0 + k * beat, chords[i % 4][k % 4] + 24, beat * 1.4, 0.3, decay: 3.2);
      }
    }
  }

  void _synthwave(double total, double drop) {
    const bpm = 112.0;
    final step = 60 / bpm / 4, bar = step * 16;
    const roots = [33, 29, 36, 31];
    const arp = [57, 64, 69, 64, 60, 67, 72, 67];
    riser(math.max(0.0, drop - 1.8), 1.8, 0.45);
    for (var i = 0; i * bar < total; i++) {
      final t0 = i * bar;
      final full = t0 + 1e-6 >= drop;
      pad(t0, bar, [57, 60, 64, 69], 0.2, cutoff: 0.05, attack: 0.3);
      for (var s = 0; s < 16; s++) {
        final at = t0 + s * step;
        if (s % 2 == 0) pluck(at, arp[(s ~/ 2) % 8] + (i % 4 >= 2 ? 3 : 0), step * 2.2, 0.28, decay: 7);
        if (!full) {
          if (s % 4 == 0) hat(at, 0.25);
          continue;
        }
        if (s % 4 == 0) kick(at, 0.95);
        if (s == 4 || s == 12) clap(at, 0.7);
        if (s % 4 == 2) hat(at, 0.4, open: true);
        sawBass(at, roots[i % 4] + (s % 4 == 2 ? 12 : 0), step * 0.95, 0.55);
      }
    }
  }

  void _drill(double total, double drop) {
    const bpm = 142.0;
    final step = 60 / bpm / 4, bar = step * 16;
    const arp = [67, 70, 74, 70, 67, 70, 77, 74];
    riser(math.max(0.0, drop - 1.6), 1.6, 0.4);
    for (var i = 0; i < total / bar; i++) {
      final t0 = i * bar;
      final full = t0 + 1e-6 >= drop;
      pad(t0, bar, [55, 58, 62], 0.12, cutoff: 0.03, attack: 0.5);
      for (var s = 0; s < 16; s++) {
        final at = t0 + s * step;
        hat(at, (s % 2 == 0 ? 0.45 : 0.2) * (full ? 1.0 : 0.6));
        if (full && i % 4 == 3 && s >= 12) hat(at + step / 2, 0.3);
        if (s % 2 == 0) pluck(at, arp[(s ~/ 2) % 8], step * 3, 0.3, decay: 4.5);
        if (!full) continue;
        if (s == 0 || s == 10) kick(at, 1.0);
        if (s == 8) {
          snare(at, 0.8);
          clap(at, 0.4);
        }
        if (s == 0) bass808(at, 31, step * 6, 1.0, drive: 2.0, glide: 1.8);
        if (s == 6) bass808(at, 31, step * 3, 0.9, drive: 2.0, glide: 2.4);
        if (s == 10) bass808(at, 28, step * 6, 1.0, drive: 2.0, glide: 1.8);
      }
    }
  }

  void _chiptune(double total, double drop) {
    const bpm = 150.0;
    final step = 60 / bpm / 4, bar = step * 16;
    const roots = [45, 41, 48, 43];
    const chords = [
      [57, 60, 64, 69],
      [53, 57, 60, 65],
      [60, 64, 67, 72],
      [55, 59, 62, 67]
    ];
    const lead = [81, 0, 84, 0, 88, 0, 84, 81, 79, 0, 81, 0, 84, 0, 81, 79];
    for (var i = 0; i < total / bar; i++) {
      final t0 = i * bar;
      final full = t0 + 1e-6 >= drop;
      final ch = chords[i % 4];
      for (var s = 0; s < 16; s++) {
        final at = t0 + s * step;
        final fa = _mtof(ch[s % 4]);
        blip(at, fa, fa, step * 0.9, 0.22, decay: 3);
        if (!full) continue;
        if (s % 4 == 0) kick(at, 0.75);
        if (s == 4 || s == 12) snare(at, 0.5);
        if (s % 2 == 0) hat(at + step, 0.3);
        final fb = _mtof(roots[i % 4] + (s % 8 == 4 ? 12 : 0));
        blip(at, fb, fb, step * 0.95, 0.4, decay: 1.5);
        if (lead[s] != 0 && i % 2 == 1) {
          final fl = _mtof(lead[s]);
          blip(at, fl, fl, step * 1.6, 0.34, decay: 4);
        }
      }
    }
  }

  void _edm(double total, double drop) {
    const bpm = 128.0;
    final step = 60 / bpm / 4, bar = step * 16;
    const roots = [33, 29, 36, 31];
    const chords = [
      [57, 60, 64],
      [53, 57, 60],
      [60, 64, 67],
      [55, 59, 62]
    ];
    riser(math.max(0.0, drop - 2.0), 2.0, 0.6);
    for (var i = 0; i < total / bar; i++) {
      final t0 = i * bar;
      final full = t0 + 1e-6 >= drop;
      final lastBuild = !full && t0 + bar + 1e-6 >= drop;
      pad(t0, bar, chords[i % 4], full ? 0.1 : 0.16, cutoff: 0.05, attack: 0.25);
      for (var s = 0; s < 16; s++) {
        final at = t0 + s * step;
        if (lastBuild && s % 2 == 0) snare(at, 0.2 + 0.04 * s);
        if (!full) {
          if (s % 4 == 0) hat(at, 0.25);
          continue;
        }
        if (s % 4 == 0) kick(at, 1.0);
        if (s == 4 || s == 12) clap(at, 0.8);
        if (s % 4 == 2) {
          hat(at, 0.5, open: true);
          sawBass(at, roots[i % 4], step * 3, 0.7);
        }
        if (const [0, 3, 6, 10, 13].contains(s)) pad(at, step * 2.6, [for (final m in chords[i % 4]) m + 12], 0.3, cutoff: 0.12, attack: 0.01);
      }
    }
  }

  /// Adds the user's own song (16-bit mono little-endian PCM) to the mix.
  void mixCustom(Uint8List pcm) {
    final bd = ByteData.sublistView(pcm);
    final count = math.min(n, pcm.length ~/ 2);
    for (var i = 0; i < count; i++) {
      b[i] += bd.getInt16(i * 2, Endian.little) / 32768.0 * 0.9;
    }
  }

  // ------------------------------------------------------------------ master
  Uint8List master() {
    var peak = 0.0;
    for (var i = 0; i < n; i++) {
      final v = b[i].abs();
      if (v > peak) peak = v;
    }
    final scale = peak > 0 ? 0.92 / peak : 1.0;
    final out = ByteData(n * 2);
    final fadeOutStart = n - (sr * 1.4).round();
    for (var i = 0; i < n; i++) {
      var v = _tanh(b[i] * scale * 1.25) * 0.95;
      if (i < 800) v *= i / 800;
      if (i > fadeOutStart) v *= math.max(0.0, (n - i) / (n - fadeOutStart));
      out.setInt16(i * 2, (v * 32767).round().clamp(-32768, 32767).toInt(), Endian.little);
    }
    return out.buffer.asUint8List();
  }
}

/// Estimates the tempo (beats per minute, 70..180) of 16-bit mono 44.1 kHz PCM from its loudness pulses.
Future<double> estimateTempo(Uint8List pcm) => compute(_tempoEntry, pcm);

double _tempoEntry(Uint8List pcm) {
  final n = pcm.length ~/ 2;
  const hop = 441; // 10 ms
  final frames = n ~/ hop;
  if (frames < 600) return 120;
  final bd = ByteData.sublistView(pcm);
  final env = List<double>.filled(frames, 0);
  for (var f = 0; f < frames; f++) {
    var sum = 0.0;
    for (var i = 0; i < hop; i++) {
      final v = bd.getInt16((f * hop + i) * 2, Endian.little) / 32768.0;
      sum += v * v;
    }
    env[f] = math.sqrt(sum / hop);
  }
  final flux = List<double>.filled(frames, 0);
  for (var f = 1; f < frames; f++) {
    flux[f] = math.max(0.0, env[f] - env[f - 1]);
  }
  var mean = 0.0;
  for (final v in flux) {
    mean += v;
  }
  mean /= frames;
  for (var f = 0; f < frames; f++) {
    flux[f] = math.max(0.0, flux[f] - mean);
  }
  var best = 120.0, bestScore = -1.0;
  for (var bpm = 70.0; bpm <= 180.0; bpm += 0.5) {
    final lag = 6000 / bpm; // beat length in 10 ms frames
    var score = 0.0;
    for (var m = 1; m <= 4; m++) {
      final l = (lag * m).round();
      if (l >= frames) break;
      var acc = 0.0;
      for (var f = 0; f + l < frames; f++) {
        acc += flux[f] * flux[f + l];
      }
      score += acc / (frames - l);
    }
    // gentle preference for the usual 85..150 range, so 70 is not picked for a 140 song
    final w = (bpm >= 85 && bpm <= 150) ? 1.0 : 0.82;
    score *= w;
    if (score > bestScore) {
      bestScore = score;
      best = bpm;
    }
  }
  return best.roundToDouble();
}
