import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'database/app_database_repo.dart';
import 'providers.dart';
import 'public_keys.dart';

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
    this.acoustidKey = PublicKeys.acoustidApplicationKey,
    this.focusMode = false,
    this.themeMode = 'amoled',
    this.accentPreset = 'violet',
    this.scrobbleEnabled = true,
    this.lastfmEnabled = false,
    this.listenbrainzEnabled = false,
    this.scrobbleRulesJson = '',
    this.paletteFromArtwork = true,
    this.compactDensity = false,
    this.animationsEnabled = true,
    this.playerBackground = 'gradient',
    this.waveMood = 'any',
    this.waveVocalMode = 'any',
    this.waveDiscoveryRatio = 0.3,
    this.waveHistoryHours = 72,
    this.incognito = false,
    this.smartAutoplay = true,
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

  /// UI theme: amoled | dark | light | system.
  final String themeMode;

  /// Accent preset: violet | cyan | amber | rose | emerald.
  final String accentPreset;

  /// Master switch for Last.fm / ListenBrainz scrobbling.
  final bool scrobbleEnabled;
  final bool lastfmEnabled;
  final bool listenbrainzEnabled;

  /// Regex metadata rules JSON for scrobbling (see `docs/MAX_PLAN.md`).
  final String scrobbleRulesJson;

  /// Derive accent color from the current artwork when available.
  final bool paletteFromArtwork;

  /// Compact visual density / smaller controls.
  final bool compactDensity;

  /// UI animations and splash effects.
  final bool animationsEnabled;

  /// Player background: gradient | plain.
  final String playerBackground;

  /// «Моя волна» preferences (persisted so the wave configuration survives restarts).
  final String waveMood; // any | energetic | invigorating | calm | focus
  final String waveVocalMode; // any | instrumental | russian | foreign
  final double waveDiscoveryRatio; // 0.0 .. 0.8
  final int waveHistoryHours; // 12 .. 168

  /// Incognito playback: no play history, radio history, taste updates or scrobbles.
  final bool incognito;

  /// Smart Autoplay: continue a finished non-radio queue with a generated wave.
  final bool smartAutoplay;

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
    String? themeMode,
    String? accentPreset,
    bool? scrobbleEnabled,
    bool? lastfmEnabled,
    bool? listenbrainzEnabled,
    String? scrobbleRulesJson,
    bool? paletteFromArtwork,
    bool? compactDensity,
    bool? animationsEnabled,
    String? playerBackground,
    String? waveMood,
    String? waveVocalMode,
    double? waveDiscoveryRatio,
    int? waveHistoryHours,
    bool? incognito,
    bool? smartAutoplay,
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
    themeMode: themeMode ?? this.themeMode,
    accentPreset: accentPreset ?? this.accentPreset,
    scrobbleEnabled: scrobbleEnabled ?? this.scrobbleEnabled,
    lastfmEnabled: lastfmEnabled ?? this.lastfmEnabled,
    listenbrainzEnabled: listenbrainzEnabled ?? this.listenbrainzEnabled,
    scrobbleRulesJson: scrobbleRulesJson ?? this.scrobbleRulesJson,
    paletteFromArtwork: paletteFromArtwork ?? this.paletteFromArtwork,
    compactDensity: compactDensity ?? this.compactDensity,
    animationsEnabled: animationsEnabled ?? this.animationsEnabled,
    playerBackground: playerBackground ?? this.playerBackground,
    waveMood: waveMood ?? this.waveMood,
    waveVocalMode: waveVocalMode ?? this.waveVocalMode,
    waveDiscoveryRatio: waveDiscoveryRatio ?? this.waveDiscoveryRatio,
    waveHistoryHours: waveHistoryHours ?? this.waveHistoryHours,
    incognito: incognito ?? this.incognito,
    smartAutoplay: smartAutoplay ?? this.smartAutoplay,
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
    'acoustidKey': acoustidKey,
    'volumeKeysMedia': volumeKeysMedia,
    'focusMode': focusMode,
    'themeMode': themeMode,
    'accentPreset': accentPreset,
    'scrobbleEnabled': scrobbleEnabled,
    'lastfmEnabled': lastfmEnabled,
    'listenbrainzEnabled': listenbrainzEnabled,
    'scrobbleRulesJson': scrobbleRulesJson,
    'paletteFromArtwork': paletteFromArtwork,
    'compactDensity': compactDensity,
    'animationsEnabled': animationsEnabled,
    'playerBackground': playerBackground,
    'waveMood': waveMood,
    'waveVocalMode': waveVocalMode,
    'waveDiscoveryRatio': waveDiscoveryRatio,
    'waveHistoryHours': waveHistoryHours,
    'incognito': incognito,
    'smartAutoplay': smartAutoplay,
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
        acoustidKey: ((json['acoustidKey'] as String?) ?? '').trim().isEmpty
            ? PublicKeys.acoustidApplicationKey
            : (json['acoustidKey'] as String).trim(),
        volumeKeysMedia: json['volumeKeysMedia'] == true,
        focusMode: json['focusMode'] == true,
        themeMode: (json['themeMode'] as String?) ?? 'amoled',
        accentPreset: (json['accentPreset'] as String?) ?? 'violet',
        scrobbleEnabled: json['scrobbleEnabled'] != false,
        lastfmEnabled: json['lastfmEnabled'] == true,
        listenbrainzEnabled: json['listenbrainzEnabled'] == true,
        scrobbleRulesJson: (json['scrobbleRulesJson'] as String?) ?? '',
        paletteFromArtwork: json['paletteFromArtwork'] != false,
        compactDensity: json['compactDensity'] == true,
        animationsEnabled: json['animationsEnabled'] != false,
        playerBackground: (json['playerBackground'] as String?) ?? 'gradient',
        waveMood: (json['waveMood'] as String?) ?? 'any',
        waveVocalMode: (json['waveVocalMode'] as String?) ?? 'any',
        waveDiscoveryRatio:
            ((json['waveDiscoveryRatio'] as num?)?.toDouble() ?? 0.3).clamp(
              0.0,
              0.8,
            ),
        waveHistoryHours: ((json['waveHistoryHours'] as num?)?.toInt() ?? 72)
            .clamp(12, 168),
        incognito: json['incognito'] == true,
        smartAutoplay: json['smartAutoplay'] != false,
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
    } catch (error) {
      // Corrupt settings fall back to defaults without blocking startup.
      debugPrint('OmniMusic: app settings load failed (${error.runtimeType})');
    }
  }

  Future<void> update(AppSettingsState next) async {
    state = next;
    try {
      await ref
          .read(appDatabaseProvider)
          .setSetting(settingsKey, jsonEncode(next.toJson()));
    } catch (error) {
      // Persistence is best-effort; the in-memory setting still applies.
      debugPrint('OmniMusic: app settings save failed (${error.runtimeType})');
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

  /// Persists «Моя волна» preferences so the configured mood/vocal/discovery/history survive
  /// restarts (previously they lived only in transient Riverpod state).
  Future<void> setWaveConfig({
    String? mood,
    String? vocalMode,
    double? discoveryRatio,
    int? historyHours,
  }) => update(
    state.copyWith(
      waveMood: mood,
      waveVocalMode: vocalMode,
      waveDiscoveryRatio: discoveryRatio?.clamp(0.0, 0.8).toDouble(),
      waveHistoryHours: historyHours?.clamp(12, 168),
    ),
  );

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

  Future<void> setThemeMode(String mode) {
    const allowed = {'amoled', 'dark', 'light', 'system'};
    return update(
      state.copyWith(themeMode: allowed.contains(mode) ? mode : 'amoled'),
    );
  }

  Future<void> setAccentPreset(String preset) {
    const allowed = {'violet', 'cyan', 'amber', 'rose', 'emerald'};
    return update(
      state.copyWith(
        accentPreset: allowed.contains(preset) ? preset : 'violet',
      ),
    );
  }

  Future<void> setScrobbleEnabled(bool enabled) =>
      update(state.copyWith(scrobbleEnabled: enabled));

  Future<void> setLastfmEnabled(bool enabled) =>
      update(state.copyWith(lastfmEnabled: enabled));

  Future<void> setListenbrainzEnabled(bool enabled) =>
      update(state.copyWith(listenbrainzEnabled: enabled));

  Future<void> setScrobbleRules(String rulesJson) =>
      update(state.copyWith(scrobbleRulesJson: rulesJson.trim()));

  Future<void> setPaletteFromArtwork(bool enabled) =>
      update(state.copyWith(paletteFromArtwork: enabled));

  Future<void> setCompactDensity(bool enabled) =>
      update(state.copyWith(compactDensity: enabled));

  Future<void> setAnimationsEnabled(bool enabled) =>
      update(state.copyWith(animationsEnabled: enabled));

  Future<void> setPlayerBackground(String style) {
    const allowed = {'gradient', 'plain'};
    return update(
      state.copyWith(
        playerBackground: allowed.contains(style) ? style : 'gradient',
      ),
    );
  }

  Future<void> setIncognito(bool enabled) =>
      update(state.copyWith(incognito: enabled));

  Future<void> setSmartAutoplay(bool enabled) =>
      update(state.copyWith(smartAutoplay: enabled));
}

final appSettingsProvider =
    NotifierProvider<AppSettingsController, AppSettingsState>(
      AppSettingsController.new,
    );
