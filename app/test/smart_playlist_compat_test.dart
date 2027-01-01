import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/theme.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/playlists/playlists_controller.dart';
import 'package:omnimusic/features/playlists/playlists_page.dart';
import 'package:omnimusic/features/playlists/smart_rules.dart';
import 'package:omnimusic/features/wave/wave_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';
import 'support/harness.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-smart-compat-');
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
  int smartFilterCalls = 0;
  String? lastRulesJson;

  @override
  List<rust.CanonicalTrack> smartPlaylistFilter({
    required List<rust.CanonicalTrack> tracks,
    required String rulesJson,
    required List<rust.TrackFeatures> features,
    required List<String> featureIds,
    required List<rust.PlaybackHistoryEvent> history,
    int? nowMs,
  }) {
    smartFilterCalls++;
    lastRulesJson = rulesJson;
    return super.smartPlaylistFilter(
      tracks: tracks,
      rulesJson: rulesJson,
      features: features,
      featureIds: featureIds,
      history: history,
      nowMs: nowMs,
    );
  }
}

class _Env {
  _Env({
    required this.container,
    required this.db,
    required this.dir,
    required this.bridge,
  });

  final ProviderContainer container;
  final AppDatabase db;
  final Directory dir;
  final _CountingBridge bridge;

  Future<void> dispose() async {
    container.dispose();
    await db.closeDatabase();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_Env> _openEnv() async {
  final (db, dir) = await _openDb();
  final bridge = _CountingBridge();
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      audioEngineProvider.overrideWithValue(FakeAudioEngine()),
      platformServicesProvider.overrideWithValue(FakePlatformServices()),
      coreBridgeProvider.overrideWithValue(bridge),
      vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
      secretStoreProvider.overrideWithValue(FakeSecretStore()),
      storageRootProvider.overrideWithValue(dir.path),
    ],
  );
  return _Env(container: container, db: db, dir: dir, bridge: bridge);
}

rust.CanonicalTrack _track({
  required String id,
  required String title,
  List<String> artists = const ['Daft Punk'],
  rust.AudioCodec? codec = rust.AudioCodec.flac,
  String? localPath,
  String? isrc,
  int addedAtMs = 1700000000000,
}) => rust.CanonicalTrack(
  id: id,
  title: title,
  artists: artists,
  album: 'Test Album',
  durationMs: BigInt.from(180000),
  isrc: isrc,
  isExplicit: false,
  hasCleanVersion: false,
  localPath: localPath,
  cacheStatus: rust.CacheStatus.downloaded,
  container: codec == rust.AudioCodec.mp3 ? 'mp3' : 'flac',
  codec: codec,
  addedAtMs: addedAtMs,
  sourceHints: const {},
);

SmartRuleset _ruleset(
  List<SmartRule> rules, {
  SmartMatch match = SmartMatch.all,
}) => SmartRuleset(match: match, rules: rules);

SmartRule _rule(
  SmartRuleField field,
  SmartOperator operator, [
  String value = '',
  String value2 = '',
]) => SmartRule(field: field, operator: operator, value: value, value2: value2);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Legacy smart rules evaluation', () {
    test('classifies v1, legacy and malformed JSON payloads', () {
      expect(classifySmartRulesJson(null), SmartRulesFormat.empty);
      expect(classifySmartRulesJson('  '), SmartRulesFormat.empty);
      expect(
        classifySmartRulesJson(const SmartRuleset().encode()),
        SmartRulesFormat.v1,
      );
      expect(isRulesetV1Json('{"schema_version":1,"rules":[]}'), isTrue);
      expect(isRulesetV1Json('{"limit":10}'), isFalse);
      expect(classifySmartRulesJson('{"limit":10}'), SmartRulesFormat.legacy);
      expect(classifySmartRulesJson('not json'), SmartRulesFormat.malformed);
      expect(classifySmartRulesJson('[1,2]'), SmartRulesFormat.malformed);
      expect(SmartRuleset.tryDecodeStrict('{"limit":10}'), isNull);
      expect(SmartRuleset.tryDecodeStrict('not json'), isNull);
      expect(
        SmartRuleset.tryDecodeStrict('{"schema_version":2,"rules":[]}'),
        isNull,
      );
      final ruleset = SmartRuleset.tryDecodeStrict(
        const SmartRuleset(
          rules: [
            SmartRule(
              field: SmartRuleField.artist,
              operator: SmartOperator.contains,
              value: 'daft',
            ),
          ],
        ).encode(),
      );
      expect(ruleset, isNotNull);
      expect(ruleset!.rules.single.value, 'daft');
    });

    test('mirrors wave_engine filter_smart_playlist semantics', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      final old = now - 60 * 86400000;
      final tracks = [
        _track(
          id: 't1',
          title: 'Around The World',
          codec: rust.AudioCodec.flac,
          localPath: r'C:\Music\t1.flac',
          isrc: 'ISRC1',
          addedAtMs: now,
        ),
        _track(
          id: 't2',
          title: 'Chill Vibes',
          codec: rust.AudioCodec.mp3,
          localPath: r'C:\Music\t2.mp3',
          addedAtMs: now,
        ),
        _track(
          id: 't3',
          title: 'Harder Better',
          artists: const ['Other Band'],
          codec: rust.AudioCodec.flac,
          localPath: r'C:\Music\t3.flac',
          isrc: 'ISRC3',
          addedAtMs: old,
        ),
      ];
      final features = <String, rust.TrackFeatures>{
        't1': const rust.TrackFeatures(bpm: 128, camelot: '8B', energy: 0.8),
        't2': const rust.TrackFeatures(bpm: 90, camelot: '4A', energy: 0.3),
        't3': const rust.TrackFeatures(bpm: 125, camelot: '9A', energy: 0.7),
      };
      final history = [
        rust.PlaybackHistoryEvent(
          trackId: 't1',
          startedAtMs: now,
          msPlayed: BigInt.from(30000),
          completed: true,
          skippedEarly: false,
          context: 'test',
        ),
      ];
      List<String> ids(String rules) => evaluateLegacySmartRules(
        rules,
        tracks: tracks,
        features: features,
        history: history,
        nowMs: now,
      ).map((t) => t.id).toList();

      expect(ids('{"only_lossless":true}'), ['t1', 't3']);
      expect(ids('{"artist":"daft"}'), ['t1', 't2']);
      expect(ids('{"min_bpm":100,"max_bpm":130}'), ['t1', 't3']);
      expect(ids('{"camelot_prefix":"8"}'), ['t1']);
      expect(ids('{"isrc_present":true}'), ['t1', 't3']);
      expect(ids('{"limit":1}'), ['t1']);
      expect(ids('{"added_within_days":7}'), ['t1', 't2']);
      expect(ids('{"not_played_within_days":7}'), ['t2', 't3']);
      expect(ids('{}'), ['t1', 't2', 't3']);
      // Malformed JSON falls back to the Rust serde default (no filters).
      expect(ids('not json'), ['t1', 't2', 't3']);
    });
  });

  group('Playlists controller legacy compatibility', () {
    test(
      'opens legacy smart playlists, evaluates tracks and converts rules',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        final now = DateTime.now().millisecondsSinceEpoch;
        await env.db.upsertTracks([
          _track(
            id: 't1',
            title: 'Around The World',
            addedAtMs: now,
            localPath: r'C:\Music\t1.flac',
          ),
          _track(
            id: 't2',
            title: 'Chill Vibes',
            addedAtMs: now - 1000,
            localPath: r'C:\Music\t2.mp3',
            codec: rust.AudioCodec.mp3,
          ),
          _track(
            id: 't3',
            title: 'Harder Better',
            artists: const ['Other Band'],
            addedAtMs: now - 60 * 86400000,
            localPath: r'C:\Music\t3.flac',
          ),
        ]);
        await env.db.saveFeatures('t1', bpm: 128, camelot: '8B', energy: 0.8);
        await env.db.saveFeatures('t2', bpm: 90, camelot: '4A', energy: 0.3);
        await env.db.saveFeatures('t3', bpm: 125, camelot: '9A', energy: 0.7);

        final legacyJson = jsonEncode({
          'artist': 'daft',
          'min_bpm': 80,
          'max_bpm': 130,
          'limit': 1,
        });
        final id = await env.db.createPlaylist(
          name: 'Wave Legacy',
          isSmart: true,
          smartRulesJson: legacyJson,
        );
        final controller = env.container.read(
          playlistsControllerProvider.notifier,
        );
        await controller.load();
        final playlist = (await env.db.playlists()).singleWhere(
          (x) => x.id == id,
        );
        await controller.openPlaylist(playlist);

        var state = env.container.read(playlistsControllerProvider);
        expect(state.smartRuleErrors, isEmpty);
        expect(state.smartLegacy, isTrue);
        expect(state.tracks.map((t) => t.id), ['t1']);
        expect(state.smartLegacyNotes, contains(contains('limit')));
        expect(state.smartRuleset!.rules, hasLength(2));
        expect(state.smartRuleset!.rules[0].field, SmartRuleField.artist);
        expect(state.smartRuleset!.rules[0].operator, SmartOperator.contains);
        expect(state.smartRuleset!.rules[0].value, 'daft');
        expect(state.smartRuleset!.rules[1].field, SmartRuleField.bpm);
        expect(state.smartRuleset!.rules[1].operator, SmartOperator.between);
        expect(state.smartRuleset!.rules[1].value, '80');
        expect(state.smartRuleset!.rules[1].value2, '130');
        expect(state.smartPreviews[id]?.map((t) => t.id), ['t1']);
        // Stored legacy JSON stays untouched until the user explicitly saves.
        final stored = (await env.db.playlists()).singleWhere(
          (x) => x.id == id,
        );
        expect(stored.smartRulesJson, legacyJson);

        // Saving from the converted ruleset overwrites the legacy payload with v1 JSON.
        final errors = await controller.saveSmartRules(state.smartRuleset!);
        expect(errors, isEmpty);
        final updated = (await env.db.playlists()).singleWhere(
          (x) => x.id == id,
        );
        final decoded = jsonDecode(updated.smartRulesJson!) as Map;
        expect(decoded['schema_version'], 1);
        expect(decoded['match'], 'all');
        expect((decoded['rules'] as List), hasLength(2));
        state = env.container.read(playlistsControllerProvider);
        expect(state.smartLegacy, isFalse);
        expect(state.smartLegacyNotes, isEmpty);
        // The legacy-only `limit` is dropped by the conversion, so both matching tracks remain.
        expect(state.tracks.map((t) => t.id), ['t1', 't2']);
      },
    );
  });

  group('Smart playlist compatibility UI', () {
    testWidgets(
      'legacy playlist shows tracks without outdated-format error and saves v1 JSON',
      (tester) async {
        final h = (await tester.runAsync(createHarness))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        final now = DateTime.now().millisecondsSinceEpoch;
        late String playlistId;
        await tester.runAsync(() async {
          await h.db.upsertTracks([
            _track(
              id: 't1',
              title: 'Around The World',
              addedAtMs: now,
              localPath: r'C:\Music\t1.flac',
            ),
            _track(
              id: 't2',
              title: 'Chill Vibes',
              addedAtMs: now,
              localPath: r'C:\Music\t2.flac',
            ),
          ]);
          await h.db.saveFeatures('t1', bpm: 128, camelot: '8B', energy: 0.8);
          await h.db.saveFeatures('t2', bpm: 90, camelot: '4A', energy: 0.3);
          playlistId = await h.db.createPlaylist(
            name: 'Wave Legacy',
            isSmart: true,
            smartRulesJson: '{"artist":"daft","min_bpm":120,"limit":5,"only_lossless":true}',
          );
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: h.overrides(),
            child: MaterialApp(
              theme: OmniTheme.dark(),
              home: const PlaylistsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(PlaylistsPage)),
        );
        final playlist = (await tester.runAsync(() => h.db.playlists()))!
            .firstWhere((x) => x.id == playlistId);
        await tester.runAsync(
          () => container
              .read(playlistsControllerProvider.notifier)
              .openPlaylist(playlist),
        );
        await tester.pumpAndSettle();

        final scrollable = find.byType(Scrollable).first;
        Future<void> reveal(Key key) async {
          await tester.scrollUntilVisible(
            find.byKey(key),
            200,
            scrollable: scrollable,
          );
          await tester.pumpAndSettle();
        }

        await reveal(const ValueKey('smart-legacy-banner'));
        expect(
          find.byKey(const ValueKey('smart-legacy-banner')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Правила старого формата (Wave)'),
          findsOneWidget,
        );
        expect(find.textContaining('устаревший формат'), findsNothing);

        await reveal(const ValueKey('playlist-smart-editor'));
        expect(find.byKey(const ValueKey('smart-rule-0')), findsOneWidget);
        expect(find.byKey(const ValueKey('smart-rule-1')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('smart-legacy-notes')),
          findsOneWidget,
        );
        expect(find.textContaining('only_lossless'), findsOneWidget);
        expect(find.textContaining('лимит 5'), findsOneWidget);

        await reveal(const ValueKey('playlist-track-t1'));
        expect(find.byKey(const ValueKey('playlist-track-t1')), findsOneWidget);
        expect(find.byKey(const ValueKey('playlist-track-t2')), findsNothing);

        await reveal(const ValueKey('playlist-smart-save'));
        await tester.tap(find.byKey(const ValueKey('playlist-smart-save')));
        await tester.pumpAndSettle();

        final stored = (await tester.runAsync(() => h.db.playlists()))!
            .firstWhere((x) => x.id == playlistId);
        final decoded = jsonDecode(stored.smartRulesJson!) as Map;
        expect(decoded['schema_version'], 1);
        expect(decoded['match'], 'all');
        final rules = (decoded['rules'] as List).cast<Map>();
        expect(rules, hasLength(2));
        expect(rules[0]['field'], 'artist');
        expect(rules[0]['operator'], 'contains');
        expect(rules[0]['value'], 'daft');
        expect(rules[1]['field'], 'bpm');
        expect(rules[1]['operator'], 'greater_than');
        expect(rules[1]['value'], '120');
        expect(find.byKey(const ValueKey('smart-legacy-banner')), findsNothing);
      },
    );

    testWidgets(
      'malformed smart rules show rules error instead of empty match',
      (tester) async {
        final h = (await tester.runAsync(createHarness))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        late String playlistId;
        await tester.runAsync(() async {
          playlistId = await h.db.createPlaylist(
            name: 'Broken Rules',
            isSmart: true,
            smartRulesJson: '{not-json',
          );
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: h.overrides(),
            child: MaterialApp(
              theme: OmniTheme.dark(),
              home: const PlaylistsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(PlaylistsPage)),
        );
        final playlist = (await tester.runAsync(() => h.db.playlists()))!
            .firstWhere((x) => x.id == playlistId);
        await tester.runAsync(
          () => container
              .read(playlistsControllerProvider.notifier)
              .openPlaylist(playlist),
        );
        await tester.pumpAndSettle();

        final scrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('smart-rules-error')),
          200,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('smart-rules-error')), findsOneWidget);
        expect(find.text('Правила плейлиста содержат ошибки'), findsOneWidget);
        expect(find.text('Нет подходящих треков'), findsNothing);
        // The editor stays available and surfaces the parse error.
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('smart-errors')),
          -200,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('smart-errors')), findsOneWidget);
        expect(find.textContaining('корректным JSON'), findsWidgets);
      },
    );
  });

  group('Smart playlist error and cache behaviour', () {
    test('malformed JSON and failed update are reported explicitly', () async {
      final env = await _openEnv();
      addTearDown(env.dispose);
      final controller = env.container.read(
        playlistsControllerProvider.notifier,
      );

      final malformedId = await env.db.createPlaylist(
        name: 'Broken',
        isSmart: true,
        smartRulesJson: '{not-json',
      );
      final badV1Id = await env.db.createPlaylist(
        name: 'Bad V1',
        isSmart: true,
        smartRulesJson: '{"schema_version":1,"match":"all","rules":[{"field":"bpm","operator":"greater_than","value":"fast"}]}',
      );
      final okId = await env.db.createPlaylist(
        name: 'Ok',
        isSmart: true,
        smartRulesJson: const SmartRuleset().encode(),
      );

      await controller.load();
      final byId = <String, DbPlaylist>{
        for (final playlist in await env.db.playlists()) playlist.id: playlist,
      };

      await controller.openPlaylist(byId[malformedId]!);
      var state = env.container.read(playlistsControllerProvider);
      expect(state.tracks, isEmpty);
      expect(state.smartRuleErrors, isNotEmpty);
      expect(state.smartRuleErrors.single, contains('корректным JSON'));
      expect(state.smartLegacy, isFalse);

      await controller.openPlaylist(byId[badV1Id]!);
      state = env.container.read(playlistsControllerProvider);
      expect(state.tracks, isEmpty);
      expect(state.smartRuleErrors, isNotEmpty);
      expect(state.smartRuleErrors.single, contains('числом'));

      await controller.openPlaylist(byId[okId]!);
      state = env.container.read(playlistsControllerProvider);
      expect(state.smartRuleErrors, isEmpty);
      // Simulate a missing playlist row: updatePlaylistSmartRules returns false.
      await env.db.deletePlaylist(okId);
      final saveErrors = await controller.saveSmartRules(
        _ruleset([
          _rule(SmartRuleField.title, SmartOperator.contains, 'around'),
        ]),
      );
      expect(saveErrors, isNotEmpty);
      expect(saveErrors.single, contains('Не удалось сохранить правила'));
      state = env.container.read(playlistsControllerProvider);
      expect(state.smartRuleErrors, saveErrors);
      expect(state.error, contains('Не удалось сохранить правила'));
      expect(state.info, isNot(contains('Правила сохранены')));
    });

    test(
      'smart context and previews are cached per load and refreshed',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        await env.db.upsertTracks([
          _track(id: 't1', title: 'Around The World'),
          _track(id: 't2', title: 'Chill Vibes'),
        ]);
        final id = await env.db.createPlaylist(
          name: 'V1 Rules',
          isSmart: true,
          smartRulesJson: _ruleset([
            _rule(SmartRuleField.title, SmartOperator.contains, 'around'),
          ]).encode(),
        );
        final controller = env.container.read(
          playlistsControllerProvider.notifier,
        );
        await controller.load();
        final playlist = (await env.db.playlists()).singleWhere(
          (x) => x.id == id,
        );

        final context1 = await controller.loadSmartContext();
        final context2 = await controller.loadSmartContext();
        expect(identical(context1, context2), isTrue);
        expect(controller.cachedSmartContext, same(context1));

        final tracks1 = await controller.computeSmartTracks(playlist);
        final tracks2 = await controller.computeSmartTracks(playlist);
        expect(tracks1.map((t) => t.id), ['t1']);
        expect(identical(tracks1, tracks2), isTrue);
        expect(
          env.container
              .read(playlistsControllerProvider)
              .smartPreviews[id]!
              .map((t) => t.id),
          ['t1'],
        );

        // A refresh (load) reloads the library snapshot once.
        await controller.load();
        final context3 = await controller.loadSmartContext();
        expect(identical(context1, context3), isFalse);
        final tracks3 = await controller.computeSmartTracks(playlist);
        expect(tracks3.map((t) => t.id), ['t1']);
      },
    );
  });

  group('Wave smart playlist compatibility', () {
    test('runSmartPlaylist filters v1 rulesets locally and keeps legacy bridge path', () async {
      final env = await _openEnv();
      addTearDown(env.dispose);
      await env.db.upsertTracks([
        _track(id: 't1', title: 'Around The World'),
        _track(id: 't2', title: 'Chill Vibes'),
        _track(id: 't3', title: 'Lose Yourself', artists: const ['Eminem']),
      ]);
      await env.db.saveFeatures('t1', bpm: 128, camelot: '8B', energy: 0.8);
      await env.db.toggleFavorite('t2');
      final controller = env.container.read(waveControllerProvider.notifier);
      await controller.refresh();

      await controller.createPlaylist(
        'V1 Title',
        '',
        isSmart: true,
        rulesJson: _ruleset([
          _rule(SmartRuleField.title, SmartOperator.contains, 'around'),
        ]).encode(),
      );
      var playlists = env.container.read(waveControllerProvider).playlists;
      var playlist = playlists.singleWhere((x) => x.name == 'V1 Title');
      await controller.runSmartPlaylist(playlist);
      expect(env.bridge.smartFilterCalls, 0);
      expect(
        env.container
            .read(waveControllerProvider)
            .smartResults[playlist.id]!
            .map((t) => t.id),
        ['t1'],
      );

      await controller.createPlaylist(
        'V1 Favorite',
        '',
        isSmart: true,
        rulesJson: _ruleset([
          _rule(SmartRuleField.favorite, SmartOperator.equals, 'true'),
        ]).encode(),
      );
      playlists = env.container.read(waveControllerProvider).playlists;
      playlist = playlists.singleWhere((x) => x.name == 'V1 Favorite');
      await controller.runSmartPlaylist(playlist);
      expect(env.bridge.smartFilterCalls, 0);
      expect(
        env.container
            .read(waveControllerProvider)
            .smartResults[playlist.id]!
            .map((t) => t.id),
        ['t2'],
      );

      // Empty v1 ruleset (created by Playlists page) must not return every candidate.
      await controller.createPlaylist(
        'V1 Empty',
        '',
        isSmart: true,
        rulesJson: const SmartRuleset().encode(),
      );
      playlists = env.container.read(waveControllerProvider).playlists;
      playlist = playlists.singleWhere((x) => x.name == 'V1 Empty');
      await controller.runSmartPlaylist(playlist);
      expect(env.bridge.smartFilterCalls, 0);
      expect(
        env.container.read(waveControllerProvider).smartResults[playlist.id],
        isEmpty,
      );

      // Legacy Wave JSON still goes through the Rust bridge filter.
      await controller.createPlaylist(
        'Legacy Wave',
        '',
        isSmart: true,
        rulesJson: '{"only_lossless":true,"limit":10}',
      );
      playlists = env.container.read(waveControllerProvider).playlists;
      playlist = playlists.singleWhere((x) => x.name == 'Legacy Wave');
      await controller.runSmartPlaylist(playlist);
      expect(env.bridge.smartFilterCalls, 1);
      expect(env.bridge.lastRulesJson, contains('"only_lossless":true'));
      expect(
        env.container
            .read(waveControllerProvider)
            .smartResults[playlist.id]!
            .map((t) => t.id),
        unorderedEquals(['t1', 't2', 't3']),
      );
    });
  });
}
