import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/vpn_secret_store.dart';
import '../sync/sync_controller.dart';
import '../vpn/vpn_controller.dart';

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
      padding: const EdgeInsets.all(8),
      color: Colors.white,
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
    _generate(
      'omnimusic://pair?addr=${Uri.encodeQueryComponent(parsed.host)}&port=${parsed.port}',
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
    return Scaffold(
      appBar: AppBar(title: const Text('QR-перенос и пейринг')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (_error != null) _Banner(text: _error!, color: Colors.redAccent),
          if (_info != null) _Banner(text: _info!, color: scheme.primary),
          _Card(
            title: 'Создать QR',
            subtitle: 'VPN-узлы и подписка берутся из защищённого хранилища; данные не пишутся в БД и логи.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('qr-payload'),
                  controller: _payload,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Текст или omnimusic:// ссылка',
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('qr-generate'),
                      onPressed: () => _generate(),
                      icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                      label: const Text('Создать'),
                    ),
                    OutlinedButton(
                      key: const ValueKey('qr-lan-preset'),
                      onPressed: _fillLanPayload,
                      child: const Text('LAN-пейринг'),
                    ),
                    OutlinedButton(
                      key: const ValueKey('qr-vpn-nodes'),
                      onPressed: _fillVpnNodes,
                      child: const Text('VPN-узлы'),
                    ),
                    OutlinedButton(
                      key: const ValueKey('qr-vpn-sub'),
                      onPressed: _fillVpnSubscription,
                      child: const Text('VPN-подписка'),
                    ),
                  ],
                ),
                if (_matrix != null) ...[
                  const SizedBox(height: 12),
                  Center(child: QrView(matrix: _matrix!)),
                ],
              ],
            ),
          ),
          _Card(
            title: 'Сканировать QR из изображения',
            subtitle: 'Выберите PNG/JPEG со скриншотом QR: декодирование выполняется локально в Rust (rqrr), без GMS/MLKit.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('qr-decode-pick'),
                      onPressed: _busy ? null : _pickAndDecode,
                      icon: const Icon(Icons.image_search_rounded, size: 18),
                      label: const Text('Выбрать изображение'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('qr-import-vpn'),
                      onPressed: _decoded == null
                          ? null
                          : _importVpnFromDecoded,
                      icon: const Icon(Icons.vpn_key_rounded, size: 18),
                      label: const Text('Импортировать VPN'),
                    ),
                  ],
                ),
                if (_decoded != null) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    _decoded!,
                    key: const ValueKey('qr-decoded'),
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, this.subtitle, required this.child});
  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: const Color(0xFF0B0F17),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle!,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: Colors.white.withValues(alpha: 0.55),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: const TextStyle(fontSize: 12)),
    );
  }
}
