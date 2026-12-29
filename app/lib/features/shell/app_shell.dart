import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_intents.dart';
import '../../core/app_settings.dart';
import '../../core/platform_services.dart';
import '../../core/providers.dart';
import '../../widgets/mini_player.dart';
import '../../widgets/vpn_header_toggle.dart';
import '../dsp/dsp_controller.dart';
import '../home_wave/home_wave_page.dart';
import '../library/library_page.dart';
import '../library/local_library_controller.dart';
import '../player/car_mode_page.dart';
import '../player/player_controller.dart';
import '../radio/radio_page.dart';
import '../radio/radio_tools_controller.dart';
import '../trackers/tracker_controller.dart';
import '../search/search_page.dart';
import '../sync/sync_controller.dart';
import '../vpn/vpn_controller.dart';
import '../wave/wave_controller.dart';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  static const _destinations = [
    (icon: Icons.waves_rounded, label: 'Волна'),
    (icon: Icons.search_rounded, label: 'Поиск'),
    (icon: Icons.library_music_rounded, label: 'Медиатека'),
    (icon: Icons.radio_rounded, label: 'Радио'),
  ];

  static const _pages = [
    HomeWavePage(),
    SearchPage(),
    LibraryPage(),
    RadioPage(),
  ];

  StreamSubscription<bool>? _proximitySub;
  StreamSubscription<String>? _deepLinkSub;
  bool _pocketCovered = false;
  bool _intentsHandled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await ref.read(appSettingsProvider.notifier).load();
      if (!mounted) return;
      final platform = ref.read(platformServicesProvider);
      await platform.setVolumeKeyControls(
        ref.read(appSettingsProvider).volumeKeysMedia,
      );
      if (!mounted) return;
      await platform.setDynamicShortcuts(const [
        AppShortcutEntry(
          id: 'wave',
          shortLabel: 'Волна',
          longLabel: 'Моя волна',
          deepLink: 'omnimusic://wave',
        ),
        AppShortcutEntry(
          id: 'search',
          shortLabel: 'Поиск',
          longLabel: 'Поиск музыки',
          deepLink: 'omnimusic://search?q=',
        ),
        AppShortcutEntry(
          id: 'radio',
          shortLabel: 'Радио',
          longLabel: 'Интернет-радио',
          deepLink: 'omnimusic://radio',
        ),
        AppShortcutEntry(
          id: 'sync',
          shortLabel: 'Синхрон',
          longLabel: 'Синхронизация и LAN',
          deepLink: 'omnimusic://sync',
        ),
      ]);
      if (!mounted) return;
      _proximitySub = platform.proximityNear.listen((near) {
        if (!mounted) return;
        final enabled = ref.read(appSettingsProvider).pocketLockEnabled;
        final next = enabled && near;
        if (next != _pocketCovered) {
          setState(() => _pocketCovered = next);
        }
      });
      _deepLinkSub = platform.deepLinks.listen(_handleDeepLink);
      final initial = await platform.initialDeepLink();
      if (!mounted) return;
      if (initial != null) _handleDeepLink(initial);
      try {
        await ref.read(vpnControllerProvider.notifier).initialize();
        if (!mounted) return;
        await ref.read(localLibraryProvider.notifier).loadFromDatabase();
        if (!mounted) return;
        await ref
            .read(dspControllerProvider.notifier)
            .load(applyToEngine: true);
        if (!mounted) return;
        await ref.read(waveControllerProvider.notifier).refresh();
        if (!mounted) return;
        await ref.read(radioToolsControllerProvider.notifier).refresh();
      } catch (error) {
        debugPrint('OmniMusic: startup refresh failed: $error');
      }
      if (!mounted) return;
      try {
        final trackers = ref.read(trackerControllerProvider.notifier);
        await trackers.refreshStatus();
        unawaited(trackers.flushQueue());
      } catch (error) {
        debugPrint('OmniMusic: tracker queue refresh failed: $error');
      }
      if (!mounted) return;
      _runStartupIntents();
    });
  }

  @override
  void dispose() {
    _proximitySub?.cancel();
    _deepLinkSub?.cancel();
    super.dispose();
  }

  void _runStartupIntents() {
    if (_intentsHandled) return;
    _intentsHandled = true;
    final args = ref.read(startupArgsProvider);
    for (final action in parseCliArgs(args)) {
      _executeIntent(action);
    }
  }

  void _handleDeepLink(String url) {
    final action = parseOmniUri(url);
    if (action != null) _executeIntent(action);
  }

  void _executeIntent(OmniIntentAction action) {
    switch (action) {
      case OmniPlayIntent():
        if (action.kind == 'local' && action.url.startsWith('file://')) {
          final path = Uri.parse(action.url).toFilePath();
          final item = PlayerQueueItem(
            id: 'cli:${DateTime.now().millisecondsSinceEpoch}',
            title: action.title,
            artists: const ['Локальный файл'],
            kind: PlaybackKind.local,
            localPath: path,
            sourceBadge: 'Локально',
          );
          unawaited(ref.read(playerControllerProvider.notifier).playItem(item));
        } else {
          unawaited(
            ref
                .read(playerControllerProvider.notifier)
                .playItem(
                  PlayerQueueItem.fromRadio(
                    id: 'intent-${DateTime.now().millisecondsSinceEpoch}',
                    name: action.title,
                    streamUrl: action.url,
                    countryCode: 'XX',
                    codec: 'MP3',
                    bitrateKbps: 128,
                  ),
                ),
          );
        }
      case OmniSearchIntent():
        final ctx = _navigatorKey.currentContext;
        if (ctx != null) {
          ctx.go('/');
        } else {
          ref.read(tabIndexProvider.notifier).select(1);
        }
        ref.read(pendingSearchQueryProvider.notifier).setQuery(action.query);
      case OmniNavigateIntent():
        final ctx = _navigatorKey.currentContext;
        if (ctx != null) {
          if (action.route == '/') {
            ctx.go('/');
          } else {
            ctx.push(action.route);
          }
        }
      case OmniNextIntent():
        unawaited(ref.read(playerControllerProvider.notifier).next());
      case OmniHudIntent():
        unawaited(_setHud(action.enabled));
      case OmniPairIntent():
        ref
            .read(syncControllerProvider.notifier)
            .setPeer('${action.addr}:${action.port}');
        final ctx = _navigatorKey.currentContext;
        if (ctx != null) unawaited(ctx.push('/sync'));
      case OmniAlarmIntent():
        unawaited(
          action.id.isEmpty
              ? ref
                    .read(radioToolsControllerProvider.notifier)
                    .checkAlarms(DateTime.now())
              : ref
                    .read(radioToolsControllerProvider.notifier)
                    .fireAlarm(id: action.id),
        );
    }
  }

  Future<void> _setHud(bool enabled) async {
    final platform = ref.read(platformServicesProvider);
    if (Platform.isWindows) {
      await platform.setDesktopHud(enabled: enabled);
    }
    if (!mounted) return;
    if (enabled) {
      unawaited(context.push('/hud'));
    } else if (context.canPop()) {
      context.pop();
    }
  }

  final _navigatorKey = GlobalKey<NavigatorState>();

  Future<void> _openCommandPalette() async {
    final action = await showDialog<_PaletteAction>(
      context: context,
      builder: (context) => const _CommandPaletteDialog(),
    );
    if (action == null || !mounted) return;
    switch (action.kind) {
      case _PaletteKind.route:
        unawaited(context.push(action.value));
      case _PaletteKind.tab:
        ref.read(tabIndexProvider.notifier).select(int.parse(action.value));
      case _PaletteKind.player:
        final controller = ref.read(playerControllerProvider.notifier);
        if (action.value == 'toggle') await controller.togglePlayPause();
        if (action.value == 'next') await controller.next();
        if (action.value == 'prev') await controller.previous();
        if (action.value == 'lyrics') await controller.toggleLyrics();
      case _PaletteKind.hud:
        await _setHud(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tab = ref.watch(tabIndexProvider);
    final settings = ref.watch(appSettingsProvider);
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 1000;
    void select(int index) => ref.read(tabIndexProvider.notifier).select(index);

    ref.listen<AppSettingsState>(appSettingsProvider, (previous, next) {
      final platform = ref.read(platformServicesProvider);
      if (previous?.volumeKeysMedia != next.volumeKeysMedia) {
        unawaited(platform.setVolumeKeyControls(next.volumeKeysMedia));
      }
      if (!next.pocketLockEnabled && _pocketCovered) {
        setState(() => _pocketCovered = false);
      }
    });

    if (settings.carMode) {
      return const CarModePage();
    }

    final body = IndexedStack(
      index: tab.clamp(0, _pages.length - 1),
      children: _pages,
    );

    final shell = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _openCommandPalette,
        const SingleActivator(LogicalKeyboardKey.keyH, control: true): () =>
            _setHud(true),
        const SingleActivator(LogicalKeyboardKey.keyL, control: true): () =>
            ref.read(playerControllerProvider.notifier).toggleLyrics(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: const ValueKey('app-shell'),
          appBar: AppBar(
            title: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.graphic_eq_rounded, color: Color(0xFF7C5CFF)),
                SizedBox(width: 8),
                Text('OmniMusic'),
              ],
            ),
            actions: [
              IconButton(
                key: const ValueKey('shell-command-palette'),
                tooltip: 'Команды (Ctrl+K)',
                onPressed: _openCommandPalette,
                icon: const Icon(Icons.keyboard_command_key_rounded),
              ),
              const VpnHeaderToggle(),
              PopupMenuButton<String>(
                key: const ValueKey('main-menu'),
                tooltip: 'Меню',
                onSelected: (value) {
                  if (value == 'vpn') context.push('/vpn');
                  if (value == 'diagnostics') context.push('/diagnostics');
                  if (value == 'wave') context.push('/wave');
                  if (value == 'dsp') context.push('/dsp');
                  if (value == 'downloads') context.push('/downloads');
                  if (value == 'clips') context.push('/clips');
                  if (value == 'podcasts') context.push('/podcasts');
                  if (value == 'playlists') context.push('/playlists');
                  if (value == 'tools') context.push('/tools');
                  if (value == 'qr') context.push('/qr');
                  if (value == 'radio') context.push('/radio-tools');
                  if (value == 'sync') context.push('/sync');
                  if (value == 'settings') context.push('/settings');
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    value: 'wave',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.waves_rounded),
                      title: Text('Моя волна, вкусы и плейлисты'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'dsp',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.tune_rounded),
                      title: Text('DSP и эквалайзер'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'downloads',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.download_rounded),
                      title: Text('Загрузки, хранилище и аудит'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'clips',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.movie_rounded),
                      title: Text('Клипы и PiP'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'podcasts',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.podcasts_rounded),
                      title: Text('Подкасты и аудиокниги'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'playlists',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.queue_music_rounded),
                      title: Text('Плейлисты и экспорт'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'tools',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.lyrics_rounded),
                      title: Text('Тексты, аккорды, теги и импорт'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'qr',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.qr_code_2_rounded),
                      title: Text('QR-перенос и пейринг'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'radio',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.radio_rounded),
                      title: Text('Радио: каталог, запись, будильники'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'sync',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.sync_rounded),
                      title: Text('Синхронизация, бэкап и LAN'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'settings',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.system_update_rounded),
                      title: Text('Обновления, сервисы и настройки'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'vpn',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.vpn_lock_rounded),
                      title: Text('VPN и узлы'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'diagnostics',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.health_and_safety_rounded),
                      title: Text('Здоровье и краш-логи'),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: Stack(
            children: [
              wide
                  ? Row(
                      children: [
                        NavigationRail(
                          selectedIndex: tab,
                          onDestinationSelected: select,
                          labelType: NavigationRailLabelType.all,
                          destinations: [
                            for (final d in _destinations)
                              NavigationRailDestination(
                                icon: Icon(d.icon),
                                label: Text(d.label),
                              ),
                          ],
                        ),
                        const VerticalDivider(
                          width: 1,
                          color: Color(0xFF172033),
                        ),
                        Expanded(child: body),
                      ],
                    )
                  : body,
              if (_pocketCovered && settings.pocketLockEnabled)
                Positioned.fill(
                  child: Material(
                    key: const ValueKey('pocket-lock-overlay'),
                    color: Colors.black,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.lock_rounded,
                            size: 56,
                            color: Colors.white70,
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'Pocket Lock: экран закрыт датчиком приближения',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton(
                            key: const ValueKey('pocket-lock-unlock'),
                            onPressed: () =>
                                setState(() => _pocketCovered = false),
                            child: const Text('Разблокировать'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
          bottomNavigationBar: wide
              ? const MiniPlayer()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const MiniPlayer(),
                    NavigationBar(
                      selectedIndex: tab,
                      onDestinationSelected: select,
                      destinations: [
                        for (final d in _destinations)
                          NavigationDestination(
                            icon: Icon(d.icon),
                            label: d.label,
                          ),
                      ],
                    ),
                  ],
                ),
        ),
      ),
    );
    return KeyedSubtree(key: _navigatorKey, child: shell);
  }
}

enum _PaletteKind { route, tab, player, hud }

class _PaletteAction {
  const _PaletteAction(this.kind, this.value, this.label, this.icon);
  final _PaletteKind kind;
  final String value;
  final String label;
  final IconData icon;
}

class _CommandPaletteDialog extends StatefulWidget {
  const _CommandPaletteDialog();

  @override
  State<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<_CommandPaletteDialog> {
  static const _actions = [
    _PaletteAction(
      _PaletteKind.tab,
      '0',
      'Волна (главная)',
      Icons.waves_rounded,
    ),
    _PaletteAction(_PaletteKind.tab, '1', 'Поиск', Icons.search_rounded),
    _PaletteAction(
      _PaletteKind.tab,
      '2',
      'Медиатека',
      Icons.library_music_rounded,
    ),
    _PaletteAction(_PaletteKind.tab, '3', 'Радио', Icons.radio_rounded),
    _PaletteAction(
      _PaletteKind.player,
      'toggle',
      'Играть / Пауза',
      Icons.play_arrow_rounded,
    ),
    _PaletteAction(
      _PaletteKind.player,
      'next',
      'Следующий трек',
      Icons.skip_next_rounded,
    ),
    _PaletteAction(
      _PaletteKind.player,
      'prev',
      'Предыдущий трек',
      Icons.skip_previous_rounded,
    ),
    _PaletteAction(
      _PaletteKind.player,
      'lyrics',
      'Текст песни',
      Icons.lyrics_rounded,
    ),
    _PaletteAction(
      _PaletteKind.hud,
      'hud',
      'Mini-HUD',
      Icons.picture_in_picture_alt_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/wave',
      'Моя волна и плейлисты',
      Icons.waves_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/dsp',
      'DSP и эквалайзер',
      Icons.tune_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/downloads',
      'Загрузки и хранилище',
      Icons.download_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/clips',
      'Клипы и PiP',
      Icons.movie_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/tools',
      'Тексты, аккорды и импорт',
      Icons.lyrics_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/podcasts',
      'Подкасты и аудиокниги',
      Icons.podcasts_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/playlists',
      'Плейлисты и экспорт',
      Icons.queue_music_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/qr',
      'QR-перенос и пейринг',
      Icons.qr_code_2_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/radio-tools',
      'Радио: запись и будильники',
      Icons.radio_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/sync',
      'Синхронизация и LAN',
      Icons.sync_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/settings',
      'Настройки и обновления',
      Icons.settings_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/vpn',
      'VPN и узлы',
      Icons.vpn_lock_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/diagnostics',
      'Диагностика и краш-логи',
      Icons.health_and_safety_rounded,
    ),
  ];

  String _query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = _actions
        .where((a) => a.label.toLowerCase().contains(_query.toLowerCase()))
        .toList();
    return AlertDialog(
      key: const ValueKey('command-palette'),
      title: const Text('Команды · Ctrl+K'),
      content: SizedBox(
        width: 440,
        height: 360,
        child: Column(
          children: [
            TextField(
              key: const ValueKey('command-palette-field'),
              autofocus: true,
              decoration: const InputDecoration(
                isDense: true,
                hintText: 'Поиск команды…',
              ),
              onChanged: (value) => setState(() => _query = value),
              onSubmitted: (_) {
                if (filtered.isNotEmpty) {
                  Navigator.of(context).pop(filtered.first);
                }
              },
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.builder(
                itemCount: filtered.length,
                itemBuilder: (context, index) {
                  final action = filtered[index];
                  return ListTile(
                    key: ValueKey('command-palette-item-$index'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(action.icon, size: 20),
                    title: Text(action.label),
                    onTap: () => Navigator.of(context).pop(action),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
