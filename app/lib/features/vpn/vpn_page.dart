import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../src/rust/api.dart' as rust;
import 'vpn_controller.dart';

class VpnPage extends ConsumerStatefulWidget {
  const VpnPage({super.key});

  @override
  ConsumerState<VpnPage> createState() => _VpnPageState();
}

class _VpnPageState extends ConsumerState<VpnPage> {
  final _subscriptionController = TextEditingController();
  final _nodesController = TextEditingController();
  final _portController = TextEditingController();
  bool _synced = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await ref.read(vpnControllerProvider.notifier).initialize();
      if (!mounted) return;
      _syncFromState();
    });
  }

  void _syncFromState() {
    final vpn = ref.read(vpnControllerProvider);
    _subscriptionController.text = vpn.subscriptionUrl;
    _portController.text = vpn.port.toString();
    _synced = true;
  }

  @override
  void dispose() {
    _subscriptionController.dispose();
    _nodesController.dispose();
    _portController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vpn = ref.watch(vpnControllerProvider);
    final controller = ref.read(vpnControllerProvider.notifier);
    if (!_synced && vpn.initialized) {
      _syncFromState();
    }
    final running = vpn.isRunning;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('VPN и узлы')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              running
                                  ? Icons.shield_rounded
                                  : Icons.shield_outlined,
                              color: running
                                  ? scheme.secondary
                                  : Colors.white70,
                              size: 30,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    running
                                        ? 'Локальный SOCKS5-прокси запущен'
                                        : 'Прокси остановлен',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 16,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    running
                                        ? '${vpn.status.proxyHost}:${vpn.status.proxyPort}'
                                              '${vpn.status.activeNode != null ? ' · ${vpn.status.activeNode}' : ' · без узла: РФ — напрямую, остальное заблокировано'}'
                                              '${vpn.status.latencyMs != null ? ' · ${vpn.status.latencyMs} мс' : ''}'
                                        : 'Только loopback 127.0.0.1, без TUN / VpnService и прав администратора',
                                    style: TextStyle(
                                      color: Colors.white.withValues(
                                        alpha: 0.58,
                                      ),
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            FilledButton(
                              key: const ValueKey('vpn-page-toggle'),
                              onPressed: vpn.busy ? null : controller.toggle,
                              child: Text(running ? 'Выключить' : 'Включить'),
                            ),
                          ],
                        ),
                        if (vpn.error != null) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.redAccent.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              vpn.error!,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),
                        const Text(
                          'Режим маршрутизации',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 8),
                        SegmentedButton<rust.VpnMode>(
                          segments: const [
                            ButtonSegment(
                              value: rust.VpnMode.auto,
                              label: Text('Авто'),
                              icon: Icon(Icons.alt_route_rounded),
                            ),
                            ButtonSegment(
                              value: rust.VpnMode.vpnOnly,
                              label: Text('Весь VPN'),
                              icon: Icon(Icons.lock_rounded),
                            ),
                            ButtonSegment(
                              value: rust.VpnMode.directOnly,
                              label: Text('DIRECT'),
                              icon: Icon(Icons.public_rounded),
                            ),
                          ],
                          selected: {vpn.mode},
                          onSelectionChanged: (selection) =>
                              controller.setMode(selection.first),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Авто: РФ-домены идут напрямую (DIRECT), зарубежные источники — через выбранный outbound. '
                          'Весь VPN: весь трафик через outbound. DIRECT: прокси выключен.',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.52),
                            fontSize: 12,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _portController,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Локальный порт (1024–65535)',
                                ),
                                onSubmitted: (value) {
                                  final port = int.tryParse(value.trim());
                                  if (port != null) controller.setPort(port);
                                },
                              ),
                            ),
                            const SizedBox(width: 10),
                            OutlinedButton(
                              onPressed: () {
                                final port = int.tryParse(
                                  _portController.text.trim(),
                                );
                                if (port != null) controller.setPort(port);
                              },
                              child: const Text('Сохранить порт'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Узлы личного VPN-сервера',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Поддерживаются ссылки vless:// (Reality/TLS), vmess://, trojan://, ss://, hysteria2:// и sing-box JSON '
                          'outbounds. Секреты хранятся только в flutter_secure_storage (Keystore / Credential Manager), не в SQLite.',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.55),
                            fontSize: 12,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          key: const ValueKey('vpn-subscription-url'),
                          controller: _subscriptionController,
                          decoration: const InputDecoration(
                            labelText: 'URL подписки (необязательно)',
                            hintText: 'https://vpn.example.org/subscription',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          key: const ValueKey('vpn-nodes-payload'),
                          controller: _nodesController,
                          maxLines: 5,
                          minLines: 3,
                          decoration: const InputDecoration(
                            labelText: 'Ссылки узлов или sing-box JSON',
                            hintText:
                                'vless://…\ntrojan://…\nили {"outbounds":[…]}',
                            alignLabelWithHint: true,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              key: const ValueKey('vpn-save-nodes'),
                              onPressed: vpn.busy
                                  ? null
                                  : () => controller.saveNodes(
                                      _nodesController.text,
                                      subscriptionUrl:
                                          _subscriptionController.text,
                                    ),
                              icon: const Icon(Icons.save_rounded),
                              label: const Text('Сохранить узлы'),
                            ),
                            OutlinedButton.icon(
                              key: const ValueKey('vpn-refresh-nodes'),
                              onPressed: vpn.busy
                                  ? null
                                  : controller.refreshAndSelectFastest,
                              icon: vpn.busy
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.refresh_rounded),
                              label: const Text(
                                'Обновить узел и выбрать быстрейший',
                              ),
                            ),
                          ],
                        ),
                        if (vpn.nodes.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Text(
                            'Узлы в памяти: ${vpn.nodes.length}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 6),
                          for (final node in vpn.nodes)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.dns_rounded, size: 20),
                              title: Text(
                                node.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${node.protocol} · ${node.host}:${node.port}',
                              ),
                              trailing: Text(
                                node.latencyMs == null
                                    ? '—'
                                    : '${node.latencyMs} мс',
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
