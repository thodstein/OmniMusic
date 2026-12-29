import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// Dominant accent extracted from the current cover art (computed on a downscaled bitmap).
class ArtworkPaletteController extends Notifier<Color?> {
  @override
  Color? build() => null;

  void clear() => state = null;

  Future<void> setFromBytes(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 24,
        targetHeight: 24,
      );
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      frame.image.dispose();
      codec.dispose();
      if (data == null) return;
      final rgba = data.buffer.asUint8List();
      var sumR = 0.0, sumG = 0.0, sumB = 0.0, weight = 0.0;
      var fallbackR = 0.0, fallbackG = 0.0, fallbackB = 0.0, fallbackN = 0.0;
      for (var i = 0; i + 3 < rgba.length; i += 4) {
        final r = rgba[i].toDouble();
        final g = rgba[i + 1].toDouble();
        final b = rgba[i + 2].toDouble();
        final a = rgba[i + 3];
        if (a < 128) continue;
        final maxC = [r, g, b].reduce((a, b) => a > b ? a : b);
        final minC = [r, g, b].reduce((a, b) => a < b ? a : b);
        final saturation = maxC == 0 ? 0.0 : (maxC - minC) / maxC;
        fallbackR += r;
        fallbackG += g;
        fallbackB += b;
        fallbackN += 1;
        // Prefer colorful mid-tone pixels for the accent; ignore near-black/near-white.
        if (maxC < 40 || minC > 235 || saturation < 0.18) continue;
        final w = saturation * (1.0 - ((maxC - 127).abs() / 255.0));
        sumR += r * w;
        sumG += g * w;
        sumB += b * w;
        weight += w;
      }
      int clampByte(double value) => value.round().clamp(0, 255);
      if (weight > 0.5) {
        state = Color.fromARGB(
          255,
          clampByte(sumR / weight),
          clampByte(sumG / weight),
          clampByte(sumB / weight),
        );
      } else if (fallbackN > 0) {
        state = Color.fromARGB(
          255,
          clampByte(fallbackR / fallbackN),
          clampByte(fallbackG / fallbackN),
          clampByte(fallbackB / fallbackN),
        );
      }
    } catch (_) {
      // Unsupported image format / headless test environment: keep the preset seed.
    }
  }
}

final artworkPaletteProvider =
    NotifierProvider<ArtworkPaletteController, Color?>(
      ArtworkPaletteController.new,
    );
