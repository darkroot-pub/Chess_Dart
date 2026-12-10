import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One downloadable engine binary in a release manifest.
class EnginePackFileInfo {
  final String file;
  final String sha256;
  final int sizeBytes;
  const EnginePackFileInfo({
    required this.file,
    required this.sha256,
    required this.sizeBytes,
  });

  factory EnginePackFileInfo.fromJson(Map<String, dynamic> json) =>
      EnginePackFileInfo(
        file: json['file'] as String? ?? '',
        sha256: json['sha256'] as String? ?? '',
        sizeBytes:
            (json['sizeBytes'] as num?)?.toInt() ??
            (json['size'] as num?)?.toInt() ??
            0,
      );
}

/// Contents of `manifest.json` published next to the engine binary in the
/// GitHub release (see ENGINE_PACK.md). The app picks its own ABI entry.
class EnginePackManifest {
  final int version;
  final Map<String, EnginePackFileInfo> engines;
  const EnginePackManifest({required this.version, required this.engines});

  factory EnginePackManifest.fromJson(Map<String, dynamic> json) {
    final raw = json['engines'];
    final engines = <String, EnginePackFileInfo>{};
    if (raw is Map) {
      raw.forEach((key, value) {
        if (value is Map)
          engines[key.toString()] = EnginePackFileInfo.fromJson(
            value.cast<String, dynamic>(),
          );
      });
    }
    return EnginePackManifest(
      version: (json['version'] as num?)?.toInt() ?? 0,
      engines: engines,
    );
  }
}

class EnginePackException implements Exception {
  final String message;
  const EnginePackException(this.message);
  @override
  String toString() => message;
}

/// Downloads, verifies, stores and removes the external Stockfish engine pack.
///
/// The APK no longer bundles `libstockfish.so` (engine + NNUE networks, most of
/// the old APK size). After install the app downloads the `.so` for the device
/// ABI from a GitHub Release, checks its SHA-256 against `manifest.json`, and
/// keeps it in the application-support directory (NOT shared storage: Android
/// refuses to load native code from /sdcard).
class EnginePackService {
  EnginePackService._();
  static final EnginePackService instance = EnginePackService._();

  /// Release coordinates. Overridable at build time, e.g.
  /// `--dart-define=ENGINE_PACK_BASE_URL=https://example.com/engine-v1`
  static const String _tag = String.fromEnvironment(
    'ENGINE_PACK_TAG',
    defaultValue: 'engine-v1',
  );
  static const String _baseUrlOverride = String.fromEnvironment(
    'ENGINE_PACK_BASE_URL',
  );
  static String get _baseUrl => _baseUrlOverride.isNotEmpty
      ? _baseUrlOverride
      : 'https://github.com/darkroot-pub/Chess_Dart/releases/download/$_tag';

  static const String _kVersion = 'enginePackVersion';
  static const String _kSha256 = 'enginePackSha256';
  static const String _kSize = 'enginePackSizeBytes';

  bool _downloading = false;
  bool _cancelled = false;
  HttpClient? _client;
  bool get downloading => _downloading;

  /// Android ABI key used in the manifest, or null on unsupported platforms.
  String? get abiKey {
    if (!Platform.isAndroid) return null;
    switch (Abi.current()) {
      case Abi.androidArm64:
        return 'arm64-v8a';
      case Abi.androidArm:
        return 'armeabi-v7a';
      case Abi.androidX64:
        return 'x86_64';
      default:
        return null;
    }
  }

  bool get isSupported => abiKey != null;

  Future<Directory> packDirectory() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/engine');
  }

  Future<File> engineFile() async =>
      File('${(await packDirectory()).path}/libstockfish.so');

  Future<File?> installedEngineFile() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(_kSha256) == null) return null;
      final file = await engineFile();
      if (!await file.exists() || await file.length() == 0) return null;
      return file;
    } catch (_) {
      return null;
    }
  }

  Future<bool> isInstalled() async => await installedEngineFile() != null;

  Future<int> installedVersion() async =>
      (await SharedPreferences.getInstance()).getInt(_kVersion) ?? 0;

  Future<EnginePackManifest> fetchManifest() async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(Uri.parse('$_baseUrl/manifest.json'));
      final response = await request.close();
      if (response.statusCode != 200) {
        await response.drain<void>();
        throw EnginePackException(
          'Could not fetch the engine manifest (HTTP ${response.statusCode}).',
        );
      }
      final body = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map)
        throw const EnginePackException('The engine manifest is invalid.');
      final manifest = EnginePackManifest.fromJson(
        decoded.cast<String, dynamic>(),
      );
      if (manifest.version <= 0 || manifest.engines.isEmpty) {
        throw const EnginePackException('The engine manifest is empty.');
      }
      return manifest;
    } finally {
      client.close(force: true);
    }
  }

  void cancelDownload() {
    _cancelled = true;
    _client?.close(force: true);
  }

  /// Downloads the engine for this device's ABI, verifies size + SHA-256 from
  /// the release manifest, and atomically replaces any previous pack.
  /// [onProgress] reports (receivedBytes, totalBytes); total may be 0 if the
  /// server does not send a content length (the manifest size is used then).
  Future<File> download({
    void Function(int receivedBytes, int totalBytes)? onProgress,
  }) async {
    if (_downloading)
      throw const EnginePackException('A download is already in progress.');
    final abi = abiKey;
    if (abi == null)
      throw const EnginePackException(
        'The Stockfish engine pack is not available for this device.',
      );

    _downloading = true;
    _cancelled = false;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30);
    _client = client;
    File? tmp;
    IOSink? sink;
    try {
      final manifest = await fetchManifest();
      if (_cancelled) throw const EnginePackException('Download cancelled.');
      final entry = manifest.engines[abi];
      if (entry == null || entry.file.isEmpty) {
        throw EnginePackException(
          'No engine pack for $abi in release v${manifest.version}.',
        );
      }

      // Already have exactly this version? Nothing to do.
      final existing = await installedEngineFile();
      if (existing != null && await installedVersion() == manifest.version) {
        final prefs = await SharedPreferences.getInstance();
        if ((prefs.getString(_kSha256) ?? '').toLowerCase() ==
            entry.sha256.toLowerCase())
          return existing;
      }

      final dir = await packDirectory();
      await dir.create(recursive: true);
      tmp = File('${dir.path}/libstockfish.so.tmp');
      final target = await engineFile();
      if (await tmp.exists()) await tmp.delete();

      final request = await client.getUrl(Uri.parse('$_baseUrl/${entry.file}'));
      final response = await request.close();
      if (response.statusCode != 200) {
        await response.drain<void>();
        throw EnginePackException(
          'Download failed (HTTP ${response.statusCode}). Check your connection and try again.',
        );
      }
      final total = response.contentLength > 0
          ? response.contentLength
          : entry.sizeBytes;
      sink = tmp.openWrite();
      var received = 0;
      await for (final chunk in response) {
        if (_cancelled) throw const EnginePackException('Download cancelled.');
        received += chunk.length;
        sink.add(chunk);
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (_cancelled) throw const EnginePackException('Download cancelled.');

      final length = await tmp.length();
      if (entry.sizeBytes > 0 && length != entry.sizeBytes) {
        throw EnginePackException(
          'Downloaded engine has the wrong size (${formatBytes(length)} instead of ${formatBytes(entry.sizeBytes)}).',
        );
      }
      final digest = await sha256.bind(tmp.openRead()).first;
      if (entry.sha256.isNotEmpty &&
          digest.toString().toLowerCase() != entry.sha256.toLowerCase()) {
        throw const EnginePackException(
          'Downloaded engine failed its checksum check. Please download it again.',
        );
      }

      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      tmp = null;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kVersion, manifest.version);
      await prefs.setString(_kSha256, digest.toString().toLowerCase());
      await prefs.setInt(_kSize, length);
      return target;
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      final partial = tmp;
      if (partial != null) {
        try {
          if (await partial.exists()) await partial.delete();
        } catch (_) {}
      }
      if (e is EnginePackException) rethrow;
      if (_cancelled) throw const EnginePackException('Download cancelled.');
      throw EnginePackException('Download failed: $e');
    } finally {
      _downloading = false;
      _client = null;
      client.close(force: true);
    }
  }

  Future<void> deleteInstalled() async {
    if (_downloading) cancelDownload();
    try {
      final dir = await packDirectory();
      final file = File('${dir.path}/libstockfish.so');
      if (await file.exists()) await file.delete();
      final tmp = File('${dir.path}/libstockfish.so.tmp');
      if (await tmp.exists()) await tmp.delete();
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kVersion);
    await prefs.remove(_kSha256);
    await prefs.remove(_kSize);
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB'];
    var value = bytes / 1024;
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(1)} ${units[unit]}';
  }
}
