import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';

import 'core/theme.dart';
import 'features/clips/clips_page.dart';
import 'features/diagnostics/diagnostics_page.dart';
import 'features/downloads/downloads_page.dart';
import 'features/dsp/dsp_page.dart';
import 'features/player/hud_page.dart';
import 'features/player/player_page.dart';
import 'features/radio/radio_tools_page.dart';
import 'features/settings/settings_page.dart';
import 'features/shell/app_shell.dart';
import 'features/sync/sync_page.dart';
import 'features/tools/qr_page.dart';
import 'features/tools/tools_page.dart';
import 'features/wave/wave_page.dart';
import 'features/vpn/vpn_page.dart';

GoRouter createOmniRouter() {
  return GoRouter(
    routes: [
      GoRoute(path: '/', builder: (context, state) => const AppShell()),
      GoRoute(path: '/player', builder: (context, state) => const PlayerPage()),
      GoRoute(path: '/vpn', builder: (context, state) => const VpnPage()),
      GoRoute(path: '/wave', builder: (context, state) => const WavePage()),
      GoRoute(path: '/dsp', builder: (context, state) => const DspPage()),
      GoRoute(
        path: '/downloads',
        builder: (context, state) => const DownloadsPage(),
      ),
      GoRoute(path: '/clips', builder: (context, state) => const ClipsPage()),
      GoRoute(path: '/hud', builder: (context, state) => const HudPage()),
      GoRoute(path: '/qr', builder: (context, state) => const QrPage()),
      GoRoute(path: '/tools', builder: (context, state) => const ToolsPage()),
      GoRoute(
        path: '/radio-tools',
        builder: (context, state) => const RadioToolsPage(),
      ),
      GoRoute(path: '/sync', builder: (context, state) => const SyncPage()),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsPage(),
      ),
      GoRoute(
        path: '/diagnostics',
        builder: (context, state) => const DiagnosticsPage(),
      ),
    ],
  );
}

class OmniMusicApp extends StatefulWidget {
  const OmniMusicApp({super.key});

  @override
  State<OmniMusicApp> createState() => _OmniMusicAppState();
}

class _OmniMusicAppState extends State<OmniMusicApp> {
  late final GoRouter _router = createOmniRouter();

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'OmniMusic',
      debugShowCheckedModeBanner: false,
      theme: OmniTheme.dark(),
      routerConfig: _router,
    );
  }
}
