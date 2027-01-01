import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../core/providers.dart';
import 'extensions_controller.dart';

class ExtensionsPage extends ConsumerStatefulWidget {
  const ExtensionsPage({super.key});

  @override
  ConsumerState<ExtensionsPage> createState() => _ExtensionsPageState();
}

class _ExtensionsPageState extends ConsumerState<ExtensionsPage> {
  final _repoIndex = TextEditingController();
  final _repoPluginId = TextEditingController();
  final _castFileName = TextEditingController();
  final _castFilePath = TextEditingController();
  final _castProxyName = TextEditingController();
  final _castProxyUrl = TextEditingController();
  final _castSeekSeconds = TextEditingController();
  final _castVolume = TextEditingController();
  final _castDialPayload = TextEditingController();
  final _mpdPort = TextEditingController(text: '6600');
  final _discordClientId = TextEditingController();
  ExtensionsController? _extensions;

  @override
  void initState() {
    super.initState();
    _extensions = ref.read(extensionsControllerProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await ref.read(extensionsControllerProvider.notifier).initialize();
      if (!mounted) return;
      final ext = ref.read(extensionsControllerProvider);
      if (_mpdPort.text.trim().isEmpty || _mpdPort.text.trim() == '6600') {
        _mpdPort.text = '${ext.mpd.configuredPort}';
      }
      final discord = ref.read(discordConfigProvider.notifier);
      await discord.initialize();
      if (!mounted) return;
      final clientId = ref.read(discordConfigProvider).clientId;
      if (clientId.isNotEmpty && _discordClientId.text.isEmpty) {
        _discordClientId.text = clientId;
      }
    });
  }

  @override
  void dispose() {
    _repoIndex.dispose();
    _repoPluginId.dispose();
    _castFileName.dispose();
    _castFilePath.dispose();
    _castProxyName.dispose();
    _castProxyUrl.dispose();
    _castSeekSeconds.dispose();
    _castVolume.dispose();
    _castDialPayload.dispose();
    _mpdPort.dispose();
    _discordClientId.dispose();
    try {
      _extensions?.shutdownPage();
      _extensions = null;
    } catch (error) {
      debugPrint(
        'OmniMusic: extensions shutdown skipped: ${error.runtimeType}',
      );
    }
    super.dispose();
  }

  Future<void> _pickPluginDirectory() async {
    final picker = ref.read(directoryPickerProvider);
    String? path;
    try {
      path = await picker();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.trArgs('Выбор папки плагина: {0}', [error])),
        ),
      );
      return;
    }
    if (path == null || path.trim().isEmpty || !mounted) return;
    await ref
        .read(extensionsControllerProvider.notifier)
        .installPluginFromDirectory(path);
  }

  Future<void> _pickCastFile() async {
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.audio,
        dialogTitle: context.tr('Выберите аудиофайл для трансляции'),
      );
      if (picked == null || !mounted) return;
      final pickedPath = picked.path;
      if (pickedPath == null || pickedPath.isEmpty) return;
      setState(() {
        _castFilePath.text = pickedPath;
        if (_castFileName.text.trim().isEmpty) {
          _castFileName.text = p.basename(pickedPath);
        }
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.trArgs('Выбор файла: {0}', [error]))),
      );
    }
  }

  Future<bool?> _confirm({
    required String title,
    required String message,
    String? confirmLabel,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SizedBox(width: 360, child: Text(message)),
        actions: [
          TextButton(
            key: const ValueKey('extensions-confirm-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.tr('Отмена')),
          ),
          FilledButton(
            key: const ValueKey('extensions-confirm-ok'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel ?? dialogContext.tr('Подтвердить')),
          ),
        ],
      ),
    );
  }

  Future<void> _removePlugin(PluginInfo plugin) async {
    final confirmed = await _confirm(
      title: context.tr('Удалить плагин?'),
      message: context.trArgs(
        'Плагин «{0}» ({1}) будет удалён с устройства. '
        'Его настройки и файлы в папке plugins будут стёрты.',
        [plugin.name, plugin.id],
      ),
      confirmLabel: context.tr('Удалить'),
    );
    if (confirmed != true || !mounted) return;
    await ref
        .read(extensionsControllerProvider.notifier)
        .removePlugin(plugin.id);
  }

  Future<void> _addTrustedKey() async {
    final result = await showDialog<({String id, String publicKeyHex})>(
      context: context,
      builder: (_) => const _TrustedKeyDialog(),
    );
    if (result == null || !mounted) return;
    await ref
        .read(extensionsControllerProvider.notifier)
        .addTrustedKey(id: result.id, publicKeyHex: result.publicKeyHex);
  }

  Future<void> _removeTrustedKey(String id) async {
    final confirmed = await _confirm(
      title: context.tr('Удалить доверенный ключ?'),
      message: context.trArgs(
        'Плагины с подписью ключа «{0}» больше не смогут быть установлены или '
        'выполнены: подпись будет считаться неизвестной.',
        [id],
      ),
      confirmLabel: context.tr('Удалить'),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(extensionsControllerProvider.notifier).removeTrustedKey(id);
  }

  @override
  Widget build(BuildContext context) {
    final ext = ref.watch(extensionsControllerProvider);
    final discord = ref.watch(discordConfigProvider);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(context.tr('Расширения')),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final side = math.max(OmniSpace.lg, (constraints.maxWidth - 960) / 2);
          return ListView(
            key: const PageStorageKey('extensions-scroll'),
            scrollCacheExtent: const ScrollCacheExtent.pixels(1200),
            padding: EdgeInsets.fromLTRB(
              side,
              OmniSpace.sm,
              side,
              OmniSpace.huge,
            ),
            children: [
              _IntroBanner(),
              _SectionTitle(context.tr('Плагины')),
              _buildPluginsCard(ext.plugins),
              const _SectionTitle('Cast / DLNA'),
              _buildCastCard(ext.cast),
              const _SectionTitle('Discord Rich Presence'),
              _buildDiscordCard(discord),
              _SectionTitle(context.tr('MPD сервер')),
              _buildMpdCard(ext.mpd),
            ],
          );
        },
      ),
    );
  }

  // ---- Plugins section -----------------------------------------------------------------------

  Widget _buildPluginsCard(PluginsState plugins) {
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(extensionsControllerProvider.notifier);
    return _ExtensionCard(
      title: context.tr('Плагины (sandboxed JS)'),
      subtitle: context.tr(
        'Плагины устанавливаются из папки или подписанного репозитория. '
        'Перед установкой и каждым вызовом проверяется подпись ed25519 по '
        'списку доверенных ключей — неподписанные плагины отклоняются.',
      ),
      icon: Icons.extension_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (plugins.error != null)
            _Banner(
              text: plugins.error!,
              color: scheme.error,
              icon: Icons.error_outline_rounded,
              key: const ValueKey('extensions-plugins-error'),
            ),
          if (plugins.info != null)
            _Banner(
              text: plugins.info!,
              color: scheme.primary,
              icon: Icons.check_circle_outline_rounded,
              key: const ValueKey('extensions-plugins-info'),
            ),
          if (plugins.error != null || plugins.info != null)
            const SizedBox(height: OmniSpace.md),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('extensions-plugins-refresh'),
                onPressed: plugins.loading
                    ? null
                    : () => unawaited(notifier.refreshPlugins()),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(context.tr('Обновить список')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('extensions-plugins-install-dir'),
                onPressed: plugins.busy ? null : _pickPluginDirectory,
                icon: const Icon(Icons.folder_open_rounded, size: 18),
                label: Text(context.tr('Установить из папки')),
              ),
              if (plugins.loading)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: OmniSpace.sm),
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          TextField(
            key: const ValueKey('extensions-plugins-repo-url'),
            controller: _repoIndex,
            decoration: InputDecoration(
              isDense: true,
              labelText: context.tr('URL индекса репозитория (https://…)'),
              prefixIcon: const Icon(Icons.link_rounded, size: 18),
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('extensions-plugins-repo-id'),
                  controller: _repoPluginId,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: context.tr(
                      'ID плагина (slug, например lyrics-lrc)',
                    ),
                    prefixIcon: const Icon(Icons.extension_outlined, size: 18),
                  ),
                ),
              ),
              const SizedBox(width: OmniSpace.sm),
              FilledButton.icon(
                key: const ValueKey('extensions-plugins-repo-install'),
                onPressed: plugins.busy
                    ? null
                    : () => unawaited(
                        notifier.installPluginFromRepository(
                          indexUrl: _repoIndex.text,
                          pluginId: _repoPluginId.text,
                        ),
                      ),
                icon: const Icon(Icons.cloud_download_rounded, size: 18),
                label: Text(context.tr('Установить')),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.lg),
          Text(
            context.tr('Установленные плагины'),
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          if (plugins.loading && plugins.items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: OmniSpace.lg),
              child: Center(
                child: Semantics(
                  label: context.tr('Загрузка списка плагинов'),
                  child: const CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else if (plugins.items.isEmpty)
            Text(
              context.tr(
                'Плагины не установлены. Добавьте доверенный ключ издателя и '
                'установите подписанный плагин из папки или репозитория.',
              ),
              key: const ValueKey('extensions-plugins-empty'),
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: scheme.onSurfaceVariant,
              ),
            )
          else
            for (final plugin in plugins.items) _buildPluginTile(plugin),
          const SizedBox(height: OmniSpace.lg),
          Row(
            children: [
              Expanded(
                child: Text(
                  context.tr('Доверенные ключи издателей'),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              OutlinedButton.icon(
                key: const ValueKey('extensions-trusted-key-add'),
                onPressed: plugins.busy ? null : _addTrustedKey,
                icon: const Icon(Icons.key_rounded, size: 18),
                label: Text(context.tr('Добавить ключ')),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.xs),
          Text(
            context.tr(
              'Неподписанные плагины отклоняются. Ключ — 32 байта ed25519 в hex '
              '(64 символа); ID ключа — латиница, цифры, «.», «_», «-».',
            ),
            key: const ValueKey('extensions-trusted-keys-note'),
            style: TextStyle(
              fontSize: 11.5,
              height: 1.4,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          if (plugins.trustedKeys.isEmpty)
            Text(
              context.tr(
                'Доверенные ключи не заданы — установка подписанных плагинов '
                'невозможна, пока ключ издателя не добавлен.',
              ),
              key: const ValueKey('extensions-trusted-keys-empty'),
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            )
          else
            for (final key in plugins.trustedKeys) _buildTrustedKeyTile(key),
        ],
      ),
    );
  }

  Widget _buildPluginTile(PluginInfo plugin) {
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(extensionsControllerProvider.notifier);
    final busy = ref.read(extensionsControllerProvider).plugins.busy;
    return Container(
      key: ValueKey('extensions-plugin-${plugin.id}'),
      margin: const EdgeInsets.only(bottom: OmniSpace.sm),
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: _fieldFill(context),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: _cardBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                plugin.signedBy.isNotEmpty
                    ? Icons.verified_user_rounded
                    : Icons.gpp_bad_rounded,
                size: 20,
                color: plugin.signedBy.isNotEmpty
                    ? scheme.primary
                    : scheme.error,
              ),
              const SizedBox(width: OmniSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      plugin.version.isEmpty
                          ? plugin.name
                          : '${plugin.name} · v${plugin.version}',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      plugin.id,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Semantics(
                label: plugin.enabled
                    ? context.trArgs('Плагин {0} включён', [plugin.name])
                    : context.trArgs('Плагин {0} выключен', [plugin.name]),
                child: Switch(
                  key: ValueKey('extensions-plugin-toggle-${plugin.id}'),
                  value: plugin.enabled,
                  onChanged: busy
                      ? null
                      : (value) => unawaited(
                          notifier.setPluginEnabled(plugin.id, value),
                        ),
                ),
              ),
              IconButton(
                key: ValueKey('extensions-plugin-remove-${plugin.id}'),
                tooltip: context.trArgs('Удалить плагин {0}', [plugin.name]),
                onPressed: busy ? null : () => _removePlugin(plugin),
                icon: Icon(
                  Icons.delete_outline_rounded,
                  size: 20,
                  color: scheme.error,
                ),
              ),
            ],
          ),
          if (plugin.capabilities.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: OmniSpace.xs),
              child: Text(
                context.trArgs('Возможности: {0}', [
                  plugin.capabilities.join(', '),
                ]),
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: OmniSpace.xxs),
            child: Text(
              '${context.trArgs('Подпись: {0}', [plugin.signedBy.isEmpty ? '—' : plugin.signedBy])}${plugin.path.isEmpty ? '' : ' · ${plugin.path}'}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrustedKeyTile(TrustedPluginKey key) {
    final scheme = Theme.of(context).colorScheme;
    final busy = ref.read(extensionsControllerProvider).plugins.busy;
    return Container(
      key: ValueKey('extensions-trusted-key-${key.id}'),
      margin: const EdgeInsets.only(bottom: OmniSpace.xs),
      padding: const EdgeInsets.symmetric(
        horizontal: OmniSpace.md,
        vertical: OmniSpace.sm,
      ),
      decoration: BoxDecoration(
        color: _fieldFill(context),
        borderRadius: BorderRadius.circular(OmniRadii.md),
        border: Border.all(color: _cardBorder(context)),
      ),
      child: Row(
        children: [
          Icon(Icons.vpn_key_rounded, size: 18, color: scheme.primary),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  key.id,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  key.publicKeyHex,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: ValueKey('extensions-trusted-key-remove-${key.id}'),
            tooltip: context.trArgs('Удалить ключ {0}', [key.id]),
            onPressed: busy ? null : () => unawaited(_removeTrustedKey(key.id)),
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  // ---- Cast / DLNA section -------------------------------------------------------------------

  Widget _buildCastCard(CastState cast) {
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(extensionsControllerProvider.notifier);
    final hasDevice = cast.selected != null;
    return _ExtensionCard(
      title: 'Cast / DLNA',
      subtitle: context.tr(
        'Поиск DLNA MediaRenderer в локальной сети (SSDP), выбор устройства, '
        'локальный медиасервер для раздачи файлов и потоков и управление '
        'AVTransport (set_uri, play, pause, seek, громкость).',
      ),
      icon: Icons.cast_connected_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (cast.error != null)
            _Banner(
              text: cast.error!,
              color: scheme.error,
              icon: Icons.error_outline_rounded,
              key: const ValueKey('extensions-cast-error'),
            ),
          if (cast.info != null)
            _Banner(
              text: cast.info!,
              color: scheme.primary,
              icon: Icons.check_circle_outline_rounded,
              key: const ValueKey('extensions-cast-info'),
            ),
          if (cast.error != null || cast.info != null)
            const SizedBox(height: OmniSpace.md),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                key: const ValueKey('extensions-cast-discover'),
                onPressed: cast.discovering
                    ? null
                    : () => unawaited(notifier.discoverCastDevices()),
                icon: const Icon(Icons.wifi_find_rounded, size: 18),
                label: Text(
                  cast.discovering
                      ? context.tr('Поиск устройств…')
                      : context.tr('Найти устройства'),
                ),
              ),
              if (cast.discovering)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          if (cast.devices.isEmpty)
            Text(
              context.tr(
                'Устройства не найдены. Убедитесь, что телевизор или колонка '
                'включены и находятся в той же сети.',
              ),
              key: const ValueKey('extensions-cast-empty'),
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            )
          else
            for (final device in cast.devices)
              _buildCastDeviceTile(device, cast),
          if (cast.selected != null) ...[
            const SizedBox(height: OmniSpace.md),
            _InfoPanel(
              key: const ValueKey('extensions-cast-device-info'),
              icon: Icons.tv_rounded,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    cast.description?.friendlyName.isNotEmpty == true
                        ? cast.description!.friendlyName
                        : context.tr('Устройство выбрано'),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (cast.description?.manufacturer.isNotEmpty == true)
                        cast.description!.manufacturer,
                      if (cast.description?.modelName.isNotEmpty == true)
                        cast.description!.modelName,
                      if (cast.description?.udn.isNotEmpty == true)
                        cast.description!.udn,
                    ].join(' · '),
                    style: TextStyle(
                      fontSize: 11.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 2),
                  SelectableText(
                    cast.selected!.location,
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (cast.selected != null) ...[
            const SizedBox(height: OmniSpace.lg),
            _SubHeading(context.tr('DIAL-приложения')),
            const SizedBox(height: OmniSpace.xs),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('extensions-dial-payload'),
                    controller: _castDialPayload,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: context.tr('Payload запуска (необязательно)'),
                      prefixIcon: const Icon(
                        Icons.data_object_rounded,
                        size: 18,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: OmniSpace.sm),
                OutlinedButton.icon(
                  key: const ValueKey('extensions-dial-refresh'),
                  onPressed: cast.busy
                      ? null
                      : () => unawaited(notifier.refreshDialApps()),
                  icon: const Icon(Icons.apps_rounded, size: 18),
                  label: Text(context.tr('Загрузить приложения')),
                ),
              ],
            ),
            if (cast.dialApps.isNotEmpty) ...[
              const SizedBox(height: OmniSpace.sm),
              Wrap(
                spacing: OmniSpace.sm,
                runSpacing: OmniSpace.xs,
                children: [
                  for (var index = 0; index < cast.dialApps.length; index++)
                    ActionChip(
                      key: ValueKey('extensions-dial-app-$index'),
                      label: Text(cast.dialApps[index]),
                      onPressed: cast.busy
                          ? null
                          : () => unawaited(
                              notifier.launchDialApp(
                                cast.dialApps[index],
                                payload: _castDialPayload.text,
                              ),
                            ),
                    ),
                ],
              ),
            ],
          ],
          const SizedBox(height: OmniSpace.lg),
          _SubHeading(context.tr('Локальный медиасервер')),
          const SizedBox(height: OmniSpace.xs),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('extensions-cast-server-start'),
                onPressed: cast.busy || cast.serverBaseUrl != null
                    ? null
                    : () => unawaited(notifier.startCastMediaServer()),
                icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
                label: Text(context.tr('Запустить медиасервер')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('extensions-cast-server-stop'),
                onPressed: cast.busy || cast.serverBaseUrl == null
                    ? null
                    : () => unawaited(notifier.stopCastMediaServer()),
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: Text(context.tr('Остановить медиасервер')),
              ),
            ],
          ),
          if (cast.serverBaseUrl != null) ...[
            const SizedBox(height: OmniSpace.sm),
            SelectableText(
              cast.serverBaseUrl!,
              key: const ValueKey('extensions-cast-server-url'),
              style: TextStyle(
                fontSize: 11.5,
                fontFamily: 'monospace',
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: OmniSpace.md),
          TextField(
            key: const ValueKey('extensions-cast-file-name'),
            controller: _castFileName,
            decoration: InputDecoration(
              isDense: true,
              labelText: context.tr('Имя файла для трансляции'),
              prefixIcon: const Icon(Icons.audiotrack_rounded, size: 18),
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('extensions-cast-file-path'),
                  controller: _castFilePath,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: context.tr('Локальный путь к аудиофайлу'),
                    prefixIcon: const Icon(Icons.folder_rounded, size: 18),
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('extensions-cast-file-pick'),
                tooltip: context.tr('Выбрать аудиофайл'),
                onPressed: _pickCastFile,
                icon: const Icon(Icons.file_open_rounded),
              ),
              const SizedBox(width: OmniSpace.xxs),
              FilledButton(
                key: const ValueKey('extensions-cast-file-add'),
                onPressed: cast.busy
                    ? null
                    : () => unawaited(
                        notifier.addCastLocalFile(
                          name: _castFileName.text,
                          path: _castFilePath.text,
                        ),
                      ),
                child: Text(context.tr('Добавить файл')),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          TextField(
            key: const ValueKey('extensions-cast-proxy-name'),
            controller: _castProxyName,
            decoration: InputDecoration(
              isDense: true,
              labelText: context.tr('Имя потока (например radio)'),
              prefixIcon: const Icon(Icons.radio_rounded, size: 18),
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('extensions-cast-proxy-url'),
                  controller: _castProxyUrl,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: context.tr('URL потока (http/https)'),
                    prefixIcon: const Icon(Icons.link_rounded, size: 18),
                  ),
                ),
              ),
              const SizedBox(width: OmniSpace.sm),
              FilledButton(
                key: const ValueKey('extensions-cast-proxy-add'),
                onPressed: cast.busy
                    ? null
                    : () => unawaited(
                        notifier.addCastProxy(
                          name: _castProxyName.text,
                          url: _castProxyUrl.text,
                        ),
                      ),
                child: Text(context.tr('Добавить поток')),
              ),
            ],
          ),
          if (cast.mediaUrl != null) ...[
            const SizedBox(height: OmniSpace.md),
            _InfoPanel(
              icon: Icons.lan_rounded,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${context.tr('URL для передачи на устройство')}'
                    '${cast.mediaName == null ? '' : ': ${cast.mediaName}'}',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  SelectableText(
                    cast.mediaUrl!,
                    key: const ValueKey('extensions-cast-media-url'),
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: OmniSpace.md),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                key: const ValueKey('extensions-cast-play'),
                onPressed: cast.busy || !hasDevice || cast.mediaUrl == null
                    ? null
                    : () => unawaited(notifier.playOnCastDevice()),
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: Text(context.tr('Транслировать на устройство')),
              ),
              IconButton.outlined(
                key: const ValueKey('extensions-cast-pause'),
                tooltip: context.tr('Пауза на устройстве'),
                onPressed: hasDevice && !cast.busy
                    ? () => unawaited(notifier.castPause())
                    : null,
                icon: const Icon(Icons.pause_rounded),
              ),
              IconButton.outlined(
                key: const ValueKey('extensions-cast-stop'),
                tooltip: context.tr('Стоп на устройстве'),
                onPressed: hasDevice && !cast.busy
                    ? () => unawaited(notifier.castStopPlayback())
                    : null,
                icon: const Icon(Icons.stop_rounded),
              ),
              IconButton.outlined(
                key: const ValueKey('extensions-cast-transport'),
                tooltip: context.tr('Запросить состояние рендерера'),
                onPressed: hasDevice && !cast.busy
                    ? () => unawaited(notifier.refreshCastTransport())
                    : null,
                icon: const Icon(Icons.info_outline_rounded),
              ),
              IconButton.outlined(
                key: const ValueKey('extensions-cast-volume-get'),
                tooltip: context.tr('Узнать громкость устройства'),
                onPressed: hasDevice && !cast.busy
                    ? () => unawaited(notifier.castGetVolume())
                    : null,
                icon: const Icon(Icons.volume_up_rounded),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.sm),
          Row(
            children: [
              SizedBox(
                width: 96,
                child: TextField(
                  key: const ValueKey('extensions-cast-seek-seconds'),
                  controller: _castSeekSeconds,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: context.tr('Секунды'),
                  ),
                ),
              ),
              const SizedBox(width: OmniSpace.sm),
              OutlinedButton(
                key: const ValueKey('extensions-cast-seek'),
                onPressed: hasDevice && !cast.busy
                    ? () => unawaited(
                        notifier.castSeek(
                          int.tryParse(_castSeekSeconds.text.trim()) ?? 0,
                        ),
                      )
                    : null,
                child: Text(context.tr('Перемотка')),
              ),
              const SizedBox(width: OmniSpace.lg),
              SizedBox(
                width: 96,
                child: TextField(
                  key: const ValueKey('extensions-cast-volume-set'),
                  controller: _castVolume,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: context.tr('Громкость'),
                  ),
                ),
              ),
              const SizedBox(width: OmniSpace.sm),
              OutlinedButton(
                key: const ValueKey('extensions-cast-volume-apply'),
                onPressed: hasDevice && !cast.busy
                    ? () => unawaited(
                        notifier.castSetVolume(
                          int.tryParse(_castVolume.text.trim()) ??
                              cast.volume ??
                              50,
                        ),
                      )
                    : null,
                child: Text(context.tr('Задать')),
              ),
            ],
          ),
          if (cast.transport != null) ...[
            const SizedBox(height: OmniSpace.md),
            _InfoPanel(
              key: const ValueKey('extensions-cast-transport-info'),
              icon: Icons.sensors_rounded,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.trArgs('Состояние: {0} · {1}', [
                      cast.transport!.state.isEmpty
                          ? '—'
                          : cast.transport!.state,
                      cast.transport!.status.isEmpty
                          ? '—'
                          : cast.transport!.status,
                    ]),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (cast.transport!.mediaDuration != null)
                    Text(
                      context.trArgs('Длительность: {0}', [
                        cast.transport!.mediaDuration,
                      ]),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  if (cast.transport!.currentUri != null)
                    SelectableText(
                      'URI: ${cast.transport!.currentUri}',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (cast.volume != null) ...[
            const SizedBox(height: OmniSpace.sm),
            Text(
              context.trArgs('Громкость устройства: {0}', [cast.volume]),
              key: const ValueKey('extensions-cast-volume-value'),
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCastDeviceTile(CastDeviceInfo device, CastState cast) {
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(extensionsControllerProvider.notifier);
    final selected = cast.selected?.location == device.location;
    final title =
        device.address ??
        (device.usn.isNotEmpty ? device.usn : device.location);
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.xs),
      child: ListTile(
        key: ValueKey(
          'extensions-cast-device-${device.usn.isEmpty ? device.location : device.usn}',
        ),
        selected: selected,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.md),
          side: BorderSide(
            color: selected ? scheme.primary : _cardBorder(context),
          ),
        ),
        tileColor: selected
            ? scheme.primary.withValues(alpha: 0.10)
            : _fieldFill(context),
        leading: Icon(
          Icons.tv_rounded,
          color: selected ? scheme.primary : null,
        ),
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          [if (device.st.isNotEmpty) device.st, device.location].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
        ),
        trailing: Icon(
          selected ? Icons.check_circle_rounded : Icons.chevron_right_rounded,
          size: 18,
          color: selected ? scheme.primary : scheme.onSurfaceVariant,
        ),
        onTap: cast.busy
            ? null
            : () => unawaited(notifier.selectCastDevice(device)),
      ),
    );
  }

  // ---- Discord section -----------------------------------------------------------------------

  Widget _buildDiscordCard(DiscordConfigState discord) {
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(discordConfigProvider.notifier);
    return _ExtensionCard(
      title: 'Discord Rich Presence',
      subtitle: context.tr(
        'Необязательная интеграция: статус «слушает» с названием трека и '
        'позицией. Application ID хранится в защищённом хранилище, запросы '
        'к Discord IPC отправляются только при включённом переключателе.',
      ),
      icon: Icons.discord_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (discord.error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: OmniSpace.md),
              child: _Banner(
                text: discord.error!,
                color: scheme.error,
                icon: Icons.error_outline_rounded,
                key: const ValueKey('extensions-discord-error'),
              ),
            ),
          SwitchListTile(
            key: const ValueKey('extensions-discord-enabled'),
            contentPadding: EdgeInsets.zero,
            title: Text(
              context.tr('Включить Discord Rich Presence'),
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              discord.enabled
                  ? context.tr(
                      'Presence включён: обновления транслируются в Discord',
                    )
                  : context.tr('Presence выключен'),
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
            value: discord.enabled,
            onChanged: discord.busy
                ? null
                : (value) async {
                    await notifier.setClientId(_discordClientId.text);
                    if (!mounted) return;
                    await notifier.setEnabled(value);
                  },
          ),
          const SizedBox(height: OmniSpace.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('extensions-discord-client-id'),
                  controller: _discordClientId,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: context.tr(
                      'Application ID (из Discord Developer Portal)',
                    ),
                    prefixIcon: const Icon(Icons.badge_rounded, size: 18),
                  ),
                  onSubmitted: (value) =>
                      unawaited(notifier.setClientId(value)),
                ),
              ),
              const SizedBox(width: OmniSpace.sm),
              OutlinedButton(
                key: const ValueKey('extensions-discord-save-id'),
                onPressed: discord.busy
                    ? null
                    : () => unawaited(
                        notifier.setClientId(_discordClientId.text),
                      ),
                child: Text(context.tr('Сохранить ID')),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.sm),
          Row(
            children: [
              Icon(
                discord.available
                    ? Icons.check_circle_rounded
                    : Icons.info_outline_rounded,
                size: 16,
                color: discord.available
                    ? scheme.secondary
                    : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: OmniSpace.xs),
              Expanded(
                child: Text(
                  discord.available
                      ? context.tr('Discord IPC доступен')
                      : context.tr(
                          'Discord IPC недоступен — запустите Discord на этом ПК',
                        ),
                  key: const ValueKey('extensions-discord-availability'),
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('extensions-discord-refresh'),
                tooltip: context.tr('Проверить доступность Discord'),
                onPressed: () => unawaited(notifier.refreshAvailability()),
                icon: const Icon(Icons.refresh_rounded, size: 18),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ---- MPD section ---------------------------------------------------------------------------

  Widget _buildMpdCard(MpdUiState mpd) {
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(extensionsControllerProvider.notifier);
    final statusText = mpd.running
        ? context.trArgs('Запущен на 127.0.0.1:{0}', [
            mpd.boundPort ?? mpd.configuredPort,
          ])
        : context.trArgs('Остановлен (порт {0})', [mpd.configuredPort]);
    return _ExtensionCard(
      title: context.tr('MPD сервер'),
      subtitle: context.tr(
        'Локальный MPD-сервер (только 127.0.0.1) для управления плеером из '
        'ncmpcpp, MPDroid и других MPD-клиентов. Состояние очереди и плеера '
        'обновляется каждые 400 мс, команды клиентов применяются к плееру.',
      ),
      icon: Icons.dns_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (mpd.error != null)
            _Banner(
              text: mpd.error!,
              color: scheme.error,
              icon: Icons.error_outline_rounded,
              key: const ValueKey('extensions-mpd-error'),
            ),
          if (mpd.info != null)
            _Banner(
              text: mpd.info!,
              color: scheme.primary,
              icon: Icons.check_circle_outline_rounded,
              key: const ValueKey('extensions-mpd-info'),
            ),
          if (mpd.error != null || mpd.info != null)
            const SizedBox(height: OmniSpace.md),
          SwitchListTile(
            key: const ValueKey('extensions-mpd-enabled'),
            contentPadding: EdgeInsets.zero,
            title: Text(
              context.tr('MPD сервер включён'),
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              statusText,
              key: const ValueKey('extensions-mpd-status'),
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
            value: mpd.enabled,
            onChanged: (value) async {
              if (value) {
                final parsed = int.tryParse(_mpdPort.text.trim());
                if (parsed != null && parsed != mpd.configuredPort) {
                  await notifier.setMpdPort(parsed);
                }
              }
              if (!mounted) return;
              await notifier.setMpdEnabled(value);
            },
          ),
          const SizedBox(height: OmniSpace.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              SizedBox(
                width: 180,
                child: TextField(
                  key: const ValueKey('extensions-mpd-port'),
                  controller: _mpdPort,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: context.tr('Порт (1024–65535)'),
                    prefixIcon: const Icon(
                      Icons.settings_ethernet_rounded,
                      size: 18,
                    ),
                  ),
                  onSubmitted: (value) => unawaited(
                    notifier.setMpdPort(int.tryParse(value.trim()) ?? 0),
                  ),
                ),
              ),
              const SizedBox(width: OmniSpace.sm),
              OutlinedButton(
                key: const ValueKey('extensions-mpd-port-save'),
                onPressed: () => unawaited(
                  notifier.setMpdPort(int.tryParse(_mpdPort.text.trim()) ?? 0),
                ),
                child: Text(context.tr('Применить порт')),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('extensions-mpd-start'),
                onPressed: mpd.running
                    ? null
                    : () => unawaited(notifier.setMpdEnabled(true)),
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: Text(context.tr('Запустить')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('extensions-mpd-stop'),
                onPressed: mpd.running
                    ? () => unawaited(notifier.stopMpd())
                    : null,
                icon: const Icon(Icons.stop_rounded, size: 18),
                label: Text(context.tr('Остановить')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TrustedKeyDialog extends StatefulWidget {
  const _TrustedKeyDialog();

  @override
  State<_TrustedKeyDialog> createState() => _TrustedKeyDialogState();
}

class _TrustedKeyDialogState extends State<_TrustedKeyDialog> {
  final _id = TextEditingController();
  final _hex = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _id.dispose();
    _hex.dispose();
    super.dispose();
  }

  void _submit() {
    final id = _id.text.trim();
    if (!isValidTrustedKeyId(id)) {
      setState(
        () => _error = context.tr(
          'ID ключа: латинские буквы, цифры, «.», «_», «-» (1–64 символа)',
        ),
      );
      return;
    }
    final hexError = trustedKeyHexError(_hex.text);
    if (hexError != null) {
      setState(() => _error = hexError);
      return;
    }
    Navigator.of(context).pop((id: id, publicKeyHex: _hex.text));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(context.tr('Добавить доверенный ключ')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.tr(
                  'Плагины, подписанные этим ключом ed25519, будут приниматься. '
                  'Неподписанные плагины отклоняются.',
                ),
                style: const TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('extensions-trusted-key-id-field'),
                controller: _id,
                autofocus: true,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: context.tr('ID ключа издателя'),
                  hintText: 'publisher-id',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('extensions-trusted-key-hex-field'),
                controller: _hex,
                maxLines: 2,
                style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                decoration: InputDecoration(
                  isDense: true,
                  labelText: context.tr(
                    'Публичный ключ ed25519 (64 hex-символа)',
                  ),
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    context.tr(_error!),
                    key: const ValueKey('extensions-trusted-key-error'),
                    style: TextStyle(fontSize: 12, color: scheme.error),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('extensions-trusted-key-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('Отмена')),
        ),
        FilledButton(
          key: const ValueKey('extensions-trusted-key-confirm'),
          onPressed: _submit,
          child: Text(context.tr('Добавить')),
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

class _IntroBanner extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.lg),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(scheme.surfaceContainerHigh, scheme.primary, 0.28)!,
            Color.lerp(scheme.surfaceContainerHigh, scheme.secondary, 0.18)!,
          ],
        ),
        border: Border.all(color: _cardBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr('Расширения OmniMusic'),
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: OmniSpace.xs),
          Text(
            context.tr(
              'Плагины источников, трансляция Cast / DLNA, Discord Rich Presence '
              'и MPD-сервер. Все интеграции работают локально и по явному включению.',
            ),
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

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

class _SubHeading extends StatelessWidget {
  const _SubHeading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}

class _ExtensionCard extends StatelessWidget {
  const _ExtensionCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.child,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = _isDark(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.xl),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: dark ? 0.075 : 0.82),
            Colors.white.withValues(alpha: dark ? 0.045 : 0.66),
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
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: OmniSpace.xs),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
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

class _InfoPanel extends StatelessWidget {
  const _InfoPanel({super.key, required this.icon, required this.child});

  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.20)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: scheme.primary),
          const SizedBox(width: OmniSpace.sm),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    super.key,
    required this.text,
    required this.color,
    required this.icon,
  });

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
          Expanded(
            child: Text(
              context.tr(text),
              style: const TextStyle(fontSize: 12.2),
            ),
          ),
        ],
      ),
    );
  }
}
