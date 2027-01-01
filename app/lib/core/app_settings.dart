import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'database/app_database_repo.dart';
import 'providers.dart';
import 'public_keys.dart';

/// Step of the manual lyrics offset control (half a second).
const int kLyricsOffsetStepMs = 500;

/// Lower bound of the persisted lyrics offset (advance by 30 s).
const int kLyricsOffsetMinMs = -30000;

/// Upper bound of the persisted lyrics offset (delay by 30 s).
const int kLyricsOffsetMaxMs = 30000;

/// Bounds of the auto-sync timer interval in minutes (5 minutes .. 24 hours).
const int kAutoSyncIntervalMinMinutes = 5;
const int kAutoSyncIntervalMaxMinutes = 1440;

/// Default auto-sync interval in minutes.
const int kAutoSyncIntervalDefaultMinutes = 30;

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
    this.canvasArt = false,
    this.compactDesktop = false,
    this.onboardingDone = false,
    this.customThemePreset = '',
    this.lyricsOffsetMs = 0,
    this.lyricsRomanized = false,
    this.autoLyricsOffset = true,
    this.closeToTray = false,
    this.globalMediaKeys = false,
    this.hudClickThrough = false,
    this.autoSyncEnabled = false,
    this.autoSyncIntervalMinutes = kAutoSyncIntervalDefaultMinutes,
    this.floatingMiniPlayer = false,
    this.ribbonShelves = true,
    this.language = 'system',
    this.deezerListenLog = false,
    this.deezerFlowTuner = '',
    this.chartProvider = 'deezer',
    this.chartCountry = '',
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

  /// Generative animated «Canvas-арт» backdrop driven by the artwork palette.
  final bool canvasArt;

  /// Dense desktop layout: narrower sidebar, tighter top bar and rows.
  final bool compactDesktop;

  /// First-launch onboarding tour has been seen (or skipped).
  final bool onboardingDone;

  /// Imported custom theme preset JSON (`ThemePreset`); empty means the built-in theme.
  final String customThemePreset;

  /// Global lyrics timing offset in milliseconds: positive values delay the lyrics.
  final int lyricsOffsetMs;

  /// Show the romanized (transliterated) line under the original lyrics line.
  final bool lyricsRomanized;

  /// Shift synced lyrics automatically by the SponsorBlock intro skip (Muzify parity).
  ///
  /// When enabled (default), skipping an MV intro also shifts the lyrics so audio-timed
  /// lyrics stay in sync with the shortened playback; the manual [lyricsOffsetMs] is always
  /// added on top of the automatic offset.
  final bool autoLyricsOffset;

  /// Windows desktop: closing the main window hides it into the system tray.
  final bool closeToTray;

  /// Windows desktop: register global media-key hotkeys while in the background.
  final bool globalMediaKeys;

  /// Windows desktop: Mini-HUD lets mouse clicks pass through to windows below.
  final bool hudClickThrough;

  /// Periodic background sync with the sync server (when credentials are saved).
  final bool autoSyncEnabled;

  /// Auto-sync timer interval in minutes, clamped to 5..1440.
  final int autoSyncIntervalMinutes;

  /// Draggable floating capsule mini-player instead of the docked bottom bar.
  final bool floatingMiniPlayer;

  /// Soft gradient ribbon accents on section shelves.
  final bool ribbonShelves;

  /// Interface language: system | ru | en.
  final String language;

  /// Post an anonymized listen event (`deezer.log.listen`) for every played Deezer track.
  final bool deezerListenLog;

  /// Selected Deezer Flow tuner id (empty = default Flow).
  final String deezerFlowTuner;

  /// Charts provider for the home shelf: deezer | apple.
  final String chartProvider;

  /// ISO-3166 country for Apple Music RSS charts (empty = default storefront).
  final String chartCountry;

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
    bool? canvasArt,
    bool? compactDesktop,
    bool? onboardingDone,
    String? customThemePreset,
    int? lyricsOffsetMs,
    bool? lyricsRomanized,
    bool? autoLyricsOffset,
    bool? closeToTray,
    bool? globalMediaKeys,
    bool? hudClickThrough,
    bool? autoSyncEnabled,
    int? autoSyncIntervalMinutes,
    bool? floatingMiniPlayer,
    bool? ribbonShelves,
    String? language,
    bool? deezerListenLog,
    String? deezerFlowTuner,
    String? chartProvider,
    String? chartCountry,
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
    canvasArt: canvasArt ?? this.canvasArt,
    compactDesktop: compactDesktop ?? this.compactDesktop,
    onboardingDone: onboardingDone ?? this.onboardingDone,
    customThemePreset: customThemePreset ?? this.customThemePreset,
    lyricsOffsetMs: lyricsOffsetMs ?? this.lyricsOffsetMs,
    lyricsRomanized: lyricsRomanized ?? this.lyricsRomanized,
    autoLyricsOffset: autoLyricsOffset ?? this.autoLyricsOffset,
    closeToTray: closeToTray ?? this.closeToTray,
    globalMediaKeys: globalMediaKeys ?? this.globalMediaKeys,
    hudClickThrough: hudClickThrough ?? this.hudClickThrough,
    autoSyncEnabled: autoSyncEnabled ?? this.autoSyncEnabled,
    autoSyncIntervalMinutes:
        (autoSyncIntervalMinutes ?? this.autoSyncIntervalMinutes).clamp(
          kAutoSyncIntervalMinMinutes,
          kAutoSyncIntervalMaxMinutes,
        ),
    floatingMiniPlayer: floatingMiniPlayer ?? this.floatingMiniPlayer,
    ribbonShelves: ribbonShelves ?? this.ribbonShelves,
    language: language ?? this.language,
    deezerListenLog: deezerListenLog ?? this.deezerListenLog,
    deezerFlowTuner: deezerFlowTuner ?? this.deezerFlowTuner,
    chartProvider: chartProvider ?? this.chartProvider,
    chartCountry: chartCountry ?? this.chartCountry,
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
    'canvasArt': canvasArt,
    'compactDesktop': compactDesktop,
    'onboardingDone': onboardingDone,
    'customThemePreset': customThemePreset,
    'lyricsOffsetMs': lyricsOffsetMs,
    'lyricsRomanized': lyricsRomanized,
    'autoLyricsOffset': autoLyricsOffset,
    'closeToTray': closeToTray,
    'globalMediaKeys': globalMediaKeys,
    'hudClickThrough': hudClickThrough,
    'autoSyncEnabled': autoSyncEnabled,
    'autoSyncIntervalMinutes': autoSyncIntervalMinutes,
    'floatingMiniPlayer': floatingMiniPlayer,
    'ribbonShelves': ribbonShelves,
    'language': language,
    'deezerListenLog': deezerListenLog,
    'deezerFlowTuner': deezerFlowTuner,
    'chartProvider': chartProvider,
    'chartCountry': chartCountry,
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
        canvasArt: json['canvasArt'] == true,
        compactDesktop: json['compactDesktop'] == true,
        onboardingDone: json['onboardingDone'] == true,
        customThemePreset: (json['customThemePreset'] as String?) ?? '',
        lyricsOffsetMs: ((json['lyricsOffsetMs'] as num?)?.toInt() ?? 0).clamp(
          kLyricsOffsetMinMs,
          kLyricsOffsetMaxMs,
        ),
        lyricsRomanized: json['lyricsRomanized'] == true,
        autoLyricsOffset: json['autoLyricsOffset'] != false,
        closeToTray: json['closeToTray'] == true,
        globalMediaKeys: json['globalMediaKeys'] == true,
        hudClickThrough: json['hudClickThrough'] == true,
        autoSyncEnabled: json['autoSyncEnabled'] == true,
        autoSyncIntervalMinutes:
            ((json['autoSyncIntervalMinutes'] as num?)?.toInt() ??
                    kAutoSyncIntervalDefaultMinutes)
                .clamp(
                  kAutoSyncIntervalMinMinutes,
                  kAutoSyncIntervalMaxMinutes,
                ),
        floatingMiniPlayer: json['floatingMiniPlayer'] == true,
        ribbonShelves: json['ribbonShelves'] != false,
        language: _validLanguage(json['language']),
        deezerListenLog: json['deezerListenLog'] == true,
        deezerFlowTuner: (json['deezerFlowTuner'] as String?) ?? '',
        chartProvider: _validChartProvider(json['chartProvider']),
        chartCountry: _normalizeChartCountry(json['chartCountry']),
      );

  static String _validLanguage(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    return const {'system', 'ru', 'en'}.contains(value) ? value : 'system';
  }

  static String _validChartProvider(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    return const {'deezer', 'apple'}.contains(value) ? value : 'deezer';
  }

  static String _normalizeChartCountry(Object? raw) {
    final value = raw is String ? raw.trim().toUpperCase() : '';
    if (value.length != 2) return '';
    return RegExp(r'^[A-Z]{2}$').hasMatch(value) ? value : '';
  }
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

  Future<void> setCanvasArt(bool enabled) =>
      update(state.copyWith(canvasArt: enabled));

  Future<void> setCompactDesktop(bool enabled) =>
      update(state.copyWith(compactDesktop: enabled));

  Future<void> setOnboardingDone(bool done) =>
      update(state.copyWith(onboardingDone: done));

  /// Stores the already validated custom theme preset JSON (`''` resets to the built-in theme).
  Future<void> setCustomThemePreset(String presetJson) =>
      update(state.copyWith(customThemePreset: presetJson.trim()));

  Future<void> clearCustomThemePreset() =>
      update(state.copyWith(customThemePreset: ''));

  /// Persists the global lyrics timing offset in milliseconds (positive delays the lyrics).
  Future<void> setLyricsOffsetMs(int offsetMs) => update(
    state.copyWith(
      lyricsOffsetMs: offsetMs.clamp(kLyricsOffsetMinMs, kLyricsOffsetMaxMs),
    ),
  );

  /// Persists whether the romanized lyrics line is shown under the original line.
  Future<void> setLyricsRomanized(bool enabled) =>
      update(state.copyWith(lyricsRomanized: enabled));

  /// Persists whether synced lyrics follow the SponsorBlock intro skip automatically.
  Future<void> setAutoLyricsOffset(bool enabled) =>
      update(state.copyWith(autoLyricsOffset: enabled));

  /// Persists whether closing the Windows main window hides it into the tray.
  Future<void> setCloseToTray(bool enabled) =>
      update(state.copyWith(closeToTray: enabled));

  /// Persists whether global media-key hotkeys are registered on Windows.
  Future<void> setGlobalMediaKeys(bool enabled) =>
      update(state.copyWith(globalMediaKeys: enabled));

  /// Persists whether the Windows Mini-HUD ignores mouse clicks.
  Future<void> setHudClickThrough(bool enabled) =>
      update(state.copyWith(hudClickThrough: enabled));

  /// Persists whether periodic auto-sync runs in the background.
  Future<void> setAutoSyncEnabled(bool enabled) =>
      update(state.copyWith(autoSyncEnabled: enabled));

  /// Persists the auto-sync interval in minutes (clamped to 5..1440).
  Future<void> setAutoSyncIntervalMinutes(int minutes) => update(
    state.copyWith(
      autoSyncIntervalMinutes: minutes.clamp(
        kAutoSyncIntervalMinMinutes,
        kAutoSyncIntervalMaxMinutes,
      ),
    ),
  );

  /// Persists whether the mini-player floats in a draggable capsule overlay.
  Future<void> setFloatingMiniPlayer(bool enabled) =>
      update(state.copyWith(floatingMiniPlayer: enabled));

  /// Persists whether section shelves render soft gradient ribbon accents.
  Future<void> setRibbonShelves(bool enabled) =>
      update(state.copyWith(ribbonShelves: enabled));

  /// Persists the interface language: `system`, `ru` or `en`.
  Future<void> setLanguage(String language) {
    const allowed = {'system', 'ru', 'en'};
    final normalized = language.trim().toLowerCase();
    return update(
      state.copyWith(
        language: allowed.contains(normalized) ? normalized : 'system',
      ),
    );
  }

  /// Persists whether played Deezer tracks are reported via `deezer.log.listen`.
  Future<void> setDeezerListenLog(bool enabled) =>
      update(state.copyWith(deezerListenLog: enabled));

  /// Persists the selected Deezer Flow tuner id (`''` = default Flow).
  Future<void> setDeezerFlowTuner(String tunerId) =>
      update(state.copyWith(deezerFlowTuner: tunerId.trim()));

  /// Persists the charts provider (`deezer` or `apple`).
  Future<void> setChartProvider(String provider) {
    const allowed = {'deezer', 'apple'};
    final normalized = provider.trim().toLowerCase();
    return update(
      state.copyWith(
        chartProvider: allowed.contains(normalized) ? normalized : 'deezer',
      ),
    );
  }

  /// Persists the Apple Music RSS storefront country (two-letter code or `''`).
  Future<void> setChartCountry(String country) {
    final normalized = country.trim().toUpperCase();
    final valid = RegExp(r'^[A-Z]{2}$').hasMatch(normalized) ? normalized : '';
    return update(state.copyWith(chartCountry: valid));
  }
}

final appSettingsProvider =
    NotifierProvider<AppSettingsController, AppSettingsState>(
      AppSettingsController.new,
    );
