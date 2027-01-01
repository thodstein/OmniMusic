import 'dart:async';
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
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/downloads/downloads_controller.dart';
import 'package:omnimusic/features/downloads/downloads_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<({AppDatabase db, Directory dir})> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-downloads-queue-');
  final migrations = parseMigrations({
    '0001_initial.sql': _readMigration('0001_initial.sql'),
    '0002_sprints_2_7.sql': _readMigration('0002_sprints_2_7.sql'),
  });
  final (db, _) = await AppDatabase.open(
    p.join(dir.path, 'omnimusic.sqlite'),
    migrations,
    backupDir: p.join(dir.path, 'backups'),
  );
  return (db: db, dir: dir);
}

rust.CanonicalTrack _track(
  String id, {
  String? title,
  String album = 'Homework',
  int trackNumber = 1,
}) {
  return rust.CanonicalTrack(
    id: id,
    title: title ?? 'Track $id',
    artists: const ['Daft Punk'],
    album: album,
    trackNumber: trackNumber,
    durationMs: BigInt.from(180000),
    isExplicit: false,
    hasCleanVersion: false,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: 1700000000000,
    sourceHints: {'deezer': 'deezer-$id'},
  );
}

class _QueueBridge extends FakeCoreBridge {
  final Map<String, Completer<rust.DownloadOutcome>> _completers = {};
  final List<String> started = [];
  final List<rust.DownloadRequest> downloadRequests = [];
  int inFlight = 0;
  int maxInFlight = 0;

  @override
  Future<rust.AudioStreamResult> resolveTrack({
    required rust.CanonicalTrack track,
    required rust.VpnMode mode,
    int? socksPort,
    required bool preferLossless,
    int? maxBitrateKbps,
    required bool allowVideoFallback,
  }) async {
    lastResolvedTrack = track;
    lastPreferLossless = preferLossless;
    return streamResult;
  }

  @override
  Future<rust.DownloadOutcome> downloadTrack({
    required rust.DownloadRequest request,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    final id = request.track.id;
    started.add(id);
    downloadRequests.add(request);
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    final completer = Completer<rust.DownloadOutcome>();
    _completers[id] = completer;
    try {
      return await completer.future;
    } finally {
      inFlight--;
    }
  }

  void complete(String trackId, {BigInt? bytes}) {
    final completer = _completers[trackId];
    if (completer == null || completer.isCompleted) {
      throw StateError('no active download for $trackId');
    }
    final size = bytes ?? BigInt.from(2048);
    completer.complete(
      rust.DownloadOutcome(
        outputPath: '${Platform.pathSeparator}downloads$trackId.flac',
        bytes: size,
        codec: rust.AudioCodec.flac,
        bitrateKbps: 900,
        sourceId: 'deezer',
        durationMs: BigInt.from(180000),
        indexed: true,
      ),
    );
  }

  void fail(String trackId, Object error) {
    final completer = _completers[trackId];
    if (completer == null || completer.isCompleted) {
      throw StateError('no active download for $trackId');
    }
    completer.completeError(error);
  }
}

ProviderContainer _makeContainer(
  AppDatabase db,
  Directory dir,
  FakeCoreBridge bridge,
) {
  return ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      coreBridgeProvider.overrideWithValue(bridge),
      storageRootProvider.overrideWithValue(dir.path),
      vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
      secretStoreProvider.overrideWithValue(FakeSecretStore()),
      platformServicesProvider.overrideWithValue(FakePlatformServices()),
    ],
  );
}

Future<void> _waitFor(
  bool Function() predicate, {
  String reason = 'condition',
  Duration timeout = const Duration(seconds: 8),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timeout waiting for $reason');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('repository download queue methods dedupe, list, update and reset interrupted rows', () async {
    final env = await _openDb();
    final db = env.db;
    addTearDown(() async {
      await db.closeDatabase();
      if (env.dir.existsSync()) env.dir.deleteSync(recursive: true);
    });

    final track = _track('t1', title: 'One More Time');
    final firstId = await db.enqueueDownloadRow(
      track: track,
      format: 'mp3',
      quality: 'lossy',
      sourceId: 'deezer',
    );
    expect(firstId, isNotEmpty);
    expect(
      await db.enqueueDownloadRow(track: track, format: 'flac'),
      firstId,
      reason: 'pending rows dedupe by track id',
    );

    final rows = await db.listDownloadRows();
    expect(rows, hasLength(1));
    final row = rows.single;
    expect(row.id, firstId);
    expect(row.trackId, 't1');
    expect(row.title, 'One More Time');
    expect(row.artists, ['Daft Punk']);
    expect(row.sourceId, 'deezer');
    expect(row.quality, 'lossy');
    expect(row.format, 'mp3');
    expect(row.status, 'pending');
    expect((await db.pendingDownloadRows()).single.id, firstId);

    await db.updateDownloadRow(
      firstId,
      status: 'downloading',
      progressBytes: 256,
      totalBytes: 1024,
    );
    expect(await db.pendingDownloadRows(), isEmpty);
    expect(await db.enqueueDownloadRow(track: track), firstId);

    await db.updateDownloadRow(firstId, status: 'paused');
    expect(await db.enqueueDownloadRow(track: track), firstId);

    await db.updateDownloadRow(
      firstId,
      status: 'done',
      progressBytes: 1024,
      totalBytes: 1024,
      outputPath: '/downloads/t1.flac',
      error: null,
    );
    expect(await db.enqueueDownloadRow(track: track), firstId);
    final done = (await db.listDownloadRows()).single;
    expect(done.status, 'done');
    expect(done.outputPath, '/downloads/t1.flac');
    expect(done.progressBytes, 1024);

    await db.updateDownloadRow(firstId, status: 'downloading');
    expect(await db.resetInterruptedDownloads(), 1);
    expect((await db.listDownloadRows()).single.status, 'paused');
    expect(await db.resetInterruptedDownloads(), 0);

    await db.updateDownloadRow(firstId, status: 'cancelled');
    final secondId = await db.enqueueDownloadRow(track: track);
    expect(secondId, isNot(firstId), reason: 'cancelled rows do not block');
    expect(await db.pendingDownloadRows(), hasLength(1));
    await db.deleteDownloadRow(secondId);
    expect(await db.listDownloadRows(), hasLength(1));
  });

  test(
    'queue engine runs at most concurrency downloads and completes every row',
    () async {
      final env = await _openDb();
      final db = env.db;
      final bridge = _QueueBridge();
      final container = _makeContainer(db, env.dir, bridge);
      addTearDown(() async {
        container.dispose();
        await db.closeDatabase();
        if (env.dir.existsSync()) env.dir.deleteSync(recursive: true);
      });

      final tracks = [_track('t1'), _track('t2'), _track('t3')];
      await db.upsertTracks(tracks);
      final controller = container.read(downloadsControllerProvider.notifier);
      await controller.setConcurrency(2);
      expect(await controller.enqueueTracks(tracks, format: 'auto'), 3);

      await _waitFor(
        () => bridge.started.length == 2,
        reason: 'two concurrent downloads to start',
      );
      expect(bridge.maxInFlight, 2);
      expect(
        container.read(downloadsControllerProvider).activeIds,
        hasLength(2),
      );
      final queue = container.read(downloadsControllerProvider).queue;
      expect(queue.where((r) => r.status == 'downloading').length, 2);
      expect(queue.where((r) => r.status == 'pending').length, 1);

      bridge.complete(bridge.started[0]);
      await _waitFor(
        () => bridge.started.length == 3,
        reason: 'third download to start after slot frees',
      );
      expect(bridge.maxInFlight, 2);
      expect(
        container.read(downloadsControllerProvider).activeIds,
        hasLength(2),
      );
      expect(
        container
            .read(downloadsControllerProvider)
            .queue
            .where((r) => r.status == 'pending')
            .isEmpty,
        isTrue,
      );

      bridge.complete(bridge.started[1]);
      bridge.complete(bridge.started[2]);
      await _waitFor(() {
        final rows = container.read(downloadsControllerProvider).queue;
        return rows.length == 3 && rows.every((r) => r.status == 'done');
      }, reason: 'all queued downloads to complete');

      expect(bridge.maxInFlight, 2);
      expect(container.read(downloadsControllerProvider).activeIds, isEmpty);
      final rows = await db.listDownloadRows();
      expect(rows, hasLength(3));
      for (final row in rows) {
        expect(row.status, 'done');
        expect(row.outputPath, isNotNull);
        expect(row.progressBytes, 2048);
        expect(row.totalBytes, 2048);
        expect(row.error, isNull);
      }
      expect(
        bridge.downloadRequests.every(
          (request) => request.outputDirectory.endsWith('downloads'),
        ),
        isTrue,
      );
      expect(
        Directory('${env.dir.path}${Platform.pathSeparator}downloads')
            .existsSync(),
        isTrue,
      );
    },
  );

  test('album, playlist and favorites enqueue counts dedupe tracks', () async {
    final env = await _openDb();
    final db = env.db;
    final bridge = _QueueBridge();
    final container = _makeContainer(db, env.dir, bridge);
    addTearDown(() async {
      container.dispose();
      await db.closeDatabase();
      if (env.dir.existsSync()) env.dir.deleteSync(recursive: true);
    });

    await db.upsertTracks([
      _track('t1', album: 'Homework', trackNumber: 1),
      _track('t2', album: 'Homework', trackNumber: 2),
      _track('t3', album: 'Discovery', trackNumber: 1),
      _track('t4', album: 'Discovery', trackNumber: 2),
    ]);
    final playlistId = await db.createPlaylist(name: 'Mix');
    await db.addTrackToPlaylist(playlistId, 't2');
    await db.addTrackToPlaylist(playlistId, 't3');
    for (final id in ['t1', 't3', 't4']) {
      await db.toggleFavorite(id);
    }

    final controller = container.read(downloadsControllerProvider.notifier);
    await controller.pauseQueue();
    expect(await controller.enqueueAlbum('homework'), 2);
    expect(await controller.enqueueAlbum('Homework'), 0);
    expect(await controller.enqueuePlaylist(playlistId), 1);
    expect(await controller.enqueueFavorites(), 1);
    expect(bridge.started, isEmpty);

    final queue = container.read(downloadsControllerProvider).queue;
    expect(queue, hasLength(4));
    expect(queue.every((r) => r.status == 'pending'), isTrue);
    expect(queue.map((r) => r.trackId).toSet(), {'t1', 't2', 't3', 't4'});

    expect(await db.libraryAlbums(), ['Discovery', 'Homework']);
    expect((await db.tracksByAlbum('HOMEWORK')).map((t) => t.id).toSet(), {
      't1',
      't2',
    });
    expect((await db.playlistTracks(playlistId)).map((t) => t.id).toList(), [
      't2',
      't3',
    ]);
    expect((await db.favoriteTracks()).map((t) => t.id).toSet(), {
      't1',
      't3',
      't4',
    });
  });

  test('queue rows and settings persist across containers and respect paused state', () async {
    final env = await _openDb();
    final db = env.db;
    addTearDown(() async {
      await db.closeDatabase();
      if (env.dir.existsSync()) env.dir.deleteSync(recursive: true);
    });
    final tracks = [_track('t1'), _track('t2')];
    await db.upsertTracks(tracks);

    final bridge1 = _QueueBridge();
    final firstContainer = _makeContainer(db, env.dir, bridge1);
    final firstController = firstContainer.read(
      downloadsControllerProvider.notifier,
    );
    await firstController.setConcurrency(3);
    await firstController.pauseQueue();
    expect(await firstController.enqueueTracks(tracks), 2);
    await _waitFor(
      () => firstContainer.read(downloadsControllerProvider).queue.length == 2,
      reason: 'rows visible before dispose',
    );
    firstContainer.dispose();

    final bridge2 = _QueueBridge();
    final secondContainer = _makeContainer(db, env.dir, bridge2);
    addTearDown(secondContainer.dispose);
    final secondController = secondContainer.read(
      downloadsControllerProvider.notifier,
    );
    await secondController.refresh();
    final restored = secondContainer.read(downloadsControllerProvider);
    expect(restored.paused, isTrue);
    expect(restored.concurrency, 3);
    expect(restored.queue, hasLength(2));
    expect(restored.queue.every((r) => r.status == 'pending'), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(bridge2.started, isEmpty);

    await secondController.resumeQueue();
    await _waitFor(
      () => bridge2.started.length == 2,
      reason: 'resumed queue starts pending downloads',
    );
    bridge2.complete(bridge2.started[0]);
    bridge2.complete(bridge2.started[1]);
    await _waitFor(
      () => secondContainer
          .read(downloadsControllerProvider)
          .queue
          .every((r) => r.status == 'done'),
      reason: 'resumed queue finishes',
    );
    expect(await db.getSetting('downloads.concurrency'), '3');
    expect(await db.getSetting('downloads.paused'), 'false');
  });

  test(
    'controller init resets interrupted downloading rows to paused',
    () async {
      final env = await _openDb();
      final db = env.db;
      final bridge = _QueueBridge();
      addTearDown(() async {
        await db.closeDatabase();
        if (env.dir.existsSync()) env.dir.deleteSync(recursive: true);
      });
      final track = _track('t1');
      await db.upsertTracks([track]);
      final rowId = await db.enqueueDownloadRow(track: track);
      await db.updateDownloadRow(
        rowId,
        status: 'downloading',
        progressBytes: 512,
        totalBytes: 2048,
      );

      final container = _makeContainer(db, env.dir, bridge);
      addTearDown(container.dispose);
      final controller = container.read(downloadsControllerProvider.notifier);
      await controller.refresh();

      expect(
        container.read(downloadsControllerProvider).queue.single.status,
        'paused',
      );
      expect(bridge.started, isEmpty);
      expect((await db.listDownloadRows()).single.status, 'paused');
    },
  );

  test(
    'pauseQueue stops launching new jobs and resumeQueue continues',
    () async {
      final env = await _openDb();
      final db = env.db;
      final bridge = _QueueBridge();
      final container = _makeContainer(db, env.dir, bridge);
      addTearDown(() async {
        container.dispose();
        await db.closeDatabase();
        if (env.dir.existsSync()) env.dir.deleteSync(recursive: true);
      });
      final tracks = [_track('t1'), _track('t2'), _track('t3')];
      await db.upsertTracks(tracks);
      final controller = container.read(downloadsControllerProvider.notifier);
      await controller.setConcurrency(2);
      await controller.enqueueTracks(tracks);
      await _waitFor(
        () => bridge.started.length == 2,
        reason: 'initial two downloads start',
      );

      await controller.pauseQueue();
      expect(container.read(downloadsControllerProvider).paused, isTrue);
      bridge.complete(bridge.started[0]);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(
        bridge.started.length,
        2,
        reason: 'paused queue must not launch the third download',
      );
      var queue = container.read(downloadsControllerProvider).queue;
      expect(queue.where((r) => r.status == 'pending').length, 1);
      expect(queue.where((r) => r.status == 'done').length, 1);

      await controller.resumeQueue();
      await _waitFor(
        () => bridge.started.length == 3,
        reason: 'resumed queue launches pending download',
      );
      bridge.complete(bridge.started[1]);
      bridge.complete(bridge.started[2]);
      await _waitFor(() {
        final rows = container.read(downloadsControllerProvider).queue;
        return rows.length == 3 && rows.every((r) => r.status == 'done');
      }, reason: 'all downloads complete after resume');
      queue = container.read(downloadsControllerProvider).queue;
      expect(queue.where((r) => r.status == 'pending'), isEmpty);
    },
  );

  test('cancelItem cancels pending rows and active completion wins once file is committed', () async {
    final env = await _openDb();
    final db = env.db;
    final bridge = _QueueBridge();
    final container = _makeContainer(db, env.dir, bridge);
    addTearDown(() async {
      container.dispose();
      await db.closeDatabase();
      if (env.dir.existsSync()) env.dir.deleteSync(recursive: true);
    });
    final tracks = [_track('t1'), _track('t2'), _track('t3')];
    await db.upsertTracks(tracks);
    final controller = container.read(downloadsControllerProvider.notifier);
    await controller.setConcurrency(2);
    await controller.enqueueTracks(tracks);
    await _waitFor(
      () => bridge.started.length == 2,
      reason: 'two active downloads to start',
    );

    final initialQueue = container.read(downloadsControllerProvider).queue;
    final pendingRow = initialQueue.firstWhere(
      (row) => row.status == 'pending',
    );
    await controller.cancelItem(pendingRow.id);
    await _waitFor(
      () =>
          container
              .read(downloadsControllerProvider)
              .queue
              .firstWhere((row) => row.id == pendingRow.id)
              .status ==
          'cancelled',
      reason: 'pending row cancelled',
    );
    expect(bridge.started.contains(pendingRow.trackId), isFalse);

    final activeTrackId = bridge.started[0];
    final activeRow = initialQueue.firstWhere(
      (row) => row.trackId == activeTrackId,
    );
    await controller.cancelItem(activeRow.id);
    expect(
      container
          .read(downloadsControllerProvider)
          .queue
          .firstWhere((row) => row.id == activeRow.id)
          .status,
      'cancelled',
    );

    bridge.complete(activeTrackId);
    await _waitFor(
      () => !container
          .read(downloadsControllerProvider)
          .activeIds
          .contains(activeRow.id),
      reason: 'cancelled active item to settle',
    );
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final cancelledRow = (await db.listDownloadRows()).firstWhere(
      (row) => row.id == activeRow.id,
    );
    // The Rust call completed normally (file already committed on disk), so the
    // late cancel request must not hide the finished download.
    expect(cancelledRow.status, 'done');
    expect(cancelledRow.outputPath, isNotNull);

    bridge.complete(bridge.started[1]);
    await _waitFor(
      () => container.read(downloadsControllerProvider).activeIds.isEmpty,
      reason: 'remaining active download to finish',
    );
    final rows = await db.listDownloadRows();
    expect(
      rows.firstWhere((row) => row.id == pendingRow.id).status,
      'cancelled',
    );
    expect(
      rows.firstWhere((row) => row.trackId == bridge.started[1]).status,
      'done',
    );
    expect(rows.firstWhere((row) => row.id == activeRow.id).status, 'done');
  });

  test('retryFailed requeues failed downloads and clearCompleted removes finished rows', () async {
    final env = await _openDb();
    final db = env.db;
    final bridge = _QueueBridge();
    final container = _makeContainer(db, env.dir, bridge);
    addTearDown(() async {
      container.dispose();
      await db.closeDatabase();
      if (env.dir.existsSync()) env.dir.deleteSync(recursive: true);
    });
    final track = _track('t1');
    await db.upsertTracks([track]);
    final controller = container.read(downloadsControllerProvider.notifier);
    await controller.enqueueTracks([track]);
    await _waitFor(() => bridge.started.length == 1, reason: 'download starts');

    bridge.fail('t1', StateError('network down'));
    await _waitFor(
      () =>
          container.read(downloadsControllerProvider).queue.single.status ==
          'failed',
      reason: 'failed status recorded',
    );
    final failedRow = container.read(downloadsControllerProvider).queue.single;
    expect(failedRow.error, contains('network down'));

    expect(await controller.retryFailed(), 1);
    await _waitFor(
      () => bridge.started.length == 2,
      reason: 'retried download restarts',
    );
    bridge.complete('t1');
    await _waitFor(
      () =>
          container.read(downloadsControllerProvider).queue.single.status ==
          'done',
      reason: 'retried download completes',
    );
    final doneRow = container.read(downloadsControllerProvider).queue.single;
    expect(doneRow.error, isNull);
    expect(doneRow.outputPath, isNotNull);

    expect(await controller.retryFailed(), 0);
    expect(await controller.clearCompleted(), 1);
    await _waitFor(
      () => container.read(downloadsControllerProvider).queue.isEmpty,
      reason: 'completed rows cleared',
    );
    expect(await db.listDownloadRows(), isEmpty);
  });

  testWidgets('DownloadsPage renders the queue card and enqueues favorites', (
    tester,
  ) async {
    final env = (await tester.runAsync(_openDb))!;
    final db = env.db;
    final dir = env.dir;
    final bridge = _QueueBridge();
    late ProviderContainer container;
    await tester.runAsync(() async {
      await db.upsertTracks([_track('t1', title: 'Around The World')]);
      await db.toggleFavorite('t1');
      container = _makeContainer(db, dir, bridge);
      final controller = container.read(downloadsControllerProvider.notifier);
      await controller.refresh();
      await controller.pauseQueue();
    });
    addTearDown(() async {
      await tester.runAsync(() async {
        container.dispose();
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(splashFactory: InkRipple.splashFactory),
          home: const DownloadsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('download-queue-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('download-queue-folder')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('download-queue-enqueue-favorites')),
      findsOneWidget,
    );
    final favoritesButton = find.byKey(
      const ValueKey('download-queue-enqueue-favorites'),
    );
    await tester.ensureVisible(favoritesButton);
    await tester.pumpAndSettle();
    await tester.tap(favoritesButton);
    await tester.pump();
    for (var i = 0; i < 100; i++) {
      if (container.read(downloadsControllerProvider).queue.isNotEmpty) break;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
    }
    expect(
      container.read(downloadsControllerProvider).queue,
      isNotEmpty,
      reason: 'favorites were not enqueued',
    );
    await tester.pumpAndSettle();

    final queue = container.read(downloadsControllerProvider).queue;
    expect(queue, hasLength(1));
    expect(queue.single.trackId, 't1');
    expect(queue.single.status, 'pending');
    expect(
      find.byKey(ValueKey('download-queue-item-${queue.single.id}')),
      findsOneWidget,
    );
    expect(find.text('Ожидают: 1'), findsOneWidget);
  });
}
