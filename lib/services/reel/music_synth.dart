import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show compute;
import 'reel_models.dart';

const int kReelSampleRate = 44100;

/// Original, copyright-free music made on the phone: no audio files, no licensing, safe to upload anywhere.
/// The tempo equals [ReelMusic.bpm], so every chess move lands on the beat of the video.
class MusicSynth {
  /// 16-bit mono little-endian PCM of [seconds] length, with the effects of the video mixed in.
  static Future<Uint8List> render(ReelMusic music, double seconds, double drop, List<ReelSfx> sfx) {
    return compute(_renderEntry, <String, Object>{
      'm': music.index,
      'sec': seconds,
      'drop': drop,
      'sfx': [for (final e in sfx) [e.time, e.kind]],
    });
  }
}

Uint8List _renderEntry(Map<String, Object> a) {
  final music = ReelMusic.values[a['m'] as int];
  final seconds = a['sec'] as double;
  final s = _Synth(seconds);
  if (music != ReelMusic.none) s.song(music, a['drop'] as double);
  for (final e in (a['sfx'] as List)) {
    final l = e as List;
    s.effect((l[0] as num).toDouble(), l[1] as String, music == ReelMusic.none ? 1.2 : 1.0);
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

  // ------------------------------------------------------------------ video effects
  void effect(double t, String kind, double gain) {
    switch (kind) {
      case 'move':
        {
        final nz = _hp(0.2);
        _put(t, 0.07, (x) => nz() * math.exp(-x * 110) * 0.6 + math.sin(2 * math.pi * 430 * x) * math.exp(-x * 60) * 0.35, 0.5 * gain);
        }
      case 'capture':
        {
        var ph = 0.0;
        final nz = _hp(0.15);
        _put(t, 0.25, (x) {
          ph += 2 * math.pi * (60 + 90 * math.exp(-x * 30)) / sr;
          return math.sin(ph) * math.exp(-x * 13) * 0.9 + nz() * math.exp(-x * 45) * 0.5;
        }, 0.8 * gain);
        }
      case 'check':
        {
        _put(t, 0.45, (x) => (math.sin(2 * math.pi * 1318 * x) + math.sin(2 * math.pi * 1760 * x)) * math.exp(-x * 9) * 0.5, 0.4 * gain);
        }
      case 'mate':
        {
        bass808(t, 28, 1.6, 1.2 * gain, drive: 2.6, glide: 2.2);
        final nz = _hp(0.1);
        _put(t, 0.9, (x) => nz() * math.exp(-x * 7) * 0.6, 0.6 * gain);
        }
      case 'boom':
        {
        bass808(t, 31, 1.2, 0.9 * gain, drive: 2.2);
        }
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
        _phonk(total, drop);
      case ReelMusic.darkTrap:
        _trap(total, drop);
      case ReelMusic.lofi:
        _lofi(total, drop);
      case ReelMusic.cinematic:
        _cinematic(total, drop);
      case ReelMusic.synthwave:
        _synthwave(total, drop);
      case ReelMusic.none:
        break;
    }
  }

  void _phonk(double total, double drop) {
    const bpm = 140.0;
    final step = 60 / bpm / 4, bar = step * 16;
    const roots = [33, 29, 31, 28];
    const melA = [(0, 81), (3, 81), (6, 79), (8, 76), (10, 79), (12, 81), (14, 79)];
    const melB = [(0, 76), (3, 76), (6, 74), (8, 72), (10, 74), (12, 76), (14, 72)];
    riser(math.max(0.0, drop - 1.6), 1.6, 0.5);
    for (var i = 0; i * bar < total; i++) {
      final t0 = i * bar;
      final full = t0 + 1e-6 >= drop;
      final root = roots[i % 4];
      if (i % 2 == 0) pad(t0, bar * 2, [57, 60, 64, 67], 0.16, cutoff: 0.03, attack: 0.6);
      for (var s = 0; s < 16; s++) {
        final at = t0 + s * step;
        final hv = (s % 2 == 0 ? 0.5 : 0.22) * (full ? 1.0 : 0.6);
        hat(at, hv, open: s == 14 && full);
        if (full && i % 4 == 3 && s >= 12) hat(at + step / 2, 0.3);
        if (!full) continue;
        if (const [0, 6, 10].contains(s)) kick(at, 1.0);
        if (s == 4 || s == 12) {
          clap(at, 0.8);
          snare(at, 0.35);
        }
        if (const [0, 3, 6, 10, 14].contains(s)) bass808(at, s == 14 ? root + 12 : root, s == 0 ? step * 6 : step * 3, 0.95);
      }
      if (full) {
        for (final (st, midi) in (i % 2 == 0 ? melA : melB)) {
          cowbell(t0 + st * step, midi, 0.8);
        }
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
