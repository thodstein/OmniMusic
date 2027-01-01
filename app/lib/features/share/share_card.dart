import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/omni_tokens.dart';

/// Logical size of the exported «Сейчас играет» share card (3:4 portrait).
const double shareCardWidth = 900;
const double shareCardHeight = 1200;

const double _shareMargin = 64;
const double _shareArtworkTop = 152;
const double _shareArtworkHeight = 520;
const double _shareArtworkRadius = 44;

const List<int> _pngMagic = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

/// Pure data for the rendered card. Every field is defensive against missing metadata:
/// empty titles/artists get readable fallbacks, non-finite progress is clamped to 0.
class ShareCardData {
  const ShareCardData({
    required this.title,
    required this.artist,
    this.album,
    this.progress = 0,
    this.positionLabel = '',
    this.durationLabel = '',
    this.seed = const Color(0xFF7C5CFF),
  });

  final String title;
  final String artist;
  final String? album;

  /// 0..1 playback progress; clamped, NaN/Infinity become 0.
  final double progress;
  final String positionLabel;
  final String durationLabel;

  /// Artwork palette seed (falls back to the theme accent at the call site).
  final Color seed;

  String get safeTitle {
    final value = title.trim();
    return value.isEmpty ? 'Без названия' : value;
  }

  String get safeArtist {
    final value = artist.trim();
    return value.isEmpty ? 'Неизвестный исполнитель' : value;
  }

  String? get safeAlbum {
    final value = album?.trim() ?? '';
    return value.isEmpty ? null : value;
  }

  double get safeProgress =>
      progress.isFinite ? progress.clamp(0.0, 1.0).toDouble() : 0.0;
}

/// Formats a duration as `m:ss` (or `h:mm:ss` for long mixes); used for card labels.
String formatShareClock(Duration value) {
  if (value <= Duration.zero) return '0:00';
  final totalSeconds = value.inSeconds;
  String two(int number) => number.toString().padLeft(2, '0');
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) return '$hours:${two(minutes)}:${two(seconds)}';
  return '$minutes:${two(seconds)}';
}

/// True when [bytes] start with the 8-byte PNG signature.
bool isPngBytes(Uint8List bytes) {
  if (bytes.length < _pngMagic.length) return false;
  for (var i = 0; i < _pngMagic.length; i++) {
    if (bytes[i] != _pngMagic[i]) return false;
  }
  return true;
}

/// Paints the card synchronously onto [canvas] (pure layout/paint, easy to unit test).
///
/// Pass [tr] (for example `context.tr`) to localize the fallback title/artist and the fixed
/// card captions; without it the Russian source strings are painted unchanged.
void paintShareCard(
  Canvas canvas,
  Size size,
  ShareCardData data, {
  String Function(String source)? tr,
}) {
  if (size.isEmpty) return;
  String t(String source) => tr == null ? source : tr(source);
  final width = size.width;
  final height = size.height;
  final contentWidth = width - _shareMargin * 2;
  final palette = OmniPalette.aurora(data.seed);
  final vivid = palette[0];
  final bounds = Rect.fromLTWH(0, 0, width, height);

  // 1. Deep diagonal background derived from the palette.
  canvas.drawRect(
    bounds,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(width, height),
        [
          Color.alphaBlend(
            vivid.withValues(alpha: 0.34),
            const Color(0xFF070912),
          ),
          const Color(0xFF05070C),
          Color.alphaBlend(
            palette[2].withValues(alpha: 0.30),
            const Color(0xFF070912),
          ),
        ],
        const [0.0, 0.52, 1.0],
      ),
  );

  // 2. Palette glow orbs.
  _paintGlow(
    canvas,
    bounds,
    center: Offset(width * 0.16, height * 0.12),
    radius: width * 0.72,
    color: palette[1],
    alpha: 0.34,
  );
  _paintGlow(
    canvas,
    bounds,
    center: Offset(width * 0.92, height * 0.78),
    radius: width * 0.66,
    color: palette[2],
    alpha: 0.30,
  );
  _paintGlow(
    canvas,
    bounds,
    center: Offset(width * 0.5, height * 0.46),
    radius: width * 0.85,
    color: vivid,
    alpha: 0.16,
  );

  // 3. Cinematic vignette.
  canvas.drawRect(
    bounds,
    Paint()
      ..shader = ui.Gradient.radial(
        Offset(width * 0.5, height * 0.45),
        width * 0.9,
        const [Color(0x00000000), Color(0x00000000), Color(0x8C000000)],
        const [0.0, 0.62, 1.0],
      ),
  );

  // 4. Brand row (top).
  _paintBrandMark(canvas, Rect.fromLTWH(_shareMargin, 56, 44, 44), palette);
  _paintText(
    canvas,
    'OmniMusic',
    const TextStyle(
      fontFamily: 'Poppins',
      fontSize: 28,
      fontWeight: FontWeight.w800,
      letterSpacing: -0.4,
      color: Colors.white,
    ),
    Offset(_shareMargin + 58, 62),
    maxWidth: contentWidth * 0.5,
  );
  final (sectionPainter, _) = _measureText(
    t('СЕЙЧАС ИГРАЕТ'),
    TextStyle(
      fontFamily: 'Poppins',
      fontSize: 17,
      fontWeight: FontWeight.w700,
      letterSpacing: 2.4,
      color: Colors.white.withValues(alpha: 0.55),
    ),
    maxWidth: contentWidth * 0.5,
  );
  sectionPainter.paint(
    canvas,
    Offset(width - _shareMargin - sectionPainter.width, 70),
  );
  sectionPainter.dispose();

  // 5. Hero artwork tile with a stylised vinyl and monogram.
  final artRect = Rect.fromLTWH(
    _shareMargin,
    _shareArtworkTop,
    contentWidth,
    _shareArtworkHeight,
  );
  final artRRect = RRect.fromRectAndRadius(
    artRect,
    const Radius.circular(_shareArtworkRadius),
  );
  canvas.save();
  canvas.clipRRect(artRRect);
  canvas.drawRect(
    artRect,
    Paint()
      ..shader = ui.Gradient.linear(
        artRect.topLeft,
        artRect.bottomRight,
        [
          Color.lerp(vivid, Colors.black, 0.12)!,
          palette[1],
          Color.lerp(palette[2], Colors.black, 0.24)!,
        ],
        const [0.0, 0.55, 1.0],
      ),
  );
  _paintGlow(
    canvas,
    artRect,
    center: Offset(artRect.left + artRect.width * 0.18, artRect.top + 40),
    radius: artRect.width * 0.72,
    color: Colors.white,
    alpha: 0.16,
  );
  _paintVinyl(canvas, artRect, palette, _monogram(data));
  canvas.restore();
  canvas.drawRRect(
    artRRect,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = Colors.white.withValues(alpha: 0.16),
  );

  // 6. Metadata block.
  var cursorY = artRect.bottom + 40;
  final titleSize = _paintText(
    canvas,
    t(data.safeTitle),
    const TextStyle(
      fontFamily: 'Poppins',
      fontSize: 50,
      fontWeight: FontWeight.w800,
      height: 1.08,
      letterSpacing: -0.8,
      color: Colors.white,
    ),
    Offset(_shareMargin, cursorY),
    maxWidth: contentWidth,
    maxLines: 2,
  );
  cursorY += titleSize.height + 14;
  final artistSize = _paintText(
    canvas,
    t(data.safeArtist),
    TextStyle(
      fontFamily: 'Poppins',
      fontSize: 29,
      fontWeight: FontWeight.w600,
      color: Colors.white.withValues(alpha: 0.82),
    ),
    Offset(_shareMargin, cursorY),
    maxWidth: contentWidth,
  );
  cursorY += artistSize.height + 8;
  final album = data.safeAlbum;
  if (album != null) {
    _paintText(
      canvas,
      album,
      TextStyle(
        fontFamily: 'Poppins',
        fontSize: 22,
        fontWeight: FontWeight.w500,
        color: Colors.white.withValues(alpha: 0.56),
      ),
      Offset(_shareMargin, cursorY),
      maxWidth: contentWidth,
    );
  }

  // 7. Progress track + clock labels.
  final progressY = height - 232;
  final progress = data.safeProgress;
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(_shareMargin, progressY, contentWidth, 12),
      const Radius.circular(6),
    ),
    Paint()..color = Colors.white.withValues(alpha: 0.14),
  );
  if (progress > 0.002) {
    final fillWidth = math.max(12.0, contentWidth * progress);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(_shareMargin, progressY, fillWidth, 12),
        const Radius.circular(6),
      ),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(_shareMargin, 0),
          Offset(_shareMargin + contentWidth, 0),
          [palette[0], palette[1]],
        ),
    );
  }
  final knobX = (_shareMargin + contentWidth * progress).clamp(
    _shareMargin + 7,
    _shareMargin + contentWidth - 7,
  );
  canvas.drawCircle(
    Offset(knobX, progressY + 6),
    9,
    Paint()..color = Colors.white,
  );
  canvas.drawCircle(
    Offset(knobX, progressY + 6),
    13,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = Colors.white.withValues(alpha: 0.32),
  );
  final positionLabel = data.positionLabel.trim();
  final durationLabel = data.durationLabel.trim();
  if (positionLabel.isNotEmpty || durationLabel.isNotEmpty) {
    final clockStyle = TextStyle(
      fontFamily: 'Poppins',
      fontSize: 20,
      fontWeight: FontWeight.w600,
      color: Colors.white.withValues(alpha: 0.66),
    );
    if (positionLabel.isNotEmpty) {
      _paintText(
        canvas,
        positionLabel,
        clockStyle,
        Offset(_shareMargin, progressY + 28),
        maxWidth: contentWidth / 2,
      );
    }
    if (durationLabel.isNotEmpty) {
      _paintText(
        canvas,
        durationLabel,
        clockStyle,
        Offset(_shareMargin + contentWidth / 2, progressY + 28),
        maxWidth: contentWidth / 2,
        textAlign: TextAlign.right,
      );
    }
  }

  // 8. Footer divider + brand signature.
  final dividerY = height - 132;
  canvas.drawLine(
    Offset(_shareMargin, dividerY),
    Offset(width - _shareMargin, dividerY),
    Paint()
      ..color = Colors.white.withValues(alpha: 0.10)
      ..strokeWidth = 1.5,
  );
  _paintBrandMark(
    canvas,
    Rect.fromLTWH(_shareMargin, dividerY + 26, 34, 34),
    palette,
  );
  _paintText(
    canvas,
    'OmniMusic',
    TextStyle(
      fontFamily: 'Poppins',
      fontSize: 24,
      fontWeight: FontWeight.w800,
      color: Colors.white.withValues(alpha: 0.90),
    ),
    Offset(_shareMargin + 46, dividerY + 30),
    maxWidth: contentWidth * 0.45,
  );
  final taglineWidth = contentWidth * 0.5;
  _paintText(
    canvas,
    t('Собрано в OmniMusic'),
    TextStyle(
      fontFamily: 'Poppins',
      fontSize: 17,
      fontWeight: FontWeight.w500,
      color: Colors.white.withValues(alpha: 0.45),
    ),
    Offset(width - _shareMargin - taglineWidth, dividerY + 35),
    maxWidth: taglineWidth,
    textAlign: TextAlign.right,
  );
}

/// Records the card into a PNG at [shareCardWidth] × [shareCardHeight] logical pixels
/// scaled by [pixelRatio] (clamped to `0.5..4`).
Future<Uint8List> renderShareCardPng(
  ShareCardData data, {
  double pixelRatio = 1.0,
  String Function(String source)? tr,
}) async {
  final ratio = double.parse(pixelRatio.clamp(0.5, 4.0).toStringAsFixed(3));
  final pixelWidth = (shareCardWidth * ratio).round();
  final pixelHeight = (shareCardHeight * ratio).round();
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(
    recorder,
    Rect.fromLTWH(0, 0, pixelWidth.toDouble(), pixelHeight.toDouble()),
  );
  if (ratio != 1.0) canvas.scale(ratio);
  paintShareCard(
    canvas,
    const Size(shareCardWidth, shareCardHeight),
    data,
    tr: tr,
  );
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(pixelWidth, pixelHeight);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        throw StateError('PNG-кодирование карточки недоступно');
      }
      return byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

/// Writes [png] to `<storageRoot>/exports/share-card-<timestamp>.png` atomically
/// (temp file + rename) and returns the absolute path of the saved file.
Future<String> saveShareCardPng(
  Uint8List png,
  String storageRoot, {
  DateTime? now,
}) async {
  if (png.isEmpty) {
    throw StateError('Пустой PNG-файл карточки');
  }
  final stamp = now ?? DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  final stampText =
      '${stamp.year}${two(stamp.month)}${two(stamp.day)}-'
      '${two(stamp.hour)}${two(stamp.minute)}${two(stamp.second)}-'
      '${stamp.millisecond.toString().padLeft(3, '0')}';
  final directory = Directory(p.join(storageRoot, 'exports'));
  await directory.create(recursive: true);
  var target = File(p.join(directory.path, 'share-card-$stampText.png'));
  var attempt = 0;
  while (await target.exists() && attempt < 100) {
    attempt++;
    target = File(p.join(directory.path, 'share-card-$stampText-$attempt.png'));
  }
  final temp = File('${target.path}.tmp');
  try {
    await temp.writeAsBytes(png, flush: true);
    await temp.rename(target.path);
  } catch (error) {
    try {
      if (await temp.exists()) await temp.delete();
    } catch (cleanupError) {
      debugPrint(
        'OmniMusic: share card temp cleanup failed '
        '(${cleanupError.runtimeType})',
      );
    }
    rethrow;
  }
  return target.path;
}

void _paintGlow(
  Canvas canvas,
  Rect bounds, {
  required Offset center,
  required double radius,
  required Color color,
  required double alpha,
}) {
  canvas.drawRect(
    bounds,
    Paint()
      ..blendMode = BlendMode.screen
      ..shader = ui.Gradient.radial(
        center,
        radius,
        [color.withValues(alpha: alpha), color.withValues(alpha: 0.0)],
        const [0.0, 1.0],
      ),
  );
}

void _paintBrandMark(Canvas canvas, Rect rect, List<Color> palette) {
  final rrect = RRect.fromRectAndRadius(
    rect,
    Radius.circular(rect.width * 0.32),
  );
  canvas.drawRRect(
    rrect,
    Paint()
      ..shader = ui.Gradient.linear(rect.topLeft, rect.bottomRight, [
        palette[0],
        palette[1],
      ]),
  );
  final barPaint = Paint()
    ..color = Colors.white.withValues(alpha: 0.92)
    ..strokeWidth = rect.width * 0.1
    ..strokeCap = StrokeCap.round;
  const offsets = [-0.24, 0.0, 0.24];
  const heights = [0.34, 0.56, 0.26];
  final center = rect.center;
  for (var i = 0; i < offsets.length; i++) {
    final dx = center.dx + offsets[i] * rect.width;
    final half = rect.height * heights[i] * 0.5;
    canvas.drawLine(
      Offset(dx, center.dy - half),
      Offset(dx, center.dy + half),
      barPaint,
    );
  }
}

void _paintVinyl(
  Canvas canvas,
  Rect artRect,
  List<Color> palette,
  String monogram,
) {
  final center = artRect.center;
  final discRadius = math.min(artRect.height * 0.36, artRect.width * 0.28);
  canvas.drawCircle(
    center,
    discRadius,
    Paint()..color = const Color(0xEB0A0D14),
  );
  canvas.drawCircle(
    center,
    discRadius,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = Colors.white.withValues(alpha: 0.10),
  );
  final groove = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5
    ..color = Colors.white.withValues(alpha: 0.07);
  for (final factor in const [0.84, 0.68, 0.52]) {
    canvas.drawCircle(center, discRadius * factor, groove);
  }
  final labelRadius = discRadius * 0.36;
  canvas.drawCircle(
    center,
    labelRadius,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset(center.dx - labelRadius, center.dy - labelRadius),
        Offset(center.dx + labelRadius, center.dy + labelRadius),
        [palette[0], palette[1]],
      ),
  );
  final monogramStyle = TextStyle(
    fontFamily: 'Poppins',
    fontSize: labelRadius * 0.86,
    fontWeight: FontWeight.w800,
    color: Colors.white,
  );
  final (monoPainter, monoSize) = _measureText(
    monogram,
    monogramStyle,
    maxWidth: labelRadius * 1.6,
  );
  monoPainter.paint(
    canvas,
    Offset(center.dx - monoSize.width / 2, center.dy - monoSize.height / 2),
  );
  monoPainter.dispose();
}

String _monogram(ShareCardData data) {
  final title = data.safeTitle;
  if (title.isEmpty) return 'O';
  return String.fromCharCode(title.runes.first).toUpperCase();
}

/// Lays out and measures [text] without painting it.
(TextPainter, Size) _measureText(
  String text,
  TextStyle style, {
  required double maxWidth,
  int maxLines = 1,
  TextAlign textAlign = TextAlign.left,
}) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textAlign: textAlign,
    maxLines: maxLines,
    ellipsis: '…',
  );
  painter.layout(maxWidth: maxWidth);
  final size = painter.size;
  return (painter, size);
}

/// Lays out, paints and disposes [text] at [offset]; returns the painted size.
Size _paintText(
  Canvas canvas,
  String text,
  TextStyle style,
  Offset offset, {
  required double maxWidth,
  int maxLines = 1,
  TextAlign textAlign = TextAlign.left,
}) {
  final (painter, size) = _measureText(
    text,
    style,
    maxWidth: maxWidth,
    maxLines: maxLines,
    textAlign: textAlign,
  );
  painter.paint(canvas, offset);
  painter.dispose();
  return size;
}
