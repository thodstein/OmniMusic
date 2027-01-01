import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart'
    show
        QueryExecutor,
        QueryExecutorUser,
        TransactionExecutor,
        BatchedStatements,
        SqlDialect;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/audio/audio_engine.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

const _migrationNames = [
  '0001_initial.sql',
  '0002_sprints_2_7.sql',
  '0003_sprint_extensions.sql',
  '0004_0_2_trackers_podcasts.sql',
  '0005_0_3_podcast_state.sql',
];

List<SqlMigration> _migrations() => parseMigrations({
  for (final name in _migrationNames) name: _readMigration(name),
});

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-mpd-consume-');
  final (db, _) = await AppDatabase.open(
    p.join(dir.path, 'omnimusic.sqlite'),
    _migrations(),
    backupDir: p.join(dir.path, 'backups'),
  );
  return (db, dir);
}

/// Query executor wrapper that lets a test hold `play_history` inserts so the
/// completion handler is deterministically blocked inside its DB await.
class _GatedExecutor implements QueryExecutor {
  _GatedExecutor(this._inner);

  final QueryExecutor _inner;
  Completer<void>? playHistoryGate;
  int playHistoryInserts = 0;

  @override
  SqlDialect get dialect => _inner.dialect;

  @override
  Future<bool> ensureOpen(QueryExecutorUser user) => _inner.ensureOpen(user);

  @override
  Future<List<Map<String, Object?>>> runSelect(
    String statement,
    List<Object?> args,
  ) => _inner.runSelect(statement, args);

  @override
  Future<int> runInsert(String statement, List<Object?> args) =>
      _inner.runInsert(statement, args);

  @override
  Future<int> runUpdate(String statement, List<Object?> args) =>
      _inner.runUpdate(statement, args);

  @override
  Future<int> runDelete(String statement, List<Object?> args) =>
      _inner.runDelete(statement, args);

  @override
  Future<void> runCustom(String statement, [List<Object?>? args]) async {
    if (statement.contains('INSERT INTO play_history')) {
      playHistoryInserts++;
      final gate = playHistoryGate;
      if (gate != null) await gate.future;
    }
    return _inner.runCustom(statement, args);
  }

  @override
  Future<void> runBatched(BatchedStatements statements) =>
      _inner.runBatched(statements);

  @override
  TransactionExecutor beginTransaction() => _inner.beginTransaction();

  @override
  QueryExecutor beginExclusive() => _inner.beginExclusive();

  @override
  Future<void> close() => _inner.close();
}

Future<(AppDatabase, Directory, _GatedExecutor)> _openGatedDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-mpd-race-');
  final migrations = _migrations();
  final raw = NativeDatabase(
    File(p.join(dir.path, 'omnimusic.sqlite')),
    setup: (db) {
      db.execute('PRAGMA journal_mode = WAL;');
      db.execute('PRAGMA foreign_keys = ON;');
      db.execute('PRAGMA synchronous = NORMAL;');
      for (final migration in migrations) {
        db.execute('BEGIN IMMEDIATE');
        db.execute(migration.sql);
        db.execute('PRAGMA user_version = ${migration.version}');
        db.execute('COMMIT');
      }
    },
  );
  final executor = _GatedExecutor(raw);
  final db = AppDatabase(executor, schemaVersionOverride: migrations.length);
  await db.customSelect('SELECT 1').get();
  return (db, dir, executor);
}

Future<void> _flush() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<void> _waitFor(
  bool Function() predicate, {
  String reason = 'condition',
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timeout waiting for $reason');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _CountingBridge extends FakeCoreBridge {
  int catalogSearchCalls = 0;

  @override
  Future<rust.CatalogSearchResponse> catalogSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
    required bool includeYtm,
  }) async {
    catalogSearchCalls++;
    return super.catalogSearch(
      query: query,
      limit: limit,
      mode: mode,
      socksPort: socksPort,
      includeYtm: includeYtm,
    );
  }
}

ProviderContainer _containerFor({
  required AppDatabase db,
  required Directory dir,
  required FakeAudioEngine engine,
  FakeCoreBridge? bridge,
}) {
  return ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      audioEngineProvider.overrideWithValue(engine),
      coreBridgeProvider.overrideWithValue(bridge ?? FakeCoreBridge()),
      vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
      secretStoreProvider.overrideWithValue(FakeSecretStore()),
      storageRootProvider.overrideWithValue(dir.path),
      platformServicesProvider.overrideWithValue(FakePlatformServices()),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'consume mode removes a finished track and advances to the next',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final engine = FakeAudioEngine();
      final container = _containerFor(db: db, dir: dir, engine: engine);
      addTearDown(container.dispose);
      final player = container.read(playerControllerProvider.notifier);
      final items = [
        PlayerQueueItem.fromLocalTrack(localTrack(id: 'c1', title: 'One')),
        PlayerQueueItem.fromLocalTrack(localTrack(id: 'c2', title: 'Two')),
        PlayerQueueItem.fromLocalTrack(localTrack(id: 'c3', title: 'Three')),
      ];
      await player.playQueue(items);
      await _flush();
      expect(container.read(playerControllerProvider).current?.id, 'c1');
      expect(container.read(playerControllerProvider).consume, isFalse);

      player.setConsume(true);
      expect(container.read(playerControllerProvider).consume, isTrue);

      // Finish c1 -> consumed, c2 becomes current.
      engine.emit(const AudioSnapshot(completed: true, playing: false));
      await _flush();
      var state = container.read(playerControllerProvider);
      expect(state.queue.map((e) => e.id).toList(), ['c2', 'c3']);
      expect(state.current?.id, 'c2');

      // Finish c2 -> consumed, c3 becomes current.
      engine.emit(const AudioSnapshot(completed: true, playing: false));
      await _flush();
      state = container.read(playerControllerProvider);
      expect(state.queue.map((e) => e.id).toList(), ['c3']);
      expect(state.current?.id, 'c3');

      // Finish last track -> queue empty and playback stopped.
      engine.emit(const AudioSnapshot(completed: true, playing: false));
      await _flush();
      state = container.read(playerControllerProvider);
      expect(state.queue, isEmpty);
      expect(state.current, isNull);
      expect(engine.snapshot.playing, isFalse);
      expect(state.audio.playing, isFalse);
    },
  );

  test('consume with repeat all wraps to index 0 after removing the finished track', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final engine = FakeAudioEngine();
    final container = _containerFor(db: db, dir: dir, engine: engine);
    addTearDown(container.dispose);
    final player = container.read(playerControllerProvider.notifier);
    final items = [
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'r1', title: 'One')),
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'r2', title: 'Two')),
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'r3', title: 'Three')),
    ];
    await player.playQueue(items, startIndex: 2);
    await _flush();
    player.setConsume(true);
    player.setRepeatMode(QueueRepeatMode.all);
    expect(container.read(playerControllerProvider).current?.id, 'r3');

    engine.emit(const AudioSnapshot(completed: true, playing: false));
    await _flush();
    final state = container.read(playerControllerProvider);
    expect(state.queue.map((e) => e.id).toList(), ['r1', 'r2']);
    expect(state.currentIndex, 0);
    expect(state.current?.id, 'r1');
    expect(state.repeatMode, QueueRepeatMode.all);
    expect(state.consume, isTrue);
    expect(engine.snapshot.playing, isTrue);
  });

  test('consume with repeat one removes the finished track and continues to the next entry (MPD consume+single)', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final engine = FakeAudioEngine();
    final container = _containerFor(db: db, dir: dir, engine: engine);
    addTearDown(container.dispose);
    final player = container.read(playerControllerProvider.notifier);
    final items = [
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'o1', title: 'One')),
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'o2', title: 'Two')),
    ];
    await player.playQueue(items);
    await _flush();
    player.setConsume(true);
    player.setRepeatMode(QueueRepeatMode.one);

    engine.emit(const AudioSnapshot(completed: true, playing: false));
    await _flush();
    final state = container.read(playerControllerProvider);
    expect(state.queue.map((e) => e.id).toList(), ['o2']);
    expect(state.current?.id, 'o2');
    expect(state.repeatMode, QueueRepeatMode.one);
    expect(engine.snapshot.playing, isTrue);

    // Single remaining entry is consumed and playback halts (nothing left to repeat).
    engine.emit(const AudioSnapshot(completed: true, playing: false));
    await _flush();
    final ended = container.read(playerControllerProvider);
    expect(ended.queue, isEmpty);
    expect(ended.current, isNull);
    expect(ended.repeatMode, QueueRepeatMode.one);
    expect(engine.snapshot.playing, isFalse);
  });

  test('consume end of queue without repeat halts playback, keeps flags, skips autoplay and allows a new queue', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final engine = FakeAudioEngine();
    final bridge = _CountingBridge();
    final container = _containerFor(
      db: db,
      dir: dir,
      engine: engine,
      bridge: bridge,
    );
    addTearDown(container.dispose);
    final settings = container.read(appSettingsProvider.notifier);
    await settings.setSmartAutoplay(true);
    final player = container.read(playerControllerProvider.notifier);
    final items = [
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'e1', title: 'One')),
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'e2', title: 'Two')),
    ];
    await player.playQueue(items, startIndex: 1);
    await _flush();
    player.setConsume(true);
    player.setRepeatMode(QueueRepeatMode.off);
    final requestsBefore = engine.requests.length;

    engine.emit(const AudioSnapshot(completed: true, playing: false));
    await _flush();
    final state = container.read(playerControllerProvider);
    // e2 was consumed, e1 remains queued but playback stopped at the end of the queue.
    expect(state.queue.map((e) => e.id).toList(), ['e1']);
    expect(state.currentIndex, -1);
    expect(state.current, isNull);
    expect(state.consume, isTrue);
    expect(state.repeatMode, QueueRepeatMode.off);
    expect(state.audio, const AudioSnapshot());
    expect(engine.snapshot.playing, isFalse);
    expect(engine.requests.length, requestsBefore);
    expect(bridge.catalogSearchCalls, 0);

    // A fresh playQueue after the halt must work normally.
    final nextItems = [
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'n1', title: 'New One')),
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'n2', title: 'New Two')),
    ];
    await player.playQueue(nextItems);
    await _flush();
    final restarted = container.read(playerControllerProvider);
    expect(restarted.queue.map((e) => e.id).toList(), ['n1', 'n2']);
    expect(restarted.current?.id, 'n1');
    expect(engine.snapshot.playing, isTrue);
    expect(engine.requests.last.title, 'New One');

    // Finishing the first new track consumes it normally.
    engine.emit(const AudioSnapshot(completed: true, playing: false));
    await _flush();
    final advanced = container.read(playerControllerProvider);
    expect(advanced.queue.map((e) => e.id).toList(), ['n2']);
    expect(advanced.current?.id, 'n2');
  });

  test('next() during a slow finalize never removes the new current track (consume race)', () async {
    final (db, dir, executor) = await _openGatedDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final engine = FakeAudioEngine();
    final container = _containerFor(db: db, dir: dir, engine: engine);
    addTearDown(container.dispose);
    final player = container.read(playerControllerProvider.notifier);
    final items = [
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'c1', title: 'One')),
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'c2', title: 'Two')),
      PlayerQueueItem.fromLocalTrack(localTrack(id: 'c3', title: 'Three')),
    ];
    await player.playQueue(items);
    await _flush();
    player.setConsume(true);

    final gate = Completer<void>();
    executor.playHistoryGate = gate;
    engine.emit(const AudioSnapshot(completed: true, playing: false));
    // Wait until _onCompleted is blocked inside the play-history insert.
    await _waitFor(
      () => executor.playHistoryInserts == 1,
      reason: '_onCompleted inside finalize DB await',
    );

    // User skips to the next track while the completion handler is still awaiting.
    await player.next();
    await _flush();
    // Now let the blocked completion handler resume.
    gate.complete();
    await executor.playHistoryGate!.future;
    executor.playHistoryGate = null;
    await _flush();

    final state = container.read(playerControllerProvider);
    // c2 (the new current) must never be deleted by the stale completion.
    expect(state.queue.map((e) => e.id).toList(), ['c1', 'c2', 'c3']);
    expect(state.current?.id, 'c2');
    expect(state.currentIndex, 1);
  });
}
