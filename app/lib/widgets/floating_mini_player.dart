import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';
import '../core/omni_tokens.dart';
import '../features/player/player_controller.dart';
import 'mini_player.dart';

/// Draggable floating capsule that hosts the [MiniPlayer] when the
/// «Плавающий мини-плеер» setting is enabled.
///
/// The capsule stays inside the safe area, never overlaps the keyboard or the
/// bottom navigation clearance passed by the shell, and remembers its position
/// for the lifetime of the widget state (i.e. the application session).
class FloatingMiniPlayer extends ConsumerStatefulWidget {
  const FloatingMiniPlayer({super.key, this.bottomClearance = 0});

  /// Height reserved at the bottom of the shell (mobile navigation pill).
  final double bottomClearance;

  @override
  ConsumerState<FloatingMiniPlayer> createState() => _FloatingMiniPlayerState();
}

class _FloatingMiniPlayerState extends ConsumerState<FloatingMiniPlayer> {
  static const double _edgeMargin = 12;
  static const double _maxCapsuleWidth = 520;
  static const double _minPreferredWidth = 220;

  /// Conservative first-frame height estimate (replaced by the measured size).
  static const double _estimatedCapsuleHeight = 124;

  final GlobalKey _capsuleMeasureKey = GlobalKey();

  Offset? _position;
  Offset? _dragOrigin;
  Offset _dragDelta = Offset.zero;
  double? _measuredHeight;

  void _measureCapsule() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box =
          _capsuleMeasureKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final height = box.size.height;
      final previous = _measuredHeight;
      if (previous == null || (height - previous).abs() > 0.5) {
        setState(() => _measuredHeight = height);
      }
    });
  }

  static Offset _clampPosition(Offset raw, Offset min, Offset max) {
    return Offset(raw.dx.clamp(min.dx, max.dx), raw.dy.clamp(min.dy, max.dy));
  }

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(
      playerControllerProvider.select((player) => player.current),
    );
    if (current == null) return const SizedBox.shrink();

    final media = MediaQuery.of(context);
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    _measureCapsule();

    return LayoutBuilder(
      builder: (context, constraints) {
        final overlayWidth = constraints.maxWidth;
        final overlayHeight = constraints.maxHeight;
        final padding = media.padding;
        final keyboard = media.viewInsets.bottom;
        final availableWidth =
            overlayWidth - padding.horizontal - _edgeMargin * 2;
        final capsuleWidth = availableWidth <= 0
            ? 0.0
            : math
                  .min(
                    _maxCapsuleWidth,
                    math.max(_minPreferredWidth, availableWidth),
                  )
                  .clamp(0.0, availableWidth)
                  .toDouble();
        final capsuleHeight = _measuredHeight ?? _estimatedCapsuleHeight;

        final minPosition = Offset(
          padding.left + _edgeMargin,
          padding.top + _edgeMargin,
        );
        final maxPosition = Offset(
          math.max(
            minPosition.dx,
            overlayWidth - padding.right - _edgeMargin - capsuleWidth,
          ),
          math.max(
            minPosition.dy,
            overlayHeight -
                keyboard -
                padding.bottom -
                widget.bottomClearance -
                _edgeMargin -
                capsuleHeight,
          ),
        );
        // Initial dock: bottom-right corner above navigation and keyboard.
        final fallback = Offset(maxPosition.dx, maxPosition.dy);
        final resolved = _clampPosition(
          _position ?? fallback,
          minPosition,
          maxPosition,
        );

        void onDragStart(DragStartDetails details) {
          _dragOrigin = resolved;
          _dragDelta = Offset.zero;
        }

        void onDragUpdate(DragUpdateDetails details) {
          final origin = _dragOrigin ?? resolved;
          _dragDelta += details.delta;
          final next = _clampPosition(
            origin + _dragDelta,
            minPosition,
            maxPosition,
          );
          setState(() => _position = next);
        }

        void onDragEnd() {
          _dragOrigin = null;
          _dragDelta = Offset.zero;
        }

        if (capsuleWidth <= 0 || capsuleHeight <= 0) {
          return const SizedBox.shrink();
        }

        return Stack(
          children: [
            Positioned(
              left: resolved.dx,
              top: resolved.dy,
              width: capsuleWidth,
              child: Container(
                key: const ValueKey('floating-mini-player'),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(OmniRadii.xxl + 2),
                  border: Border.all(
                    color: scheme.primary.withValues(
                      alpha: isDark ? 0.32 : 0.18,
                    ),
                    width: 1,
                  ),
                  boxShadow: OmniShadows.floating(scheme.primary, dark: isDark),
                ),
                child: Material(
                  color: Colors.transparent,
                  child: Column(
                    key: _capsuleMeasureKey,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GestureDetector(
                        key: const ValueKey('floating-mini-drag-handle'),
                        behavior: HitTestBehavior.opaque,
                        onPanStart: onDragStart,
                        onPanUpdate: onDragUpdate,
                        onPanEnd: (_) => onDragEnd(),
                        onPanCancel: onDragEnd,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.grab,
                          child: Semantics(
                            button: true,
                            label: context.tr('Перетащить мини-плеер'),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Center(
                                child: Container(
                                  width: 44,
                                  height: 4,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(
                                      OmniRadii.pill,
                                    ),
                                    gradient: LinearGradient(
                                      colors: [
                                        scheme.primary.withValues(alpha: 0.85),
                                        scheme.secondary.withValues(
                                          alpha: 0.75,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const MiniPlayer(forceCompact: true),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
