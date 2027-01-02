import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/audio/audio_engine.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/public_keys.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/radio/radio_tools_controller.dart';
import 'package:omnimusic/features/trackers/tracker_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:omnimusic/widgets/mini_player.dart';
import 'package:path/path.dart' as p;

import 'support/fakes.dart';
import 'support/harness.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-playback-');
  final migrations = parseMigrations({
    '0001_initial.sql': _readMigration('0001_initial.sql'),
    '0002_sprints_2_7.sql': _readMigration('0002_sprints_2_7.sql'),
    '0003_sprint_extensions.sql': _readMigration('0003_sprint_extensions.sql'),
    '0004_0_2_trackers_podcasts.sql': _readMigration(
      '0004_0_2_trackers_podcasts.sql',
    ),
    '0005_0_3_podcast_state.sql': _readMigration('0005_0_3_podcast_state.sql'),
  });
  final (db, report) = await AppDatabase.open(
    p.join(dir.path, 'omnimusic.sqlite'),
    migrations,
    backupDir: p.join(dir.path, 'backups'),
  );
  expect(report.toVersion, 5);
  return (db, dir);
}

class _CountingBridge extends FakeCoreBridge {
  int playlistCalls = 0;
  String? lastPlaylistUrl;
  rust.RegionRoute? lastPlaylistRegion;
  bool failPlaylist = false;

  final List<Map<String, String>> lastfmAuthArgs = [];
  int lastfmNowPlayingCalls = 0;
  String? lastAcoustidClientKey;

  @override
  Future<String> radioResolvePlaylist({
    required String url,
    required rust.RegionRoute regionRoute,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    playlistCalls++;
    lastPlaylistUrl = url;
    lastPlaylistRegion = regionRoute;
    if (failPlaylist) {
      throw StateError('playlist unreachable');
    }
    return 'https://resolved.example.org/stream';
  }

  @override
  Future<String> lastfmAuth({
    required String apiKey,
    required String apiSecret,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    lastfmAuthArgs.add({
      'key': apiKey,
      'secret': apiSecret,
      'username': username,
    });
    return 'session-key-1';
  }

  @override
  Future<void> lastfmNowPlaying({
    required String apiKey,
    required String apiSecret,
    required String sessionKey,
    required String artist,
    required String title,
    String? album,
    required BigInt durationMs,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    lastfmNowPlayingCalls++;
  }

  @override
  Future<String> acoustidLookupJson({
    required String fingerprint,
    required int durationS,
    required String clientKey,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    lastAcoustidClientKey = clientKey;
    return acoustidResult;
  }
}

/// Catalog bridge where tracks titled "Недоступен" fail with a full cascade exhaustion error
/// and every other track resolves successfully, mirroring a wave queue with an unplayable card.
class _CatalogSkipBridge extends FakeCoreBridge {
  @override
  Future<rust.AudioStreamResult> resolveTrack({
    required rust.CanonicalTrack track,
    required rust.VpnMode mode,
    int? socksPort,
    required bool preferLossless,
    int? maxBitrateKbps,
    required bool allowVideoFallback,
  }) async {
    resolveCalls++;
    if (track.title.contains('Недоступен')) {
      throw StateError(
        'all cascade levels failed: local: miss | youtube: unsupported | '
        'soundcloud search: no matching full track',
      );
    }
    return fakeStream(url: 'https://playback.example.test/${track.id}.m3u8');
  }
}

/// Audio engine that can fail N plays in a row by emitting an error snapshot, like libmpv.
class _FlakyAudioEngine extends FakeAudioEngine {
  bool failPlay = false;

  @override
  Future<void> play(PlaybackRequest request) async {
    requests.add(request);
    if (failPlay) {
      emit(
        const AudioSnapshot(
          playing: false,
          buffering: false,
          error: 'Failed to open stream: LOGIN_REQUIRED (bot check)',
        ),
      );
      return;
    }
    emit(
      AudioSnapshot(
        playing: true,
        position: request.startPosition,
        duration: request.duration ?? const Duration(minutes: 3),
      ),
    );
  }
}

ProviderContainer _container({
  required AppDatabase db,
  required Directory dir,
  FakeCoreBridge? bridge,
  AudioEngine? engine,
  FakeSecretStore? secrets,
  FakeVpnSecretStore? vpnSecrets,
}) {
  return ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      audioEngineProvider.overrideWithValue(engine ?? FakeAudioEngine()),
      coreBridgeProvider.overrideWithValue(bridge ?? FakeCoreBridge()),
      vpnSecretStoreProvider.overrideWithValue(
        vpnSecrets ?? FakeVpnSecretStore(),
      ),
      secretStoreProvider.overrideWithValue(secrets ?? FakeSecretStore()),
      storageRootProvider.overrideWithValue(dir.path),
      platformServicesProvider.overrideWithValue(FakePlatformServices()),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'engine error snapshot propagates to state.error and clears loading',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = _CountingBridge();
      final engine = FakeAudioEngine();
      final container = _container(
        db: db,
        dir: dir,
        bridge: bridge,
        engine: engine,
      );
      addTearDown(container.dispose);
      final controller = container.read(playerControllerProvider.notifier);
      await controller.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
      expect(container.read(playerControllerProvider).error, isNull);

      engine.emit(
        engine.snapshot.copyWith(
          error: 'Failed to open local file',
          playing: false,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final state = container.read(playerControllerProvider);
      expect(state.error, contains('Failed to open local file'));
      expect(state.loading, isFalse);
      expect(state.audio.error, contains('Failed to open local file'));
    },
  );

  test('remote failure auto-retries once, never scrobbles failed attempt, manual retry re-resolves', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = _CountingBridge();
    final engine = _FlakyAudioEngine()..failPlay = true;
    final secrets = FakeSecretStore();
    await secrets.write(TrackerSecretKeys.lastfmSessionKey, 'session-key');
    await secrets.write(TrackerSecretKeys.lastfmUsername, 'alice');
    final container = _container(
      db: db,
      dir: dir,
      bridge: bridge,
      engine: engine,
      secrets: secrets,
    );
    addTearDown(container.dispose);
    await container.read(appSettingsProvider.notifier).setLastfmEnabled(true);
    final controller = container.read(playerControllerProvider.notifier);

    await controller.playItem(PlayerQueueItem.fromYoutubeTrack(ytTrack()));
    await Future<void>.delayed(const Duration(milliseconds: 30));

    // First play failed, one automatic re-resolve happened, then terminal actionable error.
    final failed = container.read(playerControllerProvider);
    expect(engine.requests, hasLength(2));
    expect(bridge.resolveCalls, 2);
    expect(failed.error, isNotNull);
    expect(failed.error, contains('Повторить'));
    expect(failed.error, contains('VPN'));
    expect(failed.loading, isFalse);
    expect(failed.audio.playing, isFalse);
    // Failed attempts are not counted as now-playing scrobbles.
    expect(bridge.lastfmNowPlayingCalls, 0);

    // Manual retry resets the auto-retry budget, re-resolves and plays.
    engine.failPlay = false;
    await controller.retryCurrent();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final recovered = container.read(playerControllerProvider);
    expect(recovered.error, isNull);
    expect(engine.requests, hasLength(3));
    expect(bridge.resolveCalls, 3);
    expect(recovered.audio.playing, isTrue);
    expect(bridge.lastfmNowPlayingCalls, 1);

    // togglePlayPause after a failure retries instead of resuming an empty player.
    engine.failPlay = true;
    await controller.playItem(PlayerQueueItem.fromYoutubeTrack(ytTrack()));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(container.read(playerControllerProvider).error, isNotNull);
    final requestsBeforeRetry = engine.requests.length;
    engine.failPlay = false;
    await controller.togglePlayPause();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(engine.requests.length, requestsBeforeRetry + 1);
    expect(container.read(playerControllerProvider).error, isNull);
    expect(container.read(playerControllerProvider).audio.playing, isTrue);
  });

  test(
    'proxy decision uses classifyRoute per URL and fails closed without port',
    () {
      final bridge = FakeCoreBridge();
      expect(
        resolvePlaybackProxy(
          bridge: bridge,
          uri: 'https://stream.example.org/live',
          vpnRunning: true,
          proxyPort: 10809,
          vpnMode: rust.VpnMode.auto,
        ),
        'http://127.0.0.1:10809',
      );
      // RF-direct hosts are played directly even while VPN is running in Auto mode.
      expect(
        resolvePlaybackProxy(
          bridge: bridge,
          uri: 'https://radio.example.ru/live',
          vpnRunning: true,
          proxyPort: 10809,
          vpnMode: rust.VpnMode.auto,
        ),
        isNull,
      );
      // VpnOnly routes everything remote through the loopback HTTP proxy.
      expect(
        resolvePlaybackProxy(
          bridge: bridge,
          uri: 'https://radio.example.ru/live',
          vpnRunning: true,
          proxyPort: 10809,
          vpnMode: rust.VpnMode.vpnOnly,
        ),
        'http://127.0.0.1:10809',
      );
      // Local files and stopped VPN never get a proxy.
      expect(
        resolvePlaybackProxy(
          bridge: bridge,
          uri: Uri.file(r'D:\Music\track.flac').toString(),
          vpnRunning: true,
          proxyPort: 10809,
          vpnMode: rust.VpnMode.vpnOnly,
        ),
        isNull,
      );
      expect(
        resolvePlaybackProxy(
          bridge: bridge,
          uri: 'https://stream.example.org/live',
          vpnRunning: false,
          proxyPort: 10809,
          vpnMode: rust.VpnMode.auto,
        ),
        isNull,
      );
      // Cover-like remote image URL follows the same HTTP-proxy decision.
      expect(
        resolvePlaybackProxy(
          bridge: bridge,
          uri: 'https://img.example.org/cover.jpg',
          vpnRunning: true,
          proxyPort: 10809,
          vpnMode: rust.VpnMode.auto,
        ),
        'http://127.0.0.1:10809',
      );
      // VPN marked running but without a usable port fails closed for proxied hosts.
      expect(
        () => resolvePlaybackProxy(
          bridge: bridge,
          uri: 'https://stream.example.org/live',
          vpnRunning: true,
          proxyPort: null,
          vpnMode: rust.VpnMode.auto,
        ),
        throwsStateError,
      );
    },
  );

  test('local playback with VPN and remote cover does not proxy and cover cache never throws', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = _CountingBridge();
    bridge.status = rust.VpnStatus(
      state: rust.VpnState.running,
      mode: rust.VpnMode.auto,
      proxyHost: '127.0.0.1',
      proxyPort: 10809,
      nodeCount: BigInt.one,
    );
    final engine = FakeAudioEngine();
    final container = _container(
      db: db,
      dir: dir,
      bridge: bridge,
      engine: engine,
    );
    addTearDown(container.dispose);
    final track = localTrack();
    final item = PlayerQueueItem(
      id: track.id,
      title: track.title,
      artists: track.artists,
      album: track.album,
      coverUrl: 'https://img.example.org/cover.jpg',
      kind: PlaybackKind.local,
      localPath: track.localPath,
      duration: const Duration(minutes: 3),
    );
    await container.read(playerControllerProvider.notifier).playItem(item);
    expect(engine.requests.single.proxyUrl, isNull);
    expect(
      engine.requests.single.coverUrl,
      'https://img.example.org/cover.jpg',
    );
  });

  test(
    'radio playlist URLs are resolved through the bridge with region auto',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = _CountingBridge();
      final engine = FakeAudioEngine();
      final container = _container(
        db: db,
        dir: dir,
        bridge: bridge,
        engine: engine,
      );
      addTearDown(container.dispose);
      final controller = container.read(playerControllerProvider.notifier);

      PlayerQueueItem radio(String url) => PlayerQueueItem.fromRadio(
        id: 'station-1',
        name: 'Test Radio',
        streamUrl: url,
        countryCode: 'US',
        codec: 'AAC',
        bitrateKbps: 128,
      );

      await controller.playItem(
        radio('https://radio.example.org/live.m3u8?x=1'),
      );
      expect(bridge.playlistCalls, 1);
      expect(bridge.lastPlaylistUrl, 'https://radio.example.org/live.m3u8?x=1');
      expect(bridge.lastPlaylistRegion, rust.RegionRoute.auto);
      expect(engine.requests.last.uri, 'https://resolved.example.org/stream');

      // Non-playlist URLs are passed straight to the engine without bridge resolution.
      await controller.playItem(radio('https://radio.example.org/live.aac'));
      expect(bridge.playlistCalls, 1);
      expect(engine.requests.last.uri, 'https://radio.example.org/live.aac');

      // A failing playlist resolution surfaces an explicit error instead of a dead URI.
      bridge.failPlaylist = true;
      final requestsBefore = engine.requests.length;
      await controller.playItem(radio('https://radio.example.org/stream.pls'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(engine.requests.length, requestsBefore);
      final state = container.read(playerControllerProvider);
      expect(state.error, isNotNull);
      expect(state.error, contains('плейлист'));
      expect(state.loading, isFalse);
    },
  );

  test('public keys are defaults for acoustid settings and Last.fm login, saved values override', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    const defaults = AppSettingsState();
    expect(defaults.acoustidKey, PublicKeys.acoustidApplicationKey);
    expect(
      AppSettingsState.fromJson(const {}).acoustidKey,
      PublicKeys.acoustidApplicationKey,
    );
    expect(
      AppSettingsState.fromJson(const {'acoustidKey': 'custom-acoustid'})
          .acoustidKey,
      'custom-acoustid',
    );
    expect(
      const AppSettingsState(acoustidKey: 'saved-acoustid')
          .toJson()['acoustidKey'],
      'saved-acoustid',
    );

    // Last.fm login works with only username/password (fields empty).
    final bridge = _CountingBridge();
    final secrets = FakeSecretStore();
    final container = _container(
      db: db,
      dir: dir,
      bridge: bridge,
      secrets: secrets,
    );
    addTearDown(container.dispose);
    final tracker = container.read(trackerControllerProvider.notifier);
    await tracker.configureLastfm(
      apiKey: '',
      apiSecret: '',
      username: 'alice',
      password: 'pw',
    );
    expect(bridge.lastfmAuthArgs, hasLength(1));
    expect(bridge.lastfmAuthArgs.single['key'], PublicKeys.lastFmApiKey);
    expect(bridge.lastfmAuthArgs.single['secret'], PublicKeys.lastFmApiSecret);
    expect(
      secrets.values[TrackerSecretKeys.lastfmApiKey],
      PublicKeys.lastFmApiKey,
    );
    expect(secrets.values[TrackerSecretKeys.lastfmSessionKey], 'session-key-1');

    // Previously saved custom credentials override the public defaults.
    final bridge2 = _CountingBridge();
    final secrets2 = FakeSecretStore();
    await secrets2.write(TrackerSecretKeys.lastfmApiKey, 'saved-key');
    await secrets2.write(TrackerSecretKeys.lastfmApiSecret, 'saved-secret');
    final container2 = _container(
      db: db,
      dir: dir,
      bridge: bridge2,
      secrets: secrets2,
    );
    addTearDown(container2.dispose);
    await container2
        .read(trackerControllerProvider.notifier)
        .configureLastfm(
          apiKey: '',
          apiSecret: '',
          username: 'bob',
          password: 'pw',
        );
    expect(bridge2.lastfmAuthArgs.single['key'], 'saved-key');
    expect(bridge2.lastfmAuthArgs.single['secret'], 'saved-secret');

    // AcoustID recognition uses the built-in key without manual key entry.
    final bridge3 = _CountingBridge();
    final secrets3 = FakeSecretStore();
    final container3 = _container(
      db: db,
      dir: dir,
      bridge: bridge3,
      secrets: secrets3,
    );
    addTearDown(container3.dispose);
    final tools = container3.read(radioToolsControllerProvider.notifier);
    final recognized = await tools.recognizeRecording(r'C:\rec\station.mp3');
    expect(recognized?['title'], 'Around The World');
    expect(bridge3.lastAcoustidClientKey, PublicKeys.acoustidApplicationKey);

    // Explicitly saved AcoustID key still overrides the built-in one.
    await secrets3.write('acoustid.key', 'my-acoustid-key');
    final recognized2 = await tools.recognizeRecording(r'C:\rec\station.mp3');
    expect(recognized2?['title'], 'Around The World');
    expect(bridge3.lastAcoustidClientKey, 'my-acoustid-key');
  });

  test('catalog cascade failure skips to the next playable track and all-failed queue shows concise error', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = _CatalogSkipBridge();
    final engine = FakeAudioEngine();
    final container = _container(
      db: db,
      dir: dir,
      bridge: bridge,
      engine: engine,
    );
    addTearDown(container.dispose);
    final controller = container.read(playerControllerProvider.notifier);

    // Wave-like queue: the first card has no full-length stream anywhere, the second plays.
    await controller.playQueue([
      PlayerQueueItem.fromCatalogTrack(
        localTrack(id: 'c1', title: 'Недоступен', localPath: null),
      ),
      PlayerQueueItem.fromCatalogTrack(
        localTrack(id: 'c2', title: 'Играет', localPath: null),
      ),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    var state = container.read(playerControllerProvider);
    expect(state.currentIndex, 1);
    expect(state.error, isNull);
    expect(state.audio.playing, isTrue);
    expect(engine.requests, hasLength(1));
    expect(engine.requests.single.uri, contains('c2.m3u8'));

    // A queue where every card is unavailable ends with a concise actionable error.
    await controller.playQueue([
      PlayerQueueItem.fromCatalogTrack(
        localTrack(id: 'c3', title: 'Недоступен 1', localPath: null),
      ),
      PlayerQueueItem.fromCatalogTrack(
        localTrack(id: 'c4', title: 'Недоступен 2', localPath: null),
      ),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    state = container.read(playerControllerProvider);
    expect(state.loading, isFalse);
    expect(state.error, isNotNull);
    expect(state.error, contains('Полная версия трека не найдена'));
    expect(state.error, contains('Повторить'));
    expect(state.error, isNot(contains('all cascade levels failed')));
  });

  testWidgets('MiniPlayer surfaces playback error with retry button', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async {
      await tester.runAsync(h.dispose);
    });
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
    await tester.pump();
    expect(find.byKey(const ValueKey('mini-player')), findsOneWidget);
    expect(find.byKey(const ValueKey('mini-error')), findsNothing);

    h.engine.emit(
      h.engine.snapshot.copyWith(
        error: 'Failed to open stream: LOGIN_REQUIRED (bot check)',
        playing: false,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('mini-error')), findsOneWidget);
    expect(find.textContaining('LOGIN_REQUIRED'), findsOneWidget);
    expect(find.byKey(const ValueKey('mini-retry')), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == 'Повторить воспроизведение',
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            (widget.properties.label ?? '').startsWith(
              'Ошибка воспроизведения:',
            ),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('mini-retry')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(h.engine.requests, hasLength(2));
    expect(find.byKey(const ValueKey('mini-error')), findsNothing);
  });
}
