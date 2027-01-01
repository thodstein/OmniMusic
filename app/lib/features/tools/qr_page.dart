import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../core/vpn_secret_store.dart';
import '../sync/sync_controller.dart';
import '../vpn/vpn_controller.dart';

const double _maxContentWidth = 1100;

class QrMatrix {
  const QrMatrix({required this.size, required this.modules});
  final int size;
  final Uint8List modules;

  static QrMatrix parse(String json) {
    final decoded = jsonDecode(json) as Map<String, dynamic>;
    final size = (decoded['size'] as num).toInt();
    final modules = Uint8List.fromList(
      (decoded['modules'] as List).map((e) => (e as num).toInt()).toList(),
    );
    return QrMatrix(size: size, modules: modules);
  }
}

/// Renders a QR module matrix produced by Rust `qr_encode_json`.
class QrView extends StatelessWidget {
  const QrView({super.key, required this.matrix, this.size = 220});
  final QrMatrix matrix;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(OmniRadii.lg),
      ),
      padding: const EdgeInsets.all(12),
      child: CustomPaint(
        painter: _QrPainter(matrix),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.matrix);
  final QrMatrix matrix;

  @override
  void paint(Canvas canvas, Size size) {
    final cell = size.width / matrix.size;
    final paint = Paint()..color = Colors.black;
    final quiet = matrix.size;
    for (var y = 0; y < quiet; y++) {
      for (var x = 0; x < quiet; x++) {
        if (matrix.modules[y * matrix.size + x] == 1) {
          canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cell, cell + 0.4, cell + 0.4),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) =>
      oldDelegate.matrix != matrix;
}

InputDecoration _fieldDecoration(
  BuildContext context, {
  required String label,
  String? hint,
}) {
  final scheme = Theme.of(context).colorScheme;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final idle = OutlineInputBorder(
    borderRadius: BorderRadius.circular(OmniRadii.md),
    borderSide: BorderSide(
      color: isDark
          ? Colors.white.withValues(alpha: 0.10)
          : scheme.outlineVariant.withValues(alpha: 0.6),
    ),
  );
  return InputDecoration(
    isDense: true,
    labelText: label,
    hintText: hint,
    filled: true,
    fillColor: isDark
        ? Colors.white.withValues(alpha: 0.04)
        : scheme.surfaceContainerLow,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    border: idle,
    enabledBorder: idle,
    focusedBorder: idle.copyWith(
      borderSide: BorderSide(
        color: scheme.primary.withValues(alpha: 0.65),
        width: 1.4,
      ),
    ),
  );
}

class QrPage extends ConsumerStatefulWidget {
  const QrPage({super.key});

  @override
  ConsumerState<QrPage> createState() => _QrPageState();
}

class _QrPageState extends ConsumerState<QrPage> {
  final _payload = TextEditingController();
  QrMatrix? _matrix;
  String? _decoded;
  String? _error;
  String? _info;
  bool _busy = false;

  @override
  void dispose() {
    _payload.dispose();
    super.dispose();
  }

  void _generate([String? payload]) {
    if (!mounted) return;
    if (payload != null) _payload.text = payload;
    setState(() {
      _error = null;
      _info = null;
    });
    try {
      final raw = ref
          .read(coreBridgeProvider)
          .qrEncodeJson(text: _payload.text);
      setState(() => _matrix = QrMatrix.parse(raw));
    } catch (error) {
      setState(() {
        _matrix = null;
        _error = 'QR: $error';
      });
    }
  }

  ({String host, int port}) _parseLanAddress(String? raw) {
    final text = (raw ?? '').trim();
    if (text.isEmpty) return (host: '127.0.0.1', port: 8765);
    final sep = text.lastIndexOf(':');
    if (sep > 0 && sep < text.length - 1) {
      final port = int.tryParse(text.substring(sep + 1));
      if (port != null && port > 0 && port <= 65535) {
        return (host: text.substring(0, sep), port: port);
      }
    }
    return (host: text, port: 8765);
  }

  Future<void> _fillLanPayload() async {
    final sync = ref.read(syncControllerProvider);
    final parsed = _parseLanAddress(sync.lanAddress);
    final pairing = (sync.lanPairing ?? '').trim();
    final pairingParam = pairing.isEmpty
        ? ''
        : '&pairing=${base64Url.encode(utf8.encode(pairing)).replaceAll('=', '')}';
    _generate(
      'omnimusic://pair?addr=${Uri.encodeQueryComponent(parsed.host)}'
      '&port=${parsed.port}$pairingParam',
    );
  }

  Future<void> _fillVpnNodes() async {
    final store = ref.read(vpnSecretStoreProvider);
    final nodes = await store.readNodes();
    if (!mounted) return;
    if (nodes == null || nodes.trim().isEmpty) {
      setState(() => _error = 'Нет сохранённых VPN-узлов для экспорта');
      return;
    }
    final encoded = base64Url.encode(utf8.encode(nodes));
    _generate('omnimusic://vpn?nodes=$encoded');
  }

  Future<void> _fillVpnSubscription() async {
    final store = ref.read(vpnSecretStoreProvider);
    final url = await store.readSubscriptionUrl();
    if (!mounted) return;
    if (url == null || url.trim().isEmpty) {
      setState(() => _error = 'Нет URL подписки для экспорта');
      return;
    }
    // Subscription URL is a secret-ish link: QR is shown on request and never logged/persisted.
    _generate('omnimusic://vpn?subscription=${Uri.encodeComponent(url)}');
  }

  Future<void> _pickAndDecode() async {
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    ui.Codec? codec;
    ui.Image? image;
    try {
      final picked = await FilePicker.pickFile(type: FileType.image);
      if (picked == null) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      final bytes = await picked.xFile.readAsBytes();
      if (bytes.isEmpty) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      image = frame.image;
      final width = image.width;
      final height = image.height;
      if (width * height > 16000000) {
        throw StateError('Изображение слишком большое (максимум 16 Мп)');
      }
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) throw StateError('Не удалось декодировать изображение');
      final rgba = data.buffer.asUint8List();
      final gray = Uint8List(width * height);
      for (var i = 0; i < width * height; i++) {
        final r = rgba[i * 4];
        final g = rgba[i * 4 + 1];
        final b = rgba[i * 4 + 2];
        gray[i] = ((r * 299 + g * 587 + b * 114) ~/ 1000).clamp(0, 255);
      }
      final text = ref
          .read(coreBridgeProvider)
          .qrDecodeGray(gray: gray, width: width, height: height);
      if (!mounted) return;
      setState(() {
        _decoded = text;
        _payload.text = text;
        _info = 'QR распознан';
        _busy = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Декодирование QR: $error';
        });
      }
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  }

  Future<void> _importVpnFromDecoded() async {
    final text = _decoded;
    if (text == null || !text.startsWith('omnimusic://vpn?')) {
      setState(() => _error = 'В QR нет VPN-данных');
      return;
    }
    final uri = Uri.parse(text);
    try {
      if (uri.queryParameters.containsKey('nodes')) {
        final nodes = utf8.decode(
          base64Url.decode(uri.queryParameters['nodes']!),
        );
        await ref.read(vpnControllerProvider.notifier).saveNodes(nodes);
        if (mounted) setState(() => _info = 'VPN-узлы импортированы из QR');
      } else if (uri.queryParameters.containsKey('subscription')) {
        final url = uri.queryParameters['subscription']!;
        await ref.read(vpnSecretStoreProvider).writeSubscriptionUrl(url);
        if (mounted) setState(() => _info = 'URL подписки сохранён из QR');
      } else if (mounted) {
        setState(() => _error = 'Неизвестный формат VPN QR');
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'Импорт VPN из QR: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.8, -1.0),
                    radius: 1.15,
                    colors: [
                      scheme.primary.withValues(alpha: isDark ? 0.15 : 0.09),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final side = math.max(
                OmniSpace.lg,
                (constraints.maxWidth - _maxContentWidth) / 2,
              );
              return SingleChildScrollView(
                key: const PageStorageKey('qr-scroll'),
                padding: EdgeInsets.fromLTRB(
                  side,
                  OmniSpace.sm,
                  side,
                  OmniSpace.xxxl,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PageHero(
                      icon: Icons.qr_code_2_rounded,
                      title: context.tr('QR-перенос и пейринг'),
                      subtitle: context.tr(
                        'Быстрый обмен VPN-узлами, подпиской и LAN-адресом между устройствами',
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: _error!,
                        color: scheme.error,
                        icon: Icons.error_outline_rounded,
                      ),
                    ],
                    if (_info != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: _info!,
                        color: scheme.primary,
                        icon: Icons.check_circle_outline_rounded,
                      ),
                    ],
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.qr_code_2_rounded,
                      title: context.tr('Создать QR'),
                      subtitle: context.tr(
                        'VPN-узлы и подписка берутся из защищённого хранилища; данные не пишутся в БД и логи.',
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            key: const ValueKey('qr-payload'),
                            controller: _payload,
                            maxLines: 3,
                            decoration: _fieldDecoration(
                              context,
                              label: context.tr(
                                'Текст или omnimusic:// ссылка',
                              ),
                            ),
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _PrimaryButton(
                                key: const ValueKey('qr-generate'),
                                onPressed: () => _generate(),
                                icon: Icons.qr_code_2_rounded,
                                label: context.tr('Создать'),
                              ),
                              _GhostButton(
                                key: const ValueKey('qr-lan-preset'),
                                onPressed: _fillLanPayload,
                                icon: Icons.lan_rounded,
                                label: context.tr('LAN-пейринг'),
                              ),
                              _GhostButton(
                                key: const ValueKey('qr-vpn-nodes'),
                                onPressed: _fillVpnNodes,
                                icon: Icons.vpn_key_rounded,
                                label: context.tr('VPN-узлы'),
                              ),
                              _GhostButton(
                                key: const ValueKey('qr-vpn-sub'),
                                onPressed: _fillVpnSubscription,
                                icon: Icons.rss_feed_rounded,
                                label: context.tr('VPN-подписка'),
                              ),
                            ],
                          ),
                          if (_matrix != null) ...[
                            const SizedBox(height: OmniSpace.xl),
                            Center(
                              child: Column(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(OmniSpace.sm),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(
                                        OmniRadii.xl,
                                      ),
                                      border: Border.all(
                                        color: scheme.primary.withValues(
                                          alpha: 0.30,
                                        ),
                                      ),
                                      boxShadow: OmniShadows.artworkGlow(
                                        scheme.primary,
                                        dark: isDark,
                                      ),
                                    ),
                                    child: QrView(matrix: _matrix!),
                                  ),
                                  const SizedBox(height: OmniSpace.sm),
                                  Text(
                                    context.tr(
                                      'Наведите камеру другого устройства',
                                    ),
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.image_search_rounded,
                      title: context.tr('Сканировать QR из изображения'),
                      subtitle: context.tr(
                        'Выберите PNG/JPEG со скриншотом QR: декодирование выполняется локально в Rust (rqrr), без GMS/MLKit.',
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _PrimaryButton(
                                key: const ValueKey('qr-decode-pick'),
                                onPressed: _busy ? null : _pickAndDecode,
                                icon: Icons.image_search_rounded,
                                label: context.tr('Выбрать изображение'),
                              ),
                              _GhostButton(
                                key: const ValueKey('qr-import-vpn'),
                                onPressed: _decoded == null
                                    ? null
                                    : _importVpnFromDecoded,
                                icon: Icons.vpn_key_rounded,
                                label: context.tr('Импортировать VPN'),
                              ),
                            ],
                          ),
                          if (_decoded != null) ...[
                            const SizedBox(height: OmniSpace.md),
                            Container(
                              padding: const EdgeInsets.all(OmniSpace.md),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.04)
                                    : scheme.surfaceContainerLow,
                                borderRadius: BorderRadius.circular(
                                  OmniRadii.md,
                                ),
                                border: Border.all(
                                  color: isDark
                                      ? Colors.white.withValues(alpha: 0.06)
                                      : Colors.black.withValues(alpha: 0.05),
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.qr_code_scanner_rounded,
                                    size: 18,
                                    color: scheme.primary,
                                  ),
                                  const SizedBox(width: OmniSpace.sm),
                                  Expanded(
                                    child: SelectableText(
                                      _decoded!,
                                      key: const ValueKey('qr-decoded'),
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        height: 1.35,
                                        color: isDark
                                            ? Colors.white
                                            : scheme.onSurface,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _PageHero extends StatelessWidget {
  const _PageHero({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.primary,
              isDark ? 0.42 : 0.28,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              const Color(0xFF1D2B4D),
              isDark ? 0.50 : 0.18,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.secondary,
              isDark ? 0.30 : 0.20,
            )!,
          ],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -22,
            top: -34,
            child: IgnorePointer(
              child: Container(
                width: 140,
                height: 140,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
              ),
            ),
          ),
          Positioned(
            right: 18,
            bottom: -12,
            child: IgnorePointer(
              child: Icon(
                icon,
                size: 104,
                color: Colors.white.withValues(alpha: 0.09),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(OmniSpace.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(
                          alpha: isDark ? 0.14 : 0.42,
                        ),
                      ),
                      child: Icon(icon, size: 20, color: foreground),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                          height: 1.15,
                          color: foreground,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.xs),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 13,
                    color: foreground.withValues(alpha: 0.78),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _GlassCard extends StatelessWidget {
  const _GlassCard({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.child,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.all(OmniSpace.lg),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.06)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(OmniRadii.md),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      scheme.primary.withValues(alpha: 0.26),
                      scheme.primary.withValues(alpha: 0.08),
                    ],
                  ),
                ),
                child: Icon(icon, size: 19, color: scheme.primary),
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                        color: foreground,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.lg),
          child,
        ],
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final radius = OmniRadii.pillAll;
    return Opacity(
      opacity: enabled ? 1 : 0.42,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.primary,
              Color.lerp(scheme.primary, scheme.secondary, 0.75)!,
            ],
          ),
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.30),
                    blurRadius: 18,
                    spreadRadius: -4,
                    offset: const Offset(0, 8),
                  ),
                ]
              : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: radius,
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18, color: scheme.onPrimary),
                    const SizedBox(width: OmniSpace.sm),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      color: scheme.onPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GhostButton extends StatelessWidget {
  const _GhostButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: foreground,
        disabledForegroundColor: foreground.withValues(alpha: 0.38),
        backgroundColor: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.7),
        side: BorderSide(color: foreground.withValues(alpha: 0.16)),
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        minimumSize: const Size(0, 44),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18),
            const SizedBox(width: OmniSpace.sm),
          ],
          Text(label),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.color, required this.icon});

  final String text;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              context.tr(text),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
