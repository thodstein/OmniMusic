import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/providers.dart';
import '../../widgets/mini_player.dart';
import '../../widgets/vpn_header_toggle.dart';
import '../home_wave/home_wave_page.dart';
import '../library/library_page.dart';
import '../library/local_library_controller.dart';
import '../radio/radio_page.dart';
import '../search/search_page.dart';
import '../dsp/dsp_controller.dart';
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(vpnControllerProvider.notifier).initialize();
      ref.read(localLibraryProvider.notifier).loadFromDatabase();
      ref.read(dspControllerProvider.notifier).load(applyToEngine: true);
      ref.read(waveControllerProvider.notifier).refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    final tab = ref.watch(tabIndexProvider);
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 1000;
    void select(int index) => ref.read(tabIndexProvider.notifier).select(index);

    final body = IndexedStack(
      index: tab.clamp(0, _pages.length - 1),
      children: _pages,
    );

    return Scaffold(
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
              if (value == 'tools') context.push('/tools');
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
                value: 'tools',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.lyrics_rounded),
                  title: Text('Тексты, аккорды и импорт'),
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
                  title: Text('Обновления, сервисы и эндпоинты'),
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
      body: wide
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
                const VerticalDivider(width: 1, color: Color(0xFF172033)),
                Expanded(child: body),
              ],
            )
          : body,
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
                      NavigationDestination(icon: Icon(d.icon), label: d.label),
                  ],
                ),
              ],
            ),
    );
  }
}
