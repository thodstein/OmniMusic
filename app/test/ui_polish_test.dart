import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/app.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/settings/settings_page.dart';
import 'package:omnimusic/features/wave/wave_controller.dart';
import 'package:omnimusic/features/wave/wave_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:omnimusic/widgets/mini_player.dart';
import 'package:omnimusic/widgets/section_shelf.dart';

import 'support/fakes.dart';
import 'support/harness.dart';

Future<void> _flush(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 80)),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppSettings UI polish flags', () {
    test('defaults, copyWith and JSON round-trip', () {
      const defaults = AppSettingsState();
      expect(defaults.floatingMiniPlayer, isFalse);
      expect(defaults.ribbonShelves, isTrue);

      final updated = defaults.copyWith(
        floatingMiniPlayer: true,
        ribbonShelves: false,
      );
      expect(updated.floatingMiniPlayer, isTrue);
      expect(updated.ribbonShelves, isFalse);

      final json = updated.toJson();
      expect(json['floatingMiniPlayer'], isTrue);
      expect(json['ribbonShelves'], isFalse);
      final decoded = AppSettingsState.fromJson(
        (jsonDecode(jsonEncode(json)) as Map).cast<String, dynamic>(),
      );
      expect(decoded.floatingMiniPlayer, isTrue);
      expect(decoded.ribbonShelves, isFalse);

      final legacy = AppSettingsState.fromJson(const <String, dynamic>{});
      expect(legacy.floatingMiniPlayer, isFalse);
      expect(legacy.ribbonShelves, isTrue);
    });

    test('controller setters persist to JSON settings row', () async {
      final h = await createHarness();
      addTearDown(h.dispose);
      final container = ProviderContainer(overrides: h.overrides());
      addTearDown(container.dispose);

      final controller = container.read(appSettingsProvider.notifier);
      await controller.setFloatingMiniPlayer(true);
      await controller.setRibbonShelves(false);

      expect(container.read(appSettingsProvider).floatingMiniPlayer, isTrue);
      expect(container.read(appSettingsProvider).ribbonShelves, isFalse);

      final raw = await h.db.getSetting('app.settings');
      expect(raw, isNotNull);
      final stored = AppSettingsState.fromJson(
        (jsonDecode(raw!) as Map).cast<String, dynamic>(),
      );
      expect(stored.floatingMiniPlayer, isTrue);
      expect(stored.ribbonShelves, isFalse);
    });
  });

  testWidgets('settings page toggles floating mini player and ribbon shelves', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() => tester.runAsync(h.dispose));
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
    final scrollable = find.byType(Scrollable).first;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SettingsPage)),
    );

    Future<void> reveal(Key key) async {
      await tester.scrollUntilVisible(
        find.byKey(key),
        300,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(key));
      await tester.pumpAndSettle();
    }

    await reveal(const ValueKey('settings-floating-mini'));
    expect(find.textContaining('Перетаскиваемая капсула'), findsOneWidget);
    expect(container.read(appSettingsProvider).floatingMiniPlayer, isFalse);
    await tester.tap(find.byKey(const ValueKey('settings-floating-mini')));
    await tester.pumpAndSettle();
    expect(container.read(appSettingsProvider).floatingMiniPlayer, isTrue);

    await reveal(const ValueKey('settings-ribbon-shelves'));
    expect(find.textContaining('градиентный акцент-лента'), findsOneWidget);
    expect(container.read(appSettingsProvider).ribbonShelves, isTrue);
    await tester.tap(find.byKey(const ValueKey('settings-ribbon-shelves')));
    await tester.pumpAndSettle();
    expect(container.read(appSettingsProvider).ribbonShelves, isFalse);

    await _flush(tester);
    final raw = await tester.runAsync(() => h.db.getSetting('app.settings'));
    expect(raw, isNotNull);
    expect(raw, contains('"floatingMiniPlayer":true'));
    expect(raw, contains('"ribbonShelves":false'));
  });

  testWidgets(
    'floating mini player drags within bounds, persists and keeps dock when disabled',
    (tester) async {
      tester.view.physicalSize = const Size(420, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(OmniMusicApp)),
      );
      await tester.runAsync(() async {
        await container
            .read(playerControllerProvider.notifier)
            .playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
      });
      await tester.pumpAndSettle();

      // Disabled (default): the docked bottom bar is rendered unchanged.
      expect(find.byKey(const ValueKey('floating-mini-player')), findsNothing);
      expect(
        find.byKey(const ValueKey('floating-mini-drag-handle')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('mini-player')), findsOneWidget);
      final docked = tester.widget<MiniPlayer>(find.byType(MiniPlayer));
      expect(docked.forceCompact, isFalse);

      await tester.runAsync(
        () => container
            .read(appSettingsProvider.notifier)
            .setFloatingMiniPlayer(true),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final floating = find.byKey(const ValueKey('floating-mini-player'));
      final handle = find.byKey(const ValueKey('floating-mini-drag-handle'));
      expect(floating, findsOneWidget);
      expect(handle, findsOneWidget);
      expect(find.byKey(const ValueKey('mini-player')), findsOneWidget);
      expect(find.byKey(const ValueKey('mini-play-pause')), findsOneWidget);

      final initialRect = tester.getRect(floating);
      expect(initialRect.left, greaterThanOrEqualTo(0));
      expect(initialRect.top, greaterThanOrEqualTo(0));
      expect(initialRect.right, lessThanOrEqualTo(420));
      expect(initialRect.bottom, lessThanOrEqualTo(800));

      // A regular drag moves the capsule and keeps it inside the viewport.
      await tester.drag(handle, const Offset(0, -80));
      await tester.pumpAndSettle();
      final movedRect = tester.getRect(floating);
      expect(movedRect.top, lessThan(initialRect.top));
      expect(movedRect.left, greaterThanOrEqualTo(0));
      expect(movedRect.right, lessThanOrEqualTo(420));
      expect(movedRect.bottom, lessThanOrEqualTo(800));

      // Extreme drags clamp to safe margins (and never leave the screen).
      await tester.drag(handle, const Offset(3000, 3000));
      await tester.pumpAndSettle();
      final bottomRight = tester.getRect(floating);
      expect(bottomRight.right, lessThanOrEqualTo(420));
      // The capsule stays above the mobile navigation pill clearance.
      expect(bottomRight.bottom, lessThanOrEqualTo(800 - 76));
      expect(bottomRight.left, greaterThanOrEqualTo(0));
      expect(bottomRight.top, greaterThanOrEqualTo(0));

      await tester.drag(handle, const Offset(-3000, -3000));
      await tester.pumpAndSettle();
      final topLeft = tester.getRect(floating);
      expect(topLeft.left, closeTo(12, 0.5));
      expect(topLeft.top, closeTo(12, 0.5));
      expect(tester.takeException(), isNull);

      // Position survives a shell rebuild during the same session.
      await tester.tap(find.byKey(const ValueKey('mobile-nav-1')));
      await tester.pumpAndSettle();
      final afterTab = tester.getRect(floating);
      expect(afterTab.left, closeTo(topLeft.left, 0.5));
      expect(afterTab.top, closeTo(topLeft.top, 0.5));

      // Large desktop viewport keeps the capsule compact and still draggable.
      tester.view.physicalSize = const Size(1440, 900);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final desktopRect = tester.getRect(floating);
      expect(desktopRect.width, lessThanOrEqualTo(520));
      expect(desktopRect.left, greaterThanOrEqualTo(0));
      expect(desktopRect.top, greaterThanOrEqualTo(0));
      expect(desktopRect.right, lessThanOrEqualTo(1440));
      expect(desktopRect.bottom, lessThanOrEqualTo(900));
      expect(find.byKey(const ValueKey('mini-player')), findsOneWidget);

      await tester.drag(handle, const Offset(-3000, -3000));
      await tester.pumpAndSettle();
      final desktopOrigin = tester.getRect(floating);
      expect(desktopOrigin.left, closeTo(12, 0.5));
      expect(desktopOrigin.top, closeTo(12, 0.5));
      await tester.drag(handle, const Offset(120, 80));
      await tester.pumpAndSettle();
      final desktopMoved = tester.getRect(floating);
      expect(desktopMoved.left, greaterThan(desktopOrigin.left));
      expect(desktopMoved.top, greaterThan(desktopOrigin.top));
      await tester.drag(handle, const Offset(3000, 3000));
      await tester.pumpAndSettle();
      final desktopClamped = tester.getRect(floating);
      expect(desktopClamped.right, lessThanOrEqualTo(1440));
      expect(desktopClamped.bottom, lessThanOrEqualTo(900));
      expect(desktopClamped.left, greaterThanOrEqualTo(0));
      expect(desktopClamped.top, greaterThanOrEqualTo(0));
      expect(tester.takeException(), isNull);
    },
  );

  group('Ribbon shelves', () {
    Widget shelfHost({bool wrapScope = true}) {
      final app = MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: OmniSectionShelf(
              title: 'Тестовая полка',
              subtitle: 'Подзаголовок',
              height: 80,
              itemCount: 2,
              itemBuilder: _shelfItem,
            ),
          ),
        ),
      );
      return wrapScope ? ProviderScope(child: app) : app;
    }

    testWidgets('falls back to ribbon accent without a ProviderScope', (
      tester,
    ) async {
      await tester.pumpWidget(shelfHost(wrapScope: false));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Тестовая полка'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('shelf-ribbon-Тестовая полка')),
        findsOneWidget,
      );
    });

    testWidgets('follows the persisted ribbonShelves setting', (tester) async {
      await tester.pumpWidget(shelfHost());
      await tester.pumpAndSettle();
      final ribbon = find.byKey(const ValueKey('shelf-ribbon-Тестовая полка'));
      expect(ribbon, findsOneWidget);
      expect(find.text('Карточка 1'), findsOneWidget);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(OmniSectionShelf)),
      );
      await tester.runAsync(
        () => container
            .read(appSettingsProvider.notifier)
            .setRibbonShelves(false),
      );
      await tester.pumpAndSettle();
      expect(ribbon, findsNothing);

      await tester.runAsync(
        () =>
            container.read(appSettingsProvider.notifier).setRibbonShelves(true),
      );
      await tester.pumpAndSettle();
      expect(ribbon, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('wave page explains pipeline and quick presets update config', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() => tester.runAsync(h.dispose));
    h.bridge.searchResults = [ytTrack()];
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: WavePage()),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(WavePage)),
    );
    await tester.runAsync(() async {
      container
          .read(waveControllerProvider.notifier)
          .updateConfig(
            const rust.WaveConfig(
              mood: rust.WaveMood.any,
              discoveryRatio: 0.3,
              vocalMode: rust.VocalMode.any,
              excludeArtists: ['Daft Punk'],
              historyWindowHours: 72,
            ),
          );
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pumpAndSettle();

    final focusPreset = find.byKey(const ValueKey('wave-preset-focus'));
    final discoveryPreset = find.byKey(const ValueKey('wave-preset-discovery'));
    final comfortPreset = find.byKey(const ValueKey('wave-preset-comfort'));
    await tester.scrollUntilVisible(focusPreset, 200);
    await tester.ensureVisible(focusPreset);
    await tester.pumpAndSettle();
    expect(focusPreset, findsOneWidget);
    expect(discoveryPreset, findsOneWidget);
    expect(comfortPreset, findsOneWidget);
    expect(find.text('Фокус'), findsWidgets);
    expect(find.text('Комфорт'), findsOneWidget);

    await tester.tap(focusPreset);
    await tester.pumpAndSettle();
    var config = container.read(waveControllerProvider).config;
    expect(config.mood, rust.WaveMood.focus);
    expect(config.discoveryRatio, closeTo(0.15, 0.001));
    expect(config.historyWindowHours, 72);
    expect(config.vocalMode, rust.VocalMode.any);
    expect(config.excludeArtists, contains('Daft Punk'));
    expect(container.read(appSettingsProvider).waveMood, 'focus');
    expect(
      container.read(appSettingsProvider).waveDiscoveryRatio,
      closeTo(0.15, 0.001),
    );

    await tester.ensureVisible(comfortPreset);
    await tester.pumpAndSettle();
    await tester.tap(comfortPreset);
    await tester.pumpAndSettle();
    config = container.read(waveControllerProvider).config;
    expect(config.mood, rust.WaveMood.calm);
    expect(config.discoveryRatio, closeTo(0.1, 0.001));
    expect(config.historyWindowHours, 168);
    expect(config.vocalMode, rust.VocalMode.any);
    expect(config.excludeArtists, contains('Daft Punk'));

    final howItWorks = find.byKey(const ValueKey('wave-how-it-works'));
    await tester.scrollUntilVisible(howItWorks, 200);
    await tester.ensureVisible(howItWorks);
    await tester.pumpAndSettle();
    expect(find.text('Как работает «Моя волна»'), findsOneWidget);
    await tester.tap(howItWorks);
    await tester.pumpAndSettle();

    final summaryFinder = find.byKey(const ValueKey('wave-current-settings'));
    expect(summaryFinder, findsOneWidget);
    final summary = tester.widget<Text>(summaryFinder).data ?? '';
    expect(summary, contains('Текущие настройки'));
    expect(summary, contains('настроение — Спокойное'));
    expect(summary, contains('открытия — 10%'));
    expect(summary, contains('окно истории — 168 ч'));
    expect(summary, contains('исключено исполнителей — 1'));
    expect(summary, contains('инкогнито — выкл'));
    expect(summary, contains('Smart Autoplay — вкл'));
    expect(summary, contains('Flow Deezer — недоступен'));
    expect(find.text('Вкусы и история'), findsOneWidget);
    expect(find.text('Новизна и каталог'), findsOneWidget);
    expect(find.text('Автопродолжение и интеграции'), findsOneWidget);

    await _flush(tester);
    final raw = await tester.runAsync(() => h.db.getSetting('app.settings'));
    expect(raw, contains('"waveMood":"calm"'));
  });
}

Widget _shelfItem(BuildContext context, int index) {
  return SizedBox(
    width: 120,
    child: Padding(
      padding: const EdgeInsets.all(8),
      child: Text('Карточка ${index + 1}'),
    ),
  );
}
