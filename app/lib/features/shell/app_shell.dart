import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_intents.dart';
import '../../core/app_settings.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../core/platform_services.dart';
import '../../core/providers.dart';
import '../../widgets/aurora_backdrop.dart';
import '../../widgets/floating_mini_player.dart';
import '../../widgets/mini_player.dart';
import '../../widgets/now_playing_panel.dart';
import '../../widgets/omni_density.dart';
import '../../widgets/vpn_header_toggle.dart';
import '../dsp/dsp_controller.dart';
import '../extensions/extensions_controller.dart';
import '../home_wave/home_wave_page.dart';
import '../library/library_page.dart';
import '../library/local_library_controller.dart';
import '../player/car_mode_page.dart';
import '../player/player_controller.dart';
import '../radio/radio_page.dart';
import '../radio/radio_tools_controller.dart';
import '../search/search_page.dart';
import '../settings/sources_controller.dart';
import '../sync/sync_controller.dart';
import '../trackers/tracker_controller.dart';
import '../updater/update_controller.dart';
import '../updater/update_prompt.dart';
import '../ux/onboarding_overlay.dart';
import '../vpn/vpn_controller.dart';
import '../wave/wave_controller.dart';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell>
    with WidgetsBindingObserver {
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

  static const _toolShortcuts = [
    (icon: Icons.graphic_eq_rounded, label: 'DSP', route: '/dsp'),
    (icon: Icons.tune_rounded, label: 'Инструменты', route: '/tools'),
    (icon: Icons.sync_rounded, label: 'Синхронизация', route: '/sync'),
  ];

  static const _systemShortcuts = [
    (icon: Icons.vpn_lock_rounded, label: 'VPN', route: '/vpn'),
    (icon: Icons.settings_rounded, label: 'Настройки', route: '/settings'),
    (
      icon: Icons.health_and_safety_rounded,
      label: 'Диагностика',
      route: '/diagnostics',
    ),
  ];

  /// Secondary destinations grouped for the mobile end drawer and desktop groups.
  static const _secondaryGroups = <({String title, List<_RouteEntry> items})>[
    (
      title: 'Библиотека',
      items: [
        _RouteEntry(
          icon: Icons.queue_music_rounded,
          label: 'Плейлисты',
          route: '/playlists',
        ),
        _RouteEntry(
          icon: Icons.download_rounded,
          label: 'Загрузки',
          route: '/downloads',
        ),
        _RouteEntry(
          icon: Icons.podcasts_rounded,
          label: 'Подкасты',
          route: '/podcasts',
        ),
        _RouteEntry(
          icon: Icons.movie_rounded,
          label: 'Клипы и PiP',
          route: '/clips',
        ),
      ],
    ),
    (
      title: 'Инструменты',
      items: [
        _RouteEntry(
          icon: Icons.graphic_eq_rounded,
          label: 'DSP и эквалайзер',
          route: '/dsp',
        ),
        _RouteEntry(
          icon: Icons.radio_rounded,
          label: 'Радио-инструменты',
          route: '/radio-tools',
        ),
        _RouteEntry(
          icon: Icons.tune_rounded,
          label: 'Инструменты',
          route: '/tools',
        ),
        _RouteEntry(
          icon: Icons.sync_rounded,
          label: 'Синхронизация',
          route: '/sync',
        ),
      ],
    ),
    (
      title: 'Система',
      items: [
        _RouteEntry(
          icon: Icons.vpn_lock_rounded,
          label: 'VPN и узлы',
          route: '/vpn',
        ),
        _RouteEntry(
          icon: Icons.health_and_safety_rounded,
          label: 'Диагностика',
          route: '/diagnostics',
        ),
        _RouteEntry(
          icon: Icons.settings_rounded,
          label: 'Настройки',
          route: '/settings',
        ),
        _RouteEntry(
          icon: Icons.picture_in_picture_alt_rounded,
          label: 'HUD',
          route: '/hud',
        ),
        _RouteEntry(
          icon: Icons.qr_code_2_rounded,
          label: 'QR-перенос',
          route: '/qr',
        ),
      ],
    ),
  ];

  static const _wideBreakpoint = OmniBreakpoints.shell;
  static const _nowPlayingPanelBreakpoint = OmniBreakpoints.nowPlayingPanel;

  static const _pages = [
    HomeWavePage(),
    SearchPage(),
    LibraryPage(),
    RadioPage(),
  ];

  static List<PopupMenuItem<String>> _menuItems(BuildContext context) => [
    PopupMenuItem(
      value: 'wave',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.waves_rounded),
        title: Text(context.tr('Моя волна, вкусы и плейлисты')),
      ),
    ),
    PopupMenuItem(
      value: 'dsp',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.tune_rounded),
        title: Text(context.tr('DSP и эквалайзер')),
      ),
    ),
    PopupMenuItem(
      value: 'downloads',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.download_rounded),
        title: Text(context.tr('Загрузки, хранилище и аудит')),
      ),
    ),
    PopupMenuItem(
      value: 'clips',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.movie_rounded),
        title: Text(context.tr('Клипы и PiP')),
      ),
    ),
    PopupMenuItem(
      value: 'podcasts',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.podcasts_rounded),
        title: Text(context.tr('Подкасты и аудиокниги')),
      ),
    ),
    PopupMenuItem(
      value: 'playlists',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.queue_music_rounded),
        title: Text(context.tr('Плейлисты и экспорт')),
      ),
    ),
    PopupMenuItem(
      value: 'tools',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.lyrics_rounded),
        title: Text(context.tr('Тексты, аккорды, теги и импорт')),
      ),
    ),
    PopupMenuItem(
      value: 'qr',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.qr_code_2_rounded),
        title: Text(context.tr('QR-перенос и пейринг')),
      ),
    ),
    PopupMenuItem(
      value: 'radio',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.radio_rounded),
        title: Text(context.tr('Радио: каталог, запись, будильники')),
      ),
    ),
    PopupMenuItem(
      value: 'sync',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.sync_rounded),
        title: Text(context.tr('Синхронизация, бэкап и LAN')),
      ),
    ),
    PopupMenuItem(
      value: 'settings',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.system_update_rounded),
        title: Text(context.tr('Обновления, сервисы и настройки')),
      ),
    ),
    PopupMenuItem(
      value: 'vpn',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.vpn_lock_rounded),
        title: Text(context.tr('VPN и узлы')),
      ),
    ),
    PopupMenuItem(
      value: 'diagnostics',
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.health_and_safety_rounded),
        title: Text(context.tr('Здоровье и краш-логи')),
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
  late final DesktopIntegrationBridge _desktopBridge;
  final GlobalKey<ScaffoldState> _mobileScaffoldKey =
      GlobalKey<ScaffoldState>();
  bool _pocketCovered = false;
  bool _intentsHandled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _desktopBridge = DesktopIntegrationBridge(
      ref.read(platformServicesProvider),
      _PlayerDesktopActions(ref),
    )..start();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await ref.read(appSettingsProvider.notifier).load();
      if (!mounted) return;
      // First-launch coach tour. Skipped under `flutter test` (FLUTTER_TEST=true) so
      // widget tests stay deterministic; Settings reopens it via an explicit trigger.
      if (!ref.read(appSettingsProvider).onboardingDone &&
          Platform.environment['FLUTTER_TEST'] != 'true') {
        ref.read(onboardingVisibleProvider.notifier).show();
      }
      final platform = ref.read(platformServicesProvider);
      final desktopSettings = ref.read(appSettingsProvider);
      await platform.setVolumeKeyControls(desktopSettings.volumeKeysMedia);
      if (!mounted) return;
      // Windows desktop shell: tray icon, close-to-tray, global media keys and
      // click-through HUD follow the persisted settings on every launch.
      await platform.setTrayEnabled(desktopSettings.closeToTray);
      if (!mounted) return;
      await platform.setCloseToTray(desktopSettings.closeToTray);
      if (!mounted) return;
      await platform.setGlobalMediaKeys(desktopSettings.globalMediaKeys);
      if (!mounted) return;
      await platform.setHudClickThrough(desktopSettings.hudClickThrough);
      if (!mounted) return;
      await platform.setDynamicShortcuts([
        AppShortcutEntry(
          id: 'wave',
          shortLabel: context.tr('Волна'),
          longLabel: context.tr('Моя волна'),
          deepLink: 'omnimusic://wave',
        ),
        AppShortcutEntry(
          id: 'search',
          shortLabel: context.tr('Поиск'),
          longLabel: context.tr('Поиск музыки'),
          deepLink: 'omnimusic://search?q=',
        ),
        AppShortcutEntry(
          id: 'radio',
          shortLabel: context.tr('Радио'),
          longLabel: context.tr('Интернет-радио'),
          deepLink: 'omnimusic://radio',
        ),
        AppShortcutEntry(
          id: 'sync',
          shortLabel: context.tr('Синхрон'),
          longLabel: context.tr('Синхронизация и LAN'),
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
      try {
        await ref.read(sourcesControllerProvider.notifier).ensureLoaded();
      } catch (error) {
        debugPrint(
          'OmniMusic: sources startup load failed (${error.runtimeType})',
        );
      }
      if (!mounted) return;
      _runStartupIntents();
      // Automatic update check on every launch (download + verified installer in one tap).
      if (Platform.environment['FLUTTER_TEST'] != 'true') {
        unawaited(maybePromptForUpdate(context, ref));
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(
        ref.read(updateControllerProvider.notifier).retryPendingInstall(),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _proximitySub?.cancel();
    _deepLinkSub?.cancel();
    unawaited(_desktopBridge.dispose());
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
            artists: [context.tr('Локальный файл')],
            kind: PlaybackKind.local,
            localPath: path,
            sourceBadge: context.tr('Локально'),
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
        unawaited(
          ref
              .read(syncControllerProvider.notifier)
              .setPeer(
                '${action.addr}:${action.port}',
                pairingJson: action.pairingJson,
              ),
        );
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
      if (enabled) {
        // The runner remembers the preference, but re-sending it keeps the
        // click-through style in sync when the HUD opens after a settings edit.
        await platform.setHudClickThrough(
          ref.read(appSettingsProvider).hudClickThrough,
        );
      }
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
      tooltip: context.tr('Меню'),
      icon: const Icon(Icons.menu_rounded),
      onSelected: _onMenuSelected,
      itemBuilder: (context) => _menuItems(context),
    );
  }

  void _openMobileMenu() {
    _mobileScaffoldKey.currentState?.openEndDrawer();
  }

  void _openDrawerRoute(String route) {
    _mobileScaffoldKey.currentState?.closeEndDrawer();
    unawaited(context.push(route));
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
            Text(
              context.tr('Pocket Lock: экран закрыт датчиком приближения'),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              key: const ValueKey('pocket-lock-unlock'),
              onPressed: () => setState(() => _pocketCovered = false),
              child: Text(context.tr('Разблокировать')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBrandMark(ColorScheme scheme, {double size = 34}) {
    final radius = size * 0.3;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: OmniGradients.brand(scheme.primary, scheme.secondary),
        boxShadow: [
          BoxShadow(
            color: scheme.primary.withValues(alpha: 0.32),
            blurRadius: 14,
            spreadRadius: -4,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: Icon(
        Icons.graphic_eq_rounded,
        color: scheme.onPrimary,
        size: size * 0.6,
      ),
    );
  }

  Widget _buildBrandWordmark(ColorScheme scheme) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildBrandMark(scheme),
        const SizedBox(width: OmniSpace.sm + 2),
        Text(
          'OmniMusic',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
            color: scheme.onSurface,
          ),
        ),
      ],
    );
  }

  AppBar _buildMobileAppBar(ColorScheme scheme) {
    return AppBar(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      titleSpacing: OmniSpace.lg,
      title: _buildBrandWordmark(scheme),
      actions: [
        IconButton(
          key: const ValueKey('shell-command-palette'),
          tooltip: context.tr('Команды (Ctrl+K)'),
          onPressed: _openCommandPalette,
          icon: const Icon(Icons.keyboard_command_key_rounded),
        ),
        const VpnHeaderToggle(),
        IconButton(
          key: const ValueKey('main-menu'),
          tooltip: context.tr('Меню'),
          onPressed: _openMobileMenu,
          icon: const Icon(Icons.menu_rounded),
        ),
        const SizedBox(width: OmniSpace.xxs),
      ],
    );
  }

  Widget _buildMobileNavPill(
    ColorScheme scheme,
    int index,
    void Function(int) select,
  ) {
    final dark = scheme.brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(OmniSpace.md, 0, OmniSpace.md, 10),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: OmniGlass(
            borderRadius: BorderRadius.circular(OmniRadii.pill),
            blurSigma: 22,
            tintOpacity: dark ? 0.86 : 0.9,
            padding: const EdgeInsets.all(OmniSpace.xs),
            shadows: OmniShadows.floating(scheme.primary, dark: dark),
            child: Row(
              children: [
                for (var i = 0; i < _destinations.length; i++)
                  Expanded(
                    child: _MobileNavPillItem(
                      key: ValueKey('mobile-nav-$i'),
                      icon: _destinations[i].icon,
                      label: context.tr(_destinations[i].label),
                      selected: index == i,
                      onTap: () => select(i),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileDrawer(ColorScheme scheme) {
    final isDark = scheme.brightness == Brightness.dark;
    return Drawer(
      key: const ValueKey('mobile-menu-drawer'),
      width: 320,
      backgroundColor: isDark ? scheme.surface : scheme.surfaceContainerLow,
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            OmniSpace.md,
            OmniSpace.lg,
            OmniSpace.md,
            OmniSpace.xxl,
          ),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                OmniSpace.xxs,
                0,
                OmniSpace.xxs,
                OmniSpace.sm,
              ),
              child: Row(
                children: [
                  _buildBrandMark(scheme, size: 40),
                  const SizedBox(width: OmniSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          context.tr('Разделы'),
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.2,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          context.tr('Библиотека, инструменты и система'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            for (final group in _secondaryGroups) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  OmniSpace.sm,
                  OmniSpace.lg,
                  OmniSpace.sm,
                  OmniSpace.xs,
                ),
                child: Text(
                  context.tr(group.title),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.1,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ),
              for (final entry in group.items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: ListTile(
                    key: ValueKey('drawer-route-${entry.route}'),
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: OmniSpace.md,
                    ),
                    leading: Icon(entry.icon, size: 20),
                    title: Text(context.tr(entry.label)),
                    trailing: Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                    onTap: () => _openDrawerRoute(entry.route),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tab = ref.watch(tabIndexProvider);
    final settings = ref.watch(appSettingsProvider);
    final onboardingVisible = ref.watch(onboardingVisibleProvider);
    final scheme = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= _wideBreakpoint;
    final showNowPlayingPanel = width >= _nowPlayingPanelBreakpoint;
    final compactDesktop = settings.compactDesktop && wide;
    final index = tab.clamp(0, _pages.length - 1);
    void select(int next) => ref.read(tabIndexProvider.notifier).select(next);

    ref.listen<AppSettingsState>(appSettingsProvider, (previous, next) {
      final platform = ref.read(platformServicesProvider);
      if (previous?.volumeKeysMedia != next.volumeKeysMedia) {
        unawaited(platform.setVolumeKeyControls(next.volumeKeysMedia));
      }
      if (previous?.closeToTray != next.closeToTray) {
        unawaited(platform.setCloseToTray(next.closeToTray));
        unawaited(platform.setTrayEnabled(next.closeToTray));
      }
      if (previous?.globalMediaKeys != next.globalMediaKeys) {
        unawaited(platform.setGlobalMediaKeys(next.globalMediaKeys));
      }
      if (previous?.hudClickThrough != next.hudClickThrough) {
        unawaited(platform.setHudClickThrough(next.hudClickThrough));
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
        backgroundColor: Colors.transparent,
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
                        title: context.tr(_destinations[index].label),
                        onOpenPalette: _openCommandPalette,
                        menu: _buildMainMenu(),
                      ),
                      Expanded(child: pages),
                    ],
                  ),
                ),
                if (showNowPlayingPanel)
                  const NowPlayingPanel(width: OmniSizes.nowPlayingPanelWidth),
              ],
            ),
            ?pocketOverlay,
          ],
        ),
        bottomNavigationBar: settings.floatingMiniPlayer
            ? null
            : const MiniPlayer(),
      );
    } else {
      scaffold = KeyedSubtree(
        key: const ValueKey('app-shell'),
        child: Scaffold(
          key: _mobileScaffoldKey,
          backgroundColor: Colors.transparent,
          appBar: _buildMobileAppBar(scheme),
          endDrawer: _buildMobileDrawer(scheme),
          body: Stack(children: [pages, ?pocketOverlay]),
          bottomNavigationBar: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!settings.floatingMiniPlayer) const MiniPlayer(),
                _buildMobileNavPill(scheme, index, select),
              ],
            ),
          ),
        ),
      );
    }

    final shell = OmniDensity(
      compact: compactDesktop,
      child: CallbackShortcuts(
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
          child: Stack(
            fit: StackFit.expand,
            children: [
              const AuroraBackdrop(),
              scaffold,
              const SyncAutoSyncHost(),
              const DiscordPresenceSync(),
              if (settings.floatingMiniPlayer)
                Positioned.fill(
                  child: FloatingMiniPlayer(bottomClearance: wide ? 0 : 76),
                ),
              if (onboardingVisible)
                const Positioned.fill(child: OnboardingOverlay()),
            ],
          ),
        ),
      ),
    );
    return KeyedSubtree(key: _navigatorKey, child: shell);
  }
}

/// Bridges app lifecycle and persisted settings to the auto-sync loop:
/// loads saved credentials on startup, arms/cancels the periodic timer when settings change
/// and retries pending sync when the app returns to the foreground.
class SyncAutoSyncHost extends ConsumerStatefulWidget {
  const SyncAutoSyncHost({super.key});

  @override
  ConsumerState<SyncAutoSyncHost> createState() => _SyncAutoSyncHostState();
}

class _SyncAutoSyncHostState extends ConsumerState<SyncAutoSyncHost>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final sync = ref.read(syncControllerProvider.notifier);
      await sync.loadSavedCredentials();
      if (!mounted) return;
      await sync.refreshPendingState();
      if (!mounted) return;
      await sync.startAutoSyncTimer();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(syncControllerProvider.notifier).onAppResumed());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The periodic auto-sync timer is owned by SyncController (its settings listener
    // re-arms the timer); this host only bridges credentials and app lifecycle.
    return const SizedBox.shrink();
  }
}

/// Maps desktop tray / media-key callbacks onto the active player controller.
class _PlayerDesktopActions implements DesktopPlaybackActions {
  _PlayerDesktopActions(this._ref);

  final WidgetRef _ref;

  @override
  Future<void> togglePlayPause() =>
      _ref.read(playerControllerProvider.notifier).togglePlayPause();

  @override
  Future<void> next() => _ref.read(playerControllerProvider.notifier).next();

  @override
  Future<void> previous() =>
      _ref.read(playerControllerProvider.notifier).previous();

  @override
  Future<void> stop() => _ref.read(playerControllerProvider.notifier).stop();
}

class _RouteEntry {
  const _RouteEntry({
    required this.icon,
    required this.label,
    required this.route,
  });

  final IconData icon;
  final String label;
  final String route;
}

class _MobileNavPillItem extends StatelessWidget {
  const _MobileNavPillItem({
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
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = selected ? scheme.primary : scheme.onSurfaceVariant;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(OmniRadii.pill),
          onTap: onTap,
          child: AnimatedContainer(
            duration: OmniMotion.normal,
            curve: OmniMotion.emphasized,
            height: 52,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(OmniRadii.pill),
              gradient: selected
                  ? OmniGradients.accent(
                      scheme.primary.withValues(alpha: 0.26),
                      scheme.secondary.withValues(alpha: 0.16),
                    )
                  : null,
              border: Border.all(
                color: selected
                    ? scheme.primary.withValues(alpha: 0.34)
                    : Colors.transparent,
                width: 1,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 22, color: foreground),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    letterSpacing: 0.1,
                    color: selected
                        ? scheme.onSurface
                        : scheme.onSurfaceVariant,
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

class _DesktopSidebar extends StatelessWidget {
  const _DesktopSidebar({required this.selectedIndex, required this.onSelect});

  final int selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final compact = OmniDensity.isCompact(context);
    return Container(
      key: const ValueKey('desktop-sidebar'),
      width: OmniDensity.sidebarWidth(context),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(
              scheme.primary.withValues(alpha: 0.06),
              scheme.surfaceContainerLow,
            ),
            scheme.surfaceContainerLow,
          ],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              compact ? OmniSpace.md : OmniSpace.lg,
              compact ? 12 : 18,
              compact ? OmniSpace.md : OmniSpace.lg,
              compact ? 10 : 14,
            ),
            child: Row(
              children: [
                Container(
                  width: compact ? 32 : 36,
                  height: compact ? 32 : 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: OmniGradients.brand(
                      scheme.primary,
                      scheme.secondary,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.32),
                        blurRadius: 14,
                        spreadRadius: -4,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.graphic_eq_rounded,
                    size: compact ? 18 : 20,
                    color: scheme.onPrimary,
                  ),
                ),
                const SizedBox(width: OmniSpace.sm + 2),
                Expanded(
                  child: Text(
                    'OmniMusic',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: compact ? 18 : 20,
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
              padding: EdgeInsets.fromLTRB(
                compact ? OmniSpace.sm : OmniSpace.md,
                2,
                compact ? OmniSpace.sm : OmniSpace.md,
                compact ? 6 : 10,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < _AppShellState._destinations.length; i++)
                    Padding(
                      padding: EdgeInsets.only(bottom: compact ? 2 : 4),
                      child: _SidebarNavItem(
                        key: ValueKey('sidebar-nav-$i'),
                        icon: _AppShellState._destinations[i].icon,
                        label: context.tr(
                          _AppShellState._destinations[i].label,
                        ),
                        selected: selectedIndex == i,
                        onTap: () => onSelect(i),
                      ),
                    ),
                  _SidebarSectionLabel(
                    label: context.tr('Библиотека').toUpperCase(),
                  ),
                  for (final entry in _AppShellState._libraryShortcuts)
                    _SidebarRouteItem(
                      key: ValueKey('sidebar-route-${entry.route}'),
                      icon: entry.icon,
                      label: context.tr(entry.label),
                      onTap: () => context.push(entry.route),
                    ),
                  _SidebarSectionLabel(
                    label: context.tr('Инструменты').toUpperCase(),
                  ),
                  for (final entry in _AppShellState._toolShortcuts)
                    _SidebarRouteItem(
                      key: ValueKey('sidebar-route-${entry.route}'),
                      icon: entry.icon,
                      label: context.tr(entry.label),
                      onTap: () => context.push(entry.route),
                    ),
                  _SidebarSectionLabel(
                    label: context.tr('Система').toUpperCase(),
                  ),
                  for (final entry in _AppShellState._systemShortcuts)
                    _SidebarRouteItem(
                      key: ValueKey('sidebar-route-${entry.route}'),
                      icon: entry.icon,
                      label: context.tr(entry.label),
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
    final compact = OmniDensity.isCompact(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        OmniSpace.md,
        compact ? 12 : 18,
        OmniSpace.md,
        compact ? OmniSpace.xxs : OmniSpace.sm,
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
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
    final compact = OmniDensity.isCompact(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: OmniMotion.fast,
        curve: OmniMotion.emphasized,
        height: compact ? 38 : 44,
        decoration: BoxDecoration(
          color: selected || _hover ? null : Colors.transparent,
          gradient: selected
              ? OmniGradients.accent(
                  primary.withValues(alpha: 0.24),
                  scheme.secondary.withValues(alpha: 0.10),
                )
              : _hover
              ? LinearGradient(
                  colors: [
                    scheme.onSurface.withValues(alpha: 0.05),
                    scheme.onSurface.withValues(alpha: 0.03),
                  ],
                )
              : null,
          borderRadius: BorderRadius.circular(OmniRadii.md + 2),
          border: Border.all(
            color: selected
                ? primary.withValues(alpha: 0.32)
                : Colors.transparent,
            width: 1,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(OmniRadii.md + 2),
            onTap: widget.onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: OmniSpace.md),
              child: Row(
                children: [
                  Icon(widget.icon, size: 20, color: foreground),
                  const SizedBox(width: OmniSpace.md),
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
                        color: selected ? scheme.onSurface : foreground,
                      ),
                    ),
                  ),
                  if (selected)
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: primary,
                        boxShadow: [
                          BoxShadow(
                            color: primary.withValues(alpha: 0.55),
                            blurRadius: 8,
                          ),
                        ],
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
    final compact = OmniDensity.isCompact(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Padding(
        padding: EdgeInsets.only(bottom: compact ? 1 : 2),
        child: Material(
          color: _hover
              ? scheme.onSurface.withValues(alpha: 0.05)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(OmniRadii.md),
          child: InkWell(
            borderRadius: BorderRadius.circular(OmniRadii.md),
            onTap: widget.onTap,
            child: SizedBox(
              height: compact ? 34 : 38,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: OmniSpace.md),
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

class _SidebarVpnCard extends ConsumerWidget {
  const _SidebarVpnCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final vpn = ref.watch(vpnControllerProvider);
    final running = vpn.isRunning;
    final accent = running ? scheme.secondary : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        OmniSpace.md,
        OmniSpace.xs,
        OmniSpace.md,
        OmniSpace.md,
      ),
      child: InkWell(
        key: const ValueKey('sidebar-vpn-card'),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        onTap: () => context.push('/vpn'),
        child: AnimatedContainer(
          duration: OmniMotion.normal,
          curve: OmniMotion.standard,
          padding: const EdgeInsets.all(OmniSpace.md),
          decoration: BoxDecoration(
            color: Color.alphaBlend(
              accent.withValues(alpha: running ? 0.10 : 0.04),
              scheme.surface,
            ),
            borderRadius: BorderRadius.circular(OmniRadii.lg),
            border: Border.all(
              color: running
                  ? scheme.secondary.withValues(alpha: 0.45)
                  : scheme.outlineVariant,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: accent.withValues(alpha: 0.16),
                ),
                alignment: Alignment.center,
                child: Icon(
                  running ? Icons.shield_rounded : Icons.shield_outlined,
                  size: 18,
                  color: accent,
                ),
              ),
              const SizedBox(width: OmniSpace.sm + 2),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      running
                          ? context.tr('VPN активен')
                          : context.tr('VPN выключен'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      running
                          ? '127.0.0.1:${vpn.activePort ?? '—'}'
                          : context.tr('Маршрутизация РФ · EU'),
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
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ],
          ),
        ),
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
    final isDark = scheme.brightness == Brightness.dark;
    final compact = OmniDensity.isCompact(context);
    return Container(
      key: const ValueKey('desktop-top-bar'),
      height: OmniDensity.topBarHeightFor(context),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        border: Border(
          bottom: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
      ),
      padding: EdgeInsets.only(
        left: compact ? OmniSpace.lg : OmniSpace.xxl,
        right: 10,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
                color: scheme.onSurface,
              ),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: Material(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.05)
                  : scheme.surfaceContainerLow,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(OmniRadii.pill),
                side: BorderSide(color: scheme.outlineVariant),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: const ValueKey('shell-command-palette'),
                onTap: onOpenPalette,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: OmniSpace.md,
                    vertical: 8,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.search_rounded,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: OmniSpace.sm),
                      Expanded(
                        child: Text(
                          context.tr('Поиск или команда…'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: OmniSpace.sm),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.onSurface.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(OmniRadii.xs),
                          border: Border.all(color: scheme.outlineVariant),
                        ),
                        child: Text(
                          'Ctrl K',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: OmniSpace.sm),
          const VpnHeaderToggle(),
          menu,
          const SizedBox(width: OmniSpace.xxs),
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
  List<_PaletteAction> _actions(BuildContext context) => [
    _PaletteAction(
      _PaletteKind.tab,
      '0',
      context.tr('Волна (главная)'),
      Icons.waves_rounded,
    ),
    _PaletteAction(
      _PaletteKind.tab,
      '1',
      context.tr('Поиск'),
      Icons.search_rounded,
    ),
    _PaletteAction(
      _PaletteKind.tab,
      '2',
      context.tr('Медиатека'),
      Icons.library_music_rounded,
    ),
    _PaletteAction(
      _PaletteKind.tab,
      '3',
      context.tr('Радио'),
      Icons.radio_rounded,
    ),
    _PaletteAction(
      _PaletteKind.player,
      'toggle',
      context.tr('Играть / Пауза'),
      Icons.play_arrow_rounded,
    ),
    _PaletteAction(
      _PaletteKind.player,
      'next',
      context.tr('Следующий трек'),
      Icons.skip_next_rounded,
    ),
    _PaletteAction(
      _PaletteKind.player,
      'prev',
      context.tr('Предыдущий трек'),
      Icons.skip_previous_rounded,
    ),
    _PaletteAction(
      _PaletteKind.player,
      'lyrics',
      context.tr('Текст песни'),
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
      context.tr('Моя волна и плейлисты'),
      Icons.waves_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/dsp',
      context.tr('DSP и эквалайзер'),
      Icons.tune_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/downloads',
      context.tr('Загрузки и хранилище'),
      Icons.download_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/clips',
      context.tr('Клипы и PiP'),
      Icons.movie_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/tools',
      context.tr('Тексты, аккорды и импорт'),
      Icons.lyrics_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/podcasts',
      context.tr('Подкасты и аудиокниги'),
      Icons.podcasts_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/playlists',
      context.tr('Плейлисты и экспорт'),
      Icons.queue_music_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/qr',
      context.tr('QR-перенос и пейринг'),
      Icons.qr_code_2_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/radio-tools',
      context.tr('Радио: запись и будильники'),
      Icons.radio_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/sync',
      context.tr('Синхронизация и LAN'),
      Icons.sync_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/settings',
      context.tr('Настройки и обновления'),
      Icons.settings_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/vpn',
      context.tr('VPN и узлы'),
      Icons.vpn_lock_rounded,
    ),
    _PaletteAction(
      _PaletteKind.route,
      '/diagnostics',
      context.tr('Диагностика и краш-логи'),
      Icons.health_and_safety_rounded,
    ),
  ];

  String _query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = _actions(context)
        .where((a) => a.label.toLowerCase().contains(_query.toLowerCase()))
        .toList();
    return AlertDialog(
      key: const ValueKey('command-palette'),
      title: Text(context.tr('Команды · Ctrl+K')),
      content: SizedBox(
        width: 440,
        height: 360,
        child: Column(
          children: [
            TextField(
              key: const ValueKey('command-palette-field'),
              autofocus: true,
              decoration: InputDecoration(
                isDense: true,
                hintText: context.tr('Поиск команды…'),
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
