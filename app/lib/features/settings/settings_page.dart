import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/omni_tokens.dart';
import '../../core/platform_services.dart';
import '../../core/providers.dart';
import '../../core/public_keys.dart';
import '../../core/secret_store.dart';
import '../../core/theme_preset.dart';
import '../../src/rust/api.dart' as rust;
import '../backup/backup_controller.dart';
import '../trackers/tracker_controller.dart';
import '../trackers/tracker_wizard.dart';
import '../updater/update_controller.dart';
import '../ux/onboarding_overlay.dart';
import '../vpn/vpn_controller.dart';
import 'sources_settings_section.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _repo = TextEditingController(text: kUpdateRepo);
  final _manifest = TextEditingController(text: kUpdateManifestUrl);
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
        final key =
            await store.read(TrackerSecretKeys.acoustidUserKey) ??
            await store.read('acoustid.key');
        final settings = ref.read(appSettingsProvider);
        if (!mounted) return;
        _acoustidKey.text = (key != null && key.trim().isNotEmpty)
            ? key
            : settings.acoustidKey;
        _sleepFade.text = '${settings.sleepFadeSeconds}';
        _trackerRules.text = settings.scrobbleRulesJson;
        await _reloadTrackerFields();
        await ref.read(trackerControllerProvider.notifier).refreshStatus();
      } catch (error) {
        debugPrint(
          'OmniMusic: settings initial load failed (${error.runtimeType})',
        );
      }
    });
  }

  Future<void> _reloadTrackerFields() async {
    final store = ref.read(secretStoreProvider);
    final lastfmKey = await store.read(TrackerSecretKeys.lastfmApiKey);
    final lastfmSecret = await store.read(TrackerSecretKeys.lastfmApiSecret);
    final lastfmUser = await store.read(TrackerSecretKeys.lastfmUsername);
    final lbToken = await store.read(TrackerSecretKeys.listenbrainzToken);
    final acoustidKey =
        await store.read(TrackerSecretKeys.acoustidUserKey) ??
        await store.read('acoustid.key');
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
    if (acoustidKey != null && acoustidKey.trim().isNotEmpty) {
      _acoustidKey.text = acoustidKey;
    }
  }

  Future<void> _openTrackerWizard() async {
    await showTrackerWizard(context);
    if (!mounted) return;
    await _reloadTrackerFields();
    if (!mounted) return;
    await ref.read(trackerControllerProvider.notifier).refreshStatus();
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
    } catch (error) {
      debugPrint('OmniMusic: backup utf8 decode failed (${error.runtimeType})');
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

  /// Copies the active theme (or the user's custom preset) to the clipboard as JSON.
  Future<void> _exportThemePreset() async {
    final settings = ref.read(appSettingsProvider);
    final theme = Theme.of(context);
    final preset =
        tryDecodeThemePreset(settings.customThemePreset) ??
        ThemePreset.fromColorScheme(
          name: 'Тема OmniMusic',
          scheme: theme.colorScheme,
          background: theme.scaffoldBackgroundColor,
          amoled: settings.themeMode == 'amoled',
          author: 'OmniMusic',
        );
    final String encoded;
    try {
      encoded = encodeThemePreset(preset);
    } on ThemePresetException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Экспорт темы: ${error.message}')));
      return;
    }
    await Clipboard.setData(ClipboardData(text: encoded));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('JSON темы скопирован в буфер обмена')),
    );
  }

  /// Pastes and validates a theme preset JSON; invalid input keeps the dialog open
  /// with an inline error message.
  Future<void> _importThemePreset() async {
    final preset = await showDialog<ThemePreset>(
      context: context,
      builder: (_) => const _ThemeImportDialog(),
    );
    if (preset == null || !mounted) return;
    await ref
        .read(appSettingsProvider.notifier)
        .setCustomThemePreset(encodeThemePreset(preset));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Тема «${preset.name}» применена')));
  }

  Future<void> _resetThemePreset() async {
    await ref.read(appSettingsProvider.notifier).clearCustomThemePreset();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Пользовательская тема сброшена')),
    );
  }

  /// Clears the persisted flag and reopens the coach tour on the shell.
  Future<void> _restartOnboarding() async {
    await restartOnboardingTour(ref);
    if (!mounted) return;
    final router = GoRouter.maybeOf(context);
    if (router != null && router.canPop()) {
      router.pop();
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
      if (result.verified) {
        await _installDownloaded(result);
      }
    }, 'Обновление скачано');
  }

  Future<void> _installDownloaded([rust.UpdateDownload? package]) async {
    final download = package ?? _download;
    if (download == null || !download.verified) return;
    final status = await installUpdatePackage(ref, download);
    if (!mounted) return;
    switch (status) {
      case 'permission_required':
        setState(
          () => _info =
              'Разрешите установку обновлений для OmniMusic в настройках Android — '
              'после возврата установка продолжится автоматически.',
        );
      case 'started':
        setState(
          () => _info = 'Открыт системный установщик. Подтвердите обновление.',
        );
      case 'windows_restarting':
        setState(
          () => _info = 'Обновление установлено. Приложение закроется и перезапустится с новой версией…',
        );
      case 'unsupported':
        setState(
          () => _error =
              'Платформа не поддерживает автоматическую установку обновлений',
        );
      default:
        if (status.startsWith('error:')) {
          setState(() => _error = status);
        }
    }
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
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final side = math.max(OmniSpace.lg, (constraints.maxWidth - 840) / 2);
          return ListView(
            key: const PageStorageKey('settings-scroll'),
            scrollCacheExtent: const ScrollCacheExtent.pixels(900),
            padding: EdgeInsets.fromLTRB(
              side,
              OmniSpace.sm,
              side,
              OmniSpace.huge,
            ),
            children: [
              _SettingsHero(
                version: bridge.coreVersion(),
                platformLabel: Platform.operatingSystem,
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
              const _SectionLabel('Расширения'),
              _GlassCard(
                title: 'Расширения',
                subtitle:
                    'Плагины (JS sandbox с проверкой подписи), Cast/DLNA, '
                    'Discord Rich Presence и MPD-сервер.',
                icon: Icons.extension_rounded,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    key: const ValueKey('settings-extensions'),
                    onPressed: () => context.push('/extensions'),
                    icon: const Icon(Icons.extension_rounded, size: 18),
                    label: const Text('Открыть расширения'),
                  ),
                ),
              ),
              const _SectionLabel('Обновления'),
              _GlassCard(
                title: 'Обновление приложения',
                subtitle:
                    'Версия ядра: ${bridge.coreVersion()} · ${Platform.operatingSystem}. '
                    'Обновления загружаются из GitHub Releases с проверкой SHA-256.',
                icon: Icons.system_update_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const ValueKey('settings-update-repo'),
                      controller: _repo,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'GitHub repo owner/name',
                        prefixIcon: Icon(Icons.code_rounded, size: 18),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    TextField(
                      key: const ValueKey('settings-update-manifest'),
                      controller: _manifest,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'Прямой URL latest.json (опционально)',
                        prefixIcon: Icon(Icons.link_rounded, size: 18),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.md),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      children: [
                        _GradientButton(
                          key: const ValueKey('settings-update-check'),
                          onPressed: _busy ? null : _checkUpdate,
                          icon: Icons.system_update_rounded,
                          label: 'Проверить обновление',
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
                      const SizedBox(height: OmniSpace.md),
                      _InfoBox(
                        icon: check.updateAvailable
                            ? Icons.new_releases_rounded
                            : Icons.verified_rounded,
                        color: check.updateAvailable
                            ? scheme.primary
                            : scheme.secondary,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              check.updateAvailable
                                  ? 'Доступна версия ${check.latest?.version} (${check.latest?.tag})'
                                  : 'Обновлений нет · ${check.detail}',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (check.latest?.changelog.isNotEmpty == true)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  check.latest!.changelog,
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (_download != null) ...[
                      const SizedBox(height: OmniSpace.sm),
                      Text(
                        'Файл: ${_download!.path} · ${_download!.bytes} байт · '
                        'SHA-256 ${_download!.verified ? 'подтверждён' : 'НЕ СОВПАЛ'}: ${_download!.sha256}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: OmniSpace.sm),
                      FilledButton.icon(
                        key: const ValueKey('settings-update-install'),
                        onPressed: _busy || !_download!.verified
                            ? null
                            : _installDownloaded,
                        icon: const Icon(
                          Icons.install_mobile_rounded,
                          size: 18,
                        ),
                        label: const Text('Установить обновление'),
                      ),
                    ],
                  ],
                ),
              ),
              const _SectionLabel('Здоровье сервисов'),
              _GlassCard(
                title: 'Здоровье сервисов',
                subtitle: 'Параллельная проверка Deezer, iTunes, LRCLIB, Radio Browser DNS SRV, InnerTube/YTM и состояния VPN.',
                icon: Icons.health_and_safety_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _GradientButton(
                      key: const ValueKey('settings-health-check'),
                      onPressed: _busy ? null : _healthCheck,
                      icon: Icons.health_and_safety_rounded,
                      label: 'Проверить все сервисы',
                    ),
                    if (_health != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      for (final item in _health!.items) _HealthRow(item: item),
                      if (_health!.exportedLog.isNotEmpty) ...[
                        const SizedBox(height: OmniSpace.sm),
                        _CodePanel(
                          child: SelectableText(
                            _health!.exportedLog,
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 10.5,
                              height: 1.4,
                            ),
                            maxLines: 8,
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              const _SectionLabel('Эндпоинты'),
              _GlassCard(
                title: 'Эндпоинты (hot reload)',
                subtitle: 'config/endpoints_override.json в Rust-ядре, обновление с URL и перезагрузка из файла без перезапуска.',
                icon: Icons.hub_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const ValueKey('settings-endpoints-url'),
                      controller: _endpointsUrl,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'URL обновления (пусто = встроенный)',
                        prefixIcon: Icon(Icons.cloud_outlined, size: 18),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    TextField(
                      key: const ValueKey('settings-endpoints-path'),
                      controller: _endpointsPath,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'Локальный путь override',
                        prefixIcon: Icon(Icons.folder_outlined, size: 18),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.md),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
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
                      const SizedBox(height: OmniSpace.sm),
                      Text(
                        'Сохранено: ${_endpointsUpdate!.savedPath} · schema v${_endpointsUpdate!.schemaVersion} · '
                        '${_endpointsUpdate!.bytes} байт · ${_endpointsUpdate!.updatedAt}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: OmniSpace.sm),
                    Theme(
                      data: Theme.of(context)
                          .copyWith(dividerColor: Colors.transparent),
                      child: ExpansionTile(
                        key: const PageStorageKey(
                          'settings-endpoints-expansion',
                        ),
                        tilePadding: EdgeInsets.zero,
                        shape: const Border(),
                        collapsedShape: const Border(),
                        title: const Text(
                          'Текущая конфигурация эндпоинтов (JSON)',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        children: [
                          _CodePanel(
                            child: SelectableText(
                              bridge.endpointsCurrentJson(),
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 10.5,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const _SectionLabel('Оформление'),
              Consumer(
                builder: (context, ref, _) {
                  final settings = ref.watch(appSettingsProvider);
                  final controller = ref.read(appSettingsProvider.notifier);
                  final activeThemePreset = tryDecodeThemePreset(
                    settings.customThemePreset,
                  );
                  return _GlassCard(
                    title: 'Оформление',
                    subtitle:
                        'Тема AMOLED/Dark/Light/System и акцентный цвет Material 3. '
                        'AMOLED использует #000000 фон и #0B0F17 поверхности.',
                    icon: Icons.palette_rounded,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const _FieldLabel('Тема'),
                        Wrap(
                          spacing: OmniSpace.sm,
                          runSpacing: OmniSpace.xs,
                          children: [
                            for (final entry in const [
                              ('amoled', 'AMOLED', Icons.contrast_rounded),
                              ('dark', 'Тёмная', Icons.dark_mode_rounded),
                              ('light', 'Светлая', Icons.light_mode_rounded),
                              ('system', 'Системная', Icons.settings_rounded),
                            ])
                              ChoiceChip(
                                key: ValueKey('settings-theme-${entry.$1}'),
                                showCheckmark: false,
                                avatar: Icon(entry.$3, size: 16),
                                label: Text(entry.$2),
                                selected: settings.themeMode == entry.$1,
                                onSelected: (_) =>
                                    controller.setThemeMode(entry.$1),
                              ),
                          ],
                        ),
                        const SizedBox(height: OmniSpace.md),
                        const _FieldLabel('Акцентный цвет'),
                        Wrap(
                          spacing: OmniSpace.sm,
                          runSpacing: OmniSpace.xs,
                          children: [
                            for (final entry in const [
                              ('violet', 'Фиолетовый', Color(0xFF7C5CFF)),
                              ('cyan', 'Голубой', Color(0xFF22C7E8)),
                              ('amber', 'Янтарный', Color(0xFFFFB020)),
                              ('rose', 'Розовый', Color(0xFFFF5C8A)),
                              ('emerald', 'Изумрудный', Color(0xFF10B981)),
                            ])
                              ChoiceChip(
                                key: ValueKey('settings-accent-${entry.$1}'),
                                showCheckmark: false,
                                avatar: Container(
                                  width: 12,
                                  height: 12,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    gradient: LinearGradient(
                                      colors: [
                                        entry.$3,
                                        Color.lerp(
                                          entry.$3,
                                          Colors.white,
                                          0.35,
                                        )!,
                                      ],
                                    ),
                                  ),
                                ),
                                label: Text(entry.$2),
                                selected: settings.accentPreset == entry.$1,
                                onSelected: (_) =>
                                    controller.setAccentPreset(entry.$1),
                              ),
                          ],
                        ),
                        const SizedBox(height: OmniSpace.md),
                        const _FieldLabel('Интерфейс'),
                        Wrap(
                          spacing: OmniSpace.sm,
                          runSpacing: OmniSpace.xs,
                          children: [
                            FilterChip(
                              key: const ValueKey('settings-palette-artwork'),
                              avatar: const Icon(
                                Icons.auto_awesome_rounded,
                                size: 16,
                              ),
                              label: const Text('Палитра из обложки'),
                              selected: settings.paletteFromArtwork,
                              onSelected: (value) =>
                                  controller.setPaletteFromArtwork(value),
                            ),
                            FilterChip(
                              key: const ValueKey('settings-compact-density'),
                              avatar: const Icon(
                                Icons.view_compact_rounded,
                                size: 16,
                              ),
                              label: const Text('Компактная плотность'),
                              selected: settings.compactDensity,
                              onSelected: (value) =>
                                  controller.setCompactDensity(value),
                            ),
                            FilterChip(
                              key: const ValueKey('settings-animations'),
                              avatar: const Icon(
                                Icons.animation_rounded,
                                size: 16,
                              ),
                              label: const Text('Анимации'),
                              selected: settings.animationsEnabled,
                              onSelected: (value) =>
                                  controller.setAnimationsEnabled(value),
                            ),
                            FilterChip(
                              key: const ValueKey('settings-canvas-art'),
                              avatar: const Icon(
                                Icons.auto_awesome_rounded,
                                size: 16,
                              ),
                              label: const Text('Canvas-арт фон'),
                              selected: settings.canvasArt,
                              onSelected: (value) =>
                                  controller.setCanvasArt(value),
                            ),
                            FilterChip(
                              key: const ValueKey('settings-compact-desktop'),
                              avatar: const Icon(
                                Icons.grid_view_rounded,
                                size: 16,
                              ),
                              label: const Text('Плотный desktop-режим'),
                              selected: settings.compactDesktop,
                              onSelected: (value) =>
                                  controller.setCompactDesktop(value),
                            ),
                          ],
                        ),
                        const SizedBox(height: OmniSpace.md),
                        const _FieldLabel('Фон плеера'),
                        Wrap(
                          spacing: OmniSpace.sm,
                          runSpacing: OmniSpace.xs,
                          children: [
                            for (final style in const [
                              ('gradient', 'Фон плеера: градиент'),
                              ('plain', 'Фон плеера: простой'),
                            ])
                              ChoiceChip(
                                key: ValueKey('settings-player-bg-${style.$1}'),
                                showCheckmark: false,
                                label: Text(style.$2),
                                selected: settings.playerBackground == style.$1,
                                onSelected: (_) =>
                                    controller.setPlayerBackground(style.$1),
                              ),
                          ],
                        ),
                        const SizedBox(height: OmniSpace.md),
                        const _FieldLabel('Пресеты темы'),
                        Text(
                          activeThemePreset != null
                              ? 'Активный пресет: ${activeThemePreset.name}'
                              : 'Пользовательский пресет не выбран — используется встроенная тема',
                          key: const ValueKey('settings-theme-preset-status'),
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: OmniSpace.xs),
                        Wrap(
                          spacing: OmniSpace.sm,
                          runSpacing: OmniSpace.xs,
                          children: [
                            OutlinedButton.icon(
                              key: const ValueKey('settings-theme-export'),
                              onPressed: _busy ? null : _exportThemePreset,
                              icon: const Icon(
                                Icons.ios_share_rounded,
                                size: 18,
                              ),
                              label: const Text('Экспорт темы'),
                            ),
                            OutlinedButton.icon(
                              key: const ValueKey('settings-theme-import'),
                              onPressed: _busy ? null : _importThemePreset,
                              icon: const Icon(
                                Icons.download_rounded,
                                size: 18,
                              ),
                              label: const Text('Импорт темы'),
                            ),
                            OutlinedButton.icon(
                              key: const ValueKey('settings-theme-reset'),
                              onPressed: settings.customThemePreset.isEmpty
                                  ? null
                                  : _resetThemePreset,
                              icon: const Icon(Icons.restore_rounded, size: 18),
                              label: const Text('Сбросить тему'),
                            ),
                          ],
                        ),
                        const SizedBox(height: OmniSpace.md),
                        const _FieldLabel('Обучение'),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            key: const ValueKey('settings-onboarding-restart'),
                            onPressed: _restartOnboarding,
                            icon: const Icon(Icons.school_outlined, size: 18),
                            label: const Text('Пройти обучение ещё раз'),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
              const _SectionLabel('Режимы и интеграции'),
              Consumer(
                builder: (context, ref, _) {
                  final settings = ref.watch(appSettingsProvider);
                  final settingsController = ref.read(
                    appSettingsProvider.notifier,
                  );
                  return _GlassCard(
                    title: 'Режимы и системные интеграции',
                    subtitle:
                        'Eco/Travel снижают фоновые обновления, Ducking/Smart Pause управляют реакцией на звонки и уведомления, '
                        'Pocket Lock и кнопки громкости работают на Android. '
                        'Трей, глобальные медиа-клавиши и click-through HUD доступны в Windows-приложении.',
                    icon: Icons.tune_rounded,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _SettingsSwitch(
                          key: const ValueKey('settings-eco-mode'),
                          icon: Icons.eco_rounded,
                          title: 'Eco Mode',
                          subtitle: 'Реже обновления, меньше фоновых запросов',
                          value: settings.ecoMode,
                          onChanged: settingsController.setEcoMode,
                        ),
                        _SettingsSwitch(
                          key: const ValueKey('settings-travel-mode'),
                          icon: Icons.explore_rounded,
                          title: 'Travel Mode',
                          subtitle: 'Экономия трафика и батареи в поездке',
                          value: settings.travelMode,
                          onChanged: settingsController.setTravelMode,
                        ),
                        _SettingsSwitch(
                          key: const ValueKey('settings-ducking'),
                          icon: Icons.volume_down_rounded,
                          title: 'Audio Ducking',
                          subtitle: 'Приглушать музыку при уведомлениях',
                          value: settings.duckingEnabled,
                          onChanged: settingsController.setDucking,
                        ),
                        _SettingsSwitch(
                          key: const ValueKey('settings-smart-pause'),
                          icon: Icons.pause_circle_outline_rounded,
                          title: 'Smart Pause',
                          subtitle: 'Пауза при звонке/другом приложении и resume после',
                          value: settings.smartPauseEnabled,
                          onChanged: settingsController.setSmartPause,
                        ),
                        _SettingsSwitch(
                          key: const ValueKey('settings-pocket-lock'),
                          icon: Icons.screen_lock_portrait_rounded,
                          title: 'Pocket Lock',
                          subtitle: 'Блокировка нажатий датчиком приближения',
                          value: settings.pocketLockEnabled,
                          onChanged: settingsController.setPocketLock,
                        ),
                        _SettingsSwitch(
                          key: const ValueKey('settings-car-mode'),
                          icon: Icons.directions_car_filled_rounded,
                          title: 'Car Mode',
                          subtitle: 'Крупные кнопки и упрощённый экран',
                          value: settings.carMode,
                          onChanged: settingsController.setCarMode,
                        ),
                        _SettingsSwitch(
                          key: const ValueKey('settings-volume-keys'),
                          icon: Icons.volume_up_rounded,
                          title: 'Кнопки громкости как медиа-клавиши',
                          subtitle: 'При выключенном экране: громкость+ = следующий, − = предыдущий',
                          value: settings.volumeKeysMedia,
                          onChanged: settingsController.setVolumeKeysMedia,
                        ),
                        _SettingsSwitch(
                          key: const ValueKey('settings-close-to-tray'),
                          icon: Icons.minimize_rounded,
                          title: 'Сворачивать в трей при закрытии',
                          subtitle:
                              'Windows: крестик скрывает окно в системный трей; '
                              'выход — через меню трея',
                          value: settings.closeToTray,
                          onChanged: (enabled) {
                            unawaited(
                              settingsController.setCloseToTray(enabled),
                            );
                            final platform = ref.read(platformServicesProvider);
                            // The tray icon exists exactly while close-to-tray
                            // is enabled so the window can always be restored.
                            unawaited(platform.setCloseToTray(enabled));
                            unawaited(platform.setTrayEnabled(enabled));
                          },
                        ),
                        _SettingsSwitch(
                          key: const ValueKey('settings-global-media-keys'),
                          icon: Icons.headphones_rounded,
                          title: 'Глобальные медиа-клавиши (в фоне)',
                          subtitle:
                              'Windows: Play/Pause, следующий, предыдущий и стоп '
                              'работают, даже когда окно свёрнуто',
                          value: settings.globalMediaKeys,
                          onChanged: (enabled) {
                            unawaited(
                              settingsController.setGlobalMediaKeys(enabled),
                            );
                            unawaited(
                              ref
                                  .read(platformServicesProvider)
                                  .setGlobalMediaKeys(enabled),
                            );
                          },
                        ),
                        _SettingsSwitch(
                          key: const ValueKey('settings-hud-click-through'),
                          icon: Icons.touch_app_rounded,
                          title: 'HUD: пропускать клики (click-through)',
                          subtitle:
                              'Windows: клики проходят сквозь Mini-HUD '
                              'к окнам под ним',
                          value: settings.hudClickThrough,
                          onChanged: (enabled) {
                            unawaited(
                              settingsController.setHudClickThrough(enabled),
                            );
                            unawaited(
                              ref
                                  .read(platformServicesProvider)
                                  .setHudClickThrough(enabled),
                            );
                          },
                        ),
                        const _CardDivider(),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Затухание Sleep Timer, сек: ',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 76,
                              child: TextField(
                                key: const ValueKey('settings-sleep-fade'),
                                controller: _sleepFade,
                                keyboardType: TextInputType.number,
                                textAlign: TextAlign.center,
                                decoration: const InputDecoration(
                                  isDense: true,
                                ),
                                onSubmitted: (v) => settingsController
                                    .setSleepFade(int.tryParse(v) ?? 10),
                              ),
                            ),
                            const SizedBox(width: OmniSpace.sm),
                            OutlinedButton(
                              key: const ValueKey('settings-sleep-fade-save'),
                              onPressed: () => settingsController.setSleepFade(
                                int.tryParse(_sleepFade.text.trim()) ?? 10,
                              ),
                              child: const Text('OK'),
                            ),
                          ],
                        ),
                        const SizedBox(height: OmniSpace.md),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: OmniSpace.md,
                          ),
                          decoration: BoxDecoration(
                            color: _fieldFill(context),
                            borderRadius: BorderRadius.circular(OmniRadii.md),
                            border: Border.all(color: _cardBorder(context)),
                          ),
                          child: DropdownButton<String>(
                            key: const ValueKey('settings-visualizer'),
                            isExpanded: true,
                            underline: const SizedBox.shrink(),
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
                        ),
                        const SizedBox(height: OmniSpace.md),
                        Text(
                          bridge.ffmpegAvailable()
                              ? 'ffmpeg: найден (${bridge.ffmpegPath() ?? 'PATH'})'
                              : 'ffmpeg: не найден — FLAC→Opus и анализ не-WAV файлов недоступны. Установите ffmpeg и добавьте его в PATH.',
                          key: const ValueKey('settings-ffmpeg-status'),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: OmniSpace.md),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                key: const ValueKey('settings-acoustid-key'),
                                controller: _acoustidKey,
                                obscureText: true,
                                decoration: const InputDecoration(
                                  isDense: true,
                                  prefixIcon: Icon(
                                    Icons.fingerprint_rounded,
                                    size: 18,
                                  ),
                                  labelText: 'AcoustID application key (публичный ключ встроен)',
                                ),
                              ),
                            ),
                            const SizedBox(width: OmniSpace.sm),
                            OutlinedButton(
                              key: const ValueKey('settings-acoustid-save'),
                              onPressed: () => _run(
                                () async {
                                  final store = ref.read(secretStoreProvider);
                                  final key = _acoustidKey.text.trim();
                                  if (key.isEmpty) {
                                    await store.delete('acoustid.key');
                                    await store.delete(
                                      TrackerSecretKeys.acoustidUserKey,
                                    );
                                  } else {
                                    await store.write('acoustid.key', key);
                                    await store.write(
                                      TrackerSecretKeys.acoustidUserKey,
                                      key,
                                    );
                                  }
                                  await settingsController.update(
                                    settings.copyWith(acoustidKey: key),
                                  );
                                },
                                'AcoustID key сохранён в защищённом хранилище',
                              ),
                              child: const Text('Сохранить'),
                            ),
                          ],
                        ),
                        const SizedBox(height: OmniSpace.sm),
                        Text(
                          'Платформа: ${Platform.operatingSystem} · Car Mode включается вручную (или системным Car UI Mode).',
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        if (Platform.isWindows)
                          Padding(
                            padding: const EdgeInsets.only(top: OmniSpace.xs),
                            child: TextButton.icon(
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
                          ),
                      ],
                    ),
                  );
                },
              ),
              const _SectionLabel('Данные и резервная копия'),
              _GlassCard(
                title: 'Данные и резервная копия',
                subtitle:
                    'Полная копия базы: медиатека, плейлисты, история, настройки и кэш текстов '
                    'в одном JSON-файле. Секреты из защищённого хранилища в копию не попадают.',
                icon: Icons.backup_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      children: [
                        _GradientButton(
                          key: const ValueKey('settings-backup-export'),
                          onPressed: _busy ? null : _exportBackup,
                          icon: Icons.backup_rounded,
                          label: 'Экспортировать резервную копию',
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('settings-backup-restore'),
                          onPressed: _busy ? null : _restoreBackup,
                          icon: const Icon(Icons.restore_rounded, size: 18),
                          label: const Text('Восстановить из копии'),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.md),
                    Text(
                      'Пароль шифрует файл (Argon2id + AES-GCM). Восстановление '
                      'применяется после перезапуска, текущая база сначала '
                      'сохраняется в папку backups.',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.4,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const _SectionLabel('Скробблинг'),
              Consumer(
                builder: (context, ref, _) {
                  final settings = ref.watch(appSettingsProvider);
                  final tracker = ref.watch(trackerControllerProvider);
                  final controller = ref.read(
                    trackerControllerProvider.notifier,
                  );
                  return _GlassCard(
                    title: 'Скробблинг: Last.fm и ListenBrainz',
                    subtitle:
                        'История отправляется после 50% трека (или 4 минут для неизвестной длины), '
                        'ошибки сети попадают в офлайн-очередь. API-ключи, session key и токены '
                        'хранятся только в защищённом хранилище.',
                    icon: Icons.scatter_plot_rounded,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _SettingsSwitch(
                          key: const ValueKey('settings-scrobble-enabled'),
                          icon: Icons.podcasts_rounded,
                          title: 'Скробблинг включён',
                          value: settings.scrobbleEnabled,
                          onChanged: controller.setScrobbleEnabled,
                        ),
                        const SizedBox(height: OmniSpace.xs),
                        _GradientButton(
                          key: const ValueKey('settings-tracker-wizard'),
                          onPressed: tracker.busy ? null : _openTrackerWizard,
                          icon: Icons.auto_fix_high_rounded,
                          label: 'Мастер подключения',
                        ),
                        const SizedBox(height: OmniSpace.xs),
                        Text(
                          'Пошаговое подключение Last.fm (вход через браузер), '
                          'ListenBrainz (токен) и AcoustID (user key).',
                          key: const ValueKey('settings-tracker-wizard-note'),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        if (tracker.error != null)
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: OmniSpace.sm,
                            ),
                            child: _Banner(
                              text: tracker.error!,
                              color: scheme.error,
                              icon: Icons.error_outline_rounded,
                            ),
                          ),
                        if (tracker.info != null)
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: OmniSpace.sm,
                            ),
                            child: _Banner(
                              text: tracker.info!,
                              color: scheme.primary,
                              icon: Icons.check_circle_outline_rounded,
                            ),
                          ),
                        _TrackerStatusPill(
                          icon: Icons.music_note_rounded,
                          label:
                              'Last.fm${tracker.lastfmConfigured ? ' · подключён: ${tracker.lastfmUsername}' : ' · не настроен'}',
                          connected: tracker.lastfmConfigured,
                        ),
                        const SizedBox(height: OmniSpace.xs),
                        _SettingsSwitch(
                          key: const ValueKey('settings-lastfm-enabled'),
                          icon: Icons.cloud_upload_outlined,
                          title: 'Отправлять в Last.fm',
                          value: settings.lastfmEnabled,
                          onChanged: controller.setLastfmEnabled,
                        ),
                        const SizedBox(height: OmniSpace.sm),
                        TextField(
                          key: const ValueKey('settings-lastfm-key'),
                          controller: _lastfmKey,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Last.fm API key',
                          ),
                        ),
                        const SizedBox(height: OmniSpace.sm),
                        TextField(
                          key: const ValueKey('settings-lastfm-secret'),
                          controller: _lastfmSecret,
                          obscureText: true,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Last.fm shared secret',
                          ),
                        ),
                        const SizedBox(height: OmniSpace.xs),
                        const Text(
                          'Публичный API key/secret приложения уже встроены — '
                          'достаточно ввести логин и пароль. Поля можно изменить '
                          'для переопределения.',
                          key: ValueKey('settings-lastfm-public-note'),
                          style: TextStyle(fontSize: 11),
                        ),
                        const SizedBox(height: OmniSpace.sm),
                        TextField(
                          key: const ValueKey('settings-lastfm-user'),
                          controller: _lastfmUser,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Last.fm логин',
                          ),
                        ),
                        const SizedBox(height: OmniSpace.sm),
                        TextField(
                          key: const ValueKey('settings-lastfm-password'),
                          controller: _lastfmPassword,
                          obscureText: true,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Last.fm пароль (только для получения session key)',
                          ),
                        ),
                        const SizedBox(height: OmniSpace.md),
                        Wrap(
                          spacing: OmniSpace.sm,
                          runSpacing: OmniSpace.xs,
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
                        const _CardDivider(),
                        _TrackerStatusPill(
                          icon: Icons.timeline_rounded,
                          label:
                              'ListenBrainz${tracker.listenbrainzConfigured ? ' · подключён: ${tracker.listenbrainzUsername}' : ' · не настроен'}',
                          connected: tracker.listenbrainzConfigured,
                        ),
                        const SizedBox(height: OmniSpace.xs),
                        _SettingsSwitch(
                          key: const ValueKey('settings-listenbrainz-enabled'),
                          icon: Icons.cloud_upload_outlined,
                          title: 'Отправлять в ListenBrainz',
                          value: settings.listenbrainzEnabled,
                          onChanged: controller.setListenbrainzEnabled,
                        ),
                        const SizedBox(height: OmniSpace.sm),
                        TextField(
                          key: const ValueKey('settings-listenbrainz-token'),
                          controller: _listenbrainzToken,
                          obscureText: true,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'ListenBrainz user token',
                          ),
                        ),
                        const SizedBox(height: OmniSpace.md),
                        Wrap(
                          spacing: OmniSpace.sm,
                          runSpacing: OmniSpace.xs,
                          children: [
                            FilledButton(
                              key: const ValueKey(
                                'settings-listenbrainz-connect',
                              ),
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
                        const _CardDivider(),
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
                        const SizedBox(height: OmniSpace.sm),
                        Wrap(
                          spacing: OmniSpace.sm,
                          runSpacing: OmniSpace.xs,
                          children: [
                            OutlinedButton(
                              key: const ValueKey(
                                'settings-scrobble-rules-save',
                              ),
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
                        const _CardDivider(),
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
              const _SectionLabel('Источники'),
              const SourcesSettingsSection(),
              const _SectionLabel('Безопасность'),
              _GlassCard(
                title: 'Учётные данные',
                subtitle:
                    'Пароли синхронизации, OpenSubsonic и подписки VPN хранятся только в flutter_secure_storage '
                    '(Android Keystore / Windows Credential Manager) и никогда не пишутся в SQLite и логи.',
                icon: Icons.lock_rounded,
                child: Text(
                  'Секреты вводятся на экранах «Синхронизация», «Поиск → OpenSubsonic» и «VPN и узлы».',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Modal dialog that pastes and strictly validates a [ThemePreset] JSON payload.
///
/// It owns its [TextEditingController] so the controller outlives the dialog
/// exit animation (disposing it right after `showDialog` resolves crashed rebuilds).
class _ThemeImportDialog extends StatefulWidget {
  const _ThemeImportDialog();

  @override
  State<_ThemeImportDialog> createState() => _ThemeImportDialogState();
}

class _ThemeImportDialogState extends State<_ThemeImportDialog> {
  final _input = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _apply() {
    try {
      final preset = decodeThemePreset(_input.text);
      Navigator.of(context).pop(preset);
    } on ThemePresetException catch (error) {
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Импорт темы'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Вставьте JSON темы OmniMusic, экспортированный на этом или другом устройстве.',
                style: TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('settings-theme-import-field'),
                controller: _input,
                minLines: 4,
                maxLines: 8,
                style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '{"format":"omnimusic-theme", ...}',
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    key: const ValueKey('settings-theme-import-error'),
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('settings-theme-import-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const ValueKey('settings-theme-import-apply'),
          onPressed: _apply,
          child: const Text('Применить'),
        ),
      ],
    );
  }
}

bool _isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

Color _cardBorder(BuildContext context) {
  final dark = _isDark(context);
  return dark
      ? Colors.white.withValues(alpha: 0.08)
      : Colors.black.withValues(alpha: 0.08);
}

Color _fieldFill(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return _isDark(context)
      ? Colors.white.withValues(alpha: 0.04)
      : scheme.surfaceContainerLow;
}

class _SettingsHero extends StatelessWidget {
  const _SettingsHero({required this.version, required this.platformLabel});

  final String version;
  final String platformLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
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
              isDark ? 0.42 : 0.26,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              const Color(0xFF1D2B4D),
              isDark ? 0.50 : 0.16,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.secondary,
              isDark ? 0.30 : 0.18,
            )!,
          ],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -28,
            top: -40,
            child: IgnorePointer(
              child: Container(
                width: 150,
                height: 150,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
              ),
            ),
          ),
          Positioned(
            right: 14,
            bottom: -18,
            child: IgnorePointer(
              child: Icon(
                Icons.settings_rounded,
                size: 112,
                color: Colors.white.withValues(alpha: 0.08),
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
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                      child: const Icon(
                        Icons.settings_rounded,
                        size: 22,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    Expanded(
                      child: Text(
                        'Настройки',
                        style: TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.6,
                          height: 1.1,
                          color: foreground,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.sm),
                Text(
                  'Оформление, звук, источники, синхронизация и безопасность',
                  style: TextStyle(
                    fontSize: 13,
                    color: foreground.withValues(alpha: 0.78),
                  ),
                ),
                const SizedBox(height: OmniSpace.md),
                Wrap(
                  spacing: OmniSpace.xs,
                  runSpacing: OmniSpace.xs,
                  children: [
                    _HeroPill(
                      icon: Icons.memory_rounded,
                      label: 'Ядро $version',
                    ),
                    _HeroPill(
                      icon: Icons.computer_rounded,
                      label: platformLabel,
                    ),
                    const _HeroPill(
                      icon: Icons.shield_outlined,
                      label: 'Секреты в защищённом хранилище',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroPill extends StatelessWidget {
  const _HeroPill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: OmniSpace.md,
        vertical: OmniSpace.xs,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        color: foreground.withValues(alpha: 0.14),
        border: Border.all(color: foreground.withValues(alpha: 0.10)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: foreground),
          const SizedBox(width: OmniSpace.xs),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        OmniSpace.xs,
        OmniSpace.xxl,
        OmniSpace.xs,
        OmniSpace.sm,
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 12,
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: OmniSpace.sm),
          Text(
            text.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _GlassCard extends StatelessWidget {
  const _GlassCard({
    required this.title,
    this.subtitle,
    this.icon,
    required this.child,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.xl),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: isDark ? 0.075 : 0.82),
            Colors.white.withValues(alpha: isDark ? 0.045 : 0.66),
          ],
        ),
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        border: Border.all(color: _cardBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (icon != null) ...[
                _IconBadge(icon: icon!),
                const SizedBox(width: OmniSpace.md),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        height: 1.25,
                        color: scheme.onSurface,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: OmniSpace.xs),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.4,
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

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.xs),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _IconBadge extends StatelessWidget {
  const _IconBadge({required this.icon, this.size = 44});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.md + 2),
        color: scheme.primary.withValues(alpha: 0.16),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.18)),
      ),
      child: Icon(icon, size: size * 0.48, color: scheme.primary),
    );
  }
}

class _SettingsSwitch extends StatelessWidget {
  const _SettingsSwitch({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SwitchListTile(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(OmniRadii.lg),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: OmniSpace.xxs),
      minTileHeight: 64,
      secondary: _IconBadge(icon: icon, size: 42),
      title: Text(
        title,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.3,
                color: scheme.onSurfaceVariant,
              ),
            ),
      value: value,
      onChanged: onChanged,
    );
  }
}

class _TrackerStatusPill extends StatelessWidget {
  const _TrackerStatusPill({
    required this.icon,
    required this.label,
    required this.connected,
  });

  final IconData icon;
  final String label;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tint = connected ? scheme.secondary : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: OmniSpace.md,
        vertical: OmniSpace.xs,
      ),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        border: Border.all(color: tint.withValues(alpha: 0.24)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: tint),
          const SizedBox(width: OmniSpace.xs),
          Flexible(
            child: Text(
              label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

class _HealthRow extends StatelessWidget {
  const _HealthRow({required this.item});

  final rust.HealthItem item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = _isDark(context);
    final ok = item.state == rust.HealthState.ok;
    final degraded = item.state == rust.HealthState.degraded;
    final color = ok
        ? (dark ? const Color(0xFF3DDC97) : const Color(0xFF0E9F6E))
        : degraded
        ? const Color(0xFFFFB020)
        : scheme.error;
    final icon = ok
        ? Icons.check_circle_rounded
        : degraded
        ? Icons.warning_amber_rounded
        : Icons.error_rounded;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: OmniSpace.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color.withValues(alpha: 0.14),
            ),
            child: Icon(icon, size: 17, color: color),
          ),
          const SizedBox(width: OmniSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${item.service} · ${item.latencyMs == null ? '—' : '${item.latencyMs} мс'}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '${item.state.name} · ${item.route} · ${item.detail}',
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.3,
                    color: scheme.onSurfaceVariant,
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

class _CodePanel extends StatelessWidget {
  const _CodePanel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: _isDark(context)
            ? Colors.black.withValues(alpha: 0.35)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: _cardBorder(context)),
      ),
      child: child,
    );
  }
}

class _InfoBox extends StatelessWidget {
  const _InfoBox({
    required this.icon,
    required this.color,
    required this.child,
  });

  final IconData icon;
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _CardDivider extends StatelessWidget {
  const _CardDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1,
      margin: const EdgeInsets.symmetric(vertical: OmniSpace.md),
      color: _cardBorder(context),
    );
  }
}

class _GradientButton extends StatelessWidget {
  const _GradientButton({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.label,
  });

  final VoidCallback? onPressed;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final ink = enabled
        ? scheme.onPrimary
        : scheme.onSurface.withValues(alpha: 0.38);
    final gradient = enabled
        ? LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [scheme.primary, scheme.secondary],
          )
        : LinearGradient(
            colors: [
              scheme.onSurface.withValues(alpha: 0.12),
              scheme.onSurface.withValues(alpha: 0.12),
            ],
          );
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        child: Container(
          constraints: const BoxConstraints(minHeight: 46),
          padding: const EdgeInsets.symmetric(horizontal: OmniSpace.xl),
          decoration: BoxDecoration(
            gradient: gradient,
            borderRadius: BorderRadius.circular(OmniRadii.pill),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: ink),
              const SizedBox(width: OmniSpace.sm),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: ink,
                ),
              ),
            ],
          ),
        ),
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
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12.2))),
        ],
      ),
    );
  }
}
