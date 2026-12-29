import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/app.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/player/player_page.dart';

import 'support/fakes.dart';
import 'support/harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('command palette opens via Ctrl+K and navigates to clips', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    await tester.pumpWidget(
      ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('shell-command-palette')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('command-palette')), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('command-palette-field')),
      'Клипы',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('command-palette-item-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('clips-save')), findsOneWidget);
    expect(h.platform.shortcutSets, isNotEmpty);
  });

  testWidgets(
    'Car Mode and Pocket Lock overlays react to settings and proximity',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.runAsync(() async {
        await h.db.setSetting(
          'app.settings',
          jsonEncode(const {'pocketLockEnabled': true, 'carMode': false}),
        );
      });
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
      );
      await tester.pumpAndSettle();

      h.platform.proximityController.add(true);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pocket-lock-overlay')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pocket-lock-unlock')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pocket-lock-overlay')), findsNothing);

      await tester.runAsync(() async {
        await h.db.setSetting(
          'app.settings',
          jsonEncode(const {'pocketLockEnabled': false, 'carMode': true}),
        );
      });
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: h.overrides(),
          child: const OmniMusicApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('car-mode-page')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('car-mode-exit')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('car-mode-page')), findsNothing);
    },
  );

  testWidgets('player shows synced lyrics panel and toggles visibility', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: PlayerPage()),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PlayerPage)),
    );
    await tester.runAsync(() async {
      await container
          .read(playerControllerProvider.notifier)
          .playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
    });
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('player-sleep-15')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('player-lyrics-toggle')));
    await tester.runAsync(() async {
      await container.read(playerControllerProvider.notifier).fetchLyrics();
    });
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('player-lyrics-panel')), findsOneWidget);
    expect(find.text('Around the world'), findsOneWidget);
  });
}
