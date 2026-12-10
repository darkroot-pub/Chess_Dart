import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../services/engine_pack/engine_pack_service.dart';
import '../../services/stockfish_service/engine_service.dart';

/// Shown on first launch after install (and from Settings ▸ Offline engine)
/// so the Stockfish engine — too big to bundle in the APK — is downloaded
/// after install instead. The user can skip: online play works without it,
/// vs-AI / analysis / puzzle hints need it.
class EngineDownloadScreen extends StatefulWidget {
  const EngineDownloadScreen({
    super.key,
    this.firstRun = false,
    this.onContinue,
  });

  /// True when this replaces the splash screen on first launch (no back stack).
  final bool firstRun;

  /// Called on "Continue" when [firstRun] (the splash screen swaps in the shell).
  final VoidCallback? onContinue;

  @override
  State<EngineDownloadScreen> createState() => _EngineDownloadScreenState();
}

class _EngineDownloadScreenState extends State<EngineDownloadScreen> {
  final EnginePackService _pack = EnginePackService.instance;

  bool _loading = true;
  bool _supported = true;
  bool _installed = false;
  int _installedVersion = 0;
  int _installedSize = 0;
  int? _manifestVersion;
  int? _manifestSize;
  bool _downloading = false;
  int _received = 0;
  int _total = 0;
  String _error = '';

  bool get _updateAvailable =>
      _installed &&
      _manifestVersion != null &&
      _manifestVersion! > _installedVersion;

  @override
  void initState() {
    super.initState();
    _supported = _pack.isSupported;
    _refresh();
    _fetchManifest();
  }

  Future<void> _refresh() async {
    final file = await _pack.installedEngineFile();
    final version = await _pack.installedVersion();
    final size = file == null ? 0 : await file.length();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _installed = file != null;
      _installedVersion = version;
      _installedSize = size;
    });
  }

  Future<void> _fetchManifest() async {
    if (!_supported) return;
    try {
      final manifest = await _pack.fetchManifest();
      final abi = _pack.abiKey;
      final entry = abi == null ? null : manifest.engines[abi];
      if (!mounted) return;
      setState(() {
        _manifestVersion = manifest.version;
        _manifestSize = entry?.sizeBytes;
      });
    } catch (_) {
      // Offline or manifest not published yet: the screen still works, the
      // size label just stays unknown until a download is attempted.
    }
  }

  Future<void> _startDownload() async {
    setState(() {
      _downloading = true;
      _error = '';
      _received = 0;
      _total = _manifestSize ?? 0;
    });
    var shownBytes = 0;
    try {
      await _pack.download(
        onProgress: (received, total) {
          // Throttle setState: network chunks arrive far oftener than paint.
          if (!mounted || received - shownBytes < 262144) return;
          shownBytes = received;
          setState(() {
            _received = received;
            _total = total;
          });
        },
      );
      // Warm the engine up so "ready" here means it really starts.
      await EngineService.instance.dispose();
      final ok = await EngineService.instance.init();
      if (!mounted) return;
      await _refresh();
      if (!mounted) return;
      setState(() {
        if (!ok)
          _error =
              'The engine was downloaded but could not start on this device.';
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _remove() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Remove engine pack?'),
        content: const Text(
          'The downloaded Stockfish engine will be deleted to free space. '
          'Play vs AI, analysis and puzzle hints will stop working until you download it again. Online play is unaffected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(d, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await EngineService.instance.dispose();
    await _pack.deleteInstalled();
    if (!mounted) return;
    setState(() => _error = '');
    await _refresh();
  }

  void _finish() {
    if (widget.firstRun) {
      widget.onContinue?.call();
    } else {
      Navigator.of(context).pop();
    }
  }

  Widget _infoRow(
    IconData icon,
    String label,
    String value, {
    Color? valueColor,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Icon(icon, size: 17, color: C.primary),
        const SizedBox(width: 8),
        Text(label, style: const TextStyle(color: C.text2, fontSize: 14)),
        const Spacer(),
        Text(
          value,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 14,
            color: valueColor ?? C.text,
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final pct = _total > 0 ? (_received * 100 ~/ _total).clamp(0, 100) : null;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.firstRun ? 'Get started' : 'Stockfish engine'),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 12),
              Center(
                child: Container(
                  width: 96,
                  height: 96,
                  decoration: const BoxDecoration(
                    color: C.softBlue,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    _installed ? Icons.download_done : Icons.extension_outlined,
                    size: 46,
                    color: C.primary,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              const Text(
                'Download the chess engine',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: C.text,
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'To keep the app download small, the powerful Stockfish engine is '
                'not inside the app file. Download it once here — after that, Dark '
                'Chess AI, game analysis and puzzle hints work fully offline.',
                textAlign: TextAlign.center,
                style: TextStyle(color: C.text2, fontSize: 15, height: 1.35),
              ),
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: C.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: C.border),
                ),
                child: Column(
                  children: [
                    _infoRow(
                      Icons.download,
                      'Download size',
                      _manifestSize != null
                          ? EnginePackService.formatBytes(_manifestSize!)
                          : '…',
                    ),
                    _infoRow(
                      Icons.verified_outlined,
                      'Installed',
                      _installed
                          ? 'Version $_installedVersion • ${EnginePackService.formatBytes(_installedSize)}'
                          : 'Not downloaded',
                      valueColor: _installed ? C.success : C.text,
                    ),
                    _infoRow(
                      Icons.devices,
                      'Your device',
                      _supported ? (_pack.abiKey ?? '') : 'Not supported',
                      valueColor: _supported ? C.text : C.error,
                    ),
                    if (_updateAvailable)
                      _infoRow(
                        Icons.update,
                        'Update',
                        'Version $_manifestVersion is available',
                        valueColor: C.warning,
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const Row(
                children: [
                  Icon(Icons.check_circle_outline, size: 17, color: C.success),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Play vs Dark Chess AI at every level',
                      style: TextStyle(color: C.text2, fontSize: 14),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              const Row(
                children: [
                  Icon(Icons.check_circle_outline, size: 17, color: C.success),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Move analysis and hints',
                      style: TextStyle(color: C.text2, fontSize: 14),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              const Row(
                children: [
                  Icon(Icons.check_circle_outline, size: 17, color: C.success),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Online games and tournaments work without it',
                      style: TextStyle(color: C.text2, fontSize: 14),
                    ),
                  ),
                ],
              ),
              if (_downloading) ...[
                const SizedBox(height: 22),
                LinearProgressIndicator(
                  value: _total > 0 ? _received / _total : null,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(3),
                  backgroundColor: C.border,
                  color: C.primary,
                ),
                const SizedBox(height: 8),
                Text(
                  _total > 0
                      ? '${EnginePackService.formatBytes(_received)} of ${EnginePackService.formatBytes(_total)}${pct != null ? ' • $pct%' : ''}'
                      : 'Downloading…',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: C.text2, fontSize: 13),
                ),
              ],
              if (_error.isNotEmpty) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color.fromRGBO(239, 68, 68, 0.08),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.error_outline, size: 18, color: C.error),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error,
                          style: const TextStyle(color: C.error, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 24),
              if (_loading)
                const Center(
                  child: Padding(
                    padding: EdgeInsets.all(12),
                    child: CircularProgressIndicator(),
                  ),
                )
              else if (!_supported)
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: C.primary,
                    minimumSize: const Size.fromHeight(52),
                  ),
                  onPressed: _finish,
                  child: Text(widget.firstRun ? 'Continue' : 'Done'),
                )
              else if (_downloading)
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                  ),
                  onPressed: _pack.cancelDownload,
                  child: const Text('Cancel download'),
                )
              else if (_installed && !_updateAvailable)
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: C.success,
                    minimumSize: const Size.fromHeight(52),
                  ),
                  onPressed: _finish,
                  child: Text(
                    widget.firstRun ? 'Continue to DarkChess' : 'Done',
                  ),
                )
              else
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: C.primary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52),
                  ),
                  onPressed: _startDownload,
                  icon: Icon(_installed ? Icons.update : Icons.download),
                  label: Text(
                    _installed
                        ? 'Update engine${_manifestSize != null ? ' (${EnginePackService.formatBytes(_manifestSize!)})' : ''}'
                        : 'Download engine${_manifestSize != null ? ' (${EnginePackService.formatBytes(_manifestSize!)})' : ''}',
                  ),
                ),
              if (!_downloading && _installed) ...[
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: _remove,
                  icon: const Icon(Icons.delete_outline, color: C.error),
                  label: const Text(
                    'Remove downloaded engine',
                    style: TextStyle(color: C.error),
                  ),
                ),
              ],
              if (widget.firstRun && !_installed && !_downloading)
                TextButton(
                  onPressed: _finish,
                  child: const Text('Continue without engine'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
