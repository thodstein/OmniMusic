import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/omni_tokens.dart';
import 'player_controller.dart';

/// Live FFT spectrum visualizer. Spectrum is computed in Rust (`dsp::spectrum_bands`) from the
/// decoded audio of the current local track; no synthetic bars are drawn.
class AudioVisualizer extends ConsumerStatefulWidget {
  const AudioVisualizer({
    super.key,
    this.height = 72,
    this.bands = 32,
    this.forceFull = false,
    this.margin = const EdgeInsets.only(top: OmniSpace.md),
  });

  final double height;
  final int bands;
  final bool forceFull;
  final EdgeInsetsGeometry margin;

  @override
  ConsumerState<AudioVisualizer> createState() => _AudioVisualizerState();
}

class _AudioVisualizerState extends ConsumerState<AudioVisualizer> {
  Float32List _bands = Float32List(0);
  Timer? _timer;
  bool _busy = false;
  String? _lastPath;
  String? _lastMode;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _syncTimer(PlayerState player, AppSettingsState settings) {
    final mode = widget.forceFull ? 'full' : settings.visualizerMode;
    final path = player.current?.localPath;
    if (mode == 'off' || path == null || path.isEmpty) {
      _timer?.cancel();
      _timer = null;
      _lastPath = null;
      _lastMode = null;
      if (_bands.isNotEmpty) {
        setState(() => _bands = Float32List(0));
      }
      return;
    }
    if (_lastPath != path || _lastMode != mode) {
      _timer?.cancel();
      _timer = null;
      _lastPath = path;
      _lastMode = mode;
      _bands = Float32List(widget.bands);
      final interval = mode == 'full'
          ? const Duration(milliseconds: 90)
          : const Duration(milliseconds: 350);
      _timer = Timer.periodic(interval, (_) => _sample());
      _sample();
    }
  }

  Future<void> _sample() async {
    if (_busy || !mounted) return;
    final path = ref.read(playerControllerProvider).current?.localPath;
    if (path == null || path.isEmpty) return;
    _busy = true;
    try {
      final player = ref.read(playerControllerProvider);
      final bridge = ref.read(coreBridgeProvider);
      final next = await bridge.spectrumFrame(
        path: path,
        positionMs: player.audio.position.inMilliseconds,
        windowMs: 120,
        bands: widget.bands,
      );
      if (mounted && _lastPath == path) {
        setState(() => _bands = next);
      }
    } catch (_) {
      // Visualizer degrades silently (e.g. ffmpeg absent for non-WAV files).
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = ref.watch(playerControllerProvider);
    final settings = ref.watch(appSettingsProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncTimer(player, settings);
    });
    final scheme = Theme.of(context).colorScheme;
    final mode = widget.forceFull ? 'full' : settings.visualizerMode;
    if (mode == 'off' || player.current?.localPath == null) {
      return const SizedBox.shrink();
    }
    return Container(
      key: const ValueKey('player-visualizer'),
      height: widget.height,
      margin: widget.margin,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.black.withValues(alpha: 0.34),
            const Color(0xFF0B0F17).withValues(alpha: 0.60),
          ],
        ),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: CustomPaint(
        painter: _SpectrumPainter(
          bands: _bands,
          color: scheme.primary,
          accent: scheme.secondary,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _SpectrumPainter extends CustomPainter {
  _SpectrumPainter({
    required this.bands,
    required this.color,
    required this.accent,
  });

  final Float32List bands;
  final Color color;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    if (bands.isEmpty || size.width <= 0 || size.height <= 0) return;
    final gap = size.width * 0.015 / bands.length;
    final barWidth = (size.width - gap * (bands.length - 1)) / bands.length;
    final paint = Paint()..style = PaintingStyle.fill;
    for (var i = 0; i < bands.length; i++) {
      final value = bands[i].clamp(0.0, 1.0);
      final barHeight = (value * size.height).clamp(2.5, size.height);
      paint.color = Color.lerp(color, accent, i / bands.length)!;
      final left = i * (barWidth + gap);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, size.height - barHeight, barWidth, barHeight),
        const Radius.circular(3),
      );
      canvas.drawRRect(rect, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SpectrumPainter oldDelegate) =>
      oldDelegate.bands != bands ||
      oldDelegate.color != color ||
      oldDelegate.accent != accent;
}
