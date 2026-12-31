import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;

/// A local track queued for background BPM/Camelot/energy analysis.
class TrackAnalysisTarget {
  const TrackAnalysisTarget({
    required this.id,
    required this.path,
    required this.title,
  });

  final String id;
  final String path;
  final String title;
}

class TrackFeaturesAutofillState {
  const TrackFeaturesAutofillState({
    this.running = false,
    this.processed = 0,
    this.total = 0,
    this.analyzed = 0,
    this.failed = 0,
    this.lastError,
  });

  final bool running;
  final int processed;
  final int total;
  final int analyzed;
  final int failed;
  final String? lastError;

  TrackFeaturesAutofillState copyWith({
    bool? running,
    int? processed,
    int? total,
    int? analyzed,
    int? failed,
    String? lastError,
    bool clearError = false,
  }) => TrackFeaturesAutofillState(
    running: running ?? this.running,
    processed: processed ?? this.processed,
    total: total ?? this.total,
    analyzed: analyzed ?? this.analyzed,
    failed: failed ?? this.failed,
    lastError: clearError ? null : (lastError ?? this.lastError),
  );
}

/// Background autofill of `track_features` after library scans, queueing/playing local tracks
/// and explicit diagnostics analysis. Analysis runs sequentially with one in-flight task so it
/// never competes with playback resolution on low-end devices; duplicates and already analyzed
/// tracks are skipped via the persisted `track_features` map.
class TrackFeaturesAutofillController
    extends Notifier<TrackFeaturesAutofillState> {
  final List<TrackAnalysisTarget> _queue = [];
  final Set<String> _queuedIds = {};
  bool _draining = false;

  @override
  TrackFeaturesAutofillState build() => const TrackFeaturesAutofillState();

  void _mutate(
    TrackFeaturesAutofillState Function(TrackFeaturesAutofillState) fn,
  ) {
    if (!ref.mounted) return;
    state = fn(state);
  }

  /// Queues [tracks] that have a local file path. Already analyzed tracks are filtered inside
  /// the drain loop. Never throws; progress is exposed through the state.
  void enqueueTracks(List<rust.CanonicalTrack> tracks) {
    for (final track in tracks) {
      final path = track.localPath?.trim() ?? '';
      if (path.isEmpty) continue;
      if (!_queuedIds.add(track.id)) continue;
      _queue.add(
        TrackAnalysisTarget(id: track.id, path: path, title: track.title),
      );
    }
    if (_queue.isEmpty) return;
    unawaited(_drain());
  }

  /// Queues a single local file (e.g. when it starts playing) for background analysis.
  void enqueuePath({
    required String id,
    required String path,
    required String title,
  }) {
    final trimmed = path.trim();
    if (trimmed.isEmpty || !_queuedIds.add(id)) return;
    _queue.add(TrackAnalysisTarget(id: id, path: trimmed, title: title));
    unawaited(_drain());
  }

  /// Scans every local track currently stored in the library and analyzes the missing ones.
  Future<void> fillMissing() async {
    try {
      final db = ref.read(appDatabaseProvider);
      final tracks = await db.recentTracks();
      enqueueTracks(tracks);
    } catch (error) {
      _mutate((s) => s.copyWith(lastError: 'Автозаполнение анализа: $error'));
    }
  }

  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    final totalQueued = _queue.length;
    var processed = 0;
    var analyzed = 0;
    var failed = 0;
    _mutate(
      (s) => s.copyWith(
        running: true,
        total: totalQueued,
        processed: 0,
        analyzed: 0,
        failed: 0,
        clearError: true,
      ),
    );
    try {
      final db = ref.read(appDatabaseProvider);
      final existing = await db.trackFeatures();
      while (_queue.isNotEmpty && ref.mounted) {
        final target = _queue.removeAt(0);
        _queuedIds.remove(target.id);
        processed++;
        if (existing.containsKey(target.id)) {
          _mutate((s) => s.copyWith(processed: processed));
          continue;
        }
        // Skip lower-priority analysis while the user is in Eco/Travel mode.
        try {
          final settings = ref.read(appSettingsProvider);
          if (settings.ecoMode || settings.travelMode) {
            failed++;
            _mutate((s) => s.copyWith(processed: processed, failed: failed));
            continue;
          }
        } catch (error) {
          // Settings may be unavailable before initialization; analysis is still safe.
          debugPrint('OmniMusic: autofill settings read skipped: $error');
        }
        try {
          final features = await ref
              .read(coreBridgeProvider)
              .analyzeTrackFile(path: target.path);
          if (!ref.mounted) break;
          await db.saveFeatures(
            target.id,
            bpm: features.bpm?.toDouble(),
            camelot: features.camelot,
            energy: features.energy?.toDouble(),
          );
          analyzed++;
          _mutate((s) => s.copyWith(processed: processed, analyzed: analyzed));
        } catch (error) {
          failed++;
          _mutate(
            (s) => s.copyWith(
              processed: processed,
              failed: failed,
              lastError: '${target.title}: $error',
            ),
          );
        }
      }
    } catch (error) {
      _mutate(
        (s) => s.copyWith(
          processed: processed,
          analyzed: analyzed,
          failed: failed,
          lastError: 'Автозаполнение анализа: $error',
        ),
      );
    } finally {
      _draining = false;
      _mutate(
        (s) => s.copyWith(
          running: false,
          processed: processed,
          analyzed: analyzed,
          failed: failed,
          total: totalQueued,
        ),
      );
    }
  }
}

final trackFeaturesAutofillProvider =
    NotifierProvider<
      TrackFeaturesAutofillController,
      TrackFeaturesAutofillState
    >(TrackFeaturesAutofillController.new);
