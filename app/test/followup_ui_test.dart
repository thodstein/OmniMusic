import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/app.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/features/home_wave/home_wave_page.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/player/player_page.dart';
import 'package:omnimusic/features/search/search_page.dart';
import 'package:omnimusic/features/wave/wave_controller.dart';
import 'package:omnimusic/features/wave/wave_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:omnimusic/widgets/media_tile.dart';
import 'package:omnimusic/widgets/mini_player.dart';
import 'package:omnimusic/widgets/omni_artwork.dart';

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

  testWidgets(
    'unified search merges sources, deduplicates tracks and hides provider chips',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      h.bridge.searchResults = [
        ytTrack(),
        rust.CanonicalTrack(
          id: 'deezer-1',
          title: 'Veridis Quo',
          artists: ['Daft Punk'],
          album: 'Discovery',
          durationMs: BigInt.from(345000),
          isExplicit: false,
          hasCleanVersion: false,
          coverUrl: 'https://example.org/veridis.jpg',
          cacheStatus: rust.CacheStatus.metadata,
          addedAtMs: 1700000000000,
          sourceHints: {'deezer': '456'},
        ),
        ytTrack(id: 'yt-dup'),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(),
          child: const MaterialApp(home: Scaffold(body: SearchPage())),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('search-provider-youtube')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('search-suggestion-Daft Punk')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('search-suggestion-Daft Punk')),
      );
      await tester.pumpAndSettle();

      expect(h.bridge.lastCatalogQuery, 'Daft Punk');
      expect(h.bridge.lastCatalogIncludeYtm, isTrue);
      expect(find.text('Around The World'), findsOneWidget);
      expect(find.text('Veridis Quo'), findsOneWidget);
      expect(find.byKey(const ValueKey('search-result-yt-dup')), findsNothing);
      expect(find.text('YouTube Music'), findsOneWidget);
      expect(find.text('Deezer'), findsOneWidget);
    },
  );

  testWidgets(
    'wave page offers primary play action and persists config controls',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      h.bridge.searchResults = [ytTrack()];
      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(),
          child: const MaterialApp(home: WavePage()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('wave-play')), findsOneWidget);
      expect(find.byKey(const ValueKey('wave-generate')), findsOneWidget);
      expect(find.byKey(const ValueKey('wave-mood-calm')), findsOneWidget);
      expect(find.byKey(const ValueKey('wave-vocal-any')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('wave-discovery-slider')),
        findsOneWidget,
      );
      expect(
        find.textContaining('В медиатеке пока нет треков'),
        findsOneWidget,
      );
      // Advanced sections stay collapsed by default.
      expect(find.byKey(const ValueKey('wave-analyze')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('wave-mood-calm')));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(WavePage)),
      );
      expect(
        container.read(waveControllerProvider).config.mood,
        rust.WaveMood.calm,
      );
      expect(container.read(appSettingsProvider).waveMood, 'calm');
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      final raw = await tester.runAsync(() => h.db.getSetting('app.settings'));
      expect(raw, contains('"waveMood":"calm"'));

      await tester.tap(find.byKey(const ValueKey('wave-play')));
      await tester.pumpAndSettle();
      expect(container.read(waveControllerProvider).plan?.tracks, isNotEmpty);
      expect(find.byKey(const ValueKey('wave-track-yt-1')), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Итоги прослушиваний'), 150);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Итоги прослушиваний'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('wave-wrapped-period-30')),
        findsOneWidget,
      );

      await tester.scrollUntilVisible(
        find.text('Анализ BPM и тональности'),
        150,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Анализ BPM и тональности'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('wave-analyze')), findsOneWidget);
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

  testWidgets('OmniArtwork and MediaTile render cover, fallback and badges', (
    tester,
  ) async {
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const OmniArtwork(size: 96, radius: 20),
              MediaTile(
                title: 'Veridis Quo',
                subtitle: 'Daft Punk',
                coverUrl: 'https://example.org/cover.jpg',
                badges: const ['FLAC', '900 kbps', 'CUE', 'Скрытый'],
                trailingText: '5:45',
                onTap: () => tapped++,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(OmniArtwork),
        matching: find.byIcon(Icons.music_note_rounded),
      ),
      findsWidgets,
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.label == 'Обложка',
      ),
      findsNWidgets(2),
    );
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('Veridis Quo'), findsOneWidget);
    expect(find.text('FLAC'), findsOneWidget);
    expect(find.text('CUE'), findsOneWidget);
    expect(find.text('Скрытый'), findsNothing);
    expect(find.text('5:45'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

    await tester.tap(find.byType(MediaTile));
    expect(tapped, 1);
  });

  testWidgets(
    'home page greets, starts the wave and shows empty library actions',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      h.bridge.searchResults = [ytTrack()];
      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(),
          child: const MaterialApp(home: Scaffold(body: HomeWavePage())),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeWavePage)),
      );

      expect(find.textContaining('Что послушаем?'), findsOneWidget);
      expect(find.text('Моя волна'), findsOneWidget);
      expect(find.byKey(const ValueKey('home-open-wave')), findsOneWidget);
      expect(find.byKey(const ValueKey('home-scan-button')), findsOneWidget);
      expect(find.text('Начните слушать'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('home-open-wave')));
      await tester.pumpAndSettle();
      expect(container.read(waveControllerProvider).plan?.tracks, isNotEmpty);
      expect(h.engine.requests, hasLength(1));
      expect(find.text('Продолжить'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('home-empty-search')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-empty-search')));
      await tester.pumpAndSettle();
      expect(container.read(tabIndexProvider), 1);
      await tester.ensureVisible(
        find.byKey(const ValueKey('home-empty-radio')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-empty-radio')));
      await tester.pumpAndSettle();
      expect(container.read(tabIndexProvider), 3);
    },
  );

  testWidgets('player page shows preview badge, tabs and queue', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    h.bridge.streamResult = const rust.AudioStreamResult(
      urlOrPath: 'https://example.org/preview.mp3',
      codec: rust.AudioCodec.mp3,
      container: 'mp3',
      bitrateKbps: 128,
      sampleRateHz: 44100,
      sourceId: 'preview',
      isLossless: false,
      sponsorblockSkipRanges: [],
      headers: {},
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: PlayerPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Ничего не играет'), findsOneWidget);
    expect(find.byKey(const ValueKey('player-empty-search')), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(PlayerPage)),
    );
    await tester.runAsync(() async {
      await container
          .read(playerControllerProvider.notifier)
          .playItem(
            PlayerQueueItem.fromCatalogTrack(ytTrack(), badge: 'Каталог'),
          );
    });
    await tester.pumpAndSettle();
    expect(
      container.read(playerControllerProvider).resolvedSourceId,
      'preview',
    );
    expect(find.byKey(const ValueKey('player-preview-badge')), findsOneWidget);
    expect(find.text('Превью 30 с'), findsOneWidget);
    expect(find.textContaining('libmpv'), findsNothing);

    await tester.ensureVisible(find.text('Очередь'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Очередь'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('player-queue-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('player-queue-clear')), findsOneWidget);

    await tester.ensureVisible(find.text('Текст'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Текст'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('player-lyrics-panel')), findsOneWidget);
  });

  testWidgets('mini player shows artwork, progress and next control', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: Scaffold(body: MiniPlayer())),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MiniPlayer)),
    );
    await tester.runAsync(() async {
      await container
          .read(playerControllerProvider.notifier)
          .playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
    });
    h.engine.emit(
      h.engine.snapshot.copyWith(
        position: const Duration(seconds: 30),
        duration: const Duration(seconds: 120),
      ),
    );
    await tester.pump();

    final mini = find.byKey(const ValueKey('mini-player'));
    expect(mini, findsOneWidget);
    expect(
      find.descendant(of: mini, matching: find.byType(OmniArtwork)),
      findsOneWidget,
    );
    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, closeTo(0.25, 0.001));
    expect(find.byTooltip('Следующий'), findsOneWidget);
  });
}
