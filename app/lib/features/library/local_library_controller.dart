import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import 'track_features_autofill.dart';

class LocalLibraryState {
  const LocalLibraryState({
    this.tracks = const [],
    this.issues = const [],
    this.scanning = false,
    this.loading = false,
    this.lastRoot,
    this.error,
  });

  final List<rust.CanonicalTrack> tracks;
  final List<rust.ScanIssue> issues;
  final bool scanning;
  final bool loading;
  final String? lastRoot;
  final String? error;

  LocalLibraryState copyWith({
    List<rust.CanonicalTrack>? tracks,
    List<rust.ScanIssue>? issues,
    bool? scanning,
    bool? loading,
    String? lastRoot,
    String? error,
    bool clearError = false,
  }) {
    return LocalLibraryState(
      tracks: tracks ?? this.tracks,
      issues: issues ?? this.issues,
      scanning: scanning ?? this.scanning,
      loading: loading ?? this.loading,
      lastRoot: lastRoot ?? this.lastRoot,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class LocalLibraryController extends Notifier<LocalLibraryState> {
  @override
  LocalLibraryState build() => const LocalLibraryState();

  Future<void> loadFromDatabase() async {
    state = state.copyWith(loading: true, clearError: true);
    try {
      final db = ref.read(appDatabaseProvider);
      final tracks = await db.recentTracks();
      state = state.copyWith(tracks: tracks, loading: false);
    } catch (e) {
      state = state.copyWith(loading: false, error: e.toString());
    }
  }

  Future<void> scanFolder(String root) async {
    if (root.trim().isEmpty) return;
    state = state.copyWith(scanning: true, clearError: true);
    try {
      final report = await ref.read(coreBridgeProvider).scanLocalLibrary(root);
      final db = ref.read(appDatabaseProvider);
      if (report.tracks.isNotEmpty) {
        await db.upsertTracks(report.tracks);
        // Background BPM/Camelot/energy autofill so Automix/Smart playlists work immediately.
        ref
            .read(trackFeaturesAutofillProvider.notifier)
            .enqueueTracks(report.tracks);
      }
      final tracks = await db.recentTracks();
      state = state.copyWith(
        tracks: tracks,
        issues: report.issues,
        scanning: false,
        lastRoot: report.root,
      );
    } catch (e) {
      state = state.copyWith(scanning: false, error: e.toString());
    }
  }

  Future<List<rust.CanonicalTrack>> search(String query) async {
    final db = ref.read(appDatabaseProvider);
    return db.searchTracks(query);
  }
}

final localLibraryProvider =
    NotifierProvider<LocalLibraryController, LocalLibraryState>(
      LocalLibraryController.new,
    );
