import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/core_bridge.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _repo = TextEditingController(text: 'thodstein/OmniMusic');
  final _manifest = TextEditingController();
  final _endpointsUrl = TextEditingController();
  final _endpointsPath = TextEditingController();

  rust.UpdateCheck? _check;
  rust.UpdateDownload? _download;
  rust.EndpointsUpdate? _endpointsUpdate;
  rust.HealthReport? _health;
  bool _busy = false;
  String? _error;
  String? _info;

  @override
  void initState() {
    super.initState();
    final root = ref.read(storageRootProvider);
    _endpointsPath.text = p.join(root, 'endpoints_override.json');
  }

  @override
  void dispose() {
    _repo.dispose();
    _manifest.dispose();
    _endpointsUrl.dispose();
    _endpointsPath.dispose();
    super.dispose();
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    return (
      proxyPort == null ? rust.VpnMode.directOnly : rust.VpnMode.auto,
      proxyPort,
    );
  }

  Future<void> _run(Future<void> Function() action, String label) async {
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      await action();
      if (!mounted) return;
      setState(() => _info = label);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$label: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _checkUpdate() async {
    final bridge = ref.read(coreBridgeProvider);
    final (mode, proxyPort) = _route();
    await _run(() async {
      final result = await bridge.updaterCheck(
        repo: _repo.text.trim(),
        manifestUrl: _manifest.text.trim().isEmpty
            ? null
            : _manifest.text.trim(),
        currentVersion: bridge.coreVersion(),
        platform: Platform.isWindows ? 'windows' : 'android',
        mode: mode,
        socksPort: proxyPort,
      );
      if (!mounted) return;
      setState(() => _check = result);
    }, 'Проверка обновлений завершена');
  }

  Future<void> _downloadUpdate() async {
    final check = _check;
    final url = check?.platformAssetUrl;
    final sha = check?.platformSha256;
    if (url == null || sha == null) return;
    final bridge = ref.read(coreBridgeProvider);
    final (mode, proxyPort) = _route();
    final fileName = url.split('/').last.split('?').first;
    final dest = p.join(ref.read(storageRootProvider), 'updates', fileName);
    await _run(() async {
      final result = await bridge.updaterDownload(
        url: url,
        expectedSha256: sha,
        destPath: dest,
        mode: mode,
        socksPort: proxyPort,
      );
      if (!mounted) return;
      setState(() => _download = result);
    }, 'Обновление скачано');
  }

  Future<void> _healthCheck() async {
    final bridge = ref.read(coreBridgeProvider);
    final (mode, proxyPort) = _route();
    await _run(() async {
      final report = await bridge.healthCheckAll(
        mode: mode,
        socksPort: proxyPort,
        timeoutMs: 5000,
      );
      if (!mounted) return;
      setState(() => _health = report);
    }, 'Проверка сервисов завершена');
  }

  @override
  Widget build(BuildContext context) {
    final bridge = ref.watch(coreBridgeProvider);
    final scheme = Theme.of(context).colorScheme;
    final check = _check;
    return Scaffold(
      appBar: AppBar(title: const Text('Обновления, сервисы и эндпоинты')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (_error != null) _Banner(text: _error!, color: Colors.redAccent),
          if (_info != null) _Banner(text: _info!, color: scheme.primary),
          _Card(
            title: 'Обновление приложения',
            subtitle:
                'Ядро: ${bridge.coreVersion()} · ${Platform.operatingSystem} · '
                'проверка latest.json из GitHub Releases, SHA-256 обязателен.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('settings-update-repo'),
                  controller: _repo,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'GitHub repo owner/name',
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  key: const ValueKey('settings-update-manifest'),
                  controller: _manifest,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Прямой URL latest.json (опционально)',
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('settings-update-check'),
                      onPressed: _busy ? null : _checkUpdate,
                      icon: const Icon(Icons.system_update_rounded, size: 18),
                      label: const Text('Проверить обновление'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('settings-update-download'),
                      onPressed:
                          _busy ||
                              check == null ||
                              !check.updateAvailable ||
                              check.platformAssetUrl == null ||
                              check.platformSha256 == null
                          ? null
                          : _downloadUpdate,
                      icon: const Icon(Icons.download_rounded, size: 18),
                      label: const Text('Скачать обновление'),
                    ),
                  ],
                ),
                if (check != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    check.updateAvailable
                        ? 'Доступна версия ${check.latest?.version} (${check.latest?.tag})'
                        : 'Обновлений нет · ${check.detail}',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  if (check.latest?.changelog.isNotEmpty == true)
                    Text(
                      check.latest!.changelog,
                      style: const TextStyle(fontSize: 11.5),
                    ),
                ],
                if (_download != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Файл: ${_download!.path} · ${_download!.bytes} байт · '
                    'SHA-256 ${_download!.verified ? 'подтверждён' : 'НЕ СОВПАЛ'}: ${_download!.sha256}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ],
              ],
            ),
          ),
          _Card(
            title: 'Здоровье сервисов',
            subtitle: 'Параллельная проверка Deezer, iTunes, LRCLIB, Radio Browser DNS SRV, InnerTube/YTM и состояния VPN.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FilledButton.icon(
                  key: const ValueKey('settings-health-check'),
                  onPressed: _busy ? null : _healthCheck,
                  icon: const Icon(Icons.health_and_safety_rounded, size: 18),
                  label: const Text('Проверить все сервисы'),
                ),
                if (_health != null) ...[
                  const SizedBox(height: 8),
                  for (final item in _health!.items)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        item.state == rust.HealthState.ok
                            ? Icons.check_circle_rounded
                            : item.state == rust.HealthState.degraded
                            ? Icons.warning_amber_rounded
                            : Icons.error_rounded,
                        size: 18,
                        color: item.state == rust.HealthState.ok
                            ? Colors.greenAccent
                            : item.state == rust.HealthState.degraded
                            ? Colors.amberAccent
                            : Colors.redAccent,
                      ),
                      title: Text(
                        '${item.service} · ${item.latencyMs == null ? '—' : '${item.latencyMs} мс'}',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      subtitle: Text(
                        '${item.state.name} · ${item.route} · ${item.detail}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                  SelectableText(
                    _health!.exportedLog,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10.5,
                    ),
                    maxLines: 8,
                  ),
                ],
              ],
            ),
          ),
          _Card(
            title: 'Эндпоинты (hot reload)',
            subtitle: 'config/endpoints_override.json в Rust-ядре, обновление с URL и перезагрузка из файла без перезапуска.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('settings-endpoints-url'),
                  controller: _endpointsUrl,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'URL обновления (пусто = встроенный)',
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  key: const ValueKey('settings-endpoints-path'),
                  controller: _endpointsPath,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Локальный путь override',
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey('settings-endpoints-refresh'),
                      onPressed: _busy
                          ? null
                          : () => _run(() async {
                              final (mode, proxyPort) = _route();
                              final update = await bridge
                                  .updaterRefreshEndpoints(
                                    url: _endpointsUrl.text.trim().isEmpty
                                        ? null
                                        : _endpointsUrl.text.trim(),
                                    destPath: _endpointsPath.text.trim(),
                                    mode: mode,
                                    socksPort: proxyPort,
                                  );
                              if (!mounted) return;
                              setState(() => _endpointsUpdate = update);
                            }, 'Эндпоинты обновлены'),
                      icon: const Icon(Icons.cloud_sync_rounded, size: 18),
                      label: const Text('Обновить с URL'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('settings-endpoints-reload'),
                      onPressed: _busy
                          ? null
                          : () => _run(() async {
                              final update = bridge.endpointsReloadFile(
                                path: _endpointsPath.text.trim(),
                              );
                              if (!mounted) return;
                              setState(() => _endpointsUpdate = update);
                            }, 'Файл эндпоинтов перезагружен'),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Перезагрузить файл'),
                    ),
                  ],
                ),
                if (_endpointsUpdate != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Сохранено: ${_endpointsUpdate!.savedPath} · schema v${_endpointsUpdate!.schemaVersion} · '
                    '${_endpointsUpdate!.bytes} байт · ${_endpointsUpdate!.updatedAt}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ],
                const SizedBox(height: 6),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text(
                    'Текущая конфигурация эндпоинтов (JSON)',
                    style: TextStyle(fontSize: 12.5),
                  ),
                  children: [
                    SelectableText(
                      bridge.endpointsCurrentJson(),
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          _Card(
            title: 'Учётные данные',
            subtitle:
                'Пароли синхронизации, OpenSubsonic и подписки VPN хранятся только в flutter_secure_storage '
                '(Android Keystore / Windows Credential Manager) и никогда не пишутся в SQLite и логи.',
            child: Text(
              'Секреты вводятся на экранах «Синхронизация», «Поиск → OpenSubsonic» и «VPN и узлы».',
              style: TextStyle(
                fontSize: 12,
                color: Colors.white.withValues(alpha: 0.65),
              ),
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
