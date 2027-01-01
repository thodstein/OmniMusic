import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/home_wave/home_wave_page.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/radio/radio_catalog.dart';
import 'package:omnimusic/features/settings/sources_controller.dart';
import 'package:omnimusic/features/wave/wave_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';
import 'support/harness.dart';

String _migration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<AppDatabase> _openMemoryDb() async {
  final migrations = parseMigrations({
    '0001_initial.sql': _migration('0001_initial.sql'),
    '0002_sprints_2_7.sql': _migration('0002_sprints_2_7.sql'),
    '0003_sprint_extensions.sql': _migration('0003_sprint_extensions.sql'),
  });
  final executor = NativeDatabase.memory(
    setup: (raw) {
      for (final migration in migrations) {
        raw.execute(migration.sql);
      }
    },
  );
  final db = AppDatabase(
    executor,
    schemaVersionOverride: migrations.last.version,
  );
  await db.customSelect('SELECT 1').get();
  return db;
}

Future<Harness> _createHarness(FakeCoreBridge bridge) async {
  final tempDir = Directory.systemTemp.createTempSync(
    'omnimusic-flow-charts-test-',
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
  final radioJson = File('../assets/radio_stations_fallback.json')
      .readAsStringSync();
  return Harness(
    bridge: bridge,
    engine: FakeAudioEngine(),
    secrets: FakeVpnSecretStore(),
    db: db,
    tempDir: tempDir,
    radio: parseRadioCatalog(radioJson),
  );
}

rust.CanonicalTrack _catalogTrack(String id, String title) {
  return rust.CanonicalTrack(
    id: id,
    title: title,
    artists: const ['Daft Punk'],
    album: 'Homework',
    durationMs: BigInt.from(180000),
    isExplicit: false,
    hasCleanVersion: false,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: 1700000000000,
    sourceHints: const {'deezer': '1'},
  );
}

class _FlowChartsBridge extends FakeCoreBridge {
  bool deezerLoggedIn = false;
  List<rust.CanonicalTrack> flowTracks = const [];
  List<rust.CanonicalTrack> chartTracks = const [];
  String tunersJson = '[]';
  Object? tunersError;
  final List<Map<String, Object?>> tunerCalls = [];
  final List<Map<String, Object?>> flowCalls = [];
  final List<Map<String, Object?>> chartsCalls = [];
  final List<Map<String, Object?>> legacyFlowCalls = [];
  final List<Map<String, Object?>> legacyChartsCalls = [];
  int statusCalls = 0;

  @override
  Future<String> sourcesConfigure({
    required String qobuzToken,
    required String qobuzEmail,
    required String qobuzAppId,
    required String qobuzAppSecret,
    required String monochromeSession,
    required String monochromeServersJson,
    required String deezerArl,
  }) async => sourcesStatusJson();

  @override
  String sourcesStatusJson() {
    statusCalls++;
    return jsonEncode({
      'cascade_order': const [
        'relays',
        'deezer',
        'qobuz',
        'monochrome',
        'ytm',
        'yt_video',
        'soundcloud',
        'bandcamp',
        'jiosaavn',
        'preview',
      ],
      'deezer': {
        'enabled': true,
        'logged_in': deezerLoggedIn,
        'name': deezerLoggedIn ? 'Test User' : null,
        'offer': deezerLoggedIn ? 'PREMIUM' : null,
        'premium': deezerLoggedIn,
        'error': null,
      },
      'qobuz': {'enabled': true, 'configured': false, 'email': null},
      'monochrome': {
        'enabled': true,
        'configured': false,
        'session_configured': false,
        'servers': const <String>[],
        'base_url': 'https://mono.example.org',
      },
      'jiosaavn': {'enabled': true, 'base_url': 'https://saavn.dev'},
      'soundcloud': {'enabled': true},
      'bandcamp': {'enabled': true},
      'relays': {'count': 2},
      'preview': {'enabled': true},
    });
  }

  @override
  Future<String> deezerFlowTunersJson({
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    tunerCalls.add({'mode': mode, 'socksPort': socksPort});
    final error = tunersError;
    if (error != null) throw error;
    return tunersJson;
  }

  @override
  Future<List<rust.CanonicalTrack>> deezerFlowTracks({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    legacyFlowCalls.add({'limit': limit, 'mode': mode, 'socksPort': socksPort});
    return flowTracks;
  }

  @override
  Future<List<rust.CanonicalTrack>> deezerFlowTracksWithTuner({
    required int limit,
    String? tuner,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    flowCalls.add({
      'limit': limit,
      'tuner': tuner,
      'mode': mode,
      'socksPort': socksPort,
    });
    return flowTracks;
  }

  @override
  Future<List<rust.CanonicalTrack>> catalogCharts({
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    legacyChartsCalls.add({'mode': mode, 'socksPort': socksPort});
    return chartTracks;
  }

  @override
  Future<List<rust.CanonicalTrack>> catalogChartsProvider({
    required String provider,
    String? country,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    chartsCalls.add({
      'provider': provider,
      'country': country,
      'mode': mode,
      'socksPort': socksPort,
    });
    return chartTracks;
  }
}

ProviderContainer _controllerContainer({
  required _FlowChartsBridge bridge,
  required AppDatabase db,
  required FakeAudioEngine engine,
}) {
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      audioEngineProvider.overrideWithValue(engine),
      coreBridgeProvider.overrideWithValue(bridge),
      vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
      secretStoreProvider.overrideWithValue(FakeSecretStore()),
      platformServicesProvider.overrideWithValue(FakePlatformServices()),
      storageRootProvider.overrideWithValue(Directory.systemTemp.path),
      crashLogDirProvider.overrideWithValue(Directory.systemTemp.path),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'wave controller playDeezerFlow loads Flow tracks and plays them',
    () async {
      final db = await _openMemoryDb();
      addTearDown(db.closeDatabase);
      final bridge = _FlowChartsBridge()
        ..deezerLoggedIn = true
        ..flowTracks = [
          _catalogTrack('flow-1', 'Flow One'),
          _catalogTrack('flow-2', 'Flow Two'),
        ];
      final engine = FakeAudioEngine();
      final container = _controllerContainer(
        bridge: bridge,
        db: db,
        engine: engine,
      );
      final controller = container.read(waveControllerProvider.notifier);
      await controller.playDeezerFlow();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final state = container.read(waveControllerProvider);
      expect(state.error, isNull);
      expect(state.busy, isFalse);
      expect(state.info, 'Flow Deezer: 2 треков');
      expect(bridge.flowCalls.single, {
        'limit': 25,
        'tuner': null,
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      // The default Flow goes through `deezerFlowTracksWithTuner`, not the legacy call.
      expect(bridge.legacyFlowCalls, isEmpty);
      final player = container.read(playerControllerProvider);
      expect(player.queue.map((item) => item.id).toList(), [
        'flow-1',
        'flow-2',
      ]);
      expect(player.queue.first.context, 'flow');
      expect(engine.requests, isNotEmpty);
      expect(engine.requests.first.uri, contains('videoplayback'));
    },
  );

  test('wave controller playDeezerFlow reports login requirement when not logged in', () async {
    final db = await _openMemoryDb();
    addTearDown(db.closeDatabase);
    final bridge = _FlowChartsBridge();
    final engine = FakeAudioEngine();
    final container = _controllerContainer(
      bridge: bridge,
      db: db,
      engine: engine,
    );
    final controller = container.read(waveControllerProvider.notifier);
    await controller.playDeezerFlow();

    final state = container.read(waveControllerProvider);
    expect(state.error, 'Deezer: войдите в аккаунт в настройках источников');
    expect(state.info, isNull);
    expect(state.busy, isFalse);
    expect(bridge.statusCalls, 1);
    expect(bridge.flowCalls, isEmpty);
    expect(container.read(playerControllerProvider).queue, isEmpty);
  });

  test('wave controller playDeezerFlow reports empty Flow result', () async {
    final db = await _openMemoryDb();
    addTearDown(db.closeDatabase);
    final bridge = _FlowChartsBridge()..deezerLoggedIn = true;
    final engine = FakeAudioEngine();
    final container = _controllerContainer(
      bridge: bridge,
      db: db,
      engine: engine,
    );
    final controller = container.read(waveControllerProvider.notifier);
    await controller.playDeezerFlow();

    final state = container.read(waveControllerProvider);
    expect(
      state.error,
      'Deezer Flow не вернул треки (проверьте ARL в настройках источников)',
    );
    expect(state.busy, isFalse);
    expect(container.read(playerControllerProvider).queue, isEmpty);
  });

  testWidgets('home renders Deezer charts shelf and plays chart track', (
    tester,
  ) async {
    final bridge = _FlowChartsBridge()
      ..chartTracks = [
        _catalogTrack('chart-1', 'Chart One'),
        _catalogTrack('chart-2', 'Chart Two'),
      ];
    final h = (await tester.runAsync(() => _createHarness(bridge)))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: HomeWavePage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(bridge.chartsCalls, hasLength(1));
    expect(bridge.chartsCalls.single, {
      'provider': 'deezer',
      'country': null,
      'mode': rust.VpnMode.directOnly,
      'socksPort': null,
    });
    expect(bridge.legacyChartsCalls, isEmpty);
    await tester.ensureVisible(find.byKey(const ValueKey('home-charts-shelf')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-charts-shelf')), findsOneWidget);
    expect(find.text('Чарты Deezer'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-charts-tile-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-charts-tile-1')), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('home-charts-tile-0')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home-charts-tile-0')));
    await tester.pump();
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomeWavePage)),
    );
    final player = container.read(playerControllerProvider);
    expect(player.queue.map((item) => item.id).toList(), [
      'chart-1',
      'chart-2',
    ]);
    expect(player.queue.first.context, 'charts');
    expect(h.engine.requests, isNotEmpty);
  });

  testWidgets(
    'home reloads charts shelf when sources status signature changes',
    (tester) async {
      final bridge = _FlowChartsBridge()
        ..chartTracks = [_catalogTrack('chart-1', 'Chart One')];
      final h = (await tester.runAsync(() => _createHarness(bridge)))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(),
          child: const MaterialApp(home: HomeWavePage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(bridge.chartsCalls, hasLength(1));

      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeWavePage)),
      );
      await tester.runAsync(
        () => container.read(sourcesControllerProvider.notifier).load(),
      );
      await tester.pumpAndSettle();
      expect(bridge.chartsCalls, hasLength(2));
      expect(find.byKey(const ValueKey('home-charts-shelf')), findsOneWidget);

      // Re-applying an identical status must not reload the shelf repeatedly.
      await tester.runAsync(
        () => container.read(sourcesControllerProvider.notifier).load(),
      );
      await tester.pumpAndSettle();
      expect(bridge.chartsCalls, hasLength(2));
    },
  );
}
