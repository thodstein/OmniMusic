import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_intents.dart';
import '../../core/app_settings.dart';
import '../../core/platform_services.dart';
import '../../core/providers.dart';
import '../../widgets/mini_player.dart';
import '../../widgets/now_playing_panel.dart';
import '../../widgets/vpn_header_toggle.dart';
import '../dsp/dsp_controller.dart';
import '../home_wave/home_wave_page.dart';
import '../library/library_page.dart';
import '../library/local_library_controller.dart';
import '../player/car_mode_page.dart';
import '../player/player_controller.dart';
import '../radio/radio_page.dart';
import '../radio/radio_tools_controller.dart';
import '../search/search_page.dart';
import '../sync/sync_controller.dart';
import '../trackers/tracker_controller.dart';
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

  static const _libraryShortcuts = [
    (icon: Icons.queue_music_rounded, label: 'Плейлисты', route: '/playlists'),
    (icon: Icons.podcasts_rounded, label: 'Подкасты', route: '/podcasts'),
    (icon: Icons.download_rounded, label: 'Загрузки', route: '/downloads'),
    (icon: Icons.waves_rounded, label: 'Моя волна', route: '/wave'),
  ];

  static const _systemShortcuts = [
    (icon: Icons.tune_rounded, label: 'Инструменты', route: '/tools'),
    (icon: Icons.sync_rounded, label: 'Синхронизация', route: '/sync'),
    (icon: Icons.settings_rounded, label: 'Настройки', route: '/settings'),
  ];

  static const _wideBreakpoint = 1000.0;
  static const _nowPlayingPanelBreakpoint = 1380.0;

  static const _pages = [
    HomeWavePage(),
    SearchPage(),
    LibraryPage(),
    RadioPage(),
  ];

  static const _menuItems = [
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
  ];

  static const _menuRoutes = {
    'vpn': '/vpn',
    'diagnostics': '/diagnostics',
    'wave': '/wave',
    'dsp': '/dsp',
    'downloads': '/downloads',
    'clips': '/clips',
    'podcasts': '/podcasts',
    'playlists': '/playlists',
    'tools': '/tools',
    'qr': '/qr',
    'radio': '/radio-tools',
    'sync': '/sync',
    'settings': '/settings',
  };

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

  void _onMenuSelected(String value) {
    final route = _menuRoutes[value];
    if (route != null) context.push(route);
  }

  Widget _buildMainMenu() {
    return PopupMenuButton<String>(
      key: const ValueKey('main-menu'),
      tooltip: 'Меню',
      onSelected: _onMenuSelected,
      itemBuilder: (context) => _menuItems,
    );
  }

  Widget _buildPocketOverlay() {
    return Material(
      key: const ValueKey('pocket-lock-overlay'),
      color: Colors.black,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lock_rounded, size: 56, color: Colors.white70),
            const SizedBox(height: 12),
            const Text(
              'Pocket Lock: экран закрыт датчиком приближения',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              key: const ValueKey('pocket-lock-unlock'),
              onPressed: () => setState(() => _pocketCovered = false),
              child: const Text('Разблокировать'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBrandMark(ColorScheme scheme) {
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [scheme.primary, scheme.secondary],
        ),
      ),
      alignment: Alignment.center,
      child: Icon(Icons.graphic_eq_rounded, color: scheme.onPrimary, size: 20),
    );
  }

  AppBar _buildMobileAppBar(ColorScheme scheme) {
    return AppBar(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildBrandMark(scheme),
          const SizedBox(width: 10),
          const Text('OmniMusic'),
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
        _buildMainMenu(),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _buildMobileNavigation(
    ColorScheme scheme,
    int index,
    void Function(int) select,
  ) {
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant, width: 1)),
      ),
      child: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: select,
        height: 68,
        elevation: 0,
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        indicatorColor: scheme.primary.withValues(alpha: 0.22),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        destinations: [
          for (final d in _destinations)
            NavigationDestination(icon: Icon(d.icon), label: d.label),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tab = ref.watch(tabIndexProvider);
    final settings = ref.watch(appSettingsProvider);
    final scheme = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= _wideBreakpoint;
    final showNowPlayingPanel = width >= _nowPlayingPanelBreakpoint;
    final index = tab.clamp(0, _pages.length - 1);
    void select(int next) => ref.read(tabIndexProvider.notifier).select(next);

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

    final pages = IndexedStack(index: index, children: _pages);
    final showPocketOverlay = _pocketCovered && settings.pocketLockEnabled;
    final pocketOverlay = showPocketOverlay
        ? Positioned.fill(child: _buildPocketOverlay())
        : null;

    final Widget scaffold;
    if (wide) {
      scaffold = Scaffold(
        key: const ValueKey('app-shell'),
        body: Stack(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _DesktopSidebar(selectedIndex: index, onSelect: select),
                VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: scheme.outlineVariant,
                ),
                Expanded(
                  child: Column(
                    children: [
                      _DesktopTopBar(
                        title: _destinations[index].label,
                        onOpenPalette: _openCommandPalette,
                        menu: _buildMainMenu(),
                      ),
                      Expanded(child: pages),
                    ],
                  ),
                ),
                if (showNowPlayingPanel) const NowPlayingPanel(),
              ],
            ),
            ?pocketOverlay,
          ],
        ),
        bottomNavigationBar: const MiniPlayer(),
      );
    } else {
      scaffold = Scaffold(
        key: const ValueKey('app-shell'),
        appBar: _buildMobileAppBar(scheme),
        body: Stack(children: [pages, ?pocketOverlay]),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const MiniPlayer(),
            _buildMobileNavigation(scheme, index, select),
          ],
        ),
      );
    }

    final shell = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _openCommandPalette,
        const SingleActivator(LogicalKeyboardKey.keyH, control: true): () =>
            _setHud(true),
        const SingleActivator(LogicalKeyboardKey.keyL, control: true): () =>
            ref.read(playerControllerProvider.notifier).toggleLyrics(),
      },
      child: Focus(autofocus: true, child: scaffold),
    );
    return KeyedSubtree(key: _navigatorKey, child: shell);
  }
}

class _DesktopSidebar extends StatelessWidget {
  const _DesktopSidebar({required this.selectedIndex, required this.onSelect});

  final int selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('desktop-sidebar'),
      width: 248,
      color: scheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [scheme.primary, scheme.secondary],
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.graphic_eq_rounded,
                    size: 20,
                    color: scheme.onPrimary,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'OmniMusic',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < _AppShellState._destinations.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: _SidebarNavItem(
                        key: ValueKey('sidebar-nav-$i'),
                        icon: _AppShellState._destinations[i].icon,
                        label: _AppShellState._destinations[i].label,
                        selected: selectedIndex == i,
                        onTap: () => onSelect(i),
                      ),
                    ),
                  const _SidebarSectionLabel(label: 'БИБЛИОТЕКА'),
                  for (final entry in _AppShellState._libraryShortcuts)
                    _SidebarRouteItem(
                      key: ValueKey('sidebar-route-${entry.route}'),
                      icon: entry.icon,
                      label: entry.label,
                      onTap: () => context.push(entry.route),
                    ),
                  const _SidebarSectionLabel(label: 'СИСТЕМА'),
                  for (final entry in _AppShellState._systemShortcuts)
                    _SidebarRouteItem(
                      key: ValueKey('sidebar-route-${entry.route}'),
                      icon: entry.icon,
                      label: entry.label,
                      onTap: () => context.push(entry.route),
                    ),
                ],
              ),
            ),
          ),
          const _SidebarVpnCard(),
        ],
      ),
    );
  }
}

class _SidebarSectionLabel extends StatelessWidget {
  const _SidebarSectionLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 18, 12, 8),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
        ),
      ),
    );
  }
}

class _SidebarNavItem extends StatefulWidget {
  const _SidebarNavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SidebarNavItem> createState() => _SidebarNavItemState();
}

class _SidebarNavItemState extends State<_SidebarNavItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final primary = scheme.primary;
    final selected = widget.selected;
    final foreground = selected ? primary : scheme.onSurfaceVariant;
    final background = selected
        ? primary.withValues(alpha: 0.18)
        : (_hover
              ? scheme.onSurface.withValues(alpha: 0.05)
              : Colors.transparent);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        height: 44,
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected
                ? primary.withValues(alpha: 0.35)
                : Colors.transparent,
            width: 1,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: widget.onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Icon(widget.icon, size: 20, color: foreground),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w600,
                        letterSpacing: -0.1,
                        color: foreground,
                      ),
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

class _SidebarRouteItem extends StatefulWidget {
  const _SidebarRouteItem({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  State<_SidebarRouteItem> createState() => _SidebarRouteItemState();
}

class _SidebarRouteItemState extends State<_SidebarRouteItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Material(
          color: _hover
              ? scheme.onSurface.withValues(alpha: 0.05)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: widget.onTap,
            child: SizedBox(
              height: 38,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Icon(
                      widget.icon,
                      size: 18,
                      color: _hover
                          ? scheme.onSurface
                          : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        widget.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: _hover
                              ? scheme.onSurface
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarVpnCard extends StatelessWidget {
  const _SidebarVpnCard();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      key: const ValueKey('sidebar-vpn-card'),
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0C111C) : scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        children: [
          const VpnHeaderToggle(),
          const SizedBox(width: 4),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => context.push('/vpn'),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'VPN',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      'Маршрутизация',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DesktopTopBar extends StatelessWidget {
  const _DesktopTopBar({
    required this.title,
    required this.onOpenPalette,
    required this.menu,
  });

  final String title;
  final VoidCallback onOpenPalette;
  final Widget menu;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('desktop-top-bar'),
      height: 56,
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
      ),
      padding: const EdgeInsets.only(left: 24, right: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
                color: scheme.onSurface,
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('shell-command-palette'),
            tooltip: 'Команды (Ctrl+K)',
            onPressed: onOpenPalette,
            icon: const Icon(Icons.keyboard_command_key_rounded),
          ),
          menu,
          const SizedBox(width: 4),
        ],
      ),
    );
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
