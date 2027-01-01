import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/theme.dart';
import 'package:omnimusic/features/downloads/downloads_controller.dart';
import 'package:omnimusic/features/extensions/extensions_controller.dart';
import 'package:omnimusic/features/extensions/extensions_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;

import 'support/fakes.dart';
import 'support/harness.dart';

const String _dialLocation = 'http://192.168.1.20:8008/ssdp/device-desc.xml';

rust.CanonicalTrack _track(String id) {
  return rust.CanonicalTrack(
    id: id,
    title: 'Track $id',
    artists: const ['Daft Punk'],
    album: 'Homework',
    trackNumber: 1,
    durationMs: BigInt.from(180000),
    isExplicit: false,
    hasCleanVersion: false,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: 1700000000000,
    sourceHints: {'deezer': 'deezer-$id'},
  );
}

class _TestBridge extends FakeCoreBridge {
  final Map<String, Completer<rust.DownloadOutcome>> _downloads = {};
  final Map<String, String> _trackByKey = {};
  final List<String> started = [];
  final List<({String trackId, String cancelKey})> startedCalls = [];
  final List<String> cancelledKeys = [];
  final Set<String> activeKeys = {};

  /// When false, [downloadCancel] only records the key without aborting the in-flight future,
  /// modelling a cancel that arrives after the Rust core already committed the file.
  bool failOnCancel = true;

  @override
  Future<rust.DownloadOutcome> downloadTrack({
    required rust.DownloadRequest request,
    required rust.VpnMode mode,
    int? socksPort,
  }) {
    throw StateError(
      'downloadTrack must not be called directly: route through '
      'downloadTrackCancellable with a cancel key',
    );
  }

  @override
  Future<rust.DownloadOutcome> downloadTrackCancellable({
    required rust.DownloadRequest request,
    required rust.VpnMode mode,
    int? socksPort,
    required String cancelKey,
  }) {
    final trackId = request.track.id;
    started.add(trackId);
    startedCalls.add((trackId: trackId, cancelKey: cancelKey));
    final completer = Completer<rust.DownloadOutcome>();
    _downloads[cancelKey] = completer;
    _trackByKey[cancelKey] = trackId;
    activeKeys.add(cancelKey);
    return completer.future.whenComplete(() {
      activeKeys.remove(cancelKey);
      if (identical(_downloads[cancelKey], completer)) {
        _downloads.remove(cancelKey);
        _trackByKey.remove(cancelKey);
      }
    });
  }

  @override
  void downloadCancel({required String cancelKey}) {
    cancelledKeys.add(cancelKey);
    activeKeys.remove(cancelKey);
    if (!failOnCancel) return;
    final completer = _downloads[cancelKey];
    if (completer != null && !completer.isCompleted) {
      completer.completeError(StateError(downloadCancelledError));
    }
  }

  @override
  bool downloadIsActive({required String cancelKey}) =>
      activeKeys.contains(cancelKey);

  String _activeKeyFor(String trackId) {
    final matches = _trackByKey.entries
        .where((entry) => entry.value == trackId)
        .map((entry) => entry.key)
        .where(
          (key) => _downloads.containsKey(key) && !_downloads[key]!.isCompleted,
        )
        .toList();
    if (matches.isEmpty) {
      throw StateError('no active download for $trackId');
    }
    return matches.last;
  }

  void completeDownload(String trackId, {BigInt? bytes}) {
    final key = _activeKeyFor(trackId);
    final completer = _downloads[key]!;
    final size = bytes ?? BigInt.from(4096);
    completer.complete(
      rust.DownloadOutcome(
        outputPath:
            '${Platform.pathSeparator}downloads${Platform.pathSeparator}$trackId.flac',
        bytes: size,
        codec: rust.AudioCodec.flac,
        bitrateKbps: 900,
        sourceId: 'deezer',
        durationMs: BigInt.from(180000),
        indexed: true,
      ),
    );
  }

  void failDownload(String trackId, Object error) {
    final key = _activeKeyFor(trackId);
    final completer = _downloads[key]!;
    completer.completeError(error);
  }

  // ---- Cast DIAL -------------------------------------------------------------------------
  String dialAppsJson = '[]';
  Object? dialAppsError;
  final List<String> dialAppsLocations = [];
  final List<({String locationUrl, String app, String? payload})>
  dialLaunchCalls = [];
  Object? dialLaunchError;
  String dialLaunchResult = '{"ok":true}';

  @override
  Future<String> castDialApps({required String locationUrl}) async {
    dialAppsLocations.add(locationUrl);
    if (dialAppsError != null) throw dialAppsError!;
    return dialAppsJson;
  }

  @override
  Future<String> castDialLaunch({
    required String locationUrl,
    required String app,
    String? payload,
  }) async {
    dialLaunchCalls.add((locationUrl: locationUrl, app: app, payload: payload));
    if (dialLaunchError != null) throw dialLaunchError!;
    return dialLaunchResult;
  }

  @override
  Future<String> castDiscover({int timeoutMs = 3000}) async {
    return jsonEncode([
      {
        'usn': 'uuid:dial-tv::urn:dial-multiscreen-org:service:dial:1',
        'st': 'urn:dial-multiscreen-org:service:dial:1',
        'location': _dialLocation,
      },
    ]);
  }

  @override
  Future<String> castDeviceInfo({required String locationUrl}) async {
    return jsonEncode({
      'location': locationUrl,
      'friendly_name': 'Kitchen TV',
      'manufacturer': 'Example Corp',
      'model_name': 'Dial-1',
      'udn': 'uuid:dial-tv',
      'device_type': 'urn:dial-multiscreen-org:device:dial:1',
    });
  }
}

Future<(Harness, _TestBridge)> _createTestHarness() async {
  final base = await createHarness();
  final bridge = _TestBridge();
  final harness = Harness(
    bridge: bridge,
    engine: base.engine,
    secrets: base.secrets,
    db: base.db,
    tempDir: base.tempDir,
    radio: base.radio,
    platform: base.platform,
  );
  return (harness, bridge);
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

  test('cancelItem aborts active download through its cancel key and keeps it cancelled', () async {
    final (harness, bridge) = await _createTestHarness();
    final container = ProviderContainer(overrides: harness.overrides());
    addTearDown(() async {
      container.dispose();
      await harness.dispose();
    });
    final track = _track('t1');
    await harness.db.upsertTracks([track]);
    final controller = container.read(downloadsControllerProvider.notifier);
    await controller.setConcurrency(1);
    expect(await controller.enqueueTracks([track]), 1);
    await _waitFor(() => bridge.started.length == 1, reason: 'download start');
    final row = container.read(downloadsControllerProvider).queue.single;
    final cancelKey = bridge.startedCalls.single.cancelKey;
    expect(cancelKey, isNotEmpty);
    expect(cancelKey, isNot('t1'), reason: 'key must not be the track id');
    expect(bridge.downloadIsActive(cancelKey: cancelKey), isTrue);
    await controller.cancelItem(row.id);
    expect(bridge.cancelledKeys, [cancelKey]);
    expect((await harness.db.listDownloadRows()).single.status, 'cancelled');
    await _waitFor(
      () => container.read(downloadsControllerProvider).activeIds.isEmpty,
      reason: 'cancelled worker settles',
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final cancelledRow = (await harness.db.listDownloadRows()).single;
    expect(cancelledRow.status, 'cancelled');
    expect(cancelledRow.error, isNull);
    expect(container.read(downloadsControllerProvider).activeIds, isEmpty);
    expect(harness.bridge.downloadIsActive(cancelKey: cancelKey), isFalse);
  });

  test('pauseItem aborts active download, keeps row paused and resume re-downloads with a new key', () async {
    final (harness, bridge) = await _createTestHarness();
    final container = ProviderContainer(overrides: harness.overrides());
    addTearDown(() async {
      container.dispose();
      await harness.dispose();
    });
    final track = _track('t1');
    await harness.db.upsertTracks([track]);
    final controller = container.read(downloadsControllerProvider.notifier);
    await controller.setConcurrency(1);
    expect(await controller.enqueueTracks([track]), 1);
    await _waitFor(() => bridge.started.length == 1, reason: 'download start');
    final row = container.read(downloadsControllerProvider).queue.single;
    final firstKey = bridge.startedCalls.single.cancelKey;
    await controller.pauseItem(row.id);
    expect(bridge.cancelledKeys, [firstKey]);
    await _waitFor(() {
      final queue = container.read(downloadsControllerProvider).queue;
      return queue.isNotEmpty && queue.single.status == 'paused';
    }, reason: 'active download marked paused');
    expect(container.read(downloadsControllerProvider).activeIds, isEmpty);
    var pausedRow = (await harness.db.listDownloadRows()).single;
    expect(pausedRow.status, 'paused');
    expect(pausedRow.error, isNull);
    expect(bridge.started, ['t1']);

    await controller.resumeItem(row.id);
    await _waitFor(
      () => bridge.started.length == 2,
      reason: 'resume re-downloads',
    );
    final secondKey = bridge.startedCalls[1].cancelKey;
    expect(secondKey, isNot(firstKey), reason: 're-queue uses a fresh key');
    expect(bridge.cancelledKeys, [firstKey]);
    bridge.completeDownload('t1');
    await _waitFor(
      () =>
          container.read(downloadsControllerProvider).queue.single.status ==
          'done',
      reason: 'resumed download completes',
    );
    pausedRow = (await harness.db.listDownloadRows()).single;
    expect(pausedRow.status, 'done');
    expect(pausedRow.outputPath, isNotNull);
    expect(pausedRow.error, isNull);
  });

  test('late cancel after the core completes still persists done', () async {
    final (harness, bridge) = await _createTestHarness();
    final container = ProviderContainer(overrides: harness.overrides());
    addTearDown(() async {
      container.dispose();
      await harness.dispose();
    });
    bridge.failOnCancel = false;
    final track = _track('t1');
    await harness.db.upsertTracks([track]);
    final controller = container.read(downloadsControllerProvider.notifier);
    await controller.setConcurrency(1);
    expect(await controller.enqueueTracks([track]), 1);
    await _waitFor(() => bridge.started.length == 1, reason: 'download start');
    final row = container.read(downloadsControllerProvider).queue.single;
    final cancelKey = bridge.startedCalls.single.cancelKey;
    await controller.cancelItem(row.id);
    expect(bridge.cancelledKeys, [cancelKey]);
    await _waitFor(
      () =>
          container.read(downloadsControllerProvider).queue.single.status ==
          'cancelled',
      reason: 'cancel persisted while the core is still finishing',
    );
    bridge.completeDownload('t1', bytes: BigInt.from(8192));
    await _waitFor(
      () =>
          container.read(downloadsControllerProvider).queue.single.status ==
          'done',
      reason: 'late cancel must not undo a committed file',
    );
    final doneRow = (await harness.db.listDownloadRows()).single;
    expect(doneRow.status, 'done');
    expect(doneRow.error, isNull);
    expect(doneRow.outputPath, isNotNull);
    expect(doneRow.outputPath, contains('t1.flac'));
    expect(doneRow.progressBytes, 8192);
    expect(doneRow.totalBytes, 8192);
    expect(container.read(downloadsControllerProvider).lastQueueError, isNull);
    expect(container.read(downloadsControllerProvider).activeIds, isEmpty);
  });

  test('late pause after the core completes still persists done', () async {
    final (harness, bridge) = await _createTestHarness();
    final container = ProviderContainer(overrides: harness.overrides());
    addTearDown(() async {
      container.dispose();
      await harness.dispose();
    });
    bridge.failOnCancel = false;
    final track = _track('t1');
    await harness.db.upsertTracks([track]);
    final controller = container.read(downloadsControllerProvider.notifier);
    await controller.setConcurrency(1);
    expect(await controller.enqueueTracks([track]), 1);
    await _waitFor(() => bridge.started.length == 1, reason: 'download start');
    final row = container.read(downloadsControllerProvider).queue.single;
    final cancelKey = bridge.startedCalls.single.cancelKey;
    await controller.pauseItem(row.id);
    expect(bridge.cancelledKeys, [cancelKey]);
    bridge.completeDownload('t1', bytes: BigInt.from(4096));
    await _waitFor(
      () =>
          container.read(downloadsControllerProvider).queue.single.status ==
          'done',
      reason: 'late pause must not undo a committed file',
    );
    final doneRow = (await harness.db.listDownloadRows()).single;
    expect(doneRow.status, 'done');
    expect(doneRow.error, isNull);
    expect(doneRow.outputPath, isNotNull);
    expect(doneRow.progressBytes, 4096);
    expect(doneRow.totalBytes, 4096);
    expect(container.read(downloadsControllerProvider).lastQueueError, isNull);
  });

  test('unrelated cancel-like errors fail the row while exact rust cancel marks it cancelled', () async {
    final (harness, bridge) = await _createTestHarness();
    final container = ProviderContainer(overrides: harness.overrides());
    addTearDown(() async {
      container.dispose();
      await harness.dispose();
    });
    final tracks = [_track('t1'), _track('t2')];
    await harness.db.upsertTracks(tracks);
    final controller = container.read(downloadsControllerProvider.notifier);
    await controller.setConcurrency(2);
    expect(await controller.enqueueTracks(tracks), 2);
    await _waitFor(
      () => bridge.started.length == 2,
      reason: 'both downloads start',
    );
    final queue = container.read(downloadsControllerProvider).queue;
    final row1 = queue.firstWhere((row) => row.trackId == 't1');
    final row2 = queue.firstWhere((row) => row.trackId == 't2');
    bridge.failDownload('t1', StateError('operation was canceled by peer'));
    bridge.failDownload('t2', StateError(downloadCancelledError));
    await _waitFor(
      () => container
          .read(downloadsControllerProvider)
          .queue
          .every(
            (row) => row.status != 'downloading' && row.status != 'pending',
          ),
      reason: 'both failures settle',
    );
    final rows = await harness.db.listDownloadRows();
    final failedRow = rows.firstWhere((row) => row.id == row1.id);
    expect(failedRow.status, 'failed');
    expect(failedRow.error, contains('operation was canceled by peer'));
    final cancelledRow = rows.firstWhere((row) => row.id == row2.id);
    expect(cancelledRow.status, 'cancelled');
    expect(cancelledRow.error, isNull);
    final state = container.read(downloadsControllerProvider);
    expect(state.lastQueueError, contains('operation was canceled by peer'));
  });

  test(
    'legacy downloadTrack routes through the cancellable call with its own key',
    () async {
      final (harness, bridge) = await _createTestHarness();
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(() async {
        container.dispose();
        await harness.dispose();
      });
      final track = _track('t1');
      await harness.db.upsertTracks([track]);
      final controller = container.read(downloadsControllerProvider.notifier);
      final pending = controller.downloadTrack(track);
      await _waitFor(
        () => bridge.started.length == 1,
        reason: 'legacy single download starts',
      );
      final cancelKey = bridge.startedCalls.single.cancelKey;
      expect(cancelKey, isNotEmpty);
      expect(cancelKey, isNot('t1'));
      expect(bridge.downloadIsActive(cancelKey: cancelKey), isTrue);
      bridge.completeDownload('t1', bytes: BigInt.from(2048));
      final outcome = await pending;
      expect(outcome, isNotNull);
      expect(outcome?.bytes, BigInt.from(2048));
      expect(bridge.downloadIsActive(cancelKey: cancelKey), isFalse);
      final rows = await harness.db.listDownloadRows();
      expect(rows.single.status, 'done');
      expect(rows.single.outputPath, contains('t1.flac'));
    },
  );

  test(
    'cancelAll and removeDownload abort active downloads by their cancel keys',
    () async {
      final (harness, bridge) = await _createTestHarness();
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(() async {
        container.dispose();
        await harness.dispose();
      });
      final tracks = [_track('t1'), _track('t2')];
      await harness.db.upsertTracks(tracks);
      final controller = container.read(downloadsControllerProvider.notifier);
      await controller.setConcurrency(2);
      expect(await controller.enqueueTracks(tracks), 2);
      await _waitFor(
        () => bridge.started.length == 2,
        reason: 'both downloads start',
      );
      final keys = bridge.startedCalls.map((call) => call.cancelKey).toList();
      await controller.cancelAll();
      expect(bridge.cancelledKeys.toSet(), keys.toSet());
      await _waitFor(
        () => container.read(downloadsControllerProvider).activeIds.isEmpty,
        reason: 'cancelAll settles active workers',
      );
      expect(
        (await harness.db.listDownloadRows()).every(
          (row) => row.status == 'cancelled' && row.error == null,
        ),
        isTrue,
      );

      bridge.cancelledKeys.clear();
      bridge.startedCalls.clear();
      final third = _track('t3');
      await harness.db.upsertTracks([third]);
      expect(await controller.enqueueTracks([third]), 1);
      await _waitFor(
        () => bridge.started.length == 3,
        reason: 'third download starts',
      );
      final thirdKey = bridge.startedCalls.single.cancelKey;
      final thirdRow = container
          .read(downloadsControllerProvider)
          .queue
          .firstWhere((row) => row.trackId == 't3');
      await controller.removeDownload(thirdRow.id);
      expect(bridge.cancelledKeys, [thirdKey]);
      await _waitFor(
        () => container.read(downloadsControllerProvider).activeIds.isEmpty,
        reason: 'removed worker settles',
      );
      expect(
        (await harness.db.listDownloadRows()).any((row) => row.trackId == 't3'),
        isFalse,
      );
    },
  );

  test('cast DIAL apps refresh parses JSON, launch forwards exact args and errors surface', () async {
    final (harness, bridge) = await _createTestHarness();
    final container = ProviderContainer(overrides: harness.overrides());
    addTearDown(() async {
      container.dispose();
      await harness.dispose();
    });
    bridge.dialAppsJson = jsonEncode(['YouTube', 'Netflix', 'YouTube', '']);
    final controller = container.read(extensionsControllerProvider.notifier);
    await controller.discoverCastDevices(timeoutMs: 1000);
    final device = container
        .read(extensionsControllerProvider)
        .cast
        .devices
        .single;
    expect(device.location, _dialLocation);
    await controller.selectCastDevice(device);
    await controller.refreshDialApps();
    var cast = container.read(extensionsControllerProvider).cast;
    expect(bridge.dialAppsLocations, [_dialLocation]);
    expect(cast.dialApps, ['YouTube', 'Netflix']);
    expect(cast.error, isNull);
    expect(cast.info, contains('2'));

    await controller.launchDialApp('YouTube', payload: '  {"v":"abc"}  ');
    expect(bridge.dialLaunchCalls.single, (
      locationUrl: _dialLocation,
      app: 'YouTube',
      payload: '{"v":"abc"}',
    ));
    cast = container.read(extensionsControllerProvider).cast;
    expect(cast.error, isNull);
    expect(cast.info, contains('YouTube'));

    await controller.launchDialApp('Netflix', payload: '   ');
    expect(bridge.dialLaunchCalls.last, (
      locationUrl: _dialLocation,
      app: 'Netflix',
      payload: null,
    ));

    bridge.dialLaunchError = StateError('HTTP 404 for app Missing');
    await controller.launchDialApp('Missing');
    cast = container.read(extensionsControllerProvider).cast;
    expect(cast.error, contains('DIAL-запуск'));
    expect(cast.error, contains('404'));
    expect(cast.info, isNull);

    bridge.dialAppsError = Exception('device unreachable');
    await controller.refreshDialApps();
    cast = container.read(extensionsControllerProvider).cast;
    expect(cast.error, contains('DIAL-приложения'));
    expect(cast.error, contains('unreachable'));
  });

  testWidgets(
    'ExtensionsPage lists DIAL apps and launches with payload from the page',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 3200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final (harness, bridge) = (await tester.runAsync(_createTestHarness))!;
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(() async {
        container.dispose();
        await tester.runAsync(harness.dispose);
      });
      bridge.dialAppsJson = jsonEncode(['YouTube', 'Netflix']);
      final notifier = container.read(extensionsControllerProvider.notifier);
      await tester.runAsync(() async {
        await notifier.initialize();
        await container.read(discordConfigProvider.notifier).initialize();
        await notifier.discoverCastDevices(timeoutMs: 1000);
        final device = container
            .read(extensionsControllerProvider)
            .cast
            .devices
            .single;
        await notifier.selectCastDevice(device);
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: OmniTheme.dark(),
            home: const ExtensionsPage(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final refresh = find.byKey(const ValueKey('extensions-dial-refresh'));
      final payloadField = find.byKey(
        const ValueKey('extensions-dial-payload'),
      );
      expect(refresh, findsOneWidget);
      expect(payloadField, findsOneWidget);
      await tester.ensureVisible(refresh);
      await tester.pump();
      await tester.tap(refresh);
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      expect(bridge.dialAppsLocations, [_dialLocation]);
      final app0 = find.byKey(const ValueKey('extensions-dial-app-0'));
      final app1 = find.byKey(const ValueKey('extensions-dial-app-1'));
      expect(app0, findsOneWidget);
      expect(app1, findsOneWidget);
      expect(find.text('YouTube'), findsOneWidget);

      await tester.ensureVisible(payloadField);
      await tester.enterText(payloadField, '{"v":"abc"}');
      await tester.ensureVisible(app0);
      await tester.pump();
      await tester.tap(app0);
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      expect(bridge.dialLaunchCalls.single, (
        locationUrl: _dialLocation,
        app: 'YouTube',
        payload: '{"v":"abc"}',
      ));
      expect(find.textContaining('Запущено DIAL-приложение'), findsOneWidget);

      bridge.dialLaunchError = StateError('POST failed 404');
      await tester.ensureVisible(app1);
      await tester.pump();
      await tester.tap(app1);
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      expect(
        find.byKey(const ValueKey('extensions-cast-error')),
        findsOneWidget,
      );
      expect(find.textContaining('DIAL-запуск'), findsOneWidget);
    },
  );
}
