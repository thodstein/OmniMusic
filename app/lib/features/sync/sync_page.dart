import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_settings.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import 'sync_controller.dart';

const List<int> _autoSyncIntervalPresets = [15, 30, 60, 240];

String _formatSyncTimestamp(BuildContext context, int? ms) {
  if (ms == null || ms <= 0) return context.tr('ещё не выполнялась');
  final dt = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(dt.day)}.${two(dt.month)}.${dt.year} '
      '${two(dt.hour)}:${two(dt.minute)}';
}

String _intervalLabel(BuildContext context, int minutes) {
  if (minutes % 60 == 0) {
    final hours = minutes ~/ 60;
    return context.trArgs('{0} ч', [hours]);
  }
  return context.trArgs('{0} мин', [minutes]);
}

class SyncPage extends ConsumerStatefulWidget {
  const SyncPage({super.key});

  @override
  ConsumerState<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends ConsumerState<SyncPage> {
  final _server = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _webdavUrl = TextEditingController();
  final _webdavUser = TextEditingController();
  final _webdavPassword = TextEditingController();
  final _ghToken = TextEditingController();
  final _ghRepo = TextEditingController(text: 'thodstein/omnimusic-sync');
  final _ghPath = TextEditingController(text: 'omnimusic-sync.json');
  final _ghSha = TextEditingController();
  final _ghMessage = TextEditingController();
  final _backupPassword = TextEditingController();
  final _backupPlain = TextEditingController();
  final _backupEnvelope = TextEditingController();
  final _lanPort = TextEditingController(text: '8765');
  final _lanHost = TextEditingController(text: 'OmniMusic');
  final _lanAddr = TextEditingController(text: 'http://127.0.0.1:8765');
  final _tlsPin = TextEditingController();
  final _peerPairing = TextEditingController();
  bool _lanUseTls = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final controller = ref.read(syncControllerProvider.notifier);
      await controller.loadPersistedSecuritySettings();
      if (!mounted) return;
      await controller.loadSavedCredentials();
      if (!mounted) return;
      await controller.refreshPendingState();
      if (!mounted) return;
      await ref.read(appSettingsProvider.notifier).load();
      if (!mounted) return;
      final current = ref.read(syncControllerProvider);
      final session = current.session;
      if (session != null) {
        _server.text = session.serverUrl;
        _user.text = session.username;
      }
      if ((current.tlsPin ?? '').isNotEmpty && _tlsPin.text.isEmpty) {
        _tlsPin.text = current.tlsPin!;
      }
    });
  }

  @override
  void dispose() {
    for (final c in [
      _server,
      _user,
      _password,
      _webdavUrl,
      _webdavUser,
      _webdavPassword,
      _ghToken,
      _ghRepo,
      _ghPath,
      _ghSha,
      _ghMessage,
      _backupPassword,
      _backupPlain,
      _backupEnvelope,
      _lanPort,
      _lanHost,
      _lanAddr,
      _tlsPin,
      _peerPairing,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(syncControllerProvider);
    final controller = ref.read(syncControllerProvider.notifier);
    final settings = ref.watch(appSettingsProvider);
    final settingsController = ref.read(appSettingsProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final tlsSelected =
        (state.tlsMode == null ||
            state.tlsMode!.isEmpty ||
            state.tlsMode == 'system')
        ? 'system'
        : state.tlsMode!;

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
            key: const PageStorageKey('sync-scroll'),
            scrollCacheExtent: const ScrollCacheExtent.pixels(1200),
            padding: EdgeInsets.fromLTRB(
              side,
              OmniSpace.sm,
              side,
              OmniSpace.huge,
            ),
            children: [
              _SyncHero(
                connected: state.session != null,
                username: state.session?.username,
                jamActive: state.jamActive,
              ),
              if (state.error != null) ...[
                const SizedBox(height: OmniSpace.md),
                _Banner(
                  text: context.tr(state.error!),
                  color: scheme.error,
                  icon: Icons.error_outline_rounded,
                ),
              ],
              if (state.info != null) ...[
                const SizedBox(height: OmniSpace.md),
                _Banner(
                  text: context.tr(state.info!),
                  color: scheme.primary,
                  icon: Icons.check_circle_outline_rounded,
                ),
              ],
              _SectionLabel(context.tr('Сервер синхронизации')),
              _GlassCard(
                title: context.tr('Сервер синхронизации (zero-knowledge)'),
                subtitle: context.tr(
                  'Данные шифруются на устройстве (Argon2id + AES-GCM), сервер sync_server хранит только зашифрованные снимки. '
                  'Пароль не попадает в SQLite — только secure storage.',
                ),
                icon: Icons.cloud_sync_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const ValueKey('sync-server'),
                      controller: _server,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: context.tr(
                          'URL сервера (https://host:8787)',
                        ),
                        prefixIcon: const Icon(Icons.dns_outlined, size: 18),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SegmentedButton<String>(
                          key: const ValueKey('sync-tls-mode'),
                          showSelectedIcon: false,
                          style: const ButtonStyle(
                            visualDensity: VisualDensity.compact,
                          ),
                          segments: const [
                            ButtonSegment(
                              value: 'system',
                              label: Text('System CA'),
                            ),
                            ButtonSegment(
                              value: 'pinned',
                              label: Text('Pinned (SPKI)'),
                            ),
                            ButtonSegment(
                              value: 'self_signed',
                              label: Text('Self-signed'),
                            ),
                          ],
                          selected: {tlsSelected},
                          onSelectionChanged: (selection) {
                            if (selection.isEmpty) return;
                            controller.setTlsSettings(
                              mode: selection.first,
                              pin: _tlsPin.text,
                            );
                          },
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('sync-tls-probe'),
                          onPressed: state.busy
                              ? null
                              : () => controller.probeTls(_server.text),
                          icon: const Icon(
                            Icons.verified_user_outlined,
                            size: 18,
                          ),
                          label: Text(context.tr('Проверить TLS')),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    TextField(
                      key: const ValueKey('sync-tls-pin'),
                      controller: _tlsPin,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: context.tr(
                          'SPKI SHA-256 отпечаток (для Pinned / Self-signed)',
                        ),
                        prefixIcon: const Icon(
                          Icons.fingerprint_rounded,
                          size: 18,
                        ),
                      ),
                      onChanged: (value) => controller.setTlsSettings(
                        mode: tlsSelected,
                        pin: value,
                      ),
                    ),
                    if (state.tlsProbe != null) ...[
                      const SizedBox(height: OmniSpace.xs),
                      _InfoBox(
                        icon: Icons.lock_outline_rounded,
                        color: scheme.secondary,
                        child: SelectableText(
                          state.tlsProbe == 'none'
                              ? context.tr('TLS: plain HTTP / системный режим')
                              : state.tlsProbe!,
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: OmniSpace.sm),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('sync-username'),
                            controller: _user,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr('Логин'),
                              prefixIcon: const Icon(
                                Icons.person_outline_rounded,
                                size: 18,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: OmniSpace.sm),
                        Expanded(
                          child: TextField(
                            key: const ValueKey('sync-password'),
                            controller: _password,
                            obscureText: true,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr('Пароль'),
                              prefixIcon: const Icon(
                                Icons.lock_outline_rounded,
                                size: 18,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.md),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      children: [
                        OutlinedButton(
                          key: const ValueKey('sync-register'),
                          onPressed: state.busy
                              ? null
                              : () => controller.register(
                                  _server.text,
                                  _user.text,
                                  _password.text,
                                ),
                          child: Text(context.tr('Регистрация')),
                        ),
                        OutlinedButton(
                          key: const ValueKey('sync-login'),
                          onPressed: state.busy
                              ? null
                              : () => controller.login(
                                  _server.text,
                                  _user.text,
                                  _password.text,
                                ),
                          child: Text(context.tr('Войти')),
                        ),
                        FilledButton.icon(
                          key: const ValueKey('sync-push'),
                          onPressed: state.busy
                              ? null
                              : () => controller.push(
                                  _server.text,
                                  _user.text,
                                  _password.text,
                                ),
                          icon: const Icon(
                            Icons.cloud_upload_rounded,
                            size: 18,
                          ),
                          label: Text(context.tr('Отправить')),
                        ),
                        FilledButton.icon(
                          key: const ValueKey('sync-pull'),
                          onPressed: state.busy
                              ? null
                              : () => controller.pull(
                                  _server.text,
                                  _user.text,
                                  _password.text,
                                ),
                          icon: const Icon(
                            Icons.cloud_download_rounded,
                            size: 18,
                          ),
                          label: Text(context.tr('Получить')),
                        ),
                        TextButton(
                          key: const ValueKey('sync-logout'),
                          onPressed: state.busy
                              ? null
                              : () => controller.logout(
                                  _server.text,
                                  _user.text,
                                  _password.text,
                                ),
                          child: Text(context.tr('Выйти')),
                        ),
                      ],
                    ),
                    if (state.session != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _InfoBox(
                        icon: Icons.verified_user_rounded,
                        color: scheme.secondary,
                        child: Text(
                          state.session!.expiresAtMs == null
                              ? context.trArgs('Сессия: {0} @ {1}', [
                                  state.session!.username,
                                  state.session!.serverUrl,
                                ])
                              : context.trArgs('Сессия: {0} @ {1} · до {2}', [
                                  state.session!.username,
                                  state.session!.serverUrl,
                                  state.session!.expiresAtMs,
                                ]),
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              _SectionLabel(context.tr('Автосинхронизация')),
              _GlassCard(
                title: context.tr('Автосинхронизация и офлайн-очередь'),
                subtitle: context.tr(
                  'Периодическая синхронизация по таймеру и при возврате в приложение. '
                  'Неотправленные локальные изменения остаются в очереди и повторяются автоматически.',
                ),
                icon: Icons.cloud_sync_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                settings.autoSyncEnabled
                                    ? context.tr('Автосинхронизация включена')
                                    : context.tr('Автосинхронизация выключена'),
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                settings.autoSyncEnabled
                                    ? context.trArgs('Интервал: {0}', [
                                        _intervalLabel(
                                          context,
                                          settings.autoSyncIntervalMinutes,
                                        ),
                                      ])
                                    : context.tr(
                                        'Включите, чтобы синхронизировать изменения без ручного запуска',
                                      ),
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          key: const ValueKey('settings-auto-sync'),
                          value: settings.autoSyncEnabled,
                          onChanged: state.busy
                              ? null
                              : (value) async {
                                  await settingsController.setAutoSyncEnabled(
                                    value,
                                  );
                                },
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          context.tr('Интервал'),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        for (final minutes
                            in _autoSyncIntervalPresets.contains(
                                  settings.autoSyncIntervalMinutes,
                                )
                                ? _autoSyncIntervalPresets
                                : ([
                                    ..._autoSyncIntervalPresets,
                                    settings.autoSyncIntervalMinutes,
                                  ]..sort()))
                          ChoiceChip(
                            key: ValueKey('sync-auto-interval-$minutes'),
                            selected:
                                settings.autoSyncIntervalMinutes == minutes,
                            label: Text(_intervalLabel(context, minutes)),
                            onSelected: (selected) async {
                              if (!selected) return;
                              await settingsController
                                  .setAutoSyncIntervalMinutes(minutes);
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.md),
                    FilledButton.icon(
                      key: const ValueKey('sync-now'),
                      onPressed: state.busy ? null : () => controller.syncNow(),
                      icon: const Icon(Icons.sync_rounded, size: 18),
                      label: Text(context.tr('Синхронизировать сейчас')),
                    ),
                    const SizedBox(height: OmniSpace.md),
                    _InfoBox(
                      icon: state.pendingSync
                          ? Icons.cloud_off_rounded
                          : Icons.cloud_done_rounded,
                      color: state.lastAutoSyncError != null
                          ? scheme.error
                          : state.pendingSync
                          ? scheme.tertiary
                          : scheme.secondary,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.trArgs('Последняя синхронизация: {0}', [
                              _formatSyncTimestamp(
                                context,
                                state.lastSyncedAtMs,
                              ),
                            ]),
                            key: const ValueKey('sync-auto-status'),
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (state.pendingSync) ...[
                            const SizedBox(height: OmniSpace.xxs),
                            Text(
                              state.lastAutoSyncError != null
                                  ? context.tr(
                                      'Есть неотправленные изменения · ожидает сети',
                                    )
                                  : context.tr('Есть неотправленные изменения'),
                              key: const ValueKey('sync-auto-pending'),
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                          if ((state.autoSyncStatus ?? '').isNotEmpty) ...[
                            const SizedBox(height: OmniSpace.xxs),
                            Text(
                              context.tr(state.autoSyncStatus!),
                              style: TextStyle(
                                fontSize: 11,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (state.lastAutoSyncError != null) ...[
                            const SizedBox(height: OmniSpace.xxs),
                            Text(
                              context.trArgs('Ошибка: {0}', [
                                state.lastAutoSyncError,
                              ]),
                              key: const ValueKey('sync-auto-error'),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: scheme.error,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              _SectionLabel(context.tr('WebDAV и GitHub')),
              _GlassCard(
                title: context.tr(
                  'WebDAV (Nextcloud / OwnCloud / Яндекс.Диск WebDAV)',
                ),
                icon: Icons.folder_shared_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const ValueKey('sync-webdav-url'),
                      controller: _webdavUrl,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: context.tr('URL файла WebDAV'),
                        prefixIcon: const Icon(Icons.link_rounded, size: 18),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('sync-webdav-user'),
                            controller: _webdavUser,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr('WebDAV логин'),
                            ),
                          ),
                        ),
                        const SizedBox(width: OmniSpace.sm),
                        Expanded(
                          child: TextField(
                            key: const ValueKey('sync-webdav-password'),
                            controller: _webdavPassword,
                            obscureText: true,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr('WebDAV пароль/токен'),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.md),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      children: [
                        OutlinedButton(
                          key: const ValueKey('sync-webdav-put'),
                          onPressed: state.busy
                              ? null
                              : () => controller.webdavPut(
                                  _webdavUrl.text,
                                  _webdavUser.text,
                                  _webdavPassword.text,
                                  _user.text,
                                  _password.text,
                                ),
                          child: const Text('WebDAV PUT'),
                        ),
                        OutlinedButton(
                          key: const ValueKey('sync-webdav-get'),
                          onPressed: state.busy
                              ? null
                              : () => controller.webdavGet(
                                  _webdavUrl.text,
                                  _webdavUser.text,
                                  _webdavPassword.text,
                                  _user.text,
                                  _password.text,
                                ),
                          child: const Text('WebDAV GET'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: OmniSpace.md),
              _GlassCard(
                title: context.tr(
                  'GitHub-репозиторий (токен с fine-grained contents)',
                ),
                icon: Icons.code_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const ValueKey('sync-gh-token'),
                      controller: _ghToken,
                      obscureText: true,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: context.tr('GitHub token (не сохраняется)'),
                        prefixIcon: const Icon(Icons.key_rounded, size: 18),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('sync-gh-repo'),
                            controller: _ghRepo,
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: 'owner/repo',
                            ),
                          ),
                        ),
                        const SizedBox(width: OmniSpace.sm),
                        Expanded(
                          child: TextField(
                            key: const ValueKey('sync-gh-path'),
                            controller: _ghPath,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr('Путь файла'),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Row(
                      children: [
                        SizedBox(
                          width: 150,
                          child: TextField(
                            controller: _ghSha,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr('SHA (опционально)'),
                            ),
                          ),
                        ),
                        const SizedBox(width: OmniSpace.sm),
                        Expanded(
                          child: TextField(
                            controller: _ghMessage,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr('Коммит-сообщение'),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.md),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      children: [
                        OutlinedButton(
                          key: const ValueKey('sync-gh-put'),
                          onPressed: state.busy
                              ? null
                              : () => controller.githubPut(
                                  _ghToken.text,
                                  _ghRepo.text,
                                  _ghPath.text,
                                  _ghMessage.text,
                                  _ghSha.text,
                                  _user.text,
                                  _password.text,
                                ),
                          child: const Text('GitHub PUT'),
                        ),
                        OutlinedButton(
                          key: const ValueKey('sync-gh-get'),
                          onPressed: state.busy
                              ? null
                              : () => controller.githubGet(
                                  _ghToken.text,
                                  _ghRepo.text,
                                  _ghPath.text,
                                  _user.text,
                                  _password.text,
                                ),
                          child: const Text('GitHub GET'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              _SectionLabel(context.tr('Зашифрованный бэкап')),
              _GlassCard(
                title: context.tr('Зашифрованный бэкап (Argon2id + AES-GCM)'),
                icon: Icons.lock_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const ValueKey('sync-backup-password'),
                      controller: _backupPassword,
                      obscureText: true,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: context.tr('Пароль бэкапа'),
                        prefixIcon: const Icon(
                          Icons.lock_outline_rounded,
                          size: 18,
                        ),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    TextField(
                      key: const ValueKey('sync-backup-plain'),
                      controller: _backupPlain,
                      maxLines: 3,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: context.tr('JSON для шифрования'),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.md),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      children: [
                        FilledButton(
                          key: const ValueKey('sync-backup-encrypt'),
                          onPressed: () => controller.encryptBackup(
                            _backupPassword.text,
                            _backupPlain.text,
                          ),
                          child: Text(context.tr('Зашифровать')),
                        ),
                        OutlinedButton(
                          key: const ValueKey('sync-backup-decrypt'),
                          onPressed: () => controller.decryptBackup(
                            _backupPassword.text,
                            _backupEnvelope.text,
                          ),
                          child: Text(context.tr('Расшифровать')),
                        ),
                      ],
                    ),
                    if (state.backupEnvelope.isNotEmpty) ...[
                      const SizedBox(height: OmniSpace.md),
                      Text(
                        context.trArgs('Envelope ({0} символов)', [
                          state.backupEnvelope.length,
                        ]),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: OmniSpace.xs),
                      _CodePanel(
                        child: SelectableText(
                          state.backupEnvelope,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 10.5,
                            height: 1.4,
                          ),
                          maxLines: 4,
                        ),
                      ),
                      const SizedBox(height: OmniSpace.sm),
                      TextField(
                        controller: _backupEnvelope,
                        maxLines: 2,
                        decoration: InputDecoration(
                          isDense: true,
                          labelText: context.tr(
                            'Вставьте envelope для расшифровки',
                          ),
                        ),
                      ),
                    ],
                    if (state.backupPlain.isNotEmpty) ...[
                      const SizedBox(height: OmniSpace.md),
                      _CodePanel(
                        child: SelectableText(
                          state.backupPlain,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              _SectionLabel(context.tr('LAN и Jam')),
              _GlassCard(
                title: context.tr(
                  'LAN / Jam (HTTP loopback-совместимый LAN-сервер)',
                ),
                subtitle: context.tr(
                  'Первый экран выступает хостом, остальные подключаются по адресу http://IP:порт. '
                  'Пинг измеряет RTT и смещение часов.',
                ),
                icon: Icons.wifi_tethering_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SizedBox(
                          width: 110,
                          child: TextField(
                            key: const ValueKey('sync-lan-port'),
                            controller: _lanPort,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr('Порт'),
                            ),
                          ),
                        ),
                        const SizedBox(width: OmniSpace.sm),
                        Expanded(
                          child: TextField(
                            controller: _lanHost,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr('Имя хоста'),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.xs),
                    FilterChip(
                      key: const ValueKey('sync-lan-tls'),
                      selected: _lanUseTls,
                      onSelected: (value) => setState(() => _lanUseTls = value),
                      avatar: const Icon(Icons.https_rounded, size: 16),
                      label: Text(context.tr('TLS (rustls + pin из пейринга)')),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      children: [
                        OutlinedButton.icon(
                          key: const ValueKey('sync-lan-start'),
                          onPressed: state.busy
                              ? null
                              : () => controller.lanStart(
                                  int.tryParse(_lanPort.text) ?? 8765,
                                  _lanHost.text,
                                  useTls: _lanUseTls,
                                ),
                          icon: const Icon(Icons.wifi_rounded, size: 18),
                          label: Text(context.tr('Запустить LAN-сервер')),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('sync-lan-jam'),
                          onPressed: state.busy
                              ? null
                              : () => controller.lanStart(
                                  int.tryParse(_lanPort.text) ?? 8765,
                                  _lanHost.text,
                                  jamMode: true,
                                  useTls: _lanUseTls,
                                ),
                          icon: const Icon(Icons.groups_rounded, size: 18),
                          label: Text(context.tr('Jam-хост')),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('sync-lan-discover'),
                          onPressed: state.busy
                              ? null
                              : () => controller.discoverLan(
                                  port: int.tryParse(_lanPort.text) ?? 8765,
                                ),
                          icon: const Icon(Icons.radar_rounded, size: 18),
                          label: Text(context.tr('Найти устройства')),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('sync-lan-qr'),
                          onPressed: () => context.push('/qr'),
                          icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                          label: Text(context.tr('QR-пейринг')),
                        ),
                        TextButton(
                          key: const ValueKey('sync-lan-stop'),
                          onPressed: controller.lanStop,
                          child: Text(context.tr('Остановить')),
                        ),
                      ],
                    ),
                    if (state.lanAddress != null || state.jamActive) ...[
                      const SizedBox(height: OmniSpace.sm),
                      _InfoBox(
                        icon: state.jamActive
                            ? Icons.groups_rounded
                            : Icons.wifi_rounded,
                        color: scheme.secondary,
                        child: Text(
                          '${state.lanAddress == null ? '' : context.trArgs('Адрес: {0} · ', [state.lanAddress])}'
                          '${state.lanTls ? 'TLS · ' : ''}'
                          '${state.jamActive ? context.tr('Jam активен') : ''}',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    if ((state.lanPairing ?? '').isNotEmpty) ...[
                      const SizedBox(height: OmniSpace.sm),
                      Row(
                        children: [
                          Expanded(
                            child: _InfoBox(
                              icon: Icons.key_rounded,
                              color: scheme.primary,
                              child: SelectableText(
                                context.trArgs('Пейринг (QR): {0}', [
                                  state.lanPairing,
                                ]),
                                maxLines: 3,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: OmniSpace.xs),
                          IconButton(
                            key: const ValueKey('sync-lan-pairing-copy'),
                            tooltip: context.tr('Скопировать пейринг'),
                            icon: const Icon(Icons.copy_rounded, size: 18),
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: state.lanPairing ?? ''),
                              );
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    context.tr(
                                      'Пейринг LAN скопирован в буфер обмена',
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ],
                    if (state.discoveredPeers.isNotEmpty) ...[
                      const SizedBox(height: OmniSpace.md),
                      Wrap(
                        spacing: OmniSpace.xs,
                        runSpacing: OmniSpace.xs,
                        children: [
                          for (final peer in state.discoveredPeers)
                            ActionChip(
                              key: ValueKey('sync-peer-$peer'),
                              label: Text(peer),
                              onPressed: () {
                                _lanAddr.text = peer;
                                controller.handoffTo(peer);
                              },
                            ),
                        ],
                      ),
                    ],
                    const _CardDivider(),
                    TextField(
                      key: const ValueKey('sync-lan-addr'),
                      controller: _lanAddr,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: context.tr('Адрес хоста для клиента'),
                        prefixIcon: const Icon(Icons.link_rounded, size: 18),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      children: [
                        OutlinedButton.icon(
                          key: const ValueKey('sync-lan-rotate'),
                          onPressed: state.busy
                              ? null
                              : () => controller.rotateServerPairing(
                                  port: int.tryParse(_lanPort.text) ?? 8765,
                                  hostName: _lanHost.text,
                                  useTls: _lanUseTls,
                                ),
                          icon: const Icon(Icons.autorenew_rounded, size: 18),
                          label: Text(context.tr('Обновить пейринг сервера')),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('sync-lan-revoke-peer'),
                          onPressed: state.busy
                              ? null
                              : () => controller.revokePeer(_lanAddr.text),
                          icon: const Icon(Icons.link_off_rounded, size: 18),
                          label: Text(context.tr('Отозвать устройство')),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('sync-lan-peer-pairing'),
                            controller: _peerPairing,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr(
                                'Пейринг хоста (JSON из QR)',
                              ),
                              prefixIcon: const Icon(
                                Icons.key_rounded,
                                size: 18,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: OmniSpace.xs),
                        OutlinedButton(
                          key: const ValueKey('sync-lan-pairing-apply'),
                          onPressed: state.busy
                              ? null
                              : () => controller.setPeer(
                                  _lanAddr.text,
                                  pairingJson: _peerPairing.text,
                                ),
                          child: Text(context.tr('Применить')),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      children: [
                        OutlinedButton(
                          key: const ValueKey('sync-lan-get'),
                          onPressed: state.busy
                              ? null
                              : () => controller.lanGet(_lanAddr.text),
                          child: Text(context.tr('Получить')),
                        ),
                        OutlinedButton(
                          key: const ValueKey('sync-lan-ping'),
                          onPressed: () => controller.lanPing(_lanAddr.text),
                          child: const Text('Ping'),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('sync-lan-handoff'),
                          onPressed: state.busy
                              ? null
                              : () => controller.handoffTo(_lanAddr.text),
                          icon: const Icon(
                            Icons.send_to_mobile_rounded,
                            size: 18,
                          ),
                          label: const Text('Handoff →'),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('sync-lan-jam-join'),
                          onPressed: state.busy
                              ? null
                              : () => controller.handoffTo(
                                  _lanAddr.text,
                                  jam: true,
                                ),
                          icon: const Icon(Icons.sync_alt_rounded, size: 18),
                          label: Text(context.tr('Jam с хостом')),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('sync-lan-apply'),
                          onPressed: state.busy
                              ? null
                              : () => controller.applyRemoteLan(_lanAddr.text),
                          icon: const Icon(
                            Icons.play_circle_outline_rounded,
                            size: 18,
                          ),
                          label: Text(context.tr('← Принять и играть')),
                        ),
                      ],
                    ),
                    if (state.lanState != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _InfoBox(
                        icon: state.lanState!.isPlaying
                            ? Icons.play_circle_rounded
                            : Icons.pause_circle_rounded,
                        color: scheme.primary,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${context.trArgs('Сейчас: {0}', [state.lanState!.track?.title ?? state.lanState!.trackId ?? '—'])}'
                              ' · ${state.lanState!.isPlaying ? context.tr('играет') : context.tr('пауза')}'
                              ' · ${context.trArgs('{0} мс', [state.lanState!.positionMs])} · ${context.trArgs('хост {0}', [state.lanState!.hostName])}',
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: OmniSpace.xs),
                            Wrap(
                              spacing: OmniSpace.xs,
                              runSpacing: OmniSpace.xs,
                              children: [
                                OutlinedButton(
                                  onPressed: () => controller.lanSetState(
                                    _lanAddr.text,
                                    isPlaying: true,
                                  ),
                                  child: Text(context.tr('Отметить playing')),
                                ),
                                OutlinedButton(
                                  onPressed: () => controller.lanSetState(
                                    _lanAddr.text,
                                    isPlaying: false,
                                  ),
                                  child: Text(context.tr('Отметить paused')),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (state.clock != null) ...[
                      const SizedBox(height: OmniSpace.sm),
                      Text(
                        context.trArgs('RTT {0} мс · offset {1} мс', [
                          state.clock!.rttMs,
                          state.clock!.offsetMs,
                        ]),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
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

class _SyncHero extends StatelessWidget {
  const _SyncHero({
    required this.connected,
    required this.username,
    required this.jamActive,
  });

  final bool connected;
  final String? username;
  final bool jamActive;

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
            bottom: -16,
            child: IgnorePointer(
              child: Icon(
                Icons.sync_rounded,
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
                        Icons.sync_rounded,
                        size: 22,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    Expanded(
                      child: Text(
                        context.tr('Синхронизация, бэкап и LAN'),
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
                  context.tr(
                    'Zero-knowledge сервер, WebDAV, GitHub, зашифрованный бэкап и LAN / Jam',
                  ),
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
                      icon: connected
                          ? Icons.verified_user_rounded
                          : Icons.cloud_off_rounded,
                      label: connected
                          ? context.trArgs('Сессия: {0}', [username ?? '—'])
                          : context.tr('Нет активной сессии'),
                    ),
                    const _HeroPill(
                      icon: Icons.lock_rounded,
                      label: 'Argon2id + AES-GCM',
                    ),
                    if (jamActive)
                      _HeroPill(
                        icon: Icons.groups_rounded,
                        label: context.tr('Jam активен'),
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
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(OmniRadii.md + 2),
                    color: scheme.primary.withValues(alpha: 0.16),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.18),
                    ),
                  ),
                  child: Icon(icon, size: 21, color: scheme.primary),
                ),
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

class _CardDivider extends StatelessWidget {
  const _CardDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1,
      margin: const EdgeInsets.symmetric(vertical: OmniSpace.lg),
      color: _cardBorder(context),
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
