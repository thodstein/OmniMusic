import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/features/library/track_features_autofill.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-autofill-');
  final migrations = parseMigrations({
    '0001_initial.sql': _readMigration('0001_initial.sql'),
    '0002_sprints_2_7.sql': _readMigration('0002_sprints_2_7.sql'),
  });
  final (db, _) = await AppDatabase.open(
    p.join(dir.path, 'omnimusic.sqlite'),
    migrations,
    backupDir: p.join(dir.path, 'backups'),
  );
  return (db, dir);
}

rust.CanonicalTrack _localTrack(String id, String path, String title) {
  final base = localTrack(id: id, title: title);
  return rust.CanonicalTrack(
    id: base.id,
    title: base.title,
    artists: base.artists,
    album: base.album,
    durationMs: base.durationMs,
    isExplicit: base.isExplicit,
    hasCleanVersion: base.hasCleanVersion,
    localPath: path,
    cacheStatus: rust.CacheStatus.cached,
    bitrateKbps: base.bitrateKbps,
    container: base.container,
    codec: base.codec,
    addedAtMs: base.addedAtMs,
    sourceHints: base.sourceHints,
  );
}

Future<void> _waitIdle(ProviderContainer container) async {
  for (var i = 0; i < 100; i++) {
    final state = container.read(trackFeaturesAutofillProvider);
    if (!state.running && state.processed > 0) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'autofill analyzes local tracks once and persists track_features',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = FakeCoreBridge();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          coreBridgeProvider.overrideWithValue(bridge),
          storageRootProvider.overrideWithValue(dir.path),
        ],
      );
      addTearDown(container.dispose);

      await db.upsertTracks([
        _localTrack('t1', r'C:\music\one.flac', 'One'),
        _localTrack('t2', r'C:\music\two.mp3', 'Two'),
      ]);
      final controller = container.read(trackFeaturesAutofillProvider.notifier);
      await controller.fillMissing();
      await _waitIdle(container);
      final state = container.read(trackFeaturesAutofillProvider);
      expect(state.analyzed, 2);
      expect(state.failed, 0);
      expect(bridge.analyzedPaths.toSet(), {
        r'C:\music\one.flac',
        r'C:\music\two.mp3',
      });
      final features = await db.trackFeatures();
      expect(features['t1']?.bpm, 128.0);
      expect(features['t1']?.camelot, '8B');
      expect(features['t2']?.energy, 0.75);

      // A second run skips already analyzed tracks.
      bridge.analyzedPaths.clear();
      await controller.fillMissing();
      await _waitIdle(container);
      expect(bridge.analyzedPaths, isEmpty);
    },
  );

  test(
    'enqueuePath analyzes a newly played local file and deduplicates',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = FakeCoreBridge();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          coreBridgeProvider.overrideWithValue(bridge),
          storageRootProvider.overrideWithValue(dir.path),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(trackFeaturesAutofillProvider.notifier);
      controller.enqueuePath(
        id: 'played-1',
        path: r'C:\music\played.flac',
        title: 'Played',
      );
      controller.enqueuePath(
        id: 'played-1',
        path: r'C:\music\played.flac',
        title: 'Played',
      );
      await _waitIdle(container);
      expect(bridge.analyzedPaths, [r'C:\music\played.flac']);
      final features = await db.trackFeatures();
      expect(features.containsKey('played-1'), isTrue);
    },
  );
}
