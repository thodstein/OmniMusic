// Offline Flutter benchmark (Windows/desktop integration test, no network required).
//
// Run from `app/`:
//   flutter test integration_test/benchmark_test.dart -d windows
//
// Measures against a temporary SQLite database built from the real bundled migrations and the
// real `AppDatabase` code paths:
//   * upsert of a synthetic 10,000-track library (`AppDatabase.upsertTracks`),
//   * `recentTracks(limit: 500)` and FTS5 `searchTracks`,
//   * scroll of a 10,000-row `ListView.builder` inside `IntegrationTestWidgetsFlutterBinding`
//     `traceAction`, collecting `FrameTiming` build/raster durations (p50/p95).
//
// Each measurement is emitted as a machine-readable line prefixed with `BENCH_JSON `.
// Cold-start latency (process launch -> first frame) cannot be measured inside this test; it is
// documented as an external/device-side measurement in `docs/PERFORMANCE.md`.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/scheduler.dart' show FrameTiming;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

/// Synthetic library size.
const int kBenchTracks = 10000;

/// Scroll gestures performed by the 10k list benchmark.
const int kScrollIterations = 60;

/// Generous test-level budgets (debug-mode integration runs are slower than release builds).
const double kUpsertBudgetMs = 120000.0;
const double kRecentBudgetMs = 1000.0;
const double kSearchBudgetMs = 1000.0;

void _emit(String event, Map<String, Object?> data) {
  // ignore: avoid_print
  print('BENCH_JSON ${jsonEncode(<String, Object?>{'bench': event, ...data})}');
}

double _ms(int microseconds) => microseconds / 1000.0;

/// Nearest-rank percentile in milliseconds from raw microsecond samples.
double _percentileMs(List<int> micros, double fraction) {
  if (micros.isEmpty) return 0;
  final sorted = List<int>.of(micros)..sort();
  final index = ((sorted.length - 1) * fraction).round().clamp(
    0,
    sorted.length - 1,
  );
  return _ms(sorted[index]);
}

List<SqlMigration> _loadMigrations() {
  final candidates = <Directory>[
    Directory(p.join('assets', 'db_migrations')),
    Directory(p.join('..', 'shared', 'db_migrations')),
  ];
  for (final dir in candidates) {
    if (!dir.existsSync()) continue;
    final files = <String, String>{};
    for (final entity in dir.listSync()) {
      if (entity is File && entity.path.endsWith('.sql')) {
        files[p.basename(entity.path)] = entity.readAsStringSync();
      }
    }
    if (files.isNotEmpty) return parseMigrations(files);
  }
  throw StateError(
    'db migrations not found; run from app/ (looked in '
    '${candidates.map((d) => d.path).join(', ')})',
  );
}

rust.CanonicalTrack _syntheticTrack(int index) => rust.CanonicalTrack(
  id: 'trk-${index.toString().padLeft(6, '0')}',
  title: 'Neon Track $index',
  artists: ['Artist ${index % 500}'],
  album: 'Album ${index % 1000}',
  durationMs: BigInt.from(180000 + (index % 60) * 1000),
  isExplicit: index % 7 == 0,
  hasCleanVersion: false,
  cacheStatus: rust.CacheStatus.metadata,
  bitrateKbps: 320,
  container: 'm4a',
  codec: rust.AudioCodec.aac,
  addedAtMs: 1700000000000 + index * 1000,
  sourceHints: {'youtube': 'vid-${index.toString().padLeft(8, '0')}'},
);

class _BenchList extends StatelessWidget {
  const _BenchList({required this.controller});

  final ScrollController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: ListView.builder(
          key: const ValueKey('bench-list-10k'),
          controller: controller,
          itemCount: kBenchTracks,
          itemExtent: 56,
          itemBuilder: (context, index) {
            return ListTile(
              dense: true,
              leading: const Icon(Icons.music_note, size: 20),
              title: Text('Neon Track $index', maxLines: 1),
              subtitle: Text('Artist ${index % 500}', maxLines: 1),
            );
          },
        ),
      ),
    );
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'offline 10k library: DB upsert/query and Sliver/ListView frame timings',
    (tester) async {
      // ---- Phase 1: real SQLite DB with real migrations and 10k synthetic tracks ----
      var upsertMs = 0.0;
      var recentMs = 0.0;
      var searchMs = 0.0;
      var recentRows = 0;
      var searchRows = 0;

      await tester.runAsync(() async {
        final tempDir = Directory.systemTemp.createTempSync('omnimusic-bench-');
        AppDatabase? db;
        try {
          final migrations = _loadMigrations();
          final (opened, report) = await AppDatabase.open(
            p.join(tempDir.path, 'bench.sqlite'),
            migrations,
            backupDir: p.join(tempDir.path, 'backups'),
          );
          db = opened;
          expect(report.applied, isNotEmpty, reason: 'fresh DB must migrate');

          final tracks = <rust.CanonicalTrack>[
            for (var i = 0; i < kBenchTracks; i++) _syntheticTrack(i),
          ];

          final upsertWatch = Stopwatch()..start();
          await db.upsertTracks(tracks);
          upsertWatch.stop();
          upsertMs = _ms(upsertWatch.elapsedMicroseconds);

          final count = await db.countTracks();
          expect(count, kBenchTracks);

          // Warm up read paths once, then measure the steady-state queries.
          await db.recentTracks(limit: 500);
          await db.searchTracks('Neon Track 4242');

          final recentWatch = Stopwatch()..start();
          final recent = await db.recentTracks(limit: 500);
          recentWatch.stop();
          recentMs = _ms(recentWatch.elapsedMicroseconds);
          recentRows = recent.length;

          final searchWatch = Stopwatch()..start();
          final found = await db.searchTracks('Neon Track 4242');
          searchWatch.stop();
          searchMs = _ms(searchWatch.elapsedMicroseconds);
          searchRows = found.length;

          expect(recentRows, 500);
          expect(found.any((t) => t.id == 'trk-004242'), isTrue);
          expect(found.length, searchRows);
        } finally {
          await db?.closeDatabase();
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        }
      });

      _emit('db_upsert_10k', {
        'tracks': kBenchTracks,
        'ms': upsertMs,
        'budget_ms': kUpsertBudgetMs,
        'within_budget': upsertMs <= kUpsertBudgetMs,
      });
      _emit('recent_tracks', {
        'limit': 500,
        'rows': recentRows,
        'ms': recentMs,
        'budget_ms': kRecentBudgetMs,
        'within_budget': recentMs <= kRecentBudgetMs,
      });
      _emit('search_tracks', {
        'query': 'Neon Track 4242',
        'rows': searchRows,
        'ms': searchMs,
        'budget_ms': kSearchBudgetMs,
        'within_budget': searchMs <= kSearchBudgetMs,
      });
      expect(upsertMs, lessThanOrEqualTo(kUpsertBudgetMs));
      expect(recentMs, lessThanOrEqualTo(kRecentBudgetMs));
      expect(searchMs, lessThanOrEqualTo(kSearchBudgetMs));

      // ---- Phase 2: 10k list build + scroll with FrameTiming collection ----
      final timings = <FrameTiming>[];
      void onTimings(List<FrameTiming> reported) => timings.addAll(reported);
      WidgetsBinding.instance.addTimingsCallback(onTimings);

      final controller = ScrollController();
      addTearDown(controller.dispose);

      await binding.traceAction(() async {
        await tester.pumpWidget(_BenchList(controller: controller));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.byType(ListTile), findsWidgets);

        for (var i = 0; i < kScrollIterations; i++) {
          await tester.drag(
            find.byKey(const ValueKey('bench-list-10k')),
            const Offset(0, -600),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
      }, reportKey: 'omnimusic_scroll_10k');

      // Let queued FrameTiming callbacks drain after the traced action.
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      WidgetsBinding.instance.removeTimingsCallback(onTimings);

      expect(controller.offset, greaterThan(0));
      expect(timings, isNotEmpty, reason: 'engine must report frame timings');

      final buildSamples = timings
          .map((t) => t.buildDuration.inMicroseconds)
          .toList();
      final rasterSamples = timings
          .map((t) => t.rasterDuration.inMicroseconds)
          .toList();

      final buildP50 = _percentileMs(buildSamples, 0.50);
      final buildP95 = _percentileMs(buildSamples, 0.95);
      final rasterP50 = _percentileMs(rasterSamples, 0.50);
      final rasterP95 = _percentileMs(rasterSamples, 0.95);

      _emit('scroll_10k', {
        'iterations': kScrollIterations,
        'frames': timings.length,
        'build_p50_ms': buildP50,
        'build_p95_ms': buildP95,
        'raster_p50_ms': rasterP50,
        'raster_p95_ms': rasterP95,
        'scroll_offset_px': controller.offset,
      });

      expect(buildP50, greaterThanOrEqualTo(0));
      expect(buildP95, greaterThanOrEqualTo(buildP50));
      expect(rasterP95, greaterThanOrEqualTo(rasterP50));
      expect(controller.offset, greaterThan(kScrollIterations * 100));
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
