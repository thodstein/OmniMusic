import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/platform_services.dart';
import '../../core/providers.dart';
import '../../core/public_keys.dart';
import '../../core/secret_store.dart';
import '../../src/rust/api.dart' as rust;
import '../backup/backup_controller.dart';
import '../trackers/tracker_controller.dart';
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
  final _acoustidKey = TextEditingController();
  final _sleepFade = TextEditingController(text: '10');
  final _lastfmKey = TextEditingController();
  final _lastfmSecret = TextEditingController();
  final _lastfmUser = TextEditingController();
  final _lastfmPassword = TextEditingController();
  final _listenbrainzToken = TextEditingController();
  final _trackerRules = TextEditingController();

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
    Future.microtask(() async {
      try {
        final store = ref.read(secretStoreProvider);
        final key = await store.read('acoustid.key');
        final settings = ref.read(appSettingsProvider);
        if (!mounted) return;
        _acoustidKey.text = (key != null && key.trim().isNotEmpty)
            ? key
            : settings.acoustidKey;
        _sleepFade.text = '${settings.sleepFadeSeconds}';
        _trackerRules.text = settings.scrobbleRulesJson;
        final lastfmKey = await store.read(TrackerSecretKeys.lastfmApiKey);
        final lastfmSecret = await store.read(
          TrackerSecretKeys.lastfmApiSecret,
        );
        final lastfmUser = await store.read(TrackerSecretKeys.lastfmUsername);
        final lbToken = await store.read(TrackerSecretKeys.listenbrainzToken);
        if (!mounted) return;
        _lastfmKey.text = (lastfmKey != null && lastfmKey.trim().isNotEmpty)
            ? lastfmKey
            : PublicKeys.lastFmApiKey;
        _lastfmSecret.text =
            (lastfmSecret != null && lastfmSecret.trim().isNotEmpty)
            ? lastfmSecret
            : PublicKeys.lastFmApiSecret;
        if (lastfmUser != null) _lastfmUser.text = lastfmUser;
        if (lbToken != null) _listenbrainzToken.text = lbToken;
        await ref.read(trackerControllerProvider.notifier).refreshStatus();
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    _repo.dispose();
    _manifest.dispose();
    _endpointsUrl.dispose();
    _endpointsPath.dispose();
    _acoustidKey.dispose();
    _sleepFade.dispose();
    _lastfmKey.dispose();
    _lastfmSecret.dispose();
    _lastfmUser.dispose();
    _lastfmPassword.dispose();
    _listenbrainzToken.dispose();
    _trackerRules.dispose();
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

  Future<void> _showQueueExport(TrackerController controller) async {
    final text = await controller.exportQueueJson();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Очередь скробблинга (JSON)'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: SelectableText(
              text.isEmpty ? '[]' : text,
              style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace'),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  Future<void> _showQueueImport(TrackerController controller) async {
    final input = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Импорт очереди скробблинга'),
        content: SizedBox(
          width: 520,
          child: TextField(
            key: const ValueKey('settings-queue-import-field'),
            controller: input,
            maxLines: 6,
            decoration: const InputDecoration(
              hintText:
                  '[{"action_type":"scrobble.lastfm","payload_json":"{...}"}]',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            key: const ValueKey('settings-queue-import-confirm'),
            onPressed: () async {
              try {
                await controller.importQueueJson(input.text.trim());
                if (dialogContext.mounted) Navigator.of(dialogContext).pop();
              } catch (error) {
                if (!mounted) return;
                setState(() => _error = 'Импорт очереди: $error');
              }
            },
            child: const Text('Импортировать'),
          ),
        ],
      ),
    );
    input.dispose();
  }

  BackupController _backupController() {
    final bridge = ref.read(coreBridgeProvider);
    final db = ref.read(appDatabaseProvider);
    return BackupController(
      supportDir: Directory(ref.read(storageRootProvider)),
      encrypt: bridge.backupEncrypt,
      decrypt: bridge.backupDecrypt,
      checkpointWal: () async {
        await db.customSelect('PRAGMA wal_checkpoint(TRUNCATE)').get();
      },
      loadSettings: () => db.getSetting('app.settings'),
    );
  }

  String _backupStamp(DateTime now) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}';
  }

  Future<String?> _promptBackupPassword({
    required String title,
    required String message,
    String confirmLabel = 'Продолжить',
    bool requireNonEmpty = false,
  }) async {
    final input = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(message, style: const TextStyle(fontSize: 12.5)),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('settings-backup-password-field'),
                controller: input,
                autofocus: true,
                obscureText: true,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'Пароль',
                ),
                onSubmitted: (value) {
                  if (requireNonEmpty && value.isEmpty) return;
                  Navigator.of(dialogContext).pop(value);
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('settings-backup-password-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            key: const ValueKey('settings-backup-password-confirm'),
            onPressed: () {
              if (requireNonEmpty && input.text.isEmpty) return;
              Navigator.of(dialogContext).pop(input.text);
            },
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    input.dispose();
    return result;
  }

  Future<void> _exportBackup() async {
    final password = await _promptBackupPassword(
      title: 'Экспорт резервной копии',
      message:
          'Укажите пароль, чтобы зашифровать файл (Argon2id + AES-GCM), '
          'или оставьте поле пустым для копии без шифрования.',
    );
    if (password == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      final json = await _backupController().exportBackupJson(
        password: password.isEmpty ? null : password,
      );
      final uri = await FilePicker.saveFile(
        fileName: 'omnimusic-backup-${_backupStamp(DateTime.now())}.json',
        bytes: Uint8List.fromList(utf8.encode(json)),
        mimeType: 'application/json',
        dialogTitle: 'Сохранить резервную копию OmniMusic',
      );
      if (!mounted) return;
      if (uri != null) {
        final savedPath = uri.scheme == 'file' ? uri.toFilePath() : uri.path;
        setState(() {
          _info = savedPath.isEmpty
              ? 'Резервная копия сохранена'
              : 'Резервная копия сохранена: $savedPath';
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Экспорт резервной копии: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreBackup() async {
    final picked = await FilePicker.pickFile(
      dialogTitle: 'Выберите файл резервной копии',
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    if (picked == null || !mounted) return;
    final Uint8List raw;
    try {
      raw = await picked.readAsBytes();
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Чтение файла копии: $error');
      return;
    }
    final String text;
    try {
      text = utf8.decode(raw);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Файл резервной копии повреждён');
      return;
    }
    var password = '';
    if (backupRequiresPassword(text)) {
      final entered = await _promptBackupPassword(
        title: 'Пароль резервной копии',
        message:
            'Файл зашифрован. Введите пароль, который задали при экспорте.',
        confirmLabel: 'Расшифровать',
        requireNonEmpty: true,
      );
      if (entered == null || !mounted) return;
      password = entered;
    }
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Восстановить данные из копии?'),
        content: const Text(
          'Текущая медиатека, плейлисты, история и настройки будут заменены '
          'данными из копии после перезапуска приложения. Текущая база '
          'сохранится в папке backups на случай отката. Секреты '
          '(пароли и токены) в копию не входят и останутся как есть.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('settings-backup-restore-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            key: const ValueKey('settings-backup-restore-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Восстановить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      await _backupController().importBackupJson(
        text,
        password: password.isEmpty ? null : password,
        supportDir: Directory(ref.read(storageRootProvider)),
      );
      if (!mounted) return;
      setState(
        () => _info = 'Данные восстановлены при следующем запуске. Текущая база сохранена в backups.',
      );
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Данные восстановлены. Перезапустите приложение.'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      final message = 'Восстановление из копии: $error';
      setState(() => _error = message);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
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
      appBar: AppBar(title: const Text('Настройки')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (_error != null) _Banner(text: _error!, color: Colors.redAccent),
          if (_info != null) _Banner(text: _info!, color: scheme.primary),
          _Card(
            title: 'Обновление приложения',
            subtitle:
                'Версия ядра: ${bridge.coreVersion()} · ${Platform.operatingSystem}. '
                'Обновления загружаются из GitHub Releases с проверкой SHA-256.',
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
          Consumer(
            builder: (context, ref, _) {
              final settings = ref.watch(appSettingsProvider);
              final settingsController = ref.read(appSettingsProvider.notifier);
              return _Card(
                title: 'Режимы и системные интеграции',
                subtitle:
                    'Eco/Travel снижают фоновые обновления, Ducking/Smart Pause управляют реакцией на звонки и уведомления, '
                    'Pocket Lock и кнопки громкости работают на Android.',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SwitchListTile(
                      key: const ValueKey('settings-eco-mode'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Eco Mode'),
                      subtitle: const Text(
                        'Реже обновления, меньше фоновых запросов',
                      ),
                      value: settings.ecoMode,
                      onChanged: settingsController.setEcoMode,
                    ),
                    SwitchListTile(
                      key: const ValueKey('settings-travel-mode'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Travel Mode'),
                      subtitle: const Text(
                        'Экономия трафика и батареи в поездке',
                      ),
                      value: settings.travelMode,
                      onChanged: settingsController.setTravelMode,
                    ),
                    SwitchListTile(
                      key: const ValueKey('settings-ducking'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Audio Ducking'),
                      subtitle: const Text(
                        'Приглушать музыку при уведомлениях',
                      ),
                      value: settings.duckingEnabled,
                      onChanged: settingsController.setDucking,
                    ),
                    SwitchListTile(
                      key: const ValueKey('settings-smart-pause'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Smart Pause'),
                      subtitle: const Text(
                        'Пауза при звонке/другом приложении и resume после',
                      ),
                      value: settings.smartPauseEnabled,
                      onChanged: settingsController.setSmartPause,
                    ),
                    SwitchListTile(
                      key: const ValueKey('settings-pocket-lock'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Pocket Lock'),
                      subtitle: const Text(
                        'Блокировка нажатий датчиком приближения',
                      ),
                      value: settings.pocketLockEnabled,
                      onChanged: settingsController.setPocketLock,
                    ),
                    SwitchListTile(
                      key: const ValueKey('settings-car-mode'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Car Mode'),
                      subtitle: const Text('Крупные кнопки и упрощённый экран'),
                      value: settings.carMode,
                      onChanged: settingsController.setCarMode,
                    ),
                    SwitchListTile(
                      key: const ValueKey('settings-volume-keys'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Кнопки громкости как медиа-клавиши'),
                      subtitle: const Text(
                        'При выключенном экране: громкость+ = следующий, − = предыдущий',
                      ),
                      value: settings.volumeKeysMedia,
                      onChanged: settingsController.setVolumeKeysMedia,
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        const Text(
                          'Затухание Sleep Timer, сек: ',
                          style: TextStyle(fontSize: 12.5),
                        ),
                        SizedBox(
                          width: 72,
                          child: TextField(
                            key: const ValueKey('settings-sleep-fade'),
                            controller: _sleepFade,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(isDense: true),
                            onSubmitted: (v) => settingsController.setSleepFade(
                              int.tryParse(v) ?? 10,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          key: const ValueKey('settings-sleep-fade-save'),
                          onPressed: () => settingsController.setSleepFade(
                            int.tryParse(_sleepFade.text.trim()) ?? 10,
                          ),
                          child: const Text('OK'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    DropdownButton<String>(
                      key: const ValueKey('settings-visualizer'),
                      value: settings.visualizerMode,
                      items: const [
                        DropdownMenuItem(
                          value: 'off',
                          child: Text('Визуализатор: выкл'),
                        ),
                        DropdownMenuItem(
                          value: 'economy',
                          child: Text('Визуализатор: эконом'),
                        ),
                        DropdownMenuItem(
                          value: 'full',
                          child: Text('Визуализатор: полный'),
                        ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          settingsController.setVisualizerMode(value);
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    Text(
                      bridge.ffmpegAvailable()
                          ? 'ffmpeg: найден (${bridge.ffmpegPath() ?? 'PATH'})'
                          : 'ffmpeg: не найден — FLAC→Opus и анализ не-WAV файлов недоступны. Установите ffmpeg и добавьте его в PATH.',
                      key: const ValueKey('settings-ffmpeg-status'),
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('settings-acoustid-key'),
                            controller: _acoustidKey,
                            obscureText: true,
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: 'AcoustID application key (публичный ключ встроен)',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          key: const ValueKey('settings-acoustid-save'),
                          onPressed: () => _run(() async {
                            final store = ref.read(secretStoreProvider);
                            final key = _acoustidKey.text.trim();
                            if (key.isEmpty) {
                              await store.delete('acoustid.key');
                            } else {
                              await store.write('acoustid.key', key);
                            }
                            await settingsController.update(
                              settings.copyWith(acoustidKey: key),
                            );
                          }, 'AcoustID key сохранён в защищённом хранилище'),
                          child: const Text('Сохранить'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Платформа: ${Platform.operatingSystem} · Car Mode включается вручную (или системным Car UI Mode).',
                      style: const TextStyle(fontSize: 11),
                    ),
                    if (Platform.isWindows)
                      TextButton.icon(
                        key: const ValueKey('settings-open-hud'),
                        onPressed: () => ref
                            .read(platformServicesProvider)
                            .setDesktopHud(enabled: true),
                        icon: const Icon(
                          Icons.picture_in_picture_alt_rounded,
                          size: 18,
                        ),
                        label: const Text(
                          'Открыть Mini-HUD (Ctrl+H в главном окне)',
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
          Consumer(
            builder: (context, ref, _) {
              final settings = ref.watch(appSettingsProvider);
              final controller = ref.read(appSettingsProvider.notifier);
              return _Card(
                title: 'Оформление',
                subtitle:
                    'Тема AMOLED/Dark/Light/System и акцентный цвет Material 3. '
                    'AMOLED использует #000000 фон и #0B0F17 поверхности.',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final entry in const [
                          ('amoled', 'AMOLED'),
                          ('dark', 'Тёмная'),
                          ('light', 'Светлая'),
                          ('system', 'Системная'),
                        ])
                          ChoiceChip(
                            key: ValueKey('settings-theme-${entry.$1}'),
                            label: Text(entry.$2),
                            selected: settings.themeMode == entry.$1,
                            onSelected: (_) =>
                                controller.setThemeMode(entry.$1),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final entry in const [
                          ('violet', 'Фиолетовый'),
                          ('cyan', 'Голубой'),
                          ('amber', 'Янтарный'),
                          ('rose', 'Розовый'),
                          ('emerald', 'Изумрудный'),
                        ])
                          ChoiceChip(
                            key: ValueKey('settings-accent-${entry.$1}'),
                            label: Text(entry.$2),
                            selected: settings.accentPreset == entry.$1,
                            onSelected: (_) =>
                                controller.setAccentPreset(entry.$1),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        FilterChip(
                          key: const ValueKey('settings-palette-artwork'),
                          label: const Text('Палитра из обложки'),
                          selected: settings.paletteFromArtwork,
                          onSelected: (value) =>
                              controller.setPaletteFromArtwork(value),
                        ),
                        FilterChip(
                          key: const ValueKey('settings-compact-density'),
                          label: const Text('Компактная плотность'),
                          selected: settings.compactDensity,
                          onSelected: (value) =>
                              controller.setCompactDensity(value),
                        ),
                        FilterChip(
                          key: const ValueKey('settings-animations'),
                          label: const Text('Анимации'),
                          selected: settings.animationsEnabled,
                          onSelected: (value) =>
                              controller.setAnimationsEnabled(value),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final style in const [
                          ('gradient', 'Фон плеера: градиент'),
                          ('plain', 'Фон плеера: простой'),
                        ])
                          ChoiceChip(
                            key: ValueKey('settings-player-bg-${style.$1}'),
                            label: Text(style.$2),
                            selected: settings.playerBackground == style.$1,
                            onSelected: (_) =>
                                controller.setPlayerBackground(style.$1),
                          ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
          _Card(
            title: 'Данные и резервная копия',
            subtitle:
                'Полная копия базы: медиатека, плейлисты, история, настройки и кэш текстов '
                'в одном JSON-файле. Секреты из защищённого хранилища в копию не попадают.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('settings-backup-export'),
                      onPressed: _busy ? null : _exportBackup,
                      icon: const Icon(Icons.backup_rounded, size: 18),
                      label: const Text('Экспортировать резервную копию'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('settings-backup-restore'),
                      onPressed: _busy ? null : _restoreBackup,
                      icon: const Icon(Icons.restore_rounded, size: 18),
                      label: const Text('Восстановить из копии'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Пароль шифрует файл (Argon2id + AES-GCM). Восстановление '
                  'применяется после перезапуска, текущая база сначала '
                  'сохраняется в папку backups.',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: Colors.white.withValues(alpha: 0.55),
                  ),
                ),
              ],
            ),
          ),
          Consumer(
            builder: (context, ref, _) {
              final settings = ref.watch(appSettingsProvider);
              final tracker = ref.watch(trackerControllerProvider);
              final controller = ref.read(trackerControllerProvider.notifier);
              return _Card(
                title: 'Скробблинг: Last.fm и ListenBrainz',
                subtitle:
                    'История отправляется после 50% трека (или 4 минут для неизвестной длины), '
                    'ошибки сети попадают в офлайн-очередь. API-ключи, session key и токены '
                    'хранятся только в защищённом хранилище.',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SwitchListTile(
                      key: const ValueKey('settings-scrobble-enabled'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Скробблинг включён'),
                      value: settings.scrobbleEnabled,
                      onChanged: controller.setScrobbleEnabled,
                    ),
                    if (tracker.error != null)
                      _Banner(text: tracker.error!, color: Colors.redAccent),
                    if (tracker.info != null)
                      _Banner(
                        text: tracker.info!,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    Text(
                      'Last.fm${tracker.lastfmConfigured ? ' · подключён: ${tracker.lastfmUsername}' : ' · не настроен'}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    SwitchListTile(
                      key: const ValueKey('settings-lastfm-enabled'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Отправлять в Last.fm'),
                      value: settings.lastfmEnabled,
                      onChanged: controller.setLastfmEnabled,
                    ),
                    TextField(
                      key: const ValueKey('settings-lastfm-key'),
                      controller: _lastfmKey,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'Last.fm API key',
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      key: const ValueKey('settings-lastfm-secret'),
                      controller: _lastfmSecret,
                      obscureText: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'Last.fm shared secret',
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Публичный API key/secret приложения уже встроены — '
                      'достаточно ввести логин и пароль. Поля можно изменить '
                      'для переопределения.',
                      key: ValueKey('settings-lastfm-public-note'),
                      style: TextStyle(fontSize: 11),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      key: const ValueKey('settings-lastfm-user'),
                      controller: _lastfmUser,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'Last.fm логин',
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      key: const ValueKey('settings-lastfm-password'),
                      controller: _lastfmPassword,
                      obscureText: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText:
                            'Last.fm пароль (только для получения session key)',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        FilledButton(
                          key: const ValueKey('settings-lastfm-login'),
                          onPressed: tracker.busy
                              ? null
                              : () => controller.configureLastfm(
                                  apiKey: _lastfmKey.text,
                                  apiSecret: _lastfmSecret.text,
                                  username: _lastfmUser.text,
                                  password: _lastfmPassword.text,
                                ),
                          child: const Text('Войти в Last.fm'),
                        ),
                        OutlinedButton(
                          key: const ValueKey('settings-lastfm-disconnect'),
                          onPressed: tracker.lastfmConfigured
                              ? controller.disconnectLastfm
                              : null,
                          child: const Text('Отключить'),
                        ),
                      ],
                    ),
                    const Divider(height: 24),
                    Text(
                      'ListenBrainz${tracker.listenbrainzConfigured ? ' · подключён: ${tracker.listenbrainzUsername}' : ' · не настроен'}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    SwitchListTile(
                      key: const ValueKey('settings-listenbrainz-enabled'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Отправлять в ListenBrainz'),
                      value: settings.listenbrainzEnabled,
                      onChanged: controller.setListenbrainzEnabled,
                    ),
                    TextField(
                      key: const ValueKey('settings-listenbrainz-token'),
                      controller: _listenbrainzToken,
                      obscureText: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'ListenBrainz user token',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        FilledButton(
                          key: const ValueKey('settings-listenbrainz-connect'),
                          onPressed: tracker.busy
                              ? null
                              : () => controller.configureListenbrainz(
                                  _listenbrainzToken.text,
                                ),
                          child: const Text('Подключить ListenBrainz'),
                        ),
                        OutlinedButton(
                          key: const ValueKey(
                            'settings-listenbrainz-disconnect',
                          ),
                          onPressed: tracker.listenbrainzConfigured
                              ? controller.disconnectListenbrainz
                              : null,
                          child: const Text('Отключить'),
                        ),
                      ],
                    ),
                    const Divider(height: 24),
                    TextField(
                      key: const ValueKey('settings-scrobble-rules'),
                      controller: _trackerRules,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'Правила метаданных (JSON regex)',
                        hintText: '[{"field":"title","pattern":"\\\\s*\\\\(Remastered\\\\)","replacement":""}]',
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        OutlinedButton(
                          key: const ValueKey('settings-scrobble-rules-save'),
                          onPressed: () => ref
                              .read(appSettingsProvider.notifier)
                              .setScrobbleRules(_trackerRules.text),
                          child: const Text('Сохранить правила'),
                        ),
                        OutlinedButton(
                          key: const ValueKey('settings-tracker-export'),
                          onPressed: () => _showQueueExport(controller),
                          child: const Text('Экспорт очереди'),
                        ),
                        OutlinedButton(
                          key: const ValueKey('settings-tracker-import'),
                          onPressed: () => _showQueueImport(controller),
                          child: const Text('Импорт очереди'),
                        ),
                      ],
                    ),
                    const Divider(height: 24),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Офлайн-очередь скробблинга: ${tracker.pendingCount}',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                        OutlinedButton(
                          key: const ValueKey('settings-tracker-flush'),
                          onPressed: tracker.busy
                              ? null
                              : controller.flushQueue,
                          child: const Text('Отправить очередь'),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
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
