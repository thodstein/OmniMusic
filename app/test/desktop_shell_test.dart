import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/app.dart';
import 'package:omnimusic/core/theme.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/widgets/mini_player.dart';

import 'support/fakes.dart';
import 'support/harness.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('premium theme keeps the AMOLED palette and readable light scheme', () {
    final dark = OmniTheme.dark(accentPreset: 'violet');
    expect(dark.scaffoldBackgroundColor, const Color(0xFF000000));
    expect(dark.colorScheme.surface, const Color(0xFF0B1018));
    expect(dark.colorScheme.surfaceContainerLow, const Color(0xFF0D121C));
    expect(dark.colorScheme.surfaceContainer, const Color(0xFF101724));
    expect(dark.colorScheme.surfaceContainerHigh, const Color(0xFF141C2C));
    expect(dark.colorScheme.surfaceContainerHighest, const Color(0xFF1A2436));
    expect(dark.colorScheme.outlineVariant.a, closeTo(0.08, 0.005));
    expect(dark.textTheme.headlineSmall?.fontSize, 24);
    expect(dark.textTheme.headlineSmall?.fontWeight, FontWeight.w800);
    expect(dark.textTheme.titleLarge?.fontSize, 20);
    expect(dark.textTheme.titleMedium?.fontSize, 15.5);
    expect(dark.textTheme.bodyMedium?.fontSize, 14);
    expect(dark.textTheme.labelSmall?.fontSize, 11.5);
    expect(dark.textTheme.displaySmall?.fontSize, 30);
    expect(dark.textTheme.displaySmall?.fontWeight, FontWeight.w800);
    expect(dark.cardTheme.shape, isA<RoundedRectangleBorder>());
    expect(
      dark.filledButtonTheme.style?.shape?.resolve(<WidgetState>{}),
      isA<StadiumBorder>(),
    );
    expect(dark.chipTheme.shape, isA<StadiumBorder>());
    expect(dark.snackBarTheme.behavior, SnackBarBehavior.floating);
    expect(
      _contrast(dark.colorScheme.onSurface, dark.colorScheme.surface),
      greaterThan(7),
    );
    expect(
      _contrast(dark.colorScheme.onSurfaceVariant, dark.colorScheme.surface),
      greaterThan(4.5),
    );

    final dim = OmniTheme.dark(amoled: false);
    expect(dim.scaffoldBackgroundColor, const Color(0xFF05070C));

    final light = OmniTheme.light(accentPreset: 'amber');
    expect(light.brightness, Brightness.light);
    expect(light.scaffoldBackgroundColor, isNot(const Color(0xFF000000)));
    expect(light.colorScheme.primary, const Color(0xFFFFB020));
    expect(
      _contrast(light.colorScheme.onSurface, light.colorScheme.surface),
      greaterThan(7),
    );
    expect(
      _contrast(light.colorScheme.onSurfaceVariant, light.colorScheme.surface),
      greaterThan(4.5),
    );
    expect(
      _contrast(light.colorScheme.onPrimary, light.colorScheme.primary),
      greaterThan(4.5),
    );
  });

  testWidgets(
    'desktop shell composes sidebar, top bar, now playing panel and mini dock',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async {
        await tester.runAsync(h.dispose);
      });

      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('app-shell')), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(MiniPlayer), findsOneWidget);

      final sidebar = find.byKey(const ValueKey('desktop-sidebar'));
      expect(sidebar, findsOneWidget);
      for (final label in const [
        'Волна',
        'Поиск',
        'Медиатека',
        'Радио',
        'Плейлисты',
        'Подкасты',
        'Загрузки',
        'Моя волна',
        'Инструменты',
        'Синхронизация',
        'Настройки',
        'БИБЛИОТЕКА',
        'СИСТЕМА',
      ]) {
        expect(
          find.descendant(of: sidebar, matching: find.text(label)),
          findsOneWidget,
          reason: 'sidebar should expose «$label»',
        );
      }
      expect(
        find.descendant(of: sidebar, matching: find.text('OmniMusic')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('sidebar-vpn-card')), findsOneWidget);

      // Desktop shell renders exactly one instance of each shell action.
      expect(find.byKey(const ValueKey('vpn-toggle')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('shell-command-palette')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('main-menu')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('desktop-top-bar')),
          matching: find.text('Волна'),
        ),
        findsOneWidget,
      );

      // Persistent Now Playing panel placeholder when idle.
      final panel = find.byKey(const ValueKey('now-playing-panel'));
      expect(panel, findsOneWidget);
      expect(
        find.descendant(of: panel, matching: find.text('Ничего не играет')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: panel,
          matching: find.text('Выберите трек, включите волну или радио'),
        ),
        findsOneWidget,
      );

      // Sidebar navigation switches the active tab without duplicating shell keys.
      expect(find.byKey(const ValueKey('search-field')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('sidebar-nav-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('search-field')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('desktop-top-bar')),
          matching: find.text('Поиск'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('vpn-toggle')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('shell-command-palette')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('main-menu')), findsOneWidget);

      // Playing a queue fills the Now Playing panel and raises the desktop dock.
      final container = ProviderScope.containerOf(tester.element(panel));
      await tester.runAsync(() async {
        final player = container.read(playerControllerProvider.notifier);
        await player.playQueue([
          PlayerQueueItem.fromLocalTrack(localTrack()),
          PlayerQueueItem.fromLocalTrack(
            localTrack(
              id: 'track-2',
              title: 'One More Time',
              localPath: r'C:\Music\Homework\02 - One More Time.flac',
            ),
          ),
        ]);
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(tester.takeException(), isNull);
      expect(
        find.descendant(of: panel, matching: find.text('СЕЙЧАС ИГРАЕТ')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: panel, matching: find.text('Around The World')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: panel, matching: find.text('Daft Punk')),
        findsWidgets,
      );
      expect(find.byKey(const ValueKey('now-panel-prev')), findsOneWidget);
      expect(find.byKey(const ValueKey('now-panel-play')), findsOneWidget);
      expect(find.byKey(const ValueKey('now-panel-next')), findsOneWidget);
      expect(find.byKey(const ValueKey('now-panel-lyrics')), findsOneWidget);
      expect(find.byKey(const ValueKey('now-panel-love')), findsOneWidget);
      expect(find.byKey(const ValueKey('now-panel-playlist')), findsOneWidget);
      expect(
        find.descendant(of: panel, matching: find.text('Далее')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('now-panel-queue-1')), findsOneWidget);
      expect(
        find.descendant(of: panel, matching: find.text('One More Time')),
        findsOneWidget,
      );

      final mini = find.byKey(const ValueKey('mini-player'));
      expect(mini, findsOneWidget);
      expect(find.byKey(const ValueKey('mini-play-pause')), findsOneWidget);
      expect(find.byKey(const ValueKey('mini-prev')), findsOneWidget);
      expect(find.byKey(const ValueKey('mini-next')), findsOneWidget);
      expect(find.byKey(const ValueKey('mini-lyrics')), findsOneWidget);
      expect(find.byKey(const ValueKey('mini-volume')), findsOneWidget);
      expect(find.byKey(const ValueKey('mini-expand')), findsOneWidget);
      expect(find.byKey(const ValueKey('mini-error')), findsNothing);
      expect(
        find.descendant(of: mini, matching: find.text('Around The World')),
        findsOneWidget,
      );

      // Panel transport drives the shared player controller.
      await tester.tap(find.byKey(const ValueKey('now-panel-play')));
      await tester.pump();
      expect(h.engine.snapshot.playing, isFalse);
      await tester.tap(find.byKey(const ValueKey('now-panel-play')));
      await tester.pump();
      expect(h.engine.snapshot.playing, isTrue);
    },
  );
}
