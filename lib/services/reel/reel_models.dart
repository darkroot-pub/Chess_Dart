import 'package:flutter/material.dart';

/// What a reel is made from: one finished game.
class ReelSource {
  final String white, black, event, result, reason;
  final int? whiteRating, blackRating;
  final List<String> ucis;
  final String? startFen;

  /// Optional engine data (from Game Review): white centipawns for every position (length = moves + 1), the move
  /// class of every ply ('brilliant', 'great', 'best', 'mistake', 'miss', 'blunder', ...) and both accuracies.
  final List<int>? evals;
  final List<String>? classes;
  final List<String?>? bests; // engine's best move (uci) before every ply, for the green arrows
  final double? accWhite, accBlack;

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
    this.evals,
    this.classes,
    this.bests,
    this.accWhite,
    this.accBlack,
  });

  bool get hasAnalysis => evals != null && classes != null && evals!.length == ucis.length + 1 && classes!.length == ucis.length;
}

enum ReelMusic { phonk, phonkAggro, phonkMemphis, phonkBrazil, drill, darkTrap, lofi, cinematic, synthwave, chiptune, edm, none }

enum ReelFont { title, modern, display, classic, mono, poppins, archivo, interBold }

extension ReelFontX on ReelFont {
  String get label => switch (this) {
        ReelFont.title => 'Cinzel (Title)',
        ReelFont.modern => 'Inter (Modern)',
        ReelFont.display => 'Anton (Display)',
        ReelFont.classic => 'Crimson Text (Classic)',
        ReelFont.mono => 'Anonymous Pro (Mono)',
        ReelFont.poppins => 'Poppins (Clean)',
        ReelFont.archivo => 'Archivo Black (Bold)',
        ReelFont.interBold => 'Inter ExtraBold (Strong)',
      };
  String get fontFamilyName => family ?? 'System default';
  String? get family => switch (this) {
        ReelFont.title => 'Cinzel',
        ReelFont.modern => 'Inter',
        ReelFont.display => 'Anton',
        ReelFont.classic => 'CrimsonText',
        ReelFont.mono => 'AnonymousPro',
        ReelFont.poppins => 'Poppins',
        ReelFont.archivo => 'ArchivoBlack',
        ReelFont.interBold => 'Inter',
      };
}

extension ReelMusicX on ReelMusic {
  String get label => switch (this) {
        ReelMusic.phonk => 'Phonk · Drift',
        ReelMusic.phonkAggro => 'Phonk · Aggressive',
        ReelMusic.phonkMemphis => 'Phonk · Memphis',
        ReelMusic.phonkBrazil => 'Phonk · Brazilian',
        ReelMusic.drill => 'Drill',
        ReelMusic.darkTrap => 'Dark trap',
        ReelMusic.lofi => 'Lo-fi',
        ReelMusic.cinematic => 'Cinematic',
        ReelMusic.synthwave => 'Synthwave',
        ReelMusic.chiptune => '8-bit',
        ReelMusic.edm => 'EDM',
        ReelMusic.none => 'No music',
      };

  /// Every move of the video lands on this tempo.
  double get bpm => switch (this) {
        ReelMusic.phonk => 140,
        ReelMusic.phonkAggro => 150,
        ReelMusic.phonkMemphis => 128,
        ReelMusic.phonkBrazil => 132,
        ReelMusic.drill => 142,
        ReelMusic.darkTrap => 140,
        ReelMusic.lofi => 84,
        ReelMusic.cinematic => 96,
        ReelMusic.synthwave => 112,
        ReelMusic.chiptune => 150,
        ReelMusic.edm => 128,
        ReelMusic.none => 120,
      };
}

/// How the pieces and the board sound.
enum ReelSfxPack { wood, glass, arcade, epic, bass }

extension ReelSfxPackX on ReelSfxPack {
  String get label => switch (this) {
        ReelSfxPack.wood => 'Wooden board',
        ReelSfxPack.glass => 'Glass',
        ReelSfxPack.arcade => 'Arcade 8-bit',
        ReelSfxPack.epic => 'Epic cinematic',
        ReelSfxPack.bass => 'Bass stabs',
      };
}

/// Colour treatment of the piece graphics (works on every piece set).
enum PieceLook { original, gold, neon, blood, ice, emerald }

extension PieceLookX on PieceLook {
  String get label => switch (this) {
        PieceLook.original => 'Original',
        PieceLook.gold => 'Gold & steel',
        PieceLook.neon => 'Neon',
        PieceLook.blood => 'Blood',
        PieceLook.ice => 'Ice',
        PieceLook.emerald => 'Emerald',
      };
}

enum ReelPace { even, fast, normal, dramatic }

extension ReelPaceX on ReelPace {
  String get label => switch (this) { ReelPace.even => 'Normal · every move equal', ReelPace.fast => 'Fast', ReelPace.normal => 'Lively', ReelPace.dramatic => 'Dramatic' };
}

enum ReelStyle { review, phonk, neon, gold, clean, broadcast, creator, night, cyber, arcade, anime }

/// A look: colours, board, pieces and the kind of motion graphics behind the board.
class ReelTemplate {
  final String id, name, tagline;
  final ReelStyle style;
  final Color bg1, bg2, accent, accent2, boardLight, boardDark, text;
  final String pieceSet;
  final ReelMusic music;
  final String titleFont, uiFont;

  /// Length of the intro in seconds: 6 for the cinematic ones (photo scenes), 3 for the graphic ones.
  final double introSeconds;
  const ReelTemplate({
    this.titleFont = 'Poppins',
    this.uiFont = 'Poppins',
    this.introSeconds = 3.0,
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
    id: 'review',
    name: 'DarkChess Review',
    tagline: 'Clean game-review look, cinematic intro',
    style: ReelStyle.review,
    bg1: Color(0xFFF5F5EE),
    bg2: Color(0xFFF5F5EE),
    accent: Color(0xFF26C281),
    accent2: Color(0xFFF5A623),
    boardLight: Color(0xFFEDD9B1),
    boardDark: Color(0xFFB58863),
    text: Color(0xFF1C1C1A),
    pieceSet: 'cburnett',
    music: ReelMusic.phonkMemphis,
    titleFont: 'Poppins',
    uiFont: 'Poppins',
    introSeconds: 6.0,
  ),
  ReelTemplate(
    id: 'phonk',
    name: 'Phonk Night',
    tagline: 'Gritty red & black, film grain, Anton type',
    style: ReelStyle.phonk,
    bg1: Color(0xFF050505),
    bg2: Color(0xFF260607),
    accent: Color(0xFFE5202F),
    accent2: Color(0xFFFFB02E),
    boardLight: Color(0xFFC9BDB4),
    boardDark: Color(0xFF3B2A2C),
    text: Color(0xFFFFFFFF),
    pieceSet: 'cburnett',
    music: ReelMusic.phonk,
    titleFont: 'Anton',
    uiFont: 'InterReel',
    introSeconds: 6.0,
  ),
  ReelTemplate(
    id: 'gold',
    name: 'Royal Marble',
    tagline: 'Black marble, gold veins, serif type',
    style: ReelStyle.gold,
    bg1: Color(0xFF070707),
    bg2: Color(0xFF2A1E06),
    accent: Color(0xFFD9A93C),
    accent2: Color(0xFFFFE9A8),
    boardLight: Color(0xFFE3CFA0),
    boardDark: Color(0xFF6B4E1E),
    text: Color(0xFFFFF4D6),
    pieceSet: 'merida',
    music: ReelMusic.cinematic,
    titleFont: 'CrimsonText',
    uiFont: 'InterReel',
    introSeconds: 6.0,
  ),
  ReelTemplate(
    id: 'neon',
    titleFont: 'ArchivoBlack',
    uiFont: 'InterReel',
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
    id: 'clean',
    titleFont: 'Poppins',
    uiFont: 'Poppins',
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
  ReelTemplate(
    id: 'broadcast',
    titleFont: 'ArchivoBlack',
    uiFont: 'InterReel',
    name: 'Pro Broadcast',
    tagline: 'TV-style, blue & amber, eval bar',
    style: ReelStyle.broadcast,
    bg1: Color(0xFF071226),
    bg2: Color(0xFF0F2C5A),
    accent: Color(0xFFFFB400),
    accent2: Color(0xFF4DA3FF),
    boardLight: Color(0xFFDCE6F5),
    boardDark: Color(0xFF3F6FB0),
    text: Color(0xFFFFFFFF),
    pieceSet: 'cburnett',
    music: ReelMusic.edm,
  ),
  ReelTemplate(
    id: 'creator',
    titleFont: 'ArchivoBlack',
    uiFont: 'Poppins',
    name: 'Creator Green',
    tagline: 'Chess.com look, bold yellow captions',
    style: ReelStyle.creator,
    bg1: Color(0xFF1F1D1B),
    bg2: Color(0xFF302E2B),
    accent: Color(0xFF81B64C),
    accent2: Color(0xFFF7C631),
    boardLight: Color(0xFFEEEED2),
    boardDark: Color(0xFF769656),
    text: Color(0xFFFFFFFF),
    pieceSet: 'cburnett',
    music: ReelMusic.darkTrap,
  ),
  ReelTemplate(
    id: 'night',
    titleFont: 'InterReel',
    uiFont: 'InterReel',
    name: 'Night Analysis',
    tagline: 'Lichess-style dark, calm blue',
    style: ReelStyle.night,
    bg1: Color(0xFF111111),
    bg2: Color(0xFF1B1B1B),
    accent: Color(0xFF3692E7),
    accent2: Color(0xFF9BD1FF),
    boardLight: Color(0xFFF0D9B5),
    boardDark: Color(0xFFB58863),
    text: Color(0xFFEDEDED),
    pieceSet: 'cburnett',
    music: ReelMusic.lofi,
  ),
  ReelTemplate(
    id: 'cyber',
    titleFont: 'Anton',
    uiFont: 'AnonymousPro',
    name: 'Cyber Glitch',
    tagline: 'Heavy glitch, cyan & yellow',
    style: ReelStyle.cyber,
    bg1: Color(0xFF02060F),
    bg2: Color(0xFF0A1A33),
    accent: Color(0xFF00F0FF),
    accent2: Color(0xFFFFE600),
    boardLight: Color(0xFF7FA6B8),
    boardDark: Color(0xFF0E2A3A),
    text: Color(0xFFFFFFFF),
    pieceSet: 'alpha',
    music: ReelMusic.drill,
  ),
  ReelTemplate(
    id: 'arcade',
    titleFont: 'AnonymousPro',
    uiFont: 'AnonymousPro',
    name: 'Arcade Pixel',
    tagline: '8-bit, pixel pieces, chiptune',
    style: ReelStyle.arcade,
    bg1: Color(0xFF0A0A23),
    bg2: Color(0xFF1B1647),
    accent: Color(0xFF39FF14),
    accent2: Color(0xFFFF4DFF),
    boardLight: Color(0xFFB8B5FF),
    boardDark: Color(0xFF4B3FA8),
    text: Color(0xFFFFFFFF),
    pieceSet: 'pixel',
    music: ReelMusic.chiptune,
  ),
  ReelTemplate(
    id: 'anime',
    titleFont: 'ArchivoBlack',
    uiFont: 'Poppins',
    name: 'Anime Hype',
    tagline: 'Speed lines, pink & orange',
    style: ReelStyle.anime,
    bg1: Color(0xFF2B0B3F),
    bg2: Color(0xFFD9266B),
    accent: Color(0xFFFFD23F),
    accent2: Color(0xFFFF5EA8),
    boardLight: Color(0xFFFFE9F3),
    boardDark: Color(0xFFD96CA3),
    text: Color(0xFFFFFFFF),
    pieceSet: 'cburnett',
    music: ReelMusic.edm,
  ),
];

const List<Color> kReelAccents = [
  Color(0xFFFF2A3D), Color(0xFFFF8A00), Color(0xFFF2B93B), Color(0xFF39D353), Color(0xFF00E5FF), Color(0xFF3B82F6), Color(0xFFA855F7), Color(0xFFFF4DB8),
];
const List<String> kReelAccentNames = ['Red', 'Orange', 'Gold', 'Green', 'Cyan', 'Blue', 'Purple', 'Pink'];

const List<String> kReelFonts = ['Poppins', 'Anton', 'ArchivoBlack', 'InterReel', 'CrimsonText', 'AnonymousPro'];
const Map<String, String> kReelFontNames = {
  'Poppins': 'Poppins (Clean)',
  'Anton': 'Anton (Impact / Display)',
  'ArchivoBlack': 'Archivo Black (Heavy)',
  'InterReel': 'Inter (Modern UI)',
  'CrimsonText': 'Crimson Text (Serif)',
  'AnonymousPro': 'Anonymous Pro (Mono)',
};

const List<String> kReelPieceSets = [
  'cburnett', 'merida', 'alpha', 'staunty', 'celtic', 'fantasy', 'pixel', 'anarcandy', 'caliente', 'california', 'cardinal', 'chess7', 'chessnut',
  'companion', 'cooke', 'dubrovny', 'firi', 'fresca', 'gioco', 'governor', 'horsey', 'icpieces', 'spatial',
];

/// Everything the admin can change in the studio.
class ReelOptions {
  ReelTemplate template;
  ReelMusic music;
  ReelSfxPack sfx;
  ReelPace pace;
  PieceLook look;
  Color? accent; // overrides the template's main colour
  String pieceSet;
  String? titleFont; // overrides the template's headline font
  String title; // intro headline
  String hook; // intro sub-headline ("" = made automatically)
  String handle; // outro call to action
  bool flipped, showCaptured, showMoveText, captions, evalBar, quiz;
  double maxMoveSeconds; // length budget for the moves (12 = quick, 26 = standard, 38 = long); ignored by the "even" pace

  /// Music chosen from the phone (decoded natively). When set it replaces the generated music, and the video follows
  /// its tempo ([customBpm], detected automatically and adjustable).
  String? customMusicPath, customMusicName;
  double customMusicStart = 0, customMusicLength = 0, customBpm = 120;

  /// Level of the piece / board sound effects: 0 = off ... 1 = normal ... 1.6 = loud.
  double sfxLevel = 1.0;

  double get bpm => customMusicPath != null ? customBpm : music.bpm;

  /// Photo-scene intro (6 s). Null = the template's own choice.
  bool? cinematic;
  bool get cinematicIntro => cinematic ?? template.introSeconds > 4;
  ReelOptions({
    required this.template,
    required this.music,
    this.sfx = ReelSfxPack.wood,
    this.pace = ReelPace.even,
    this.look = PieceLook.original,
    this.accent,
    required this.pieceSet,
    this.titleFont,
    this.title = 'GAME OF THE DAY',
    this.hook = '',
    this.handle = '@DarkRoot',
    this.flipped = false,
    this.showCaptured = true,
    this.showMoveText = true,
    this.captions = true,
    this.evalBar = true,
    this.quiz = false,
    this.maxMoveSeconds = 26,
  });

  factory ReelOptions.forTemplate(ReelTemplate t) => ReelOptions(
        template: t,
        music: t.music,
        pieceSet: t.pieceSet,
        sfx: switch (t.style) {
          ReelStyle.review => ReelSfxPack.wood,
          ReelStyle.arcade => ReelSfxPack.arcade,
          ReelStyle.phonk || ReelStyle.cyber => ReelSfxPack.bass,
          ReelStyle.gold || ReelStyle.broadcast => ReelSfxPack.epic,
          ReelStyle.neon || ReelStyle.anime => ReelSfxPack.glass,
          _ => ReelSfxPack.wood,
        },
      );
}

/// A timed text pop-up ("QUEEN DOWN!", "BRILLIANT!!") shown over the video.
class ReelCaption {
  final double time, dur;
  final String text;
  final String kind; // plain | good | bad
  const ReelCaption(this.time, this.dur, this.text, this.kind);
}

/// A sound effect placed on the video timeline (mixed into the music at export).
class ReelSfx {
  final double time;
  /// move:n | capture:q | castle | promo | check | mate | tick | go | hit | whoosh | boom | cls:brilliant ...
  final String kind;
  const ReelSfx(this.time, this.kind);
}
