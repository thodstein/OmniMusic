import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/home_wave/home_charts_controller.dart';
import 'package:omnimusic/features/home_wave/home_wave_page.dart';
import 'package:omnimusic/features/radio/radio_catalog.dart';
import 'package:omnimusic/features/settings/sources_controller.dart';
import 'package:omnimusic/features/wave/wave_controller.dart';
import 'package:omnimusic/features/wave/wave_page.dart';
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
    'omnimusic-flow-tuners-test-',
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
  final Map<String, List<rust.CanonicalTrack>> chartResponses = {};
  String tunersJson = '[]';
  Object? tunersError;
  Object? chartsError;
  final List<Map<String, Object?>> tunerCalls = [];
  final List<Map<String, Object?>> flowCalls = [];
  final List<Map<String, Object?>> chartsCalls = [];
  final List<Map<String, Object?>> legacyFlowCalls = [];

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
    final error = chartsError;
    if (error != null) throw error;
    return chartResponses['$provider|${country ?? ''}'] ?? chartTracks;
  }
}

/// Bridge whose charts calls stay pending until completed by the test.
class _ManualChartsBridge extends _FlowChartsBridge {
  final List<Completer<List<rust.CanonicalTrack>>> pending = [];

  @override
  Future<List<rust.CanonicalTrack>> catalogChartsProvider({
    required String provider,
    String? country,
    required rust.VpnMode mode,
    int? socksPort,
  }) {
    chartsCalls.add({
      'provider': provider,
      'country': country,
      'mode': mode,
      'socksPort': socksPort,
    });
    final completer = Completer<List<rust.CanonicalTrack>>();
    pending.add(completer);
    return completer.future;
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

Future<void> _flush(WidgetTester tester) async {
  await tester.runAsync(
    () async => Future<void>.delayed(const Duration(milliseconds: 80)),
  );
  await tester.pumpAndSettle();
}

Finder _pageScrollable(String storageKey) => find
    .descendant(
      of: find.byKey(PageStorageKey<String>(storageKey)),
      matching: find.byType(Scrollable),
    )
    .first;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WaveFlowTuner parsing', () {
    test('parses valid payload and skips malformed rows', () {
      const raw =
          '[{"id":"focus","title":"Фокус"},'
          '{"id":"","title":"Пустой"},'
          '{"id":"focus","title":"Дубликат"},'
          '{"id":"chill","title":" Спокойствие "},'
          '{"id":7,"title":"Число"},'
          '"мусор"]';
      final tuners = WaveFlowTuner.parseList(raw);
      expect(tuners.map((tuner) => tuner.id).toList(), ['focus', 'chill']);
      expect(tuners.last.title, 'Спокойствие');
    });

    test('rejects non-list and broken JSON payloads', () {
      expect(
        () => WaveFlowTuner.parseList('{"id":"focus"}'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => WaveFlowTuner.parseList('not json'),
        throwsA(isA<FormatException>()),
      );
      expect(WaveFlowTuner.parseList('[]'), isEmpty);
    });
  });

  group('Wave controller Flow tuners', () {
    test('loadFlowTuners loads tuners through the bridge route', () async {
      final db = await _openMemoryDb();
      addTearDown(db.closeDatabase);
      final bridge = _FlowChartsBridge()
        ..deezerLoggedIn = true
        ..tunersJson =
            '[{"id":"focus","title":"Фокус"},{"id":"chill","title":"Спокойствие"}]';
      final container = _controllerContainer(
        bridge: bridge,
        db: db,
        engine: FakeAudioEngine(),
      );
      final controller = container.read(waveControllerProvider.notifier);
      await controller.loadFlowTuners();

      final state = container.read(waveControllerProvider);
      expect(state.flowTuners.map((tuner) => tuner.id).toList(), [
        'focus',
        'chill',
      ]);
      expect(state.flowTunersLoaded, isTrue);
      expect(state.flowTunersLoading, isFalse);
      expect(state.flowTunersError, isNull);
      expect(bridge.tunerCalls.single, {
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
    });

    test('selectFlowTuner persists the id and playDeezerFlow requests that tuner', () async {
      final db = await _openMemoryDb();
      addTearDown(db.closeDatabase);
      final bridge = _FlowChartsBridge()
        ..deezerLoggedIn = true
        ..tunersJson = '[{"id":"focus","title":"Фокус"},{"id":"chill","title":"Спокойствие"}]'
        ..flowTracks = [
          _catalogTrack('flow-1', 'Flow One'),
          _catalogTrack('flow-2', 'Flow Two'),
        ];
      final container = _controllerContainer(
        bridge: bridge,
        db: db,
        engine: FakeAudioEngine(),
      );
      final controller = container.read(waveControllerProvider.notifier);
      await controller.loadFlowTuners();
      await controller.selectFlowTuner('focus');

      expect(container.read(appSettingsProvider).deezerFlowTuner, 'focus');
      // The tuner list survives the settings-driven rebuild of the wave state.
      final afterSelect = container.read(waveControllerProvider);
      expect(afterSelect.flowTuners, hasLength(2));
      expect(afterSelect.flowTunersError, isNull);

      await controller.playDeezerFlow();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bridge.flowCalls.single, {
        'limit': 25,
        'tuner': 'focus',
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      expect(bridge.legacyFlowCalls, isEmpty);
      var state = container.read(waveControllerProvider);
      expect(state.error, isNull);
      expect(state.info, 'Flow Deezer · Фокус: 2 треков');

      await controller.selectFlowTuner('');
      expect(container.read(appSettingsProvider).deezerFlowTuner, '');
      await controller.playDeezerFlow();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bridge.flowCalls, hasLength(2));
      expect(bridge.flowCalls.last['tuner'], isNull);
      state = container.read(waveControllerProvider);
      expect(state.error, isNull);
      expect(state.info, 'Flow Deezer: 2 треков');
    });

    test(
      'tuner list failure falls back to the default Flow with tuner null',
      () async {
        final db = await _openMemoryDb();
        addTearDown(db.closeDatabase);
        final bridge = _FlowChartsBridge()
          ..deezerLoggedIn = true
          ..tunersError = Exception('unauthorized')
          ..flowTracks = [_catalogTrack('flow-1', 'Flow One')];
        final container = _controllerContainer(
          bridge: bridge,
          db: db,
          engine: FakeAudioEngine(),
        );
        await container
            .read(appSettingsProvider.notifier)
            .setDeezerFlowTuner('focus');
        final controller = container.read(waveControllerProvider.notifier);
        await controller.loadFlowTuners();

        var state = container.read(waveControllerProvider);
        expect(state.flowTuners, isEmpty);
        expect(state.flowTunersLoaded, isFalse);
        expect(state.flowTunersLoading, isFalse);
        expect(
          state.flowTunersError,
          'Deezer: войдите в аккаунт в настройках источников',
        );

        await controller.playDeezerFlow();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(bridge.flowCalls.single['tuner'], isNull);
        state = container.read(waveControllerProvider);
        expect(state.error, isNull);
        expect(state.info, 'Flow Deezer: 1 треков');
      },
    );

    test('generic tuner list errors keep a readable prefix', () async {
      final db = await _openMemoryDb();
      addTearDown(db.closeDatabase);
      final bridge = _FlowChartsBridge()
        ..deezerLoggedIn = true
        ..tunersError = Exception('сеть недоступна');
      final container = _controllerContainer(
        bridge: bridge,
        db: db,
        engine: FakeAudioEngine(),
      );
      final controller = container.read(waveControllerProvider.notifier);
      await controller.loadFlowTuners();

      final state = container.read(waveControllerProvider);
      expect(state.flowTunersError, 'Тюнеры Flow: сеть недоступна');
    });

    test('invalid tuner JSON is reported as a readable error', () async {
      final db = await _openMemoryDb();
      addTearDown(db.closeDatabase);
      final bridge = _FlowChartsBridge()
        ..deezerLoggedIn = true
        ..tunersJson = '{"not":"a list"}';
      final container = _controllerContainer(
        bridge: bridge,
        db: db,
        engine: FakeAudioEngine(),
      );
      final controller = container.read(waveControllerProvider.notifier);
      await controller.loadFlowTuners();

      final state = container.read(waveControllerProvider);
      expect(
        state.flowTunersError,
        'Тюнеры Flow: некорректный формат списка тюнеров',
      );
      expect(state.flowTunersLoaded, isFalse);
    });

    test('a saved tuner missing from the loaded list falls back to the default Flow', () async {
      final db = await _openMemoryDb();
      addTearDown(db.closeDatabase);
      final bridge = _FlowChartsBridge()
        ..deezerLoggedIn = true
        ..tunersJson = '[{"id":"focus","title":"Фокус"}]'
        ..flowTracks = [_catalogTrack('flow-1', 'Flow One')];
      final container = _controllerContainer(
        bridge: bridge,
        db: db,
        engine: FakeAudioEngine(),
      );
      await container
          .read(appSettingsProvider.notifier)
          .setDeezerFlowTuner('stale-tuner');
      final controller = container.read(waveControllerProvider.notifier);
      await controller.loadFlowTuners();
      await controller.playDeezerFlow();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(bridge.flowCalls.single['tuner'], isNull);
      expect(container.read(waveControllerProvider).error, isNull);
    });
  });

  group('Home charts controller', () {
    test('loads charts for the provider and country from settings', () async {
      final db = await _openMemoryDb();
      addTearDown(db.closeDatabase);
      final bridge = _FlowChartsBridge()
        ..chartTracks = [
          _catalogTrack('chart-1', 'Chart One'),
          _catalogTrack('chart-2', 'Chart Two'),
        ];
      final container = _controllerContainer(
        bridge: bridge,
        db: db,
        engine: FakeAudioEngine(),
      );
      final controller = container.read(homeChartsControllerProvider.notifier);
      await controller.load();

      var state = container.read(homeChartsControllerProvider);
      expect(state.tracks.map((track) => track.id).toList(), [
        'chart-1',
        'chart-2',
      ]);
      expect(state.loading, isFalse);
      expect(state.error, isNull);
      expect(bridge.chartsCalls.single, {
        'provider': 'deezer',
        'country': null,
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });

      await container
          .read(appSettingsProvider.notifier)
          .setChartProvider('apple');
      await controller.load();
      expect(bridge.chartsCalls.last, {
        'provider': 'apple',
        'country': null,
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });

      await container.read(appSettingsProvider.notifier).setChartCountry('ru');
      expect(container.read(appSettingsProvider).chartCountry, 'RU');
      await controller.load();
      expect(bridge.chartsCalls.last, {
        'provider': 'apple',
        'country': 'RU',
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });

      await container
          .read(appSettingsProvider.notifier)
          .setChartProvider('deezer');
      await controller.load();
      expect(bridge.chartsCalls.last, {
        'provider': 'deezer',
        'country': 'RU',
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      state = container.read(homeChartsControllerProvider);
      expect(state.error, isNull);
    });

    test('reports charts errors without throwing or duplicating prefixes', () async {
      final db = await _openMemoryDb();
      addTearDown(db.closeDatabase);
      final bridge = _FlowChartsBridge()
        ..chartsError = Exception(
          'Чарты: неизвестный провайдер "lastfm" (доступны "deezer" и "apple")',
        );
      final container = _controllerContainer(
        bridge: bridge,
        db: db,
        engine: FakeAudioEngine(),
      );
      final controller = container.read(homeChartsControllerProvider.notifier);
      await controller.load();

      var state = container.read(homeChartsControllerProvider);
      expect(
        state.error,
        'Чарты: неизвестный провайдер "lastfm" (доступны "deezer" и "apple")',
      );
      expect(state.loading, isFalse);
      expect(state.tracks, isEmpty);

      bridge.chartsError = Exception('сеть недоступна');
      await controller.load();
      state = container.read(homeChartsControllerProvider);
      expect(state.error, 'Чарты: сеть недоступна');
    });

    test('ignores stale charts responses from superseded requests', () async {
      final db = await _openMemoryDb();
      addTearDown(db.closeDatabase);
      final bridge = _ManualChartsBridge();
      final container = _controllerContainer(
        bridge: bridge,
        db: db,
        engine: FakeAudioEngine(),
      );
      final controller = container.read(homeChartsControllerProvider.notifier);
      final first = controller.load();
      await container
          .read(appSettingsProvider.notifier)
          .setChartProvider('apple');
      final second = controller.load();
      expect(bridge.pending, hasLength(2));

      bridge.pending[1].complete([_catalogTrack('apple-1', 'Apple One')]);
      await second;
      var state = container.read(homeChartsControllerProvider);
      expect(state.provider, 'apple');
      expect(state.tracks.single.id, 'apple-1');

      bridge.pending[0].complete([_catalogTrack('deezer-1', 'Deezer One')]);
      await first;
      state = container.read(homeChartsControllerProvider);
      expect(state.provider, 'apple');
      expect(state.tracks.single.id, 'apple-1');
    });
  });

  group('Wave page Flow tuners UI', () {
    testWidgets(
      'shows tuner chips, saves the selection and starts Flow with the tuner',
      (tester) async {
        final bridge = _FlowChartsBridge()
          ..deezerLoggedIn = true
          ..tunersJson = '[{"id":"focus","title":"Фокус"},{"id":"chill","title":"Спокойствие"}]'
          ..flowTracks = [
            _catalogTrack('flow-1', 'Flow One'),
            _catalogTrack('flow-2', 'Flow Two'),
          ];
        final h = (await tester.runAsync(() => _createHarness(bridge)))!;
        addTearDown(() async => tester.runAsync(h.dispose));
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
        // Sources load asynchronously (stored ARL): tuners load once Deezer is in.
        await tester.runAsync(
          () => container
              .read(sourcesControllerProvider.notifier)
              .refreshStatus(),
        );
        await tester.pumpAndSettle();

        expect(bridge.tunerCalls, hasLength(1));
        final waveScroll = _pageScrollable('wave-scroll');
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('wave-flow-tuner-focus')),
          120,
          scrollable: waveScroll,
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('wave-flow-tuner-default')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('wave-flow-tuner-focus')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('wave-flow-tuner-chill')),
          findsOneWidget,
        );
        expect(find.text('Обычный Flow'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('wave-flow-tuner-focus')));
        await tester.pumpAndSettle();
        expect(container.read(appSettingsProvider).deezerFlowTuner, 'focus');
        // Chips stay rendered after the selection is persisted.
        expect(
          find.byKey(const ValueKey('wave-flow-tuner-focus')),
          findsOneWidget,
        );
        final selectedChip = tester.widget<ChoiceChip>(
          find.byKey(const ValueKey('wave-flow-tuner-focus')),
        );
        expect(selectedChip.selected, isTrue);

        final start = find.byKey(const ValueKey('wave-flow-start'));
        await tester.ensureVisible(start);
        await tester.pumpAndSettle();
        await tester.tap(start);
        await _flush(tester);

        expect(bridge.flowCalls.single, {
          'limit': 25,
          'tuner': 'focus',
          'mode': rust.VpnMode.directOnly,
          'socksPort': null,
        });
        expect(bridge.legacyFlowCalls, isEmpty);
        expect(container.read(waveControllerProvider).error, isNull);

        // Back to «Обычный Flow»: the start button sends tuner null.
        final defaultChip = find.byKey(
          const ValueKey('wave-flow-tuner-default'),
        );
        await tester.ensureVisible(defaultChip);
        await tester.pumpAndSettle();
        await tester.tap(defaultChip);
        await tester.pumpAndSettle();
        expect(container.read(appSettingsProvider).deezerFlowTuner, '');
        await tester.ensureVisible(start);
        await tester.pumpAndSettle();
        await tester.tap(start);
        await _flush(tester);
        expect(bridge.flowCalls, hasLength(2));
        expect(bridge.flowCalls.last['tuner'], isNull);
      },
    );

    testWidgets(
      'tuner load failure shows the error and Flow still starts with tuner null',
      (tester) async {
        final bridge = _FlowChartsBridge()
          ..deezerLoggedIn = true
          ..tunersError = Exception('unauthorized')
          ..flowTracks = [_catalogTrack('flow-1', 'Flow One')];
        final h = (await tester.runAsync(() => _createHarness(bridge)))!;
        addTearDown(() async => tester.runAsync(h.dispose));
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
        await container
            .read(appSettingsProvider.notifier)
            .setDeezerFlowTuner('focus');
        await tester.runAsync(
          () => container
              .read(sourcesControllerProvider.notifier)
              .refreshStatus(),
        );
        await tester.pumpAndSettle();

        final errorFinder = find.byKey(
          const ValueKey('wave-flow-tuners-error'),
        );
        await tester.scrollUntilVisible(
          errorFinder,
          120,
          scrollable: _pageScrollable('wave-scroll'),
        );
        await tester.pumpAndSettle();
        expect(errorFinder, findsOneWidget);
        expect(
          find.textContaining(
            'Deezer: войдите в аккаунт в настройках источников',
          ),
          findsWidgets,
        );
        expect(find.textContaining('запустится обычный Flow'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('wave-flow-tuner-focus')),
          findsNothing,
        );
        // The default chip is still offered.
        expect(
          find.byKey(const ValueKey('wave-flow-tuner-default')),
          findsOneWidget,
        );

        final start = find.byKey(const ValueKey('wave-flow-start'));
        await tester.ensureVisible(start);
        await tester.pumpAndSettle();
        await tester.tap(start);
        await _flush(tester);
        expect(bridge.flowCalls.single['tuner'], isNull);
        expect(container.read(waveControllerProvider).error, isNull);

        // Retry after the account is fixed loads the tuner list again.
        bridge
          ..tunersError = null
          ..tunersJson = '[{"id":"focus","title":"Фокус"}]';
        final retry = find.byKey(const ValueKey('wave-flow-tuners-retry'));
        await tester.ensureVisible(retry);
        await tester.pumpAndSettle();
        await tester.tap(retry);
        await tester.pumpAndSettle();
        expect(errorFinder, findsNothing);
        expect(bridge.tunerCalls, hasLength(2));
        final retried = container.read(waveControllerProvider);
        expect(retried.flowTunersError, isNull);
        expect(retried.flowTunersLoaded, isTrue);
        expect(retried.flowTuners.map((tuner) => tuner.id), ['focus']);
        // The error block collapsed, so scroll the tuner chips back into the viewport.
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('wave-flow-tuner-focus')),
          -120,
          scrollable: _pageScrollable('wave-scroll'),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('wave-flow-tuner-focus')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('wave-flow-tuner-focus')),
            matching: find.text('Фокус'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('empty tuner list keeps the default Flow available', (
      tester,
    ) async {
      final bridge = _FlowChartsBridge()..deezerLoggedIn = true;
      final h = (await tester.runAsync(() => _createHarness(bridge)))!;
      addTearDown(() async => tester.runAsync(h.dispose));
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
      await tester.runAsync(
        () =>
            container.read(sourcesControllerProvider.notifier).refreshStatus(),
      );
      await tester.pumpAndSettle();

      final emptyFinder = find.byKey(const ValueKey('wave-flow-tuners-empty'));
      await tester.scrollUntilVisible(
        emptyFinder,
        120,
        scrollable: _pageScrollable('wave-scroll'),
      );
      await tester.pumpAndSettle();
      expect(emptyFinder, findsOneWidget);
      expect(find.textContaining('используется обычный Flow'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('wave-flow-tuner-default')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('wave-flow-tuners-error')),
        findsNothing,
      );
    });

    testWidgets('without Deezer login only the hint is shown', (tester) async {
      final bridge = _FlowChartsBridge();
      final h = (await tester.runAsync(() => _createHarness(bridge)))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(),
          child: const MaterialApp(home: WavePage()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('wave-deezer-hint')), findsOneWidget);
      expect(find.byKey(const ValueKey('wave-flow-start')), findsNothing);
      expect(
        find.byKey(const ValueKey('wave-flow-tuner-default')),
        findsNothing,
      );
      expect(bridge.tunerCalls, isEmpty);
    });
  });

  group('Home charts shelf UI', () {
    testWidgets('switches provider and country and reloads the shelf', (
      tester,
    ) async {
      final bridge = _FlowChartsBridge()
        ..chartResponses['deezer|'] = [_catalogTrack('dz-1', 'Deezer One')]
        ..chartResponses['apple|'] = [_catalogTrack('ap-1', 'Apple One')]
        ..chartResponses['apple|RU'] = [_catalogTrack('ru-1', 'Russian One')]
        ..chartResponses['deezer|RU'] = [
          _catalogTrack('dz-2', 'Deezer RU One'),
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
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeWavePage)),
      );
      final homeScroll = _pageScrollable('home-scroll');

      expect(bridge.chartsCalls, hasLength(1));
      expect(bridge.chartsCalls.single, {
        'provider': 'deezer',
        'country': null,
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('home-charts-provider-apple')),
        200,
        scrollable: homeScroll,
      );
      await tester.pumpAndSettle();
      expect(find.text('Чарты Deezer'), findsOneWidget);
      expect(find.byKey(const ValueKey('home-charts-tile-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('home-charts-country')), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('home-charts-provider-apple')),
      );
      await tester.pumpAndSettle();
      expect(container.read(appSettingsProvider).chartProvider, 'apple');
      expect(bridge.chartsCalls, hasLength(2));
      expect(bridge.chartsCalls.last, {
        'provider': 'apple',
        'country': null,
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      expect(find.text('Чарты Apple Music'), findsOneWidget);
      expect(find.text('Apple One'), findsOneWidget);
      expect(find.byKey(const ValueKey('home-charts-country')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('home-charts-country')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Россия').last);
      await tester.pumpAndSettle();
      expect(container.read(appSettingsProvider).chartCountry, 'RU');
      expect(bridge.chartsCalls, hasLength(3));
      expect(bridge.chartsCalls.last, {
        'provider': 'apple',
        'country': 'RU',
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      expect(find.text('Russian One'), findsOneWidget);

      // Back to Deezer: the country setting is still forwarded.
      await tester.tap(
        find.byKey(const ValueKey('home-charts-provider-deezer')),
      );
      await tester.pumpAndSettle();
      expect(container.read(appSettingsProvider).chartProvider, 'deezer');
      expect(bridge.chartsCalls, hasLength(4));
      expect(bridge.chartsCalls.last, {
        'provider': 'deezer',
        'country': 'RU',
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      expect(find.text('Deezer RU One'), findsOneWidget);
      expect(find.byKey(const ValueKey('home-charts-country')), findsNothing);
    });

    testWidgets('charts errors are shown inline without breaking home', (
      tester,
    ) async {
      final bridge = _FlowChartsBridge()
        ..chartsError = Exception(
          'Чарты: неизвестный провайдер "lastfm" (доступны "deezer" и "apple")',
        );
      final h = (await tester.runAsync(() => _createHarness(bridge)))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(),
          child: const MaterialApp(home: HomeWavePage()),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('Что послушаем?'), findsOneWidget);
      final errorFinder = find.byKey(const ValueKey('home-charts-error'));
      await tester.ensureVisible(errorFinder);
      await tester.pumpAndSettle();
      expect(errorFinder, findsOneWidget);
      expect(
        find.text(
          'Чарты: неизвестный провайдер "lastfm" (доступны "deezer" и "apple")',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('home-charts-shelf')), findsNothing);
      // The picker stays usable so the user can switch to another provider.
      expect(
        find.byKey(const ValueKey('home-charts-provider-deezer')),
        findsOneWidget,
      );
    });

    testWidgets('empty charts result shows a friendly empty state', (
      tester,
    ) async {
      final bridge = _FlowChartsBridge();
      final h = (await tester.runAsync(() => _createHarness(bridge)))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(),
          child: const MaterialApp(home: HomeWavePage()),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final emptyFinder = find.byKey(const ValueKey('home-charts-empty'));
      await tester.ensureVisible(emptyFinder);
      await tester.pumpAndSettle();
      expect(emptyFinder, findsOneWidget);
      expect(
        find.textContaining('Чарты Deezer: треков пока нет'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('home-charts-shelf')), findsNothing);
      expect(find.byKey(const ValueKey('home-charts-error')), findsNothing);
      expect(
        find.byKey(const ValueKey('home-charts-provider-apple')),
        findsOneWidget,
      );
    });
  });
}
