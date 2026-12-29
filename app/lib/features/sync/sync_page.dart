import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'sync_controller.dart';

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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final session = ref.read(syncControllerProvider).session;
      if (session != null) {
        _server.text = session.serverUrl;
        _user.text = session.username;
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
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(syncControllerProvider);
    final controller = ref.read(syncControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Синхронизация, бэкап и LAN')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (state.error != null)
            _Banner(text: state.error!, color: Colors.redAccent),
          if (state.info != null)
            _Banner(text: state.info!, color: scheme.primary),
          _Card(
            title: 'Сервер синхронизации (zero-knowledge)',
            subtitle:
                'Данные шифруются на устройстве (Argon2id + AES-GCM), сервер sync_server хранит только зашифрованные снимки. '
                'Пароль не попадает в SQLite — только secure storage.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('sync-server'),
                  controller: _server,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'URL сервера (http://host:8787)',
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('sync-username'),
                        controller: _user,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Логин',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        key: const ValueKey('sync-password'),
                        controller: _password,
                        obscureText: true,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Пароль',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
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
                      child: const Text('Регистрация'),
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
                      child: const Text('Войти'),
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
                      icon: const Icon(Icons.cloud_upload_rounded, size: 18),
                      label: const Text('Отправить'),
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
                      icon: const Icon(Icons.cloud_download_rounded, size: 18),
                      label: const Text('Получить'),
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
                      child: const Text('Выйти'),
                    ),
                  ],
                ),
                if (state.session != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Сессия: ${state.session!.username} @ ${state.session!.serverUrl}'
                    '${state.session!.expiresAtMs == null ? '' : ' · до ${state.session!.expiresAtMs}'}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ],
              ],
            ),
          ),
          _Card(
            title: 'WebDAV (Nextcloud / OwnCloud / Яндекс.Диск WebDAV)',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('sync-webdav-url'),
                  controller: _webdavUrl,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'URL файла WebDAV',
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('sync-webdav-user'),
                        controller: _webdavUser,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'WebDAV логин',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        key: const ValueKey('sync-webdav-password'),
                        controller: _webdavPassword,
                        obscureText: true,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'WebDAV пароль/токен',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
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
          _Card(
            title: 'GitHub-репозиторий (токен с fine-grained contents)',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('sync-gh-token'),
                  controller: _ghToken,
                  obscureText: true,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'GitHub token (не сохраняется)',
                  ),
                ),
                const SizedBox(height: 6),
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
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        key: const ValueKey('sync-gh-path'),
                        controller: _ghPath,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Путь файла',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    SizedBox(
                      width: 150,
                      child: TextField(
                        controller: _ghSha,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'SHA (опционально)',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _ghMessage,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Коммит-сообщение',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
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
          _Card(
            title: 'Зашифрованный бэкап (Argon2id + AES-GCM)',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('sync-backup-password'),
                  controller: _backupPassword,
                  obscureText: true,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Пароль бэкапа',
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  key: const ValueKey('sync-backup-plain'),
                  controller: _backupPlain,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'JSON для шифрования',
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton(
                      key: const ValueKey('sync-backup-encrypt'),
                      onPressed: () => controller.encryptBackup(
                        _backupPassword.text,
                        _backupPlain.text,
                      ),
                      child: const Text('Зашифровать'),
                    ),
                    OutlinedButton(
                      key: const ValueKey('sync-backup-decrypt'),
                      onPressed: () => controller.decryptBackup(
                        _backupPassword.text,
                        _backupEnvelope.text,
                      ),
                      child: const Text('Расшифровать'),
                    ),
                  ],
                ),
                if (state.backupEnvelope.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Envelope (${state.backupEnvelope.length} символов)',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  SelectableText(
                    state.backupEnvelope,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10.5,
                    ),
                    maxLines: 4,
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _backupEnvelope,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'Вставьте envelope для расшифровки',
                    ),
                  ),
                ],
                if (state.backupPlain.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  SelectableText(
                    state.backupPlain,
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          _Card(
            title: 'LAN / Jam (HTTP loopback-совместимый LAN-сервер)',
            subtitle:
                'Первый экран выступает хостом, остальные подключаются по адресу http://IP:порт. '
                'Пинг измеряет RTT и смещение часов.',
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
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Порт',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _lanHost,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Имя хоста',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey('sync-lan-start'),
                      onPressed: state.busy
                          ? null
                          : () => controller.lanStart(
                              int.tryParse(_lanPort.text) ?? 8765,
                              _lanHost.text,
                            ),
                      icon: const Icon(Icons.wifi_rounded, size: 18),
                      label: const Text('Запустить LAN-сервер'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('sync-lan-jam'),
                      onPressed: state.busy
                          ? null
                          : () => controller.lanStart(
                              int.tryParse(_lanPort.text) ?? 8765,
                              _lanHost.text,
                              jamMode: true,
                            ),
                      icon: const Icon(Icons.groups_rounded, size: 18),
                      label: const Text('Jam-хост'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('sync-lan-discover'),
                      onPressed: state.busy
                          ? null
                          : () => controller.discoverLan(
                              port: int.tryParse(_lanPort.text) ?? 8765,
                            ),
                      icon: const Icon(Icons.radar_rounded, size: 18),
                      label: const Text('Найти устройства'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('sync-lan-qr'),
                      onPressed: () => context.push('/qr'),
                      icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                      label: const Text('QR-пейринг'),
                    ),
                    TextButton(
                      key: const ValueKey('sync-lan-stop'),
                      onPressed: controller.lanStop,
                      child: const Text('Остановить'),
                    ),
                  ],
                ),
                if (state.lanAddress != null || state.jamActive)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '${state.lanAddress == null ? '' : 'Адрес: ${state.lanAddress} · '}'
                      '${state.jamActive ? 'Jam активен' : ''}',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                if (state.discoveredPeers.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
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
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('sync-lan-addr'),
                        controller: _lanAddr,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Адрес хоста для клиента',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      key: const ValueKey('sync-lan-get'),
                      onPressed: state.busy
                          ? null
                          : () => controller.lanGet(_lanAddr.text),
                      child: const Text('Получить'),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton(
                      key: const ValueKey('sync-lan-ping'),
                      onPressed: () => controller.lanPing(_lanAddr.text),
                      child: const Text('Ping'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey('sync-lan-handoff'),
                      onPressed: state.busy
                          ? null
                          : () => controller.handoffTo(_lanAddr.text),
                      icon: const Icon(Icons.send_to_mobile_rounded, size: 18),
                      label: const Text('Handoff →'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('sync-lan-jam-join'),
                      onPressed: state.busy
                          ? null
                          : () =>
                                controller.handoffTo(_lanAddr.text, jam: true),
                      icon: const Icon(Icons.sync_alt_rounded, size: 18),
                      label: const Text('Jam с хостом'),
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
                      label: const Text('← Принять и играть'),
                    ),
                  ],
                ),
                if (state.lanState != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Сейчас: ${state.lanState!.track?.title ?? state.lanState!.trackId ?? '—'}'
                    ' · ${state.lanState!.isPlaying ? 'играет' : 'пауза'}'
                    ' · ${state.lanState!.positionMs} мс · хост ${state.lanState!.hostName}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      OutlinedButton(
                        onPressed: () => controller.lanSetState(
                          _lanAddr.text,
                          isPlaying: true,
                        ),
                        child: const Text('Отметить playing'),
                      ),
                      OutlinedButton(
                        onPressed: () => controller.lanSetState(
                          _lanAddr.text,
                          isPlaying: false,
                        ),
                        child: const Text('Отметить paused'),
                      ),
                    ],
                  ),
                ],
                if (state.clock != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'RTT ${state.clock!.rttMs} мс · offset ${state.clock!.offsetMs} мс',
                    style: const TextStyle(fontSize: 11.5),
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
