import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/tools/service_import_controller.dart';
import 'package:omnimusic/features/tools/tools_controller.dart';
import 'package:omnimusic/features/tools/tools_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';
import 'support/harness.dart';

const _spotifyLink =
    'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=test';

class _ImportBridge extends FakeCoreBridge {
  final List<String> detectInputs = [];
  final List<({String input, int limit, rust.VpnMode mode, int? socksPort})>
  importCalls = [];
  final List<({String input, int limit, rust.VpnMode mode, int? socksPort})>
  rssCalls = [];
  String? Function(String input)? detectHandler;
  Future<rust.ServicePlaylistImport> Function()? importHandler;
  Future<List<rust.CanonicalTrack>> Function()? rssHandler;

  @override
  String? detectServiceLinkJson({required String input}) {
    detectInputs.add(input);
    final handler = detectHandler;
    if (handler != null) return handler(input);
    final trimmed = input.trim();
    final spotify = RegExp(
      r'spotify\.com/(?:[a-z-]+/)?(playlist|album|track)/([A-Za-z0-9]+)',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (spotify != null) {
      return jsonEncode({
        'service': 'spotify',
        'kind': spotify.group(1)!.toLowerCase(),
        'id': spotify.group(2),
        'storefront': null,
      });
    }
    final apple = RegExp(
      r'music\.apple\.com/([a-z]{2})/(album|playlist)/([^/?#]+)',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (apple != null) {
      return jsonEncode({
        'service': 'apple_music',
        'kind': apple.group(2)!.toLowerCase(),
        'id': apple.group(3),
        'storefront': apple.group(1)!.toUpperCase(),
      });
    }
    return null;
  }

  @override
  Future<rust.ServicePlaylistImport> importServicePlaylist({
    required String input,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    importCalls.add((
      input: input,
      limit: limit,
      mode: mode,
      socksPort: socksPort,
    ));
    final handler = importHandler;
    if (handler != null) return handler();
    throw StateError('unexpected importServicePlaylist call');
  }

  @override
  Future<List<rust.CanonicalTrack>> youtubeRssFetch({
    required String input,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    rssCalls.add((
      input: input,
      limit: limit,
      mode: mode,
      socksPort: socksPort,
    ));
    final handler = rssHandler;
    if (handler != null) return handler();
    throw StateError('unexpected youtubeRssFetch call');
  }
}

rust.CanonicalTrack _serviceTrack({
  required String id,
  required String title,
  required String remoteId,
  String service = 'spotify',
  String artist = 'Test Artist',
}) => rust.CanonicalTrack(
  id: id,
  title: title,
  artists: [artist],
  album: 'Imported Album',
  durationMs: BigInt.from(180000),
  isExplicit: false,
  hasCleanVersion: false,
  cacheStatus: rust.CacheStatus.metadata,
  addedAtMs: 1700000000000,
  sourceHints: {service: remoteId},
);

rust.CanonicalTrack _rssTrack({
  required String id,
  required String title,
  required String videoId,
  String channel = 'Example Music Channel',
}) => rust.CanonicalTrack(
  id: id,
  title: title,
  artists: [channel],
  album: channel,
  durationMs: BigInt.from(200000),
  isExplicit: false,
  hasCleanVersion: false,
  cacheStatus: rust.CacheStatus.metadata,
  addedAtMs: 1700000000000,
  sourceHints: {'youtube': videoId},
);

Future<Harness> _harness(_ImportBridge bridge) async {
  final tempDir = Directory.systemTemp.createTempSync(
    'omnimusic-service-import-',
  );
  final migrations = <String, String>{};
  for (final entity in Directory('../shared/db_migrations').listSync()) {
    if (entity is File && entity.path.endsWith('.sql')) {
      migrations[p.basename(entity.path)] = entity.readAsStringSync();
    }
  }
  final (db, _) = await AppDatabase.open(
    p.join(tempDir.path, 'omnimusic.sqlite'),
    parseMigrations(migrations),
    backupDir: p.join(tempDir.path, 'backups'),
  );
  return Harness(
    bridge: bridge,
    engine: FakeAudioEngine(),
    secrets: FakeVpnSecretStore(),
    db: db,
    tempDir: tempDir,
    radio: const [],
  );
}

Future<void> _flush(WidgetTester tester) async {
  await tester.runAsync(
    () async => Future<void>.delayed(const Duration(milliseconds: 120)),
  );
  await tester.pumpAndSettle();
}

Finder _toolsScrollable() => find
    .descendant(
      of: find.byKey(const PageStorageKey<String>('tools-scroll')),
      matching: find.byType(Scrollable),
    )
    .first;

Future<void> _scrollTo(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(target, 250, scrollable: _toolsScrollable());
  await tester.pumpAndSettle();
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ServiceImportController', () {
    test(
      'detects supported service links and hints on unknown input',
      () async {
        final bridge = _ImportBridge();
        final h = await _harness(bridge);
        addTearDown(h.dispose);
        final container = ProviderContainer(overrides: h.overrides());
        addTearDown(container.dispose);
        final controller = container.read(
          serviceImportControllerProvider.notifier,
        );

        controller.detectServiceLink(_spotifyLink);
        var state = container.read(serviceImportControllerProvider);
        expect(state.detectedLink?.service, 'spotify');
        expect(state.detectedLink?.kind, 'playlist');
        expect(state.detectedLink?.id, '37i9dQZF1DXcBWIGoYBM5M');
        expect(state.detectedLink?.kindLabel, 'плейлист');
        expect(state.detectedLink?.summary, 'Spotify · плейлист');
        expect(state.detectHint, isNull);
        expect(bridge.detectInputs.last, _spotifyLink);

        controller.detectServiceLink(
          'https://music.apple.com/us/album/homework/12345',
        );
        state = container.read(serviceImportControllerProvider);
        expect(state.detectedLink?.service, 'apple_music');
        expect(state.detectedLink?.serviceLabel, 'Apple Music');
        expect(state.detectedLink?.kindLabel, 'альбом');
        expect(state.detectedLink?.storefront, 'US');
        expect(state.detectedLink?.summary, contains('US'));

        controller.detectServiceLink('https://example.com/not-a-service');
        state = container.read(serviceImportControllerProvider);
        expect(state.detectedLink, isNull);
        expect(state.detectHint, contains('не распознана'));

        controller.detectServiceLink('   ');
        state = container.read(serviceImportControllerProvider);
        expect(state.detectedLink, isNull);
        expect(state.detectHint, isNull);
      },
    );

    test(
      'imports playlist into local DB and dedupes re-import with fresh ids',
      () async {
        final bridge = _ImportBridge();
        final h = await _harness(bridge);
        addTearDown(h.dispose);
        final container = ProviderContainer(overrides: h.overrides());
        addTearDown(container.dispose);
        final controller = container.read(
          serviceImportControllerProvider.notifier,
        );

        bridge.importHandler = () async => rust.ServicePlaylistImport(
          service: 'spotify',
          kind: 'playlist',
          id: '37i9dQZF1DXcBWIGoYBM5M',
          name: 'Chill Mix',
          owner: 'Tester',
          description: 'Evening playlist',
          coverUrl: 'https://i.scdn.co/image/cover',
          tracks: [
            _serviceTrack(id: 'tr-1', title: 'First Song', remoteId: 's1'),
            _serviceTrack(id: 'tr-2', title: 'Second Song', remoteId: 's2'),
            // Duplicate of the first remote item inside the same import batch.
            _serviceTrack(id: 'tr-dup', title: 'First Song', remoteId: 's1'),
          ],
        );

        await controller.importService(_spotifyLink);
        var state = container.read(serviceImportControllerProvider);
        expect(bridge.importCalls.single.input, _spotifyLink);
        expect(bridge.importCalls.single.limit, 100);
        expect(bridge.importCalls.single.mode, rust.VpnMode.directOnly);
        expect(bridge.importCalls.single.socksPort, isNull);
        expect(state.importing, isFalse);
        expect(state.importError, isNull);
        expect(state.importInfo, 'Импортировано 2 треков');
        expect(state.importPlaylistName, 'Chill Mix');
        expect(state.importPlaylistId, isNotNull);
        expect(state.importResult?.tracks, hasLength(3));

        final playlists = await h.db.playlists();
        expect(playlists, hasLength(1));
        expect(playlists.single.name, 'Chill Mix');
        expect(playlists.single.description, contains('Spotify'));
        expect(playlists.single.description, contains('Tester'));
        final firstIds = await h.db.playlistTrackIds(playlists.single.id);
        expect(firstIds, ['tr-1', 'tr-2']);
        final storedTracks = await h.db.tracksByIds(firstIds);
        expect(storedTracks.map((t) => t.title), ['First Song', 'Second Song']);
        expect(storedTracks.first.sourceHints['spotify'], 's1');
        expect(await h.db.countTracks(), 2);
        // Playlist list of the Tools page is refreshed after the import.
        expect(
          container.read(toolsControllerProvider).playlists.single.name,
          'Chill Mix',
        );

        // Second import: the Rust importer mints fresh UUIDs for the same remote IDs.
        bridge.importHandler = () async => rust.ServicePlaylistImport(
          service: 'spotify',
          kind: 'playlist',
          id: '37i9dQZF1DXcBWIGoYBM5M',
          name: 'Chill Mix',
          owner: 'Tester',
          tracks: [
            _serviceTrack(id: 'fresh-1', title: 'First Song', remoteId: 's1'),
            _serviceTrack(id: 'fresh-2', title: 'Second Song', remoteId: 's2'),
          ],
        );
        await controller.importService(_spotifyLink);
        state = container.read(serviceImportControllerProvider);
        expect(state.importError, isNull);
        expect(state.importInfo, 'Импортировано 2 треков');
        expect(state.importPlaylistId, playlists.single.id);

        final afterPlaylists = await h.db.playlists();
        expect(afterPlaylists, hasLength(1));
        expect(await h.db.playlistTrackIds(playlists.single.id), [
          'tr-1',
          'tr-2',
        ]);
        expect(await h.db.countTracks(), 2);
        final existing = await h.db.tracksByIds(['tr-1']);
        expect(existing.single.title, 'First Song');
        expect(await h.db.tracksByIds(['fresh-1']), isEmpty);
      },
    );

    test('handles empty input, empty source and bridge errors', () async {
      final bridge = _ImportBridge();
      final h = await _harness(bridge);
      addTearDown(h.dispose);
      final container = ProviderContainer(overrides: h.overrides());
      addTearDown(container.dispose);
      final controller = container.read(
        serviceImportControllerProvider.notifier,
      );

      await controller.importService('   ');
      var state = container.read(serviceImportControllerProvider);
      expect(state.importError, 'Импорт: вставьте ссылку на плейлист или трек');
      expect(bridge.importCalls, isEmpty);

      bridge.importHandler = () async => const rust.ServicePlaylistImport(
        service: 'deezer',
        kind: 'album',
        id: '42',
        name: 'Empty Album',
        tracks: [],
      );
      await controller.importService('https://www.deezer.com/album/42');
      state = container.read(serviceImportControllerProvider);
      expect(state.importing, isFalse);
      expect(state.importError, 'Импорт: в источнике нет треков');
      expect(state.importInfo, isNull);
      expect(state.importPlaylistId, isNull);
      expect(await h.db.playlists(), isEmpty);

      bridge.importHandler = () async =>
          throw Exception('Импорт: сервис временно недоступен');
      await controller.importService(_spotifyLink);
      state = container.read(serviceImportControllerProvider);
      expect(state.importing, isFalse);
      expect(state.importError, 'Импорт: сервис временно недоступен');
      expect(state.importInfo, isNull);

      bridge.importHandler = () async => throw StateError('network down');
      await controller.importService(_spotifyLink);
      state = container.read(serviceImportControllerProvider);
      expect(state.importing, isFalse);
      expect(state.importError, startsWith('Импорт: '));
      expect(state.importError, contains('network down'));
      expect(await h.db.playlists(), isEmpty);

      expect(
        ServiceImportController.formatBridgeError(
          Exception('Импорт: уже с префиксом'),
          'Импорт',
        ),
        'Импорт: уже с префиксом',
      );
    });

    test(
      'fetches YouTube RSS and saves a local playlist without duplicates',
      () async {
        final bridge = _ImportBridge();
        final h = await _harness(bridge);
        addTearDown(h.dispose);
        final container = ProviderContainer(overrides: h.overrides());
        addTearDown(container.dispose);
        final controller = container.read(
          serviceImportControllerProvider.notifier,
        );

        await controller.fetchYoutubeRss('  ');
        var state = container.read(serviceImportControllerProvider);
        expect(state.rssError, contains('YouTube RSS:'));
        expect(bridge.rssCalls, isEmpty);

        await controller.saveYoutubeRssPlaylist();
        state = container.read(serviceImportControllerProvider);
        expect(state.rssError, contains('сначала загрузите видео'));

        bridge.rssHandler = () async => [
          _rssTrack(id: 'yt-1', title: 'Video One', videoId: 'vid1'),
          _rssTrack(id: 'yt-2', title: 'Video Two', videoId: 'vid2'),
        ];
        await controller.fetchYoutubeRss('@ExampleMusic');
        state = container.read(serviceImportControllerProvider);
        expect(bridge.rssCalls.single.input, '@ExampleMusic');
        expect(bridge.rssCalls.single.limit, 30);
        expect(bridge.rssCalls.single.mode, rust.VpnMode.directOnly);
        expect(state.rssLoading, isFalse);
        expect(state.rssError, isNull);
        expect(state.rssFetched, isTrue);
        expect(state.rssTracks, hasLength(2));
        expect(state.rssChannelName, 'Example Music Channel');
        expect(state.rssInfo, 'Последних видео: 2');

        await controller.saveYoutubeRssPlaylist();
        state = container.read(serviceImportControllerProvider);
        expect(state.rssSaving, isFalse);
        expect(state.rssError, isNull);
        expect(state.rssInfo, contains('YouTube: Example Music Channel'));
        expect(state.rssPlaylistId, isNotNull);
        var playlists = await h.db.playlists();
        expect(playlists, hasLength(1));
        expect(playlists.single.name, 'YouTube: Example Music Channel');
        expect(await h.db.playlistTrackIds(playlists.single.id), [
          'yt-1',
          'yt-2',
        ]);
        expect(await h.db.countTracks(), 2);

        // Re-fetch with fresh UUIDs for the same video ids and save again.
        bridge.rssHandler = () async => [
          _rssTrack(id: 'yt-fresh-1', title: 'Video One', videoId: 'vid1'),
          _rssTrack(id: 'yt-fresh-2', title: 'Video Two', videoId: 'vid2'),
        ];
        await controller.fetchYoutubeRss('@ExampleMusic');
        await controller.saveYoutubeRssPlaylist();
        state = container.read(serviceImportControllerProvider);
        expect(state.rssError, isNull);
        playlists = await h.db.playlists();
        expect(playlists, hasLength(1));
        expect(await h.db.playlistTrackIds(playlists.single.id), [
          'yt-1',
          'yt-2',
        ]);
        expect(await h.db.countTracks(), 2);
        expect(await h.db.tracksByIds(['yt-fresh-1']), isEmpty);
      },
    );

    test('reports empty RSS feed and bridge errors', () async {
      final bridge = _ImportBridge();
      final h = await _harness(bridge);
      addTearDown(h.dispose);
      final container = ProviderContainer(overrides: h.overrides());
      addTearDown(container.dispose);
      final controller = container.read(
        serviceImportControllerProvider.notifier,
      );

      bridge.rssHandler = () async => const [];
      await controller.fetchYoutubeRss('UC_x5XG1OV2P6uZZ5FSM9Ttw');
      var state = container.read(serviceImportControllerProvider);
      expect(state.rssLoading, isFalse);
      expect(state.rssFetched, isTrue);
      expect(state.rssTracks, isEmpty);
      expect(state.rssError, isNull);
      expect(await h.db.playlists(), isEmpty);

      bridge.rssHandler = () async =>
          throw Exception('YouTube RSS: канал не найден');
      await controller.fetchYoutubeRss('@missing');
      state = container.read(serviceImportControllerProvider);
      expect(state.rssLoading, isFalse);
      expect(state.rssError, 'YouTube RSS: канал не найден');
      expect(state.rssTracks, isEmpty);
    });

    test('derives fallback channel labels from handles and URLs', () {
      expect(
        ServiceImportController.youtubeChannelLabel('@Some.Handle'),
        '@Some.Handle',
      );
      expect(
        ServiceImportController.youtubeChannelLabel(
          'https://www.youtube.com/@Handle/videos',
        ),
        '@Handle',
      );
      expect(
        ServiceImportController.youtubeChannelLabel(
          'youtube.com/channel/UC_x5XG1OV2P6uZZ5FSM9Ttw',
        ),
        'UC_x5XG1OV2P6uZZ5FSM9Ttw',
      );
      expect(
        ServiceImportController.youtubeChannelLabel('youtube.com/user/Name'),
        'Name',
      );
      expect(
        ServiceImportController.youtubeChannelLabel('UC_x5XG1OV2P6uZZ5FSM9Ttw'),
        'UC_x5XG1OV2P6uZZ5FSM9Ttw',
      );
    });
  });

  testWidgets('Tools page detects links, imports service playlists and RSS', (
    tester,
  ) async {
    final bridge = _ImportBridge();
    final h = (await tester.runAsync(() => _harness(bridge)))!;
    addTearDown(() async => tester.runAsync(h.dispose));

    bridge.importHandler = () async => rust.ServicePlaylistImport(
      service: 'spotify',
      kind: 'playlist',
      id: '37i9dQZF1DXcBWIGoYBM5M',
      name: 'Spotify Mix',
      owner: 'Tester',
      tracks: [
        _serviceTrack(id: 'tr-1', title: 'First Song', remoteId: 's1'),
        _serviceTrack(id: 'tr-2', title: 'Second Song', remoteId: 's2'),
      ],
    );
    bridge.rssHandler = () async => [
      _rssTrack(id: 'yt-1', title: 'Video One', videoId: 'vid1'),
      _rssTrack(id: 'yt-2', title: 'Video Two', videoId: 'vid2'),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: ToolsPage()),
      ),
    );
    await tester.pumpAndSettle();

    final linkField = find.byKey(const ValueKey('tools-service-link-field'));
    await _scrollTo(tester, linkField);
    await tester.enterText(linkField, _spotifyLink);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('tools-service-detected')),
      findsOneWidget,
    );
    expect(
      find.textContaining('Определён сервис: Spotify · плейлист'),
      findsOneWidget,
    );

    await tester.enterText(linkField, 'https://example.com/unknown');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tools-service-detected')), findsNothing);
    expect(find.byKey(const ValueKey('tools-service-hint')), findsOneWidget);
    expect(find.textContaining('не распознана'), findsOneWidget);

    await tester.enterText(linkField, _spotifyLink);
    await tester.pumpAndSettle();
    final importButton = find.byKey(const ValueKey('tools-service-import'));
    await _scrollTo(tester, importButton);
    await tester.tap(importButton);
    await _flush(tester);
    expect(find.text('Импортировано 2 треков'), findsOneWidget);
    final savedPlaylists = (await tester.runAsync(h.db.playlists))!;
    expect(savedPlaylists.map((p) => p.name), ['Spotify Mix']);
    final savedTrackIds = (await tester.runAsync(
      () => h.db.playlistTrackIds(savedPlaylists.single.id),
    ))!;
    expect(savedTrackIds, ['tr-1', 'tr-2']);

    final rssField = find.byKey(const ValueKey('tools-youtube-rss-field'));
    await _scrollTo(tester, rssField);
    await tester.enterText(rssField, '@ExampleMusic');
    await tester.pumpAndSettle();
    final rssLoad = find.byKey(const ValueKey('tools-youtube-rss-load'));
    await _scrollTo(tester, rssLoad);
    await tester.tap(rssLoad);
    await _flush(tester);
    expect(
      find.byKey(const ValueKey('tools-youtube-rss-item-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('tools-youtube-rss-item-1')),
      findsOneWidget,
    );
    expect(find.text('Video One'), findsOneWidget);
    expect(find.textContaining('Последних видео: 2'), findsOneWidget);

    final queueButton = find.byKey(const ValueKey('tools-youtube-rss-queue-0'));
    await _scrollTo(tester, queueButton);
    await tester.tap(queueButton);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ToolsPage)),
    );
    expect(
      container
          .read(playerControllerProvider)
          .queue
          .map((item) => item.title)
          .toList(),
      ['Video One'],
    );

    final saveButton = find.byKey(const ValueKey('tools-youtube-rss-save'));
    await _scrollTo(tester, saveButton);
    await tester.tap(saveButton);
    await _flush(tester);
    final rssPlaylists = (await tester.runAsync(h.db.playlists))!;
    expect(
      rssPlaylists.map((p) => p.name),
      contains('YouTube: Example Music Channel'),
    );
    final rssPlaylist = rssPlaylists.firstWhere(
      (p) => p.name == 'YouTube: Example Music Channel',
    );
    final rssIds = (await tester.runAsync(
      () => h.db.playlistTrackIds(rssPlaylist.id),
    ))!;
    expect(rssIds, ['yt-1', 'yt-2']);
  });
}
