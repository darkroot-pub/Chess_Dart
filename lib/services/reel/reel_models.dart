import 'package:flutter/material.dart';

/// What a reel is made from: one finished game.
class ReelSource {
  final String white, black, event, result, reason;
  final int? whiteRating, blackRating;
  final List<String> ucis;
  final String? startFen;
  const ReelSource({
    required this.white,
    required this.black,
    required this.ucis,
    this.event = '',
    this.result = '',
    this.reason = '',
    this.whiteRating,
    this.blackRating,
    this.startFen,
  });
}

enum ReelMusic { phonk, darkTrap, lofi, cinematic, synthwave, none }

extension ReelMusicX on ReelMusic {
  String get label => switch (this) {
        ReelMusic.phonk => 'Phonk',
        ReelMusic.darkTrap => 'Dark trap',
        ReelMusic.lofi => 'Lo-fi',
        ReelMusic.cinematic => 'Cinematic',
        ReelMusic.synthwave => 'Synthwave',
        ReelMusic.none => 'No music',
      };

  /// Every move of the video lands on this tempo.
  double get bpm => switch (this) {
        ReelMusic.phonk => 140,
        ReelMusic.darkTrap => 140,
        ReelMusic.lofi => 84,
        ReelMusic.cinematic => 96,
        ReelMusic.synthwave => 112,
        ReelMusic.none => 120,
      };
}

enum ReelPace { fast, normal, dramatic }

extension ReelPaceX on ReelPace {
  String get label => switch (this) { ReelPace.fast => 'Fast', ReelPace.normal => 'Normal', ReelPace.dramatic => 'Dramatic' };
}

enum ReelStyle { phonk, neon, gold, clean }

/// A look: colours, board, pieces and the kind of motion graphics behind the board.
class ReelTemplate {
  final String id, name, tagline;
  final ReelStyle style;
  final Color bg1, bg2, accent, accent2, boardLight, boardDark, text;
  final String pieceSet;
  final ReelMusic music;
  const ReelTemplate({
    required this.id,
    required this.name,
    required this.tagline,
    required this.style,
    required this.bg1,
    required this.bg2,
    required this.accent,
    required this.accent2,
    required this.boardLight,
    required this.boardDark,
    required this.text,
    required this.pieceSet,
    required this.music,
  });
}

const List<ReelTemplate> kReelTemplates = [
  ReelTemplate(
    id: 'phonk',
    name: 'Phonk Drift',
    tagline: 'Red & black, glitch, cowbell',
    style: ReelStyle.phonk,
    bg1: Color(0xFF050505),
    bg2: Color(0xFF3A0508),
    accent: Color(0xFFFF2A3D),
    accent2: Color(0xFFFFB02E),
    boardLight: Color(0xFFB9AFA7),
    boardDark: Color(0xFF3B2A2C),
    text: Color(0xFFFFFFFF),
    pieceSet: 'cburnett',
    music: ReelMusic.phonk,
  ),
  ReelTemplate(
    id: 'neon',
    name: 'Neon Night',
    tagline: 'Retro grid, cyan & magenta',
    style: ReelStyle.neon,
    bg1: Color(0xFF0B0620),
    bg2: Color(0xFF2B0B4F),
    accent: Color(0xFF22E6FF),
    accent2: Color(0xFFFF3DCB),
    boardLight: Color(0xFF8E86C9),
    boardDark: Color(0xFF2A2260),
    text: Color(0xFFFFFFFF),
    pieceSet: 'cburnett',
    music: ReelMusic.synthwave,
  ),
  ReelTemplate(
    id: 'gold',
    name: 'Royal Gold',
    tagline: 'Black, gold, cinematic',
    style: ReelStyle.gold,
    bg1: Color(0xFF070707),
    bg2: Color(0xFF2A1E06),
    accent: Color(0xFFF2B93B),
    accent2: Color(0xFFFFE9A8),
    boardLight: Color(0xFFE3CFA0),
    boardDark: Color(0xFF6B4E1E),
    text: Color(0xFFFFF4D6),
    pieceSet: 'merida',
    music: ReelMusic.cinematic,
  ),
  ReelTemplate(
    id: 'clean',
    name: 'Clean Light',
    tagline: 'Bright, minimal, lo-fi',
    style: ReelStyle.clean,
    bg1: Color(0xFFF5F8FF),
    bg2: Color(0xFFD5E2FF),
    accent: Color(0xFF2563EB),
    accent2: Color(0xFF16A34A),
    boardLight: Color(0xFFEEEED2),
    boardDark: Color(0xFF769656),
    text: Color(0xFF0F172A),
    pieceSet: 'cburnett',
    music: ReelMusic.lofi,
  ),
];

const List<String> kReelPieceSets = ['cburnett', 'merida', 'alpha', 'staunty', 'celtic', 'fantasy', 'pixel'];

/// Everything the admin can change in the studio.
class ReelOptions {
  ReelTemplate template;
  ReelMusic music;
  ReelPace pace;
  String pieceSet;
  String title; // intro headline
  String handle; // outro call to action
  bool flipped, showCaptured, showMoveText;
  ReelOptions({
    required this.template,
    required this.music,
    this.pace = ReelPace.normal,
    required this.pieceSet,
    this.title = 'GAME OF THE DAY',
    this.handle = '@DarkRoot',
    this.flipped = false,
    this.showCaptured = true,
    this.showMoveText = true,
  });

  factory ReelOptions.forTemplate(ReelTemplate t) => ReelOptions(template: t, music: t.music, pieceSet: t.pieceSet);
}

/// A sound effect placed on the video timeline (mixed into the music at export).
class ReelSfx {
  final double time;
  final String kind; // move | capture | check | mate | hit | whoosh | boom
  const ReelSfx(this.time, this.kind);
}
