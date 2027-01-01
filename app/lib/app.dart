import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/app_settings.dart';
import 'core/artwork_palette.dart';
import 'core/l10n.dart';
import 'core/theme.dart';
import 'core/theme_preset.dart';
import 'features/clips/clips_page.dart';
import 'features/diagnostics/diagnostics_page.dart';
import 'features/downloads/downloads_page.dart';
import 'features/dsp/dsp_page.dart';
import 'features/extensions/extensions_page.dart';
import 'features/player/hud_page.dart';
import 'features/player/player_page.dart';
import 'features/playlists/playlists_page.dart';
import 'features/podcasts/podcasts_page.dart';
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
      GoRoute(
        path: '/podcasts',
        builder: (context, state) => const PodcastsPage(),
      ),
      GoRoute(
        path: '/playlists',
        builder: (context, state) => const PlaylistsPage(),
      ),
      GoRoute(path: '/hud', builder: (context, state) => const HudPage()),
      GoRoute(path: '/qr', builder: (context, state) => const QrPage()),
      GoRoute(path: '/tools', builder: (context, state) => const ToolsPage()),
      GoRoute(
        path: '/radio-tools',
        builder: (context, state) => const RadioToolsPage(),
      ),
      GoRoute(path: '/sync', builder: (context, state) => const SyncPage()),
      GoRoute(
        path: '/extensions',
        builder: (context, state) => const ExtensionsPage(),
      ),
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

class OmniMusicApp extends ConsumerStatefulWidget {
  const OmniMusicApp({super.key});

  @override
  ConsumerState<OmniMusicApp> createState() => _OmniMusicAppState();
}

class _OmniMusicAppState extends ConsumerState<OmniMusicApp> {
  late final GoRouter _router = createOmniRouter();

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final artworkColor = settings.paletteFromArtwork
        ? ref.watch(artworkPaletteProvider)
        : null;
    // An imported custom theme preset fully overrides the built-in palette, so a
    // corrupt or missing preset silently falls back to the stock theme (`null`).
    final preset = tryDecodeThemePreset(settings.customThemePreset);
    final darkTheme = OmniTheme.dark(
      accentPreset: settings.accentPreset,
      amoled: settings.themeMode == 'amoled',
      seedOverride: artworkColor,
      compactDensity: settings.compactDensity,
      animationsEnabled: settings.animationsEnabled,
      preset: preset,
    );
    final lightTheme = OmniTheme.light(
      accentPreset: settings.accentPreset,
      seedOverride: artworkColor,
      compactDensity: settings.compactDensity,
      animationsEnabled: settings.animationsEnabled,
      preset: preset,
    );
    final themeMode = preset != null
        ? (preset.isLight ? ThemeMode.light : ThemeMode.dark)
        : switch (settings.themeMode) {
            'light' => ThemeMode.light,
            'system' => ThemeMode.system,
            _ => ThemeMode.dark,
          };
    return MaterialApp.router(
      title: 'OmniMusic',
      debugShowCheckedModeBanner: false,
      theme: lightTheme,
      darkTheme: darkTheme,
      themeMode: themeMode,
      locale: localeForSetting(settings.language),
      supportedLocales: kSupportedLocales,
      localizationsDelegates: const [
        OmniLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      localeListResolutionCallback: (locales, supported) {
        for (final locale in locales ?? const <Locale>[]) {
          for (final candidate in supported) {
            if (candidate.languageCode == locale.languageCode) {
              return candidate;
            }
          }
        }
        return kFallbackLocale;
      },
      routerConfig: _router,
    );
  }
}
