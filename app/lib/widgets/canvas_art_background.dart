import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_settings.dart';
import '../core/omni_tokens.dart';

/// Deterministic generative «Canvas-арт» backdrop: slowly flowing luminous ribbons and
/// soft orbs driven by the current artwork palette (falls back to the theme accent).
///
/// Performance contract:
/// * a single [Ticker] quantised to [fps] (default 30) updates one [ValueNotifier];
/// * the ticker is stopped when `MediaQuery.disableAnimationsOf`, `TickerMode`
///   (offstage/covered routes) or `AppSettings.animationsEnabled == false` demand it —
///   the last painted frame simply stays on screen;
/// * [RepaintBoundary] isolates the repaint from the rest of the UI and the painter
///   runs without widget rebuilds;
/// * the paint hot path only does arc-free float math into a preallocated
///   [Float32List] and reuses preallocated paints/shaders (shaders are cached per size),
///   so per-frame allocations are limited to cheap math;
/// * the geometry is bounded: [_ribbonCount] polylines of [_ribbonPoints] points and
///   [_orbCount] gradient circles, all deterministic functions of the phase and seed.
class CanvasArtBackground extends ConsumerStatefulWidget {
  const CanvasArtBackground({
    super.key,
    this.seed,
    this.paused = false,
    this.fps = 30,
  });

  /// Palette seed (usually the artwork accent); defaults to `colorScheme.primary`.
  final Color? seed;

  /// Extra pause switch (e.g. when the surface is not visible).
  final bool paused;

  /// Target repaint rate; clamped to `1..60`.
  final int fps;

  @override
  ConsumerState<CanvasArtBackground> createState() =>
      _CanvasArtBackgroundState();
}

class _CanvasArtBackgroundState extends ConsumerState<CanvasArtBackground>
    with SingleTickerProviderStateMixin {
  static const int _cycleMicros = 18 * 1000 * 1000;

  late final Ticker _ticker;
  final ValueNotifier<double> _phase = ValueNotifier<double>(0);

  _CanvasArtPlan? _plan;
  Color? _planSeed;
  bool _wantAnimate = false;
  bool _tickerRunning = false;
  int _baseMicros = 0;
  int _lastMicros = 0;
  int _lastStep = -1;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
  }

  void _onTick(Duration elapsed) {
    final micros = _baseMicros + elapsed.inMicroseconds;
    final fps = widget.fps.clamp(1, 60);
    final stepMicros = 1000000 ~/ fps;
    final step = micros ~/ stepMicros;
    if (step == _lastStep) return;
    _lastStep = step;
    _lastMicros = micros;
    _phase.value = (micros % _cycleMicros) / _cycleMicros;
  }

  void _applyTickerState() {
    if (!mounted) return;
    if (_wantAnimate && !_tickerRunning) {
      _ticker.start();
      _tickerRunning = true;
    } else if (!_wantAnimate && _tickerRunning) {
      _baseMicros = _lastMicros;
      _ticker.stop();
      _tickerRunning = false;
      _lastStep = -1;
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final animationsEnabled = ref.watch(
      appSettingsProvider.select((settings) => settings.animationsEnabled),
    );
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final tickerMode = TickerMode.valuesOf(context).enabled;
    final animate =
        !widget.paused && !reduceMotion && animationsEnabled && tickerMode;
    if (animate != _wantAnimate) {
      _wantAnimate = animate;
      WidgetsBinding.instance.addPostFrameCallback((_) => _applyTickerState());
    }
    final seed = widget.seed ?? scheme.primary;
    if (_plan == null || _planSeed != seed) {
      _plan = _CanvasArtPlan(seed: seed);
      _planSeed = seed;
    }
    return ExcludeSemantics(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _CanvasArtPainter(plan: _plan!, frame: _phase),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}

const double _twoPi = math.pi * 2;
const int _ribbonCount = 4;
const int _ribbonPoints = 30;
const int _orbCount = 6;

/// Immutable geometry parameters plus reusable paints/shaders for one palette seed.
class _CanvasArtPlan {
  _CanvasArtPlan({required this.seed});

  final Color seed;

  late final List<Color> palette = OmniPalette.aurora(seed);

  /// Scratch buffer for one polyline (x, y interleaved), reused for every ribbon.
  late final Float32List ribbonBuffer = Float32List(_ribbonPoints * 2);

  late final Paint _basePaint = Paint();

  late final List<Paint> _ribbonPaints = [
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..blendMode = BlendMode.screen,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..blendMode = BlendMode.screen,
  ];

  late final List<Paint> _orbPaints = [
    for (var i = 0; i < 3; i++)
      Paint()
        ..blendMode = BlendMode.screen
        ..shader = ui.Gradient.radial(
          Offset.zero,
          1.0,
          [
            palette[i].withValues(alpha: 0.30),
            palette[i].withValues(alpha: 0.0),
          ],
          const [0.0, 1.0],
        ),
  ];

  Size? _shaderSize;
  ui.Shader? _baseShader;
  ui.Shader? _ribbonShaderA;
  ui.Shader? _ribbonShaderB;

  /// Rebuilds the gradient shaders only when the paint box size changes.
  void prepareShaders(Size size) {
    if (_shaderSize == size && _baseShader != null) return;
    _shaderSize = size;
    _baseShader = ui.Gradient.linear(
      Offset.zero,
      Offset(size.width, size.height),
      [
        Color.alphaBlend(
          palette[2].withValues(alpha: 0.42),
          const Color(0xFF04060B),
        ),
        const Color(0xFF05070C),
        Color.alphaBlend(
          palette[1].withValues(alpha: 0.22),
          const Color(0xFF04060B),
        ),
      ],
      const [0.0, 0.55, 1.0],
    );
    final a = Offset.zero;
    final b = Offset(size.width, 0);
    _ribbonShaderA = ui.Gradient.linear(
      a,
      b,
      [
        palette[0].withValues(alpha: 0.72),
        palette[1].withValues(alpha: 0.52),
        palette[2].withValues(alpha: 0.34),
      ],
      const [0.0, 0.5, 1.0],
    );
    _ribbonShaderB = ui.Gradient.linear(
      a,
      b,
      [
        palette[2].withValues(alpha: 0.36),
        palette[0].withValues(alpha: 0.46),
        palette[1].withValues(alpha: 0.56),
      ],
      const [0.0, 0.5, 1.0],
    );
  }

  Paint get basePaint => _basePaint..shader = _baseShader;

  Paint ribbonPaint(int index) {
    final paint = _ribbonPaints[index.isEven ? 0 : 1];
    paint.shader = index.isEven ? _ribbonShaderA : _ribbonShaderB;
    return paint;
  }

  Paint orbPaint(int index) => _orbPaints[index % _orbPaints.length];
}

class _CanvasArtPainter extends CustomPainter {
  _CanvasArtPainter({required this.plan, required this.frame})
    : super(repaint: frame);

  final _CanvasArtPlan plan;
  final ValueNotifier<double> frame;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final phase = frame.value * _twoPi;
    final shortest = size.shortestSide;
    final width = size.width;
    final height = size.height;
    plan.prepareShaders(size);

    canvas.drawPaint(plan.basePaint);

    // Soft gradient orbs drifting on deterministic Lissajous paths.
    for (var i = 0; i < _orbCount; i++) {
      final cx =
          width * (0.5 + 0.40 * math.sin(phase * (0.60 + 0.13 * i) + i * 1.9));
      final cy =
          height * (0.5 + 0.34 * math.cos(phase * (0.45 + 0.11 * i) + i * 2.3));
      final radius = shortest * (0.22 + 0.05 * (i % 3));
      canvas.save();
      canvas.translate(cx, cy);
      canvas.scale(radius);
      canvas.drawCircle(Offset.zero, 1.0, plan.orbPaint(i));
      canvas.restore();
    }

    // Flowing ribbons: preallocated buffer + polyline points, no Path allocation.
    final buffer = plan.ribbonBuffer;
    final lastIndex = _ribbonPoints - 1;
    for (var r = 0; r < _ribbonCount; r++) {
      final baseY = height * (0.20 + 0.17 * r);
      final amp1 = height * (0.055 + 0.012 * r);
      final amp2 = height * (0.020 + 0.006 * r);
      final speed1 = 1.0 + 0.22 * r;
      final freq1 = 1.0 + 0.5 * r;
      final speed2 = -1.4 - 0.17 * r;
      final freq2 = 2.0 + 0.35 * r;
      for (var i = 0; i < _ribbonPoints; i++) {
        final u = i / lastIndex;
        final x = width * u;
        final y =
            baseY +
            amp1 * math.sin(phase * speed1 + u * _twoPi * freq1 + r * 0.8) +
            amp2 *
                math.sin(phase * speed2 + u * _twoPi * freq2 + r * 1.7 + 1.3);
        buffer[i * 2] = x;
        buffer[i * 2 + 1] = y;
      }
      final paint = plan.ribbonPaint(r);
      paint.strokeWidth = shortest * (r.isEven ? 0.045 : 0.022);
      canvas.drawRawPoints(ui.PointMode.polygon, buffer, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _CanvasArtPainter oldDelegate) =>
      oldDelegate.plan != plan;
}
