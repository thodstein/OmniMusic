import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/features/home_wave/home_wave_page.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/player/player_page.dart';
import 'package:omnimusic/features/radio/radio_catalog.dart';
import 'package:omnimusic/features/radio/radio_page.dart';
import 'package:omnimusic/features/search/search_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:omnimusic/widgets/ambient_background.dart';
import 'package:omnimusic/widgets/cover_card.dart';
import 'package:omnimusic/widgets/media_tile.dart';
import 'package:omnimusic/widgets/omni_artwork.dart';

import 'support/harness.dart';

rust.CanonicalTrack _catalogTrack({
  String id = 'deezer-1',
  String title = 'Veridis Quo',
  String? coverUrl = 'https://example.org/veridis.jpg',
  Map<String, String> sourceHints = const {'deezer': '456'},
}) {
  return rust.CanonicalTrack(
    id: id,
    title: title,
    artists: const ['Daft Punk'],
    album: 'Discovery',
    durationMs: BigInt.from(345000),
    isExplicit: false,
    hasCleanVersion: false,
    coverUrl: coverUrl,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: 1700000000000,
    sourceHints: sourceHints,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('home redesign shows aura glow, wave hero and onboarding tiles', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: Scaffold(body: HomeWavePage())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const PageStorageKey('home-scroll')), findsOneWidget);
    expect(find.text('Моя волна'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-open-wave')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-scan-button')), findsOneWidget);
    expect(find.text('Начните слушать'), findsOneWidget);
    expect(find.text('Своя музыка'), findsOneWidget);
    expect(find.text('Онлайн-поиск'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-empty-scan')), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomeWavePage)),
    );
    await tester.tap(find.byKey(const ValueKey('home-empty-search')));
    await tester.pumpAndSettle();
    expect(container.read(tabIndexProvider), 1);

    await tester.tap(find.byKey(const ValueKey('home-empty-radio')));
    await tester.pumpAndSettle();
    expect(container.read(tabIndexProvider), 3);
  });

  testWidgets('home shelf renders CoverCard artwork for scanned tracks', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    final track = _catalogTrack(
      id: 'track-1',
      title: 'Veridis Quo',
      coverUrl: 'https://example.org/veridis.jpg',
      sourceHints: const {'local': '01 - Veridis Quo.flac'},
    );
    h.bridge.scanReport = rust.LocalScanReport(
      root: r'D:\Music',
      audioFiles: BigInt.one,
      cueSheets: BigInt.zero,
      tracks: [track],
      issues: const [],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(picker: () async => r'D:\Music'),
        child: const MaterialApp(home: Scaffold(body: HomeWavePage())),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('home-scan-button')));
    await tester.pumpAndSettle();

    expect(find.text('Недавние треки'), findsOneWidget);
    expect(find.text('Veridis Quo'), findsOneWidget);
    final cardFinder = find.byKey(const ValueKey('home-track-track-1'));
    expect(cardFinder, findsOneWidget);
    expect(tester.widget<CoverCard>(cardFinder).coverUrl, track.coverUrl);
    expect(
      find.descendant(of: cardFinder, matching: find.byType(OmniArtwork)),
      findsOneWidget,
    );
    expect(find.text('Начните слушать'), findsNothing);
  });

  testWidgets('radio redesign renders monogram and favicon cards and plays', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    h.radio
      ..clear()
      ..addAll(const [
        RadioStationEntry(
          id: 'mono-1',
          name: 'Эхо Москвы',
          streamUrl: 'https://example.org/mono',
          countryCode: 'RU',
          tags: ['talk', 'news'],
          codec: 'AAC',
          bitrateKbps: 128,
          regionRoute: 'DirectRF',
        ),
        RadioStationEntry(
          id: 'fav-1',
          name: 'Radio Paradise',
          streamUrl: 'https://example.org/fav',
          countryCode: 'US',
          tags: ['eclectic'],
          codec: 'FLAC',
          bitrateKbps: 900,
          regionRoute: 'ProxyEU',
          faviconUrl: 'https://example.org/favicon.ico',
        ),
      ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: Scaffold(body: RadioPage())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Радио'), findsOneWidget);
    final monoCard = find.byKey(const ValueKey('radio-station-mono-1'));
    final favCard = find.byKey(const ValueKey('radio-station-fav-1'));
    expect(monoCard, findsOneWidget);
    expect(favCard, findsOneWidget);

    expect(
      find.descendant(of: monoCard, matching: find.text('Э')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: monoCard, matching: find.byType(OmniArtwork)),
      findsNothing,
    );
    final favicon = tester.widget<OmniArtwork>(
      find.descendant(of: favCard, matching: find.byType(OmniArtwork)),
    );
    expect(favicon.url, 'https://example.org/favicon.ico');
    expect(find.textContaining('128 kbps'), findsOneWidget);
    expect(find.text('РФ'), findsOneWidget);
    expect(find.text('VPN'), findsOneWidget);

    await tester.tap(monoCard);
    await tester.pumpAndSettle();
    expect(h.engine.requests, hasLength(1));
    expect(h.engine.requests.single.uri, 'https://example.org/mono');
    expect(h.engine.requests.single.sourceId, 'radio');

    await tester.tap(find.byKey(const ValueKey('radio-play-mono-1')));
    await tester.pumpAndSettle();
    expect(h.engine.snapshot.playing, isFalse);
  });

  testWidgets('search redesign shows suggestions and artwork in results', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    h.bridge.searchResults = [_catalogTrack()];
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: Scaffold(body: SearchPage())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Поиск'), findsOneWidget);
    for (final suggestion in const [
      'Daft Punk',
      'Кино',
      'The Weeknd',
      'Radiohead',
    ]) {
      expect(
        find.byKey(ValueKey('search-suggestion-$suggestion')),
        findsOneWidget,
      );
    }

    await tester.tap(find.byKey(const ValueKey('search-suggestion-Daft Punk')));
    await tester.pumpAndSettle();

    expect(find.text('Результаты'), findsOneWidget);
    expect(find.text('1 треков'), findsOneWidget);
    expect(find.byKey(const ValueKey('search-suggestion-Кино')), findsNothing);
    final tileFinder = find.byKey(const ValueKey('search-result-deezer-1'));
    expect(tileFinder, findsOneWidget);
    final tile = tester.widget<MediaTile>(tileFinder);
    expect(tile.coverUrl, 'https://example.org/veridis.jpg');
    final artwork = tester.widget<OmniArtwork>(
      find.descendant(of: tileFinder, matching: find.byType(OmniArtwork)),
    );
    expect(artwork.url, 'https://example.org/veridis.jpg');
  });

  testWidgets(
    'player redesign renders ambient backdrop, tabs and preview badge',
    (tester) async {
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
      final track = _catalogTrack(
        id: 'yt-preview',
        title: 'Around The World',
        coverUrl: 'https://example.org/cover.jpg',
        sourceHints: const {'youtube': 'K0HSD_i2DvA'},
      );
      await tester.runAsync(() async {
        await container
            .read(playerControllerProvider.notifier)
            .playItem(
              PlayerQueueItem.fromCatalogTrack(track, badge: 'Каталог'),
            );
      });
      await tester.pumpAndSettle();

      final ambient = tester.widget<AmbientArtworkBackground>(
        find.byType(AmbientArtworkBackground),
      );
      expect(ambient.artworkUrl, 'https://example.org/cover.jpg');
      expect(find.text('Сейчас играет'), findsOneWidget);
      expect(find.text('Плеер'), findsOneWidget);
      expect(find.text('Текст'), findsOneWidget);
      expect(find.text('Очередь'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('player-preview-badge')),
        findsOneWidget,
      );
      expect(find.text('Превью 30 с'), findsOneWidget);
      expect(find.byKey(const ValueKey('player-progress')), findsOneWidget);
      expect(find.byKey(const ValueKey('player-play-pause')), findsOneWidget);

      await tester.ensureVisible(find.text('Очередь'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Очередь'));
      await tester.pumpAndSettle();
      final queueRow = find.byKey(const ValueKey('player-queue-0'));
      expect(queueRow, findsOneWidget);
      expect(
        find.descendant(of: queueRow, matching: find.byType(OmniArtwork)),
        findsOneWidget,
      );
      expect(find.text('Очередь · 1'), findsOneWidget);
      expect(find.byKey(const ValueKey('player-queue-clear')), findsOneWidget);
    },
  );

  testWidgets('player wide layout renders cover column with visualizer', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
          .playItem(
            PlayerQueueItem.fromCatalogTrack(
              _catalogTrack(
                id: 'yt-wide',
                title: 'Wide Track',
                sourceHints: const {'youtube': 'K0HSD_i2DvA'},
              ),
              badge: 'Каталог',
            ),
          );
    });
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(AmbientArtworkBackground), findsOneWidget);
    expect(find.text('Wide Track'), findsOneWidget);
    expect(find.byKey(const ValueKey('player-tabs')), findsOneWidget);
    expect(find.byKey(const ValueKey('player-sleep-15')), findsOneWidget);
  });
}
