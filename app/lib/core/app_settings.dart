import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'database/app_database_repo.dart';
import 'providers.dart';

/// User-facing runtime switches introduced by Sprint 5/6 (persisted in the `settings` table).
class AppSettingsState {
  const AppSettingsState({
    this.ecoMode = false,
    this.travelMode = false,
    this.duckingEnabled = true,
    this.smartPauseEnabled = true,
    this.sleepFadeSeconds = 10,
    this.visualizerMode = 'economy',
    this.pocketLockEnabled = false,
    this.carMode = false,
    this.volumeKeysMedia = false,
    this.acoustidKey = '',
    this.focusMode = false,
  });

  final bool ecoMode;
  final bool travelMode;
  final bool duckingEnabled;
  final bool smartPauseEnabled;
  final int sleepFadeSeconds;
  final String visualizerMode; // off | economy | full
  final bool pocketLockEnabled;
  final bool carMode;
  final bool volumeKeysMedia;

  /// Non-secret AcoustID application key (stored in secure storage, mirrored when loaded).
  final String acoustidKey;
  final bool focusMode;

  bool get lowPower => ecoMode || travelMode;

  AppSettingsState copyWith({
    bool? ecoMode,
    bool? travelMode,
    bool? duckingEnabled,
    bool? smartPauseEnabled,
    int? sleepFadeSeconds,
    String? visualizerMode,
    bool? pocketLockEnabled,
    bool? carMode,
    bool? volumeKeysMedia,
    String? acoustidKey,
    bool? focusMode,
  }) => AppSettingsState(
    ecoMode: ecoMode ?? this.ecoMode,
    travelMode: travelMode ?? this.travelMode,
    duckingEnabled: duckingEnabled ?? this.duckingEnabled,
    smartPauseEnabled: smartPauseEnabled ?? this.smartPauseEnabled,
    sleepFadeSeconds: sleepFadeSeconds ?? this.sleepFadeSeconds,
    visualizerMode: visualizerMode ?? this.visualizerMode,
    pocketLockEnabled: pocketLockEnabled ?? this.pocketLockEnabled,
    carMode: carMode ?? this.carMode,
    volumeKeysMedia: volumeKeysMedia ?? this.volumeKeysMedia,
    acoustidKey: acoustidKey ?? this.acoustidKey,
    focusMode: focusMode ?? this.focusMode,
  );

  Map<String, dynamic> toJson() => {
    'ecoMode': ecoMode,
    'travelMode': travelMode,
    'duckingEnabled': duckingEnabled,
    'smartPauseEnabled': smartPauseEnabled,
    'sleepFadeSeconds': sleepFadeSeconds,
    'visualizerMode': visualizerMode,
    'pocketLockEnabled': pocketLockEnabled,
    'carMode': carMode,
    'volumeKeysMedia': volumeKeysMedia,
    'focusMode': focusMode,
  };

  static AppSettingsState fromJson(Map<String, dynamic> json) =>
      AppSettingsState(
        ecoMode: json['ecoMode'] == true,
        travelMode: json['travelMode'] == true,
        duckingEnabled: json['duckingEnabled'] != false,
        smartPauseEnabled: json['smartPauseEnabled'] != false,
        sleepFadeSeconds: (json['sleepFadeSeconds'] as num?)?.toInt() ?? 10,
        visualizerMode: (json['visualizerMode'] as String?) ?? 'economy',
        pocketLockEnabled: json['pocketLockEnabled'] == true,
        carMode: json['carMode'] == true,
        volumeKeysMedia: json['volumeKeysMedia'] == true,
        focusMode: json['focusMode'] == true,
      );
}

class AppSettingsController extends Notifier<AppSettingsState> {
  static const settingsKey = 'app.settings';

  @override
  AppSettingsState build() => const AppSettingsState();

  Future<void> load() async {
    try {
      final raw = await ref.read(appDatabaseProvider).getSetting(settingsKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        state = AppSettingsState.fromJson(decoded);
      }
    } catch (_) {
      // Corrupt settings fall back to defaults without blocking startup.
    }
  }

  Future<void> update(AppSettingsState next) async {
    state = next;
    try {
      await ref
          .read(appDatabaseProvider)
          .setSetting(settingsKey, jsonEncode(next.toJson()));
    } catch (_) {
      // Persistence is best-effort; the in-memory setting still applies.
    }
  }

  Future<void> setEcoMode(bool enabled) =>
      update(state.copyWith(ecoMode: enabled));

  Future<void> setTravelMode(bool enabled) =>
      update(state.copyWith(travelMode: enabled));

  Future<void> setDucking(bool enabled) =>
      update(state.copyWith(duckingEnabled: enabled));

  Future<void> setSmartPause(bool enabled) =>
      update(state.copyWith(smartPauseEnabled: enabled));

  Future<void> setSleepFade(int seconds) =>
      update(state.copyWith(sleepFadeSeconds: seconds.clamp(0, 60)));

  Future<void> setVisualizerMode(String mode) {
    const allowed = {'off', 'economy', 'full'};
    return update(
      state.copyWith(visualizerMode: allowed.contains(mode) ? mode : 'economy'),
    );
  }

  Future<void> setPocketLock(bool enabled) =>
      update(state.copyWith(pocketLockEnabled: enabled));

  Future<void> setCarMode(bool enabled) =>
      update(state.copyWith(carMode: enabled));

  Future<void> setVolumeKeysMedia(bool enabled) =>
      update(state.copyWith(volumeKeysMedia: enabled));

  Future<void> setFocusMode(bool enabled) =>
      update(state.copyWith(focusMode: enabled));
}

final appSettingsProvider =
    NotifierProvider<AppSettingsController, AppSettingsState>(
      AppSettingsController.new,
    );
