// Run with: flutter test
// (Written for CI; NOT executed in the authoring sandbox because it has no Flutter SDK.)
import 'package:darkchess/services/engine_pack/engine_pack_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('EnginePackManifest.fromJson', () {
    test('parses version and per-ABI file info', () {
      final m = EnginePackManifest.fromJson({
        'version': 2,
        'engines': {
          'arm64-v8a': {
            'file': 'libstockfish-arm64-v8a.so',
            'sha256': 'abc123',
            'sizeBytes': 42000000,
          },
        },
      });
      expect(m.version, 2);
      final entry = m.engines['arm64-v8a'];
      expect(entry, isNotNull);
      expect(entry!.file, 'libstockfish-arm64-v8a.so');
      expect(entry.sha256, 'abc123');
      expect(entry.sizeBytes, 42000000);
    });

    test('accepts the legacy size key', () {
      final m = EnginePackManifest.fromJson({
        'version': 1,
        'engines': {
          'arm64-v8a': {
            'file': 'libstockfish-arm64-v8a.so',
            'sha256': 'x',
            'size': 10,
          },
        },
      });
      expect(m.engines['arm64-v8a']!.sizeBytes, 10);
    });

    test('missing or malformed fields default safely', () {
      final empty = EnginePackManifest.fromJson({});
      expect(empty.version, 0);
      expect(empty.engines, isEmpty);

      final junk = EnginePackManifest.fromJson({
        'version': 'nope',
        'engines': 'nope',
      });
      expect(junk.version, 0);
      expect(junk.engines, isEmpty);
    });
  });

  group('EnginePackService.formatBytes', () {
    test('formats common sizes', () {
      expect(EnginePackService.formatBytes(512), '512 B');
      expect(EnginePackService.formatBytes(1536), '1.5 KB');
      expect(EnginePackService.formatBytes(5242880), '5.0 MB');
      expect(EnginePackService.formatBytes(42000000), isNot(contains('B B')));
    });
  });
}
