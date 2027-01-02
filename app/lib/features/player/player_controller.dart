import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:audio_service/audio_service.dart' show MediaItem;

import '../../audio/audio_engine.dart';
import '../../core/app_settings.dart';
import '../../core/artwork_palette.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/platform_services.dart';
import '../../core/providers.dart';
import '../../core/source_labels.dart';
import '../../src/rust/api.dart' as rust;
import '../library/track_features_autofill.dart';
import '../trackers/tracker_controller.dart';
import '../vpn/vpn_controller.dart';
import '../wave/wave_controller.dart';
import 'lyrics_rich.dart';

enum PlaybackKind { local, youtube, radio, catalog, subsonic, podcast }

/// Repeat behaviour applied when the queue reaches its last entry.
enum QueueRepeatMode { off, all, one }

class PlayerQueueItem {
  const PlayerQueueItem({
    required this.id,
    required this.title,
    required this.artists,
    this.album,
    this.coverUrl,
    required this.kind,
    this.localPath,
    this.cue,
    this.youtubeId,
    this.radioUrl,
    this.bitrateKbps,
    this.codecLabel,
    this.duration,
    this.sourceBadge,
    this.track,
    this.subsonicBaseUrl,
    this.subsonicUsername,
    this.subsonicPassword,
    this.context = 'library',
  });

  final String id;
  final String title;
  final List<String> artists;
  final String? album;
  final String? coverUrl;
  final PlaybackKind kind;
  final String? localPath;
  final rust.CueSlice? cue;
  final String? youtubeId;
  final String? radioUrl;
  final int? bitrateKbps;
  final String? codecLabel;
  final Duration? duration;
  final String? sourceBadge;
  final rust.CanonicalTrack? track;
  final String? subsonicBaseUrl;
  final String? subsonicUsername;
  final String? subsonicPassword;
  final String context;

  factory PlayerQueueItem.fromLocalTrack(
    rust.CanonicalTrack track, {
    String context = 'library',
  }) {
    final codec = track.codec?.name.toUpperCase();
    final cue = track.cue;
    final badge = cue != null
        ? 'CUE ${cue.trackNumber.toString().padLeft(2, '0')}'
        : 'Локально';
    return PlayerQueueItem(
      id: track.id,
      title: track.title,
      artists: track.artists,
      album: track.album,
      coverUrl: track.coverUrl,
      kind: PlaybackKind.local,
      localPath: track.localPath,
      cue: cue,
      bitrateKbps: track.bitrateKbps,
      codecLabel: codec,
      duration: Duration(milliseconds: track.durationMs.toInt()),
      sourceBadge: badge,
      track: track,
      context: context,
    );
  }

  factory PlayerQueueItem.fromCatalogTrack(
    rust.CanonicalTrack track, {
    String context = 'search',
    String? badge,
  }) {
    final hasLocal = track.localPath != null && track.localPath!.isNotEmpty;
    if (hasLocal) {
      return PlayerQueueItem.fromLocalTrack(track, context: context);
    }
    final sourceLabel =
        badge ??
        sourceLabelForHints(track.sourceHints, localPath: track.localPath);
    return PlayerQueueItem(
      id: track.id,
      title: track.title,
      artists: track.artists,
      album: track.album,
      coverUrl: track.coverUrl,
      kind: PlaybackKind.catalog,
      youtubeId: track.sourceHints['youtube'],
      bitrateKbps: track.bitrateKbps,
      codecLabel: track.codec?.name.toUpperCase(),
      duration: Duration(milliseconds: track.durationMs.toInt()),
      sourceBadge: sourceLabel,
      track: track,
      context: context,
    );
  }

  factory PlayerQueueItem.fromYoutubeTrack(rust.CanonicalTrack track) {
    return PlayerQueueItem(
      id: track.id,
      title: track.title,
      artists: track.artists,
      album: track.album,
      coverUrl: track.coverUrl,
      kind: PlaybackKind.youtube,
      youtubeId: track.sourceHints['youtube'],
      duration: Duration(milliseconds: track.durationMs.toInt()),
      sourceBadge: 'YouTube Music',
      track: track,
    );
  }

  factory PlayerQueueItem.fromSubsonicTrack(
    rust.CanonicalTrack track, {
    required String baseUrl,
    required String username,
    required String password,
  }) {
    return PlayerQueueItem(
      id: track.id,
      title: track.title,
      artists: track.artists,
      album: track.album,
      coverUrl: track.coverUrl,
      kind: PlaybackKind.subsonic,
      bitrateKbps: track.bitrateKbps,
      codecLabel: track.codec?.name.toUpperCase(),
      duration: Duration(milliseconds: track.durationMs.toInt()),
      sourceBadge: 'OpenSubsonic',
      track: track,
      subsonicBaseUrl: baseUrl,
      subsonicUsername: username,
      subsonicPassword: password,
      context: 'subsonic',
    );
  }

  factory PlayerQueueItem.fromRadio({
    required String id,
    required String name,
    required String streamUrl,
    required String countryCode,
    required String codec,
    required int bitrateKbps,
  }) {
    return PlayerQueueItem(
      id: 'radio:$id',
      title: name,
      artists: const ['Интернет-радио'],
      album: countryCode,
      kind: PlaybackKind.radio,
      radioUrl: streamUrl,
      codecLabel: codec,
      bitrateKbps: bitrateKbps,
      sourceBadge: 'Радио · $countryCode',
      context: 'radio',
    );
  }
}

class PlayerState {
  const PlayerState({
    this.queue = const [],
    this.currentIndex = -1,
    this.audio = const AudioSnapshot(),
    this.volume = 1.0,
    this.loading = false,
    this.error,
    this.sleepEndsAtMs,
    this.sleepAfterTrack = false,
    this.sleepExtends = 0,
    this.ducked = false,
    this.interruptionPaused = false,
    this.lyrics,
    this.richLyrics,
    this.aiTranslation = const [],
    this.lyricsLoading = false,
    this.lyricsError,
    this.lyricsVisible = false,
    this.skipRanges = const [],
    this.resolvedSourceId,
    this.shuffleEnabled = false,
    this.repeatMode = QueueRepeatMode.off,
    this.consume = false,
    this.currentFavorite = false,
    this.quickMuted = false,
  });

  final List<PlayerQueueItem> queue;
  final int currentIndex;
  final AudioSnapshot audio;
  final double volume;
  final bool loading;
  final String? error;

  /// Shuffle playback mode: upcoming entries are drawn in randomised order.
  final bool shuffleEnabled;

  /// Queue wrap/replay behaviour at the end of the queue.
  final QueueRepeatMode repeatMode;

  /// MPD-compatible consume mode: completed tracks are removed from the queue.
  final bool consume;

  /// Source that actually produced the current stream (e.g. `youtube`, `preview`,
  /// `soundcloud`, `local`). Lets the UI show a «Превью 30 с» badge when the full track was
  /// unavailable.
  final String? resolvedSourceId;
  final int? sleepEndsAtMs;
  final bool sleepAfterTrack;
  final int sleepExtends;
  final bool ducked;
  final bool interruptionPaused;
  final rust.LyricsBundle? lyrics;

  /// Word-level (or line-level fallback) rich lyrics for karaoke rendering.
  final RichLyrics? richLyrics;

  /// User-requested AI translation lines paired by index with the displayed lyric rows.
  final List<String> aiTranslation;
  final bool lyricsLoading;
  final String? lyricsError;
  final bool lyricsVisible;

  /// SponsorBlock non-music ranges of the current playback request (intro/outro/…).
  /// Used by the lyrics panel for the automatic intro-skip offset.
  final List<rust.TimeRange> skipRanges;

  /// Whether the current track is persisted in the local `favorites` table.
  final bool currentFavorite;

  /// Quick mute: the engine volume is forced to zero while [volume] keeps the nominal level.
  final bool quickMuted;

  PlayerQueueItem? get current {
    if (currentIndex < 0 || currentIndex >= queue.length) return null;
    return queue[currentIndex];
  }

  bool get hasSleepTimer => sleepEndsAtMs != null || sleepAfterTrack;

  PlayerState copyWith({
    List<PlayerQueueItem>? queue,
    int? currentIndex,
    AudioSnapshot? audio,
    double? volume,
    bool? loading,
    String? error,
    bool clearError = false,
    int? sleepEndsAtMs,
    bool clearSleep = false,
    bool? sleepAfterTrack,
    int? sleepExtends,
    bool? ducked,
    bool? interruptionPaused,
    rust.LyricsBundle? lyrics,
    bool clearLyrics = false,
    RichLyrics? richLyrics,
    bool clearRichLyrics = false,
    List<String>? aiTranslation,
    bool clearAiTranslation = false,
    bool? lyricsLoading,
    String? lyricsError,
    bool clearLyricsError = false,
    bool? lyricsVisible,
    List<rust.TimeRange>? skipRanges,
    String? resolvedSourceId,
    bool clearResolvedSource = false,
    bool? shuffleEnabled,
    QueueRepeatMode? repeatMode,
    bool? consume,
    bool? currentFavorite,
    bool? quickMuted,
  }) {
    return PlayerState(
      queue: queue ?? this.queue,
      currentIndex: currentIndex ?? this.currentIndex,
      audio: audio ?? this.audio,
      volume: volume ?? this.volume,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      sleepEndsAtMs: clearSleep ? null : (sleepEndsAtMs ?? this.sleepEndsAtMs),
      sleepAfterTrack:
          sleepAfterTrack ?? (clearSleep ? false : this.sleepAfterTrack),
      sleepExtends: clearSleep ? 0 : (sleepExtends ?? this.sleepExtends),
      ducked: ducked ?? this.ducked,
      interruptionPaused: interruptionPaused ?? this.interruptionPaused,
      lyrics: clearLyrics ? null : (lyrics ?? this.lyrics),
      richLyrics: clearRichLyrics ? null : (richLyrics ?? this.richLyrics),
      aiTranslation: clearAiTranslation
          ? const []
          : (aiTranslation ?? this.aiTranslation),
      lyricsLoading: clearLyrics
          ? false
          : (lyricsLoading ?? this.lyricsLoading),
      // An explicit error wins over `clearLyrics`: "text not found" is reported together with
      // the cleared bundle so the lyrics panel can explain why nothing is shown.
      lyricsError:
          lyricsError ??
          (clearLyrics || clearLyricsError ? null : this.lyricsError),
      lyricsVisible: lyricsVisible ?? this.lyricsVisible,
      skipRanges: skipRanges ?? this.skipRanges,
      resolvedSourceId: clearResolvedSource
          ? null
          : (resolvedSourceId ?? this.resolvedSourceId),
      shuffleEnabled: shuffleEnabled ?? this.shuffleEnabled,
      repeatMode: repeatMode ?? this.repeatMode,
      consume: consume ?? this.consume,
      currentFavorite: currentFavorite ?? this.currentFavorite,
      quickMuted: quickMuted ?? this.quickMuted,
    );
  }
}

/// Decides whether [uri] must be fetched through the in-app sing-box `mixed` loopback proxy.
///
/// Returns `http://127.0.0.1:<port>` when the Rust route classifier reports `viaProxy`, and
/// `null` for direct/local URLs (local files and RF-direct hosts). Throws [StateError] when
/// the route requires the proxy while the VPN is running without a usable proxy port
/// (fail-closed: never silently fall back to a direct connection).
String? resolvePlaybackProxy({
  required CoreBridge bridge,
  required String uri,
  required bool vpnRunning,
  required int? proxyPort,
  required rust.VpnMode vpnMode,
}) {
  if (!uri.startsWith('http://') && !uri.startsWith('https://')) return null;
  if (!vpnRunning) return null;
  final decision = bridge.classifyRoute(uri, vpnMode);
  if (!decision.viaProxy) return null;
  if (proxyPort == null || proxyPort <= 0) {
    throw StateError(
      'VPN включён, но прокси-порт недоступен. Перезапустите VPN и повторите.',
    );
  }
  return 'http://127.0.0.1:$proxyPort';
}

/// True when a radio URL points at a playlist that must be resolved to a real stream URL.
bool isRadioPlaylistUrl(String url) {
  final lower = url.trim().toLowerCase();
  if (lower.isEmpty) return false;
  final uri = Uri.tryParse(lower);
  final path = uri?.path ?? lower;
  if (path.endsWith('.m3u') ||
      path.endsWith('.m3u8') ||
      path.endsWith('.pls')) {
    return true;
  }
  final query = uri?.query ?? '';
  if (query.isEmpty) return false;
  return query.contains('m3u') ||
      query.contains('pls') ||
      query.contains('playlist');
}

class _PlaySession {
  _PlaySession({
    required this.item,
    required this.startedAtMs,
    required this.durationMs,
    this.incognito = false,
  });

  final PlayerQueueItem item;
  final int startedAtMs;
  final int durationMs;
  final bool incognito;
  bool finalized = false;
}

class PlayerController extends Notifier<PlayerState> {
  late AudioEngine _engine;
  late CoreBridge _bridge;
  late PlatformServices _platform;
  StreamSubscription<AudioSnapshot>? _subscription;
  StreamSubscription<AudioInterruption>? _interruptionSub;
  StreamSubscription<void>? _shakeSub;
  int _playGeneration = 0;
  int _lastCompletedGeneration = -1;
  int _autoRetriesUsed = 0;
  int _autoSkipCount = 0;
  int _errorHandledGeneration = -1;
  int _sessionStartGeneration = -1;
  bool _awaitingPlaybackStart = false;
  bool _currentLoaded = false;
  _PlaySession? _session;
  String? _sidecarTrackId;
  RichLyrics? _sidecarRich;
  double? _volumeBeforeMute;
  Timer? _sleepTimer;
  Timer? _sleepFadeTimer;
  Timer? _fadeRampTimer;
  Timer? _autofillTimer;
  int _lastPositionSaveMs = 0;
  int? _radioHistoryId;
  bool _resumeAfterInterruption = false;
  int _lastWidgetMs = 0;
  int _lyricsRequestId = 0;
  final math.Random _shuffleRandom = math.Random();
  List<PlayerQueueItem>? _preShuffleQueue;
  int? _preShuffleIndex;
  String? _favoriteItemId;

  // Smart Pre-cache (next 3 upcoming streamable tracks, sequential and cancellable).
  static const int _precacheLookahead = 3;
  int _precacheGeneration = 0;
  final Set<String> _precacheAttempted = <String>{};

  // Smart Autoplay (queue continuation when the last track completes).
  static const int _autoplayMaxTracks = 20;
  static const int _autoplayMaxAttempts = 3;
  bool _autoplayBusy = false;
  int _autoplayFailedAttempts = 0;
  String? _lastIcyTitle;
  int _icyGeneration = -1;

  @override
  PlayerState build() {
    _engine = ref.watch(audioEngineProvider);
    _bridge = ref.watch(coreBridgeProvider);
    _platform = ref.watch(platformServicesProvider);
    _subscription?.cancel();
    _interruptionSub?.cancel();
    _shakeSub?.cancel();
    _subscription = _engine.snapshots.listen(_onAudioSnapshot);
    _interruptionSub = _engine.interruptions.listen(_onInterruption);
    try {
      _shakeSub = _platform.shakeEvents.listen((_) => shakeToExtendSleep());
    } catch (error) {
      // Shake detection is an optional sensor feature; playback works without it.
      debugPrint(
        'OmniMusic: shake listener unavailable: ${_describeError(error)}',
      );
      _shakeSub = null;
    }
    _engine.setBrowseCallback(_browseChildren);
    _engine.setMediaItemCallbacks(
      onPlayMediaItem: _playMediaItem,
      onPlayFromMediaId: _playMediaId,
      onSearch: _playFromSearch,
      onCustomAction: _handleCustomAction,
    );
    ref.onDispose(() {
      _precacheGeneration++;
      _subscription?.cancel();
      _interruptionSub?.cancel();
      _shakeSub?.cancel();
      _sleepTimer?.cancel();
      _sleepFadeTimer?.cancel();
      _fadeRampTimer?.cancel();
      _autofillTimer?.cancel();
    });
    _engine.setSkipCallbacks(next, previous);
    return PlayerState(audio: _engine.snapshot);
  }

  // ---- Audio focus / ducking / smart pause --------------------------------------------------
  void _onInterruption(AudioInterruption event) {
    final settings = ref.read(appSettingsProvider);
    if (event.begin) {
      if (event.noisy) {
        // Unplugging headphones is not a temporary focus loss: pause and never auto-resume.
        _resumeAfterInterruption = false;
        if (_engine.snapshot.playing) unawaited(_engine.pause());
        state = state.copyWith(interruptionPaused: false);
        return;
      }
      if (!event.duckHint || !settings.duckingEnabled) {
        if (!settings.smartPauseEnabled) return;
        final wasPlaying = _engine.snapshot.playing;
        if (wasPlaying) {
          _resumeAfterInterruption = true;
          unawaited(_engine.pause());
        }
        state = state.copyWith(interruptionPaused: wasPlaying);
        return;
      }
      unawaited(_engine.setDuckFactor(0.25));
      state = state.copyWith(ducked: true);
    } else {
      if (state.ducked) {
        unawaited(_engine.setDuckFactor(1.0));
        state = state.copyWith(ducked: false);
      }
      if (_resumeAfterInterruption) {
        _resumeAfterInterruption = false;
        unawaited(_engine.resume());
      }
      state = state.copyWith(interruptionPaused: false);
    }
  }

  void _onAudioSnapshot(AudioSnapshot snapshot) {
    state = state.copyWith(audio: snapshot);
    final item = state.current;
    if (_icyGeneration != _playGeneration) {
      _icyGeneration = _playGeneration;
      _lastIcyTitle = null;
    }
    final icyTitle = snapshot.icyTitle?.trim();
    if (item != null &&
        item.kind == PlaybackKind.radio &&
        icyTitle != null &&
        icyTitle.isNotEmpty &&
        icyTitle != _lastIcyTitle) {
      _lastIcyTitle = icyTitle;
      final incognito =
          (_session?.incognito ?? false) ||
          ref.read(appSettingsProvider).incognito;
      if (!incognito) {
        unawaited(_recordLiveIcy(icyTitle, item));
      }
    }
    final errorText = snapshot.error;
    if (errorText != null && errorText.trim().isNotEmpty) {
      if (item != null) {
        _handlePlaybackFailure(item, _playGeneration, errorText);
      }
    } else if (item != null &&
        _awaitingPlaybackStart &&
        _sessionStartGeneration != _playGeneration &&
        snapshot.playing) {
      unawaited(_startPlaybackSession(item, _playGeneration));
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (item != null && nowMs - _lastWidgetMs > 1000) {
      _lastWidgetMs = nowMs;
      unawaited(
        _platform.updateWidget(
          title: item.title,
          artist: item.artists.isEmpty ? '' : item.artists.join(', '),
          playing: snapshot.playing,
          coverUrl: item.coverUrl,
        ),
      );
    }
    if (item != null &&
        snapshot.playing &&
        snapshot.position.inMilliseconds > 0) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastPositionSaveMs > 5000 &&
          (item.duration?.inMinutes ?? 0) >= 20) {
        _lastPositionSaveMs = now;
        unawaited(_savePosition(item.id, snapshot));
      }
    }
    if (snapshot.completed &&
        !snapshot.playing &&
        _playGeneration != _lastCompletedGeneration) {
      _lastCompletedGeneration = _playGeneration;
      unawaited(_onCompleted());
    }
  }

  /// Persists a live ICY title reported by the player engine into `now_playing_log`.
  Future<void> _recordLiveIcy(String rawTitle, PlayerQueueItem item) async {
    try {
      final event = _bridge.radioParseIcy(
        raw: rawTitle,
        stationName: item.title,
      );
      final title = event.parsedTrack?.trim();
      if (title == null || title.isEmpty) return;
      await ref
          .read(appDatabaseProvider)
          .addNowPlaying(
            title: title,
            artist: event.parsedArtist,
            source: 'icy-live',
            metadata: {
              'rawTitle': event.rawTitle,
              'station': item.title,
              'stationId': item.id.startsWith('radio:')
                  ? item.id.substring(6)
                  : item.id,
            },
          );
    } catch (error) {
      // Live metadata logging is best-effort; playback continues regardless.
      debugPrint('OmniMusic: live ICY log skipped: ${_describeError(error)}');
    }
  }

  Future<void> _onCompleted() async {
    // Capture the finished track before awaiting DB work: the user may switch tracks or
    // replace the queue while the session is being finalized.
    final generation = _playGeneration;
    final finishedItem = state.current;
    final finishedIndex = state.currentIndex;
    await _finalizeSession(completed: true);
    if (generation != _playGeneration) return;
    if (finishedItem == null ||
        finishedIndex < 0 ||
        finishedIndex >= state.queue.length) {
      return;
    }
    final current = state.current;
    if (state.currentIndex != finishedIndex ||
        current == null ||
        !identical(current, finishedItem) ||
        current.id != finishedItem.id) {
      // The queue moved on while finalizing: never remove another track.
      return;
    }
    if (state.sleepAfterTrack) {
      await _engine.pause();
      _clearSleep();
      return;
    }
    final item = finishedItem;
    if (state.consume && state.queue.isNotEmpty) {
      // Consume takes precedence over repeat-one (MPD consume+single): the finished track is
      // removed first; playback continues to the next remaining entry when one exists and
      // stops when the queue has no next entry (repeat-all wraps around to index 0).
      final queue = List<PlayerQueueItem>.of(state.queue)
        ..removeAt(finishedIndex);
      if (queue.isEmpty) {
        state = state.copyWith(queue: const [], currentIndex: -1);
        await _haltPlaybackAfterQueueEnd();
        return;
      }
      var nextIndex = finishedIndex;
      if (nextIndex >= queue.length) {
        if (state.repeatMode == QueueRepeatMode.all) {
          nextIndex = 0;
        } else {
          state = state.copyWith(
            queue: List.unmodifiable(queue),
            currentIndex: -1,
          );
          await _haltPlaybackAfterQueueEnd();
          return;
        }
      }
      state = state.copyWith(
        queue: List.unmodifiable(queue),
        currentIndex: nextIndex,
      );
      await _playCurrent();
      return;
    }
    if (state.repeatMode == QueueRepeatMode.one) {
      await _engine.seek(Duration.zero);
      await _engine.resume();
      // Allow the next natural completion to advance the repeat loop again.
      _lastCompletedGeneration = -1;
      // Count the replay as a fresh play session for history/scrobble accounting.
      _sessionStartGeneration = -1;
      await _startPlaybackSession(item, _playGeneration);
      return;
    }
    if (state.queue.isNotEmpty &&
        (state.currentIndex + 1 < state.queue.length ||
            state.repeatMode == QueueRepeatMode.all)) {
      await next();
      return;
    }
    // Queue ended without repeat: optionally continue with Smart Autoplay.
    if (state.queue.isNotEmpty) {
      await _tryAutoplayContinue();
    }
  }

  Future<void> playItem(PlayerQueueItem item) {
    return playQueue([item], startIndex: 0);
  }

  Future<void> playQueue(
    List<PlayerQueueItem> items, {
    int startIndex = 0,
  }) async {
    if (items.isEmpty) return;
    await _finalizeSession(completed: false);
    _resumeAfterInterruption = false;
    _autoplayFailedAttempts = 0;
    _clearShuffleRestore();
    final index = startIndex.clamp(0, items.length - 1);
    final queue = List<PlayerQueueItem>.of(items);
    if (state.shuffleEnabled && index + 1 < queue.length) {
      final upcoming = queue.sublist(index + 1)..shuffle(_shuffleRandom);
      queue.setRange(index + 1, queue.length, upcoming);
    }
    state = state.copyWith(
      queue: List.unmodifiable(queue),
      currentIndex: index,
      clearError: true,
      ducked: false,
      interruptionPaused: false,
    );
    await _playCurrent();
  }

  Future<void> _playCurrent({bool autoRetry = false}) async {
    final item = state.current;
    if (item == null) return;
    final hadLoadedTrack = _currentLoaded;
    if (_favoriteItemId != item.id) {
      _favoriteItemId = item.id;
      if (state.currentFavorite) {
        state = state.copyWith(currentFavorite: false);
      }
    }
    unawaited(_refreshFavoriteFor(item));
    if (!autoRetry) _autoRetriesUsed = 0;
    final generation = ++_playGeneration;
    _lastCompletedGeneration = -1;
    _errorHandledGeneration = -1;
    _sessionStartGeneration = -1;
    _awaitingPlaybackStart = false;
    _currentLoaded = false;
    _sidecarTrackId = null;
    _sidecarRich = null;
    // Quick mute never survives a track change: restore the nominal volume for the new track.
    if (state.quickMuted) await _restoreVolumeAfterQuickMute();
    state = state.copyWith(
      loading: true,
      clearError: true,
      clearRichLyrics: true,
      clearAiTranslation: true,
      // Never carry the previous track's SponsorBlock ranges into the new track.
      skipRanges: const [],
    );
    try {
      var request = await _resolve(item);
      if (generation != _playGeneration) return;
      request = await _maybeResume(item, request);
      if (generation != _playGeneration) return;
      final proxyUrl = _proxyUrlForUri(request.uri);
      if (proxyUrl != request.proxyUrl) {
        request = PlaybackRequest(
          uri: request.uri,
          title: request.title,
          artists: request.artists,
          album: request.album,
          coverUrl: request.coverUrl,
          sourceId: request.sourceId,
          bitrateKbps: request.bitrateKbps,
          codecLabel: request.codecLabel,
          duration: request.duration,
          startPosition: request.startPosition,
          endPosition: request.endPosition,
          headers: request.headers,
          skipRanges: request.skipRanges,
          proxyUrl: proxyUrl,
        );
      }
      state = state.copyWith(
        loading: false,
        resolvedSourceId: request.sourceId,
        skipRanges: request.skipRanges,
      );
      _resumeAfterInterruption = false;
      // Artwork caching on Android downloads the cover over HTTP; it must never delay the
      // audio open (a slow/blocked image CDN used to freeze playback start for seconds).
      final coverUrlForCache = request.coverUrl;
      final coverRequest = request;
      unawaited(
        _cacheCover(coverUrlForCache).then((cachedCover) {
          if (generation != _playGeneration) return;
          if (cachedCover == null || cachedCover == coverUrlForCache) return;
          unawaited(
            _engine.updateArtwork(
              PlaybackRequest(
                uri: coverRequest.uri,
                title: coverRequest.title,
                artists: coverRequest.artists,
                album: coverRequest.album,
                coverUrl: cachedCover,
                sourceId: coverRequest.sourceId,
                bitrateKbps: coverRequest.bitrateKbps,
                codecLabel: coverRequest.codecLabel,
                duration: coverRequest.duration,
                startPosition: coverRequest.startPosition,
                endPosition: coverRequest.endPosition,
                headers: coverRequest.headers,
                skipRanges: coverRequest.skipRanges,
                proxyUrl: coverRequest.proxyUrl,
              ),
            ),
          );
        }),
      );
      if (hadLoadedTrack && _engine is CrossfadeCapable) {
        // Crossfade: fade the previous track out before handing libmpv the next one.
        await (_engine as CrossfadeCapable).fadeOutForSwitch();
        if (generation != _playGeneration) return;
      }
      await _engine.play(request);
      if (generation != _playGeneration) return;
      final snapshot = _engine.snapshot;
      final engineError = snapshot.error;
      if (engineError != null && engineError.trim().isNotEmpty) {
        // The error snapshot is handled through the snapshot stream listener so the
        // same code path (auto-retry, session discard) applies for sync and async errors.
        return;
      }
      _currentLoaded = true;
      if (snapshot.playing) {
        await _startPlaybackSession(item, generation);
      } else {
        _awaitingPlaybackStart = true;
        unawaited(
          _platform.updateWidget(
            title: item.title,
            artist: item.artists.join(', '),
            playing: true,
            coverUrl: item.coverUrl,
          ),
        );
      }
    } catch (error) {
      if (generation != _playGeneration) return;
      _handlePlaybackFailure(item, generation, error.toString());
    }
  }

  /// Starts the play session, tracker now-playing and radio history only once playback
  /// actually starts (never for a request that failed to open).
  Future<void> _startPlaybackSession(
    PlayerQueueItem item,
    int generation,
  ) async {
    if (generation != _playGeneration) return;
    if (_sessionStartGeneration == generation) return;
    _sessionStartGeneration = generation;
    _autoSkipCount = 0;
    _awaitingPlaybackStart = false;
    _currentLoaded = true;
    final incognito = ref.read(appSettingsProvider).incognito;
    _session = _PlaySession(
      item: item,
      startedAtMs: DateTime.now().millisecondsSinceEpoch,
      durationMs: item.duration?.inMilliseconds ?? 0,
      incognito: incognito,
    );
    // Incognito playback never reports now-playing or leaves history/scrobble traces.
    if (!incognito) {
      unawaited(
        ref
            .read(trackerControllerProvider.notifier)
            .onTrackStarted(
              kind: item.kind.name,
              title: item.title,
              artists: item.artists,
              album: item.album,
              durationMs: item.duration?.inMilliseconds ?? 0,
            ),
      );
      final deezerId = item.track?.sourceHints['deezer']?.trim() ?? '';
      if (deezerId.isNotEmpty &&
          ref.read(appSettingsProvider).deezerListenLog) {
        unawaited(_logDeezerListen(deezerId));
      }
    }
    if (item.kind == PlaybackKind.radio && !incognito) {
      final stationId = item.id.startsWith('radio:')
          ? item.id.substring(6)
          : item.id;
      try {
        _radioHistoryId = await ref
            .read(appDatabaseProvider)
            .startRadioHistory(stationId);
      } catch (error) {
        // Radio history is best-effort; playback must continue when the DB fails.
        debugPrint(
          'OmniMusic: radio history start failed: ${_describeError(error)}',
        );
        _radioHistoryId = null;
      }
    } else {
      _radioHistoryId = null;
    }
    _schedulePrecache();
    _autofillTimer?.cancel();
    if (item.kind == PlaybackKind.local &&
        (item.localPath ?? '').trim().isNotEmpty) {
      final targetId = item.id;
      final targetPath = item.localPath!;
      final targetTitle = item.title;
      // Deferred: never compete with the first lyrics cache read / playback start on the DB.
      _autofillTimer = Timer(const Duration(seconds: 2), () {
        if (!ref.mounted) return;
        ref
            .read(trackFeaturesAutofillProvider.notifier)
            .enqueuePath(id: targetId, path: targetPath, title: targetTitle);
      });
    }
    _loadRichLyricsSidecar(item);
    unawaited(_loadLyricsForCurrent(loadFromNetwork: false));
    unawaited(
      _platform.updateWidget(
        title: item.title,
        artist: item.artists.join(', '),
        playing: true,
        coverUrl: item.coverUrl,
      ),
    );
  }

  /// Drops an unfinished session without recording play history/scrobbles.
  void _discardSession() {
    _session = null;
    final radioId = _radioHistoryId;
    _radioHistoryId = null;
    if (radioId != null) {
      unawaited(() async {
        try {
          await ref.read(appDatabaseProvider).finishRadioHistory(radioId);
        } catch (error) {
          // Radio history cleanup is best-effort.
          debugPrint(
            'OmniMusic: radio history cleanup failed: ${_describeError(error)}',
          );
        }
      }());
    }
  }

  void _handlePlaybackFailure(
    PlayerQueueItem item,
    int generation,
    String rawError,
  ) {
    if (generation != _playGeneration) return;
    if (_errorHandledGeneration == generation) return;
    _errorHandledGeneration = generation;
    _awaitingPlaybackStart = false;
    _currentLoaded = false;
    _discardSession();
    final lower = rawError.toLowerCase();
    final unavailable =
        lower.contains('all cascade levels failed') ||
        lower.contains('no playable source');
    // Online catalog cards (wave, charts, search) may not have a full-length stream on any
    // configured source. Never stop the whole queue on such a card: skip to the next track
    // instead of showing a dead-end error, bounded by the queue length.
    final nextIndex = state.currentIndex + 1;
    final canSkip =
        item.kind == PlaybackKind.catalog &&
        state.repeatMode == QueueRepeatMode.off &&
        nextIndex < state.queue.length &&
        _autoSkipCount < state.queue.length &&
        (unavailable || _autoRetriesUsed >= 1);
    if (canSkip) {
      _autoSkipCount++;
      _autoRetriesUsed = 0;
      state = state.copyWith(
        currentIndex: nextIndex,
        loading: true,
        clearError: true,
      );
      unawaited(_playCurrent());
      return;
    }
    final canAutoRetry =
        item.kind != PlaybackKind.local && _autoRetriesUsed < 1;
    if (canAutoRetry) {
      _autoRetriesUsed++;
      state = state.copyWith(loading: true, clearError: true);
      unawaited(_playCurrent(autoRetry: true));
      return;
    }
    state = state.copyWith(
      loading: false,
      error: _actionablePlaybackError(rawError),
    );
  }

  static String _actionablePlaybackError(String raw) {
    final text = raw.trim();
    if (text.isEmpty) {
      return 'Не удалось воспроизвести трек. Нажмите «Повторить».';
    }
    final lower = text.toLowerCase();
    if (lower.contains('all cascade levels failed') ||
        lower.contains('no playable source')) {
      return 'Полная версия трека не найдена ни в одном источнике. '
          'Нажмите «Повторить» или включите VPN для доступа к YouTube Music.';
    }
    final needsVpn =
        lower.contains('bot check') ||
        lower.contains('login_required') ||
        lower.contains('login required') ||
        lower.contains('proxy') ||
        lower.contains('sign in') ||
        lower.contains('not a bot');
    if (needsVpn) {
      return '$text\nВключите VPN и нажмите «Повторить».';
    }
    return '$text\nНажмите «Повторить», чтобы попробовать снова.';
  }

  /// Manual retry from the player UI: clears the error and re-resolves the current item.
  Future<void> retryCurrent() async {
    if (state.current == null) return;
    _autoRetriesUsed = 0;
    _autoSkipCount = 0;
    _errorHandledGeneration = -1;
    state = state.copyWith(clearError: true, loading: false);
    await _playCurrent();
  }

  Future<PlaybackRequest> _maybeResume(
    PlayerQueueItem item,
    PlaybackRequest request,
  ) async {
    final duration = item.duration;
    if (duration == null || duration.inMinutes < 20) return request;
    if (item.kind == PlaybackKind.radio) return request;
    try {
      final db = ref.read(appDatabaseProvider);
      final saved = await db.getPosition(item.id);
      if (saved == null || saved.durationMs < 20 * 60 * 1000) return request;
      if (saved.positionMs < 5000 ||
          saved.positionMs > saved.durationMs - 5000) {
        return request;
      }
      var start = Duration(milliseconds: saved.positionMs);
      if (item.cue != null) {
        final cueStart = Duration(milliseconds: item.cue!.index01Ms.toInt());
        if (start < cueStart) start = cueStart;
      }
      return PlaybackRequest(
        uri: request.uri,
        title: request.title,
        artists: request.artists,
        album: request.album,
        coverUrl: request.coverUrl,
        sourceId: request.sourceId,
        bitrateKbps: request.bitrateKbps,
        codecLabel: request.codecLabel,
        duration: request.duration,
        startPosition: start,
        endPosition: request.endPosition,
        headers: request.headers,
        skipRanges: request.skipRanges,
        proxyUrl: request.proxyUrl,
      );
    } catch (error) {
      // Resume-position lookup is optional; start the track from the beginning on failure.
      debugPrint(
        'OmniMusic: resume position lookup skipped: ${_describeError(error)}',
      );
      return request;
    }
  }

  /// Caches artwork locally on Android and returns a content:// URI served by ArtworkProvider.
  Future<String?> _cacheCover(String? url) async {
    if (url == null || url.isEmpty) return url;
    if (url.startsWith('content://')) return url;
    final needsCache = Platform.isAndroid;
    final wantsPalette = ref.read(appSettingsProvider).paletteFromArtwork;
    if (!needsCache && !wantsPalette) return url;
    int? coverProxyPort;
    if (url.startsWith('http://') || url.startsWith('https://')) {
      try {
        final proxy = _proxyUrlForUri(url);
        if (proxy != null) coverProxyPort = Uri.tryParse(proxy)?.port;
      } on StateError {
        // Fail closed: never fetch remote artwork directly while the VPN proxy is required.
        return url;
      }
    }
    try {
      Uint8List? bytes;
      if (url.startsWith('http://') || url.startsWith('https://')) {
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 6);
        if (coverProxyPort != null && coverProxyPort > 0) {
          // sing-box `mixed` inbound supports HTTP CONNECT: local artwork goes via HTTP proxy.
          client.findProxy = (uri) => 'PROXY 127.0.0.1:$coverProxyPort';
        }
        try {
          final request = await client
              .getUrl(Uri.parse(url))
              .timeout(const Duration(seconds: 8));
          final response = await request.close().timeout(
            const Duration(seconds: 8),
          );
          if (response.statusCode >= 200 && response.statusCode < 300) {
            final builder = BytesBuilder(copy: false);
            await for (final chunk in response.timeout(
              const Duration(seconds: 8),
            )) {
              builder.add(chunk);
              if (builder.length > 6 * 1024 * 1024) break;
            }
            bytes = builder.takeBytes();
          }
        } finally {
          client.close(force: true);
        }
      } else {
        Uri? uri;
        try {
          uri = Uri.parse(url);
        } catch (error) {
          // Non-URI local cover strings are passed through unchanged (URL is never logged).
          debugPrint(
            'OmniMusic: cover URI parse skipped (${error.runtimeType})',
          );
          return url;
        }
        if (uri.scheme.isNotEmpty && uri.scheme != 'file') return url;
        final file = File(uri.scheme == 'file' ? uri.toFilePath() : url);
        final lower = file.path.toLowerCase();
        final isImage =
            lower.endsWith('.jpg') ||
            lower.endsWith('.jpeg') ||
            lower.endsWith('.png') ||
            lower.endsWith('.webp');
        if (!isImage) return url;
        if (await file.exists() && await file.length() <= 6 * 1024 * 1024) {
          bytes = await file.readAsBytes();
        }
      }
      if (bytes == null || bytes.isEmpty) return url;
      if (wantsPalette) {
        final palette = ref.read(artworkPaletteProvider.notifier);
        unawaited(palette.setFromBytes(bytes));
      }
      if (!needsCache) return url;
      final ext = bytes.length > 4 && bytes[0] == 0x89 ? 'png' : 'jpg';
      final id = '${url.hashCode.abs()}.$ext';
      final cached = await _platform.cacheArtwork(bytes: bytes, id: id);
      return cached ?? url;
    } catch (error) {
      // Artwork caching is best-effort; errors may contain signed cover URLs, so redact them.
      debugPrint('OmniMusic: cover cache skipped: ${_describeError(error)}');
      return url;
    }
  }

  Future<void> _savePosition(String trackId, AudioSnapshot snapshot) async {
    if (snapshot.duration <= Duration.zero) return;
    if (ref.read(appSettingsProvider).incognito) return;
    try {
      final db = ref.read(appDatabaseProvider);
      await db.savePosition(
        trackId,
        snapshot.position.inMilliseconds,
        snapshot.duration.inMilliseconds,
      );
    } catch (error) {
      // Resume-position persistence is best-effort and must never break playback.
      debugPrint(
        'OmniMusic: resume position save skipped: ${_describeError(error)}',
      );
    }
  }

  Future<PlaybackRequest> _resolve(PlayerQueueItem item) async {
    switch (item.kind) {
      case PlaybackKind.local:
        final path = item.localPath;
        if (path == null || path.isEmpty) {
          throw StateError('У трека нет локального пути');
        }
        final cue = item.cue;
        return PlaybackRequest(
          uri: Uri.file(path).toString(),
          title: item.title,
          artists: item.artists,
          album: item.album,
          coverUrl: item.coverUrl,
          sourceId: 'local',
          bitrateKbps: item.bitrateKbps,
          codecLabel: item.codecLabel,
          duration: item.duration,
          startPosition: cue == null
              ? Duration.zero
              : Duration(milliseconds: cue.index01Ms.toInt()),
          endPosition: cue?.endMs == null
              ? null
              : Duration(milliseconds: cue!.endMs!.toInt()),
        );
      case PlaybackKind.youtube:
        final videoId = item.youtubeId;
        if (videoId == null || videoId.isEmpty) {
          throw StateError('У трека нет YouTube video id');
        }
        final (mode, proxyPort) = _route();
        final stream = await _bridge.ytmResolve(
          videoId: videoId,
          mode: mode,
          socksPort: proxyPort,
        );
        return _fromStream(item, stream);
      case PlaybackKind.catalog:
        final track = item.track;
        if (track == null) {
          throw StateError('У трека каталога нет метаданных');
        }
        final (mode, proxyPort) = _route();
        final stream = await _bridge.resolveTrack(
          track: track,
          mode: mode,
          socksPort: proxyPort,
          preferLossless: true,
          allowVideoFallback: true,
        );
        return _fromStream(item, stream);
      case PlaybackKind.subsonic:
        final track = item.track;
        final baseUrl = item.subsonicBaseUrl;
        final username = item.subsonicUsername;
        final password = item.subsonicPassword;
        if (track == null ||
            baseUrl == null ||
            username == null ||
            password == null) {
          throw StateError('Не заданы параметры OpenSubsonic');
        }
        final (mode, proxyPort) = _route();
        final stream = await _bridge.opensubsonicResolve(
          track: track,
          baseUrl: baseUrl,
          username: username,
          password: password,
          mode: mode,
          socksPort: proxyPort,
        );
        return _fromStream(item, stream);
      case PlaybackKind.radio:
        final url = item.radioUrl;
        if (url == null || url.isEmpty) {
          throw StateError('У радиостанции нет URL потока');
        }
        var resolvedUrl = url;
        if (isRadioPlaylistUrl(url)) {
          final (mode, proxyPort) = _route();
          try {
            final resolved = await _bridge.radioResolvePlaylist(
              url: url,
              regionRoute: rust.RegionRoute.auto,
              mode: mode,
              socksPort: proxyPort,
            );
            final trimmed = resolved.trim();
            if (trimmed.isEmpty) {
              throw StateError('плейлист не содержит URL потока');
            }
            resolvedUrl = trimmed;
          } catch (error) {
            // A playlist URI passed raw to libmpv is a dead end: surface an explicit error.
            throw StateError('Не удалось разобрать плейлист радио: $error');
          }
        }
        return PlaybackRequest(
          uri: resolvedUrl,
          title: item.title,
          artists: item.artists,
          album: item.album,
          sourceId: 'radio',
          bitrateKbps: item.bitrateKbps,
          codecLabel: item.codecLabel,
        );
      case PlaybackKind.podcast:
        final url = item.radioUrl;
        if (url == null || url.isEmpty) {
          throw StateError('У подкаста нет URL эпизода');
        }
        return PlaybackRequest(
          uri: url,
          title: item.title,
          artists: item.artists,
          album: item.album,
          coverUrl: item.coverUrl,
          sourceId: 'podcast',
          bitrateKbps: item.bitrateKbps,
          codecLabel: item.codecLabel,
          duration: item.duration,
        );
    }
  }

  /// Persists the current queue tracks and creates a playlist from them (returns playlist id).
  Future<String?> saveQueueAsPlaylist(String name) async {
    final tracks = <rust.CanonicalTrack>[];
    final ids = <String>[];
    final seen = <String>{};
    for (final item in state.queue) {
      final track = item.track;
      if (track == null) continue;
      if (!seen.add(track.id)) continue;
      tracks.add(track);
      ids.add(track.id);
    }
    if (tracks.isEmpty) return null;
    final db = ref.read(appDatabaseProvider);
    await db.upsertTracks(tracks);
    final playlistName = name.trim().isEmpty ? 'Очередь' : name.trim();
    final id = await db.createPlaylist(
      name: playlistName,
      description: 'Сохранено из очереди: ${tracks.length} трек(ов)',
    );
    for (final trackId in ids) {
      await db.addTrackToPlaylist(id, trackId);
    }
    return id;
  }

  /// Plays a transient podcast episode enclosure (URL is never persisted to SQLite).
  Future<void> playPodcastEpisode({
    required String id,
    required String title,
    required String showTitle,
    required String audioUrl,
    String? artworkUrl,
    int durationMs = 0,
  }) {
    final item = PlayerQueueItem(
      id: 'podcast:$id',
      title: title,
      artists: [showTitle.isEmpty ? 'Подкаст' : showTitle],
      album: showTitle.isEmpty ? null : showTitle,
      coverUrl: artworkUrl,
      kind: PlaybackKind.podcast,
      radioUrl: audioUrl,
      duration: durationMs > 0 ? Duration(milliseconds: durationMs) : null,
      sourceBadge: 'Подкаст',
      context: 'podcast',
    );
    return playItem(item);
  }

  /// Reports one listen of a Deezer-origin track (`deezer.log.listen`) when the user enabled
  /// the listen-log setting. Best-effort: failures never interrupt playback and are logged
  /// without any track secrets.
  Future<void> _logDeezerListen(String trackId) async {
    try {
      final (mode, proxyPort) = _route();
      await _bridge.deezerLogListen(
        trackId: trackId,
        mode: mode,
        socksPort: proxyPort,
      );
    } catch (error) {
      debugPrint(
        'OmniMusic: deezer listen log skipped: ${_describeError(error)}',
      );
    }
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    final mode = proxyPort == null ? rust.VpnMode.directOnly : vpn.mode;
    return (mode, proxyPort);
  }

  /// Per-URL proxy decision via the Rust route classifier (RF-direct/local => no proxy).
  String? _proxyUrlForUri(String uri) {
    final vpn = ref.read(vpnControllerProvider);
    return resolvePlaybackProxy(
      bridge: _bridge,
      uri: uri,
      vpnRunning: vpn.isRunning,
      proxyPort: vpn.status.proxyPort,
      vpnMode: vpn.mode,
    );
  }

  PlaybackRequest _fromStream(
    PlayerQueueItem item,
    rust.AudioStreamResult stream,
  ) {
    return PlaybackRequest(
      uri: stream.urlOrPath,
      title: item.title,
      artists: item.artists,
      album: item.album,
      coverUrl: item.coverUrl,
      sourceId: stream.sourceId,
      bitrateKbps: stream.bitrateKbps > 0
          ? stream.bitrateKbps
          : item.bitrateKbps,
      codecLabel: stream.codec.name.toUpperCase(),
      duration: item.duration,
      headers: stream.headers,
      skipRanges: stream.sponsorblockSkipRanges,
    );
  }

  Future<void> _finalizeSession({required bool completed}) async {
    final session = _session;
    if (session == null || session.finalized) return;
    session.finalized = true;
    _session = null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final played = (now - session.startedAtMs).clamp(0, 1 << 50);
    final durationMs = session.durationMs > 0
        ? session.durationMs
        : state.audio.duration.inMilliseconds;
    final isCompleted =
        completed || (durationMs > 0 && played >= (durationMs * 0.8).round());
    final skippedEarly = !isCompleted && played < 15000;
    final incognito =
        session.incognito || ref.read(appSettingsProvider).incognito;
    if (incognito) {
      // Incognito: no tracker scrobbles, play history, taste weights, resume points
      // or radio history for this session.
      final radioId = _radioHistoryId;
      _radioHistoryId = null;
      if (radioId != null) {
        try {
          await ref.read(appDatabaseProvider).finishRadioHistory(radioId);
        } catch (error) {
          // Closing a radio-history row opened before incognito is best-effort.
          debugPrint(
            'OmniMusic: radio history cleanup failed: ${_describeError(error)}',
          );
        }
      }
      return;
    }
    unawaited(
      ref
          .read(trackerControllerProvider.notifier)
          .onTrackFinished(
            kind: session.item.kind.name,
            title: session.item.title,
            artists: session.item.artists,
            album: session.item.album,
            startedAtMs: session.startedAtMs,
            playedMs: played,
            durationMs: durationMs,
            completed: isCompleted,
          ),
    );
    final event = rust.PlaybackHistoryEvent(
      trackId: session.item.id,
      startedAtMs: session.startedAtMs,
      msPlayed: BigInt.from(played),
      completed: isCompleted,
      skippedEarly: skippedEarly,
      context: session.item.context,
    );
    try {
      final db = ref.read(appDatabaseProvider);
      await db.recordPlayEvent(event);
      final weights = await db.allTasteWeights();
      final profile = rust.TasteProfile(weights: weights, updatedAtMs: now);
      final artist = session.item.artists.isEmpty
          ? null
          : session.item.artists.first;
      final next = _bridge.waveApplyEvent(
        profile: profile,
        event: event,
        durationMs: BigInt.from(durationMs > 0 ? durationMs : played),
        artist: artist,
      );
      final hour = DateTime.fromMillisecondsSinceEpoch(event.startedAtMs).hour;
      final bucket = switch (hour) {
        >= 5 && <= 11 => 'morning',
        >= 12 && <= 16 => 'day',
        >= 17 && <= 22 => 'evening',
        _ => 'night',
      };
      await db.saveTasteWeights(bucket, next.weights);
      if (session.item.kind != PlaybackKind.radio) {
        await db.savePosition(
          session.item.id,
          isCompleted ? 0 : state.audio.position.inMilliseconds,
          durationMs,
        );
      }
      if (_radioHistoryId != null && session.item.kind == PlaybackKind.radio) {
        await db.finishRadioHistory(_radioHistoryId!);
        _radioHistoryId = null;
      }
    } catch (error) {
      // History/taste persistence is best-effort when DB is unavailable.
      debugPrint(
        'OmniMusic: play history persistence skipped: ${_describeError(error)}',
      );
    }
  }

  Future<void> togglePlayPause() async {
    _resumeAfterInterruption = false;
    final item = state.current;
    if (item == null) {
      if (state.queue.isNotEmpty) {
        state = state.copyWith(currentIndex: 0);
        await _playCurrent();
      }
      return;
    }
    final audio = _engine.snapshot;
    final audioError = audio.error;
    if (state.error != null ||
        !_currentLoaded ||
        (audioError != null && audioError.trim().isNotEmpty)) {
      await retryCurrent();
      return;
    }
    if (state.loading) return;
    if (audio.playing) {
      await _engine.pause();
    } else if (audio.completed) {
      _cancelSleepFade();
      await _engine.seek(Duration.zero);
      await _engine.resume();
    } else {
      _cancelSleepFade();
      await _engine.resume();
    }
  }

  Future<void> next() async {
    if (state.queue.isEmpty) return;
    await _finalizeSession(completed: false);
    final nextIndex = state.currentIndex + 1;
    if (nextIndex >= state.queue.length) {
      if (state.repeatMode == QueueRepeatMode.all) {
        state = state.copyWith(currentIndex: 0, clearError: true);
        await _playCurrent();
        return;
      }
      if (await _tryAutoplayContinue()) return;
      await _engine.stop();
      return;
    }
    state = state.copyWith(currentIndex: nextIndex, clearError: true);
    await _playCurrent();
  }

  /// Smart Autoplay: at the end of a non-radio queue generate a wave continuation from the
  /// current track and append at most [_autoplayMaxTracks] new tracks, then continue playback.
  /// Stops trying after [_autoplayMaxAttempts] consecutive empty/failed generations.
  Future<bool> _tryAutoplayContinue() async {
    if (_autoplayBusy) return false;
    final item = state.current;
    if (item == null) return false;
    if (item.kind == PlaybackKind.radio) return false;
    if (state.repeatMode != QueueRepeatMode.off) return false;
    if (!ref.read(appSettingsProvider).smartAutoplay) return false;
    if (_autoplayFailedAttempts >= _autoplayMaxAttempts) return false;
    _autoplayBusy = true;
    try {
      final wave = ref.read(waveControllerProvider.notifier);
      final tracks = await wave.autoplayContinuation(
        artist: item.artists.isEmpty ? '' : item.artists.first,
        title: item.title,
        limit: _autoplayMaxTracks,
      );
      if (!ref.mounted) return false;
      // User switched tracks/queue while the continuation was being generated.
      if (state.current?.id != item.id) return false;
      final existingIds = <String>{};
      final existingKeys = <String>{};
      for (final entry in state.queue) {
        existingIds.add(entry.id);
        existingKeys.add(_queueDedupeKey(entry.title, entry.artists));
      }
      final continuation = <PlayerQueueItem>[];
      for (final track in tracks) {
        if (continuation.length >= _autoplayMaxTracks) break;
        final title = track.title.trim();
        if (title.isEmpty) continue;
        final key = _queueDedupeKey(title, track.artists);
        if (!existingIds.add(track.id) || !existingKeys.add(key)) continue;
        continuation.add(
          track.localPath != null && track.localPath!.isNotEmpty
              ? PlayerQueueItem.fromLocalTrack(track, context: 'autoplay')
              : PlayerQueueItem.fromCatalogTrack(track, context: 'autoplay'),
        );
      }
      if (continuation.isEmpty) {
        _autoplayFailedAttempts++;
        return false;
      }
      appendQueue(continuation);
      _autoplayFailedAttempts = 0;
      await next();
      return true;
    } catch (error) {
      _autoplayFailedAttempts++;
      debugPrint('OmniMusic: smart autoplay skipped: ${_describeError(error)}');
      return false;
    } finally {
      _autoplayBusy = false;
    }
  }

  static String _queueDedupeKey(String title, List<String> artists) {
    final artist = artists.isEmpty ? '' : artists.first;
    return '${artist.trim().toLowerCase()}|${title.trim().toLowerCase()}';
  }

  Future<void> previous() async {
    if (state.queue.isEmpty) return;
    if (_engine.snapshot.position > const Duration(seconds: 3) ||
        state.currentIndex <= 0) {
      await _engine.seek(Duration.zero);
      return;
    }
    await _finalizeSession(completed: false);
    state = state.copyWith(
      currentIndex: state.currentIndex - 1,
      clearError: true,
    );
    await _playCurrent();
  }

  Future<void> seek(Duration position) => _engine.seek(position);

  Future<void> seekBy(Duration delta) async {
    final target = _engine.snapshot.position + delta;
    final duration = _engine.snapshot.duration;
    final clamped = target < Duration.zero
        ? Duration.zero
        : (duration > Duration.zero && target > duration ? duration : target);
    await _engine.seek(clamped);
  }

  Future<void> setVolume(double volume) async {
    final clamped = volume.clamp(0.0, 1.0).toDouble();
    state = state.copyWith(volume: clamped);
    if (state.quickMuted) {
      // While quick-muted the engine stays silent; remember the latest chosen level.
      _volumeBeforeMute = clamped;
      return;
    }
    await _engine.setVolume(clamped);
  }

  /// Engine volume taking quick mute into account (silent while the nominal volume is kept).
  double get _effectiveEngineVolume => state.quickMuted ? 0.0 : state.volume;

  /// Quick mute: stores the current volume, forces the engine to zero and restores the stored
  /// level on unmute. Resets automatically when the track changes or playback stops.
  Future<void> toggleQuickMute() async {
    if (state.quickMuted) {
      await _restoreVolumeAfterQuickMute();
      return;
    }
    _volumeBeforeMute = state.volume.clamp(0.0, 1.0).toDouble();
    state = state.copyWith(quickMuted: true);
    await _engine.setVolume(0.0);
  }

  Future<void> _restoreVolumeAfterQuickMute() async {
    final restore = (_volumeBeforeMute ?? state.volume)
        .clamp(0.0, 1.0)
        .toDouble();
    _volumeBeforeMute = null;
    state = state.copyWith(quickMuted: false, volume: restore);
    await _engine.setVolume(restore);
  }

  /// Sleep timer: fades volume out over the configured fade window then pauses playback.
  void setSleepTimer(Duration duration, {bool afterCurrentTrack = false}) {
    _sleepTimer?.cancel();
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _cancelSleepFade();
    if (afterCurrentTrack) {
      state = state.copyWith(clearSleep: true, sleepAfterTrack: true);
      return;
    }
    final fadeSeconds = ref.read(appSettingsProvider).sleepFadeSeconds;
    _sleepFadeSeconds = fadeSeconds;
    final ends = DateTime.now().add(duration).millisecondsSinceEpoch;
    state = state.copyWith(
      sleepEndsAtMs: ends,
      sleepAfterTrack: false,
      sleepExtends: 0,
    );
    _scheduleSleepTimers(duration);
  }

  int _sleepFadeSeconds = 0;

  void _scheduleSleepTimers(Duration remaining) {
    _sleepTimer?.cancel();
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _fadeRampTimer?.cancel();
    _fadeRampTimer = null;
    final safeRemaining = remaining.isNegative ? Duration.zero : remaining;
    final fade = Duration(
      seconds: _sleepFadeSeconds.clamp(0, safeRemaining.inSeconds),
    );
    final fadeDelay = safeRemaining - fade;
    if (fade.inMilliseconds > 0) {
      if (fadeDelay <= Duration.zero) {
        _startSleepFade(fade);
      } else {
        _sleepFadeTimer = Timer(fadeDelay, () => _startSleepFade(fade));
      }
    }
    _sleepTimer = Timer(safeRemaining, _finishSleep);
  }

  void _startSleepFade(Duration fade) {
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _fadeRampTimer?.cancel();
    final startVolume = _effectiveEngineVolume;
    const stepMs = 100;
    final steps = (fade.inMilliseconds / stepMs).ceil().clamp(1, 600);
    var step = 0;
    _fadeRampTimer = Timer.periodic(const Duration(milliseconds: stepMs), (
      timer,
    ) {
      step++;
      final factor = (1.0 - step / steps).clamp(0.0, 1.0);
      unawaited(_engine.setVolume(startVolume * factor));
      if (step >= steps) {
        timer.cancel();
        _fadeRampTimer = null;
      }
    });
  }

  /// Stops a running fade-out ramp and restores the current engine volume.
  void _cancelSleepFade() {
    final ramping = _fadeRampTimer != null;
    _fadeRampTimer?.cancel();
    _fadeRampTimer = null;
    if (ramping) unawaited(_engine.setVolume(_effectiveEngineVolume));
  }

  Future<void> _finishSleep() async {
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _fadeRampTimer?.cancel();
    _fadeRampTimer = null;
    await _engine.pause();
    await _engine.setVolume(_effectiveEngineVolume);
    _clearSleep();
  }

  /// Extends an active sleep timer (used by Shake-to-extend and UI buttons).
  void extendSleepTimer(Duration extra) {
    final ends = state.sleepEndsAtMs;
    if (ends == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final remaining = Duration(milliseconds: ends - now) + extra;
    final safe = remaining.isNegative ? extra : remaining;
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _cancelSleepFade();
    unawaited(_engine.setVolume(_effectiveEngineVolume));
    state = state.copyWith(
      sleepEndsAtMs: now + safe.inMilliseconds,
      sleepExtends: state.sleepExtends + 1,
    );
    _scheduleSleepTimers(safe);
  }

  /// Shake-to-extend: a detected shake adds 60 seconds to an active sleep timer.
  void shakeToExtendSleep() {
    if (state.sleepEndsAtMs != null) {
      extendSleepTimer(const Duration(seconds: 60));
    }
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _fadeRampTimer?.cancel();
    _fadeRampTimer = null;
    unawaited(_engine.setVolume(_effectiveEngineVolume));
    _clearSleep();
  }

  void _clearSleep() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _fadeRampTimer?.cancel();
    _fadeRampTimer = null;
    state = state.copyWith(clearSleep: true);
  }

  /// Inserts [item] right after the current track (Play Next).
  void playNext(PlayerQueueItem item) {
    final queue = List<PlayerQueueItem>.of(state.queue);
    final insertAt = queue.isEmpty
        ? 0
        : (state.currentIndex + 1).clamp(0, queue.length);
    queue.insert(insertAt, item);
    _clearShuffleRestore();
    state = state.copyWith(queue: List.unmodifiable(queue));
    _schedulePrecache();
  }

  /// Appends [item] to the end of the queue (Play Later).
  void addToQueue(PlayerQueueItem item) {
    final queue = List<PlayerQueueItem>.of(state.queue)..add(item);
    _clearShuffleRestore();
    state = state.copyWith(queue: List.unmodifiable(queue));
    _schedulePrecache();
  }

  void appendQueue(List<PlayerQueueItem> items) {
    if (items.isEmpty) return;
    final queue = List<PlayerQueueItem>.of(state.queue)..addAll(items);
    _clearShuffleRestore();
    state = state.copyWith(queue: List.unmodifiable(queue));
    _schedulePrecache();
  }

  // ---- Smart Pre-cache (next 3 upcoming streamable tracks) -----------------------------------

  void _schedulePrecache() {
    final token = ++_precacheGeneration;
    unawaited(_runPrecache(token));
  }

  /// Prefetches up to [_precacheLookahead] upcoming tracks in the background, sequentially.
  /// Bounded, non-blocking, respects the VPN route and cancels between tracks when the queue
  /// changes. Failures are logged in sanitized form and never surface UI noise.
  Future<void> _runPrecache(int token) async {
    try {
      if (!ref.mounted) return;
      final settings = ref.read(appSettingsProvider);
      if (settings.lowPower || settings.incognito) return;
      if (state.queue.isEmpty || state.currentIndex < 0) return;
      if (state.currentIndex + 1 >= state.queue.length) return;
      final upcomingTracks = <rust.CanonicalTrack>[];
      for (
        var i = state.currentIndex + 1;
        i < state.queue.length && upcomingTracks.length < _precacheLookahead;
        i++
      ) {
        final candidate = state.queue[i];
        if (candidate.kind == PlaybackKind.radio ||
            candidate.kind == PlaybackKind.podcast) {
          continue;
        }
        final track = candidate.track;
        if (track == null) continue;
        if (track.localPath != null && track.localPath!.isNotEmpty) continue;
        if (_precacheAttempted.contains(track.id)) continue;
        upcomingTracks.add(track);
      }
      if (upcomingTracks.isEmpty) return;
      List<rust.CanonicalTrack> planned;
      try {
        final currentTrack = state.current?.track;
        if (currentTrack != null) {
          planned = _bridge.planPrecache(
            queue: [currentTrack, ...upcomingTracks],
            currentIndex: 0,
            lookahead: _precacheLookahead,
          );
          if (planned.isEmpty) {
            planned = upcomingTracks.take(_precacheLookahead).toList();
          }
        } else {
          planned = upcomingTracks.take(_precacheLookahead).toList();
        }
      } catch (error) {
        // Bridge planning unavailable: fall back to the Dart queue plan (next 3 in order).
        debugPrint(
          'OmniMusic: precache plan fallback: ${_describeError(error)}',
        );
        planned = upcomingTracks.take(_precacheLookahead).toList();
      }
      final root = ref.read(storageRootProvider);
      final dir = Directory('$root${Platform.pathSeparator}downloads');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final (mode, proxyPort) = _route();
      for (final track in planned.take(_precacheLookahead)) {
        if (token != _precacheGeneration || !ref.mounted) return;
        if (_precacheAttempted.contains(track.id)) continue;
        if (track.localPath != null && track.localPath!.isNotEmpty) continue;
        _precacheAttempted.add(track.id);
        try {
          await _bridge.downloadTrack(
            request: rust.DownloadRequest(
              track: track,
              outputDirectory: dir.path,
              format: 'auto',
              embedCover: false,
              saveLrc: false,
              index: 0,
            ),
            mode: mode,
            socksPort: proxyPort,
          );
        } catch (error) {
          debugPrint('OmniMusic: precache skipped: ${_describeError(error)}');
        }
      }
    } catch (error) {
      // Pre-cache is background work; it must never throw into the playback flow.
      debugPrint('OmniMusic: precache skipped: ${_describeError(error)}');
    }
  }

  // ---- Queue editing / playback order --------------------------------------------------------

  void _clearShuffleRestore() {
    _preShuffleQueue = null;
    _preShuffleIndex = null;
  }

  /// Order-independent identity comparison of two queues (shuffle permutes the same entries).
  static bool _sameQueueItems(
    List<PlayerQueueItem> a,
    List<PlayerQueueItem> b,
  ) {
    if (a.length != b.length) return false;
    final used = List<bool>.filled(b.length, false);
    for (final item in a) {
      var found = false;
      for (var i = 0; i < b.length; i++) {
        if (!used[i] && identical(item, b[i])) {
          used[i] = true;
          found = true;
          break;
        }
      }
      if (!found) return false;
    }
    return true;
  }

  /// Reorders the queue: moves the entry at [oldIndex] to [newIndex] in the final order
  /// (same semantics as `ReorderableListView.onReorderItem`). The playing entry stays selected.
  bool reorderQueue(int oldIndex, int newIndex) {
    final length = state.queue.length;
    if (length < 2 || oldIndex < 0 || oldIndex >= length) return false;
    final target = newIndex.clamp(0, length - 1);
    if (target == oldIndex) return false;
    final queue = List<PlayerQueueItem>.of(state.queue);
    final moved = queue.removeAt(oldIndex);
    queue.insert(target, moved);
    var current = state.currentIndex;
    if (current >= 0) {
      if (current == oldIndex) {
        current = target;
      } else {
        if (oldIndex < current) current -= 1;
        if (target <= current) current += 1;
      }
    }
    _clearShuffleRestore();
    state = state.copyWith(
      queue: List.unmodifiable(queue),
      currentIndex: current,
    );
    _schedulePrecache();
    return true;
  }

  /// Removes the queue entry at [index]. Removing the playing entry advances playback to the
  /// entry that takes its place (or stops when the queue becomes empty).
  Future<void> removeFromQueue(int index) async {
    if (index < 0 || index >= state.queue.length) return;
    final queue = List<PlayerQueueItem>.of(state.queue);
    queue.removeAt(index);
    _clearShuffleRestore();
    if (index == state.currentIndex) {
      if (queue.isEmpty) {
        await stop();
        return;
      }
      final nextIndex = index.clamp(0, queue.length - 1);
      await _finalizeSession(completed: false);
      state = state.copyWith(
        queue: List.unmodifiable(queue),
        currentIndex: nextIndex,
        clearError: true,
      );
      await _playCurrent();
      return;
    }
    final nextIndex = index < state.currentIndex
        ? state.currentIndex - 1
        : state.currentIndex;
    state = state.copyWith(
      queue: List.unmodifiable(queue),
      currentIndex: nextIndex,
    );
    _schedulePrecache();
  }

  /// Randomises the queue order, keeping the playing entry selected at its current position.
  void shuffleQueue() {
    final queue = List<PlayerQueueItem>.of(state.queue);
    if (queue.length < 2) return;
    final current = state.currentIndex;
    PlayerQueueItem? playing;
    if (current >= 0 && current < queue.length) {
      playing = queue.removeAt(current);
    }
    queue.shuffle(_shuffleRandom);
    if (playing != null) {
      queue.insert(current.clamp(0, queue.length), playing);
    }
    _clearShuffleRestore();
    state = state.copyWith(queue: List.unmodifiable(queue));
    _schedulePrecache();
  }

  /// Toggles shuffle playback. Enabling keeps the playing entry and the already played history
  /// intact while randomising the upcoming entries. Disabling restores the original order when
  /// the queue was not structurally edited in the meantime.
  void toggleShuffle() {
    if (state.shuffleEnabled) {
      final snapshot = _preShuffleQueue;
      final snapshotIndex = _preShuffleIndex;
      _clearShuffleRestore();
      if (snapshot != null &&
          snapshot.isNotEmpty &&
          _sameQueueItems(snapshot, state.queue)) {
        var restoredIndex = snapshotIndex ?? state.currentIndex;
        final current = state.current;
        if (current != null) {
          final found = snapshot.indexOf(current);
          if (found >= 0) restoredIndex = found;
        }
        if (restoredIndex >= snapshot.length) {
          restoredIndex = snapshot.length - 1;
        }
        if (restoredIndex < -1) restoredIndex = -1;
        state = state.copyWith(
          shuffleEnabled: false,
          queue: List.unmodifiable(snapshot),
          currentIndex: restoredIndex,
        );
        return;
      }
      state = state.copyWith(shuffleEnabled: false);
      return;
    }
    final queue = List<PlayerQueueItem>.of(state.queue);
    _preShuffleQueue = List.unmodifiable(queue);
    _preShuffleIndex = state.currentIndex;
    final current = state.currentIndex;
    if (queue.length > 1) {
      if (current >= 0 && current < queue.length - 1) {
        final upcoming = queue.sublist(current + 1)..shuffle(_shuffleRandom);
        queue.setRange(current + 1, queue.length, upcoming);
      } else if (current < 0) {
        queue.shuffle(_shuffleRandom);
      }
    }
    state = state.copyWith(
      shuffleEnabled: true,
      queue: List.unmodifiable(queue),
    );
  }

  /// Cycles the repeat mode: off → all → one → off.
  void cycleRepeatMode() {
    state = state.copyWith(
      repeatMode: switch (state.repeatMode) {
        QueueRepeatMode.off => QueueRepeatMode.all,
        QueueRepeatMode.all => QueueRepeatMode.one,
        QueueRepeatMode.one => QueueRepeatMode.off,
      },
    );
  }

  void setRepeatMode(QueueRepeatMode mode) {
    if (state.repeatMode == mode) return;
    state = state.copyWith(repeatMode: mode);
  }

  /// Enables/disables consume mode (MPD `consume`): completed tracks leave the queue.
  void setConsume(bool value) {
    if (state.consume == value) return;
    state = state.copyWith(consume: value);
  }

  Future<void> jumpTo(int index) async {
    if (index < 0 || index >= state.queue.length) return;
    if (index == state.currentIndex) {
      await _engine.seek(Duration.zero);
      return;
    }
    await _finalizeSession(completed: false);
    state = state.copyWith(currentIndex: index, clearError: true);
    await _playCurrent();
  }

  /// Stops playback when the queue has no playable entry left while keeping the queue,
  /// repeat and shuffle flags intact (used after MPD consume removes the last entry and when
  /// the queue ends with repeat off). Mirrors the reset semantics of [stop].
  Future<void> _haltPlaybackAfterQueueEnd() async {
    _playGeneration++;
    _precacheGeneration++;
    _autoplayFailedAttempts = 0;
    _resumeAfterInterruption = false;
    _autoRetriesUsed = 0;
    _awaitingPlaybackStart = false;
    _currentLoaded = false;
    _errorHandledGeneration = -1;
    _clearShuffleRestore();
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _fadeRampTimer?.cancel();
    _fadeRampTimer = null;
    if (state.quickMuted) await _restoreVolumeAfterQuickMute();
    _sidecarTrackId = null;
    _sidecarRich = null;
    await _finalizeSession(completed: false);
    await _engine.stop();
    _favoriteItemId = null;
    _clearSleep();
    if (!ref.mounted) return;
    state = state.copyWith(
      currentIndex: -1,
      audio: const AudioSnapshot(),
      clearError: true,
      clearLyrics: true,
      clearRichLyrics: true,
      clearAiTranslation: true,
      lyricsVisible: false,
      skipRanges: const [],
      clearResolvedSource: true,
      currentFavorite: false,
      quickMuted: false,
    );
  }

  Future<void> stop() async {
    _playGeneration++;
    _precacheGeneration++;
    _autoplayFailedAttempts = 0;
    _resumeAfterInterruption = false;
    _autoRetriesUsed = 0;
    _awaitingPlaybackStart = false;
    _currentLoaded = false;
    _errorHandledGeneration = -1;
    _clearShuffleRestore();
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _fadeRampTimer?.cancel();
    _fadeRampTimer = null;
    if (state.quickMuted) await _restoreVolumeAfterQuickMute();
    _sidecarTrackId = null;
    _sidecarRich = null;
    await _finalizeSession(completed: false);
    await _engine.stop();
    _favoriteItemId = null;
    state = state.copyWith(
      queue: const [],
      currentIndex: -1,
      audio: const AudioSnapshot(),
      clearError: true,
      clearLyrics: true,
      clearRichLyrics: true,
      clearAiTranslation: true,
      lyricsVisible: false,
      skipRanges: const [],
      clearResolvedSource: true,
      shuffleEnabled: false,
      repeatMode: QueueRepeatMode.off,
      currentFavorite: false,
      quickMuted: false,
    );
  }

  // ---- Persisted favorites (local SQLite) ---------------------------------------------------

  /// Track id used by the `favorites` table, or null for streams without track metadata (radio).
  static String? _favoriteKeyFor(PlayerQueueItem? item) {
    if (item == null) return null;
    final track = item.track;
    if (track != null) return track.id;
    if (item.kind == PlaybackKind.local) return item.id;
    return null;
  }

  Future<void> _refreshFavoriteFor(PlayerQueueItem item) async {
    final key = _favoriteKeyFor(item);
    if (key == null) return;
    try {
      final favorite = await ref.read(appDatabaseProvider).isFavorite(key);
      if (!ref.mounted) return;
      if (state.current?.id != item.id || _favoriteItemId != item.id) return;
      if (state.currentFavorite != favorite) {
        state = state.copyWith(currentFavorite: favorite);
      }
    } catch (error) {
      // Favorites persistence is best-effort when the database is unavailable.
      debugPrint(
        'OmniMusic: favorite state read skipped: ${_describeError(error)}',
      );
    }
  }

  /// Toggles the persisted favorite flag for the current track and reflects it in [PlayerState].
  Future<bool> toggleFavorite() async {
    final item = state.current;
    final key = _favoriteKeyFor(item);
    if (item == null || key == null) return state.currentFavorite;
    try {
      final db = ref.read(appDatabaseProvider);
      final track = item.track;
      if (track != null) {
        // Catalog search results are not stored until played; persist the metadata first so
        // the favorites foreign key always resolves.
        await db.upsertTracks([track]);
      }
      final favorite = await db.toggleFavorite(key);
      if (!ref.mounted) return favorite;
      if (state.current?.id == item.id) {
        state = state.copyWith(currentFavorite: favorite);
      }
      return favorite;
    } catch (error) {
      // Favorite toggle is best-effort; keep the previous UI state on failure.
      debugPrint(
        'OmniMusic: favorite toggle skipped: ${_describeError(error)}',
      );
      return state.currentFavorite;
    }
  }

  // ---- Synced lyrics -------------------------------------------------------------------------
  static String lyricsKeyFor(rust.CanonicalTrack track) {
    final artist = track.artists.isEmpty ? 'unknown' : track.artists.first;
    return '${artist.toLowerCase()}|${track.title.toLowerCase()}';
  }

  Future<void> toggleLyrics() async {
    final visible = !state.lyricsVisible;
    state = state.copyWith(lyricsVisible: visible);
    if (visible && state.lyrics == null) {
      await _loadLyricsForCurrent(loadFromNetwork: true);
    }
  }

  Future<void> fetchLyrics({String? translateTo}) async {
    await _loadLyricsForCurrent(
      loadFromNetwork: true,
      translateTo: translateTo,
    );
  }

  /// Best-effort load of a word-level lyrics sidecar (`.ttml` / `.yrc` / `.lrc`) next to the
  /// local audio file. Never triggers a network fetch and never throws into playback.
  void _loadRichLyricsSidecar(PlayerQueueItem item) {
    final path = (item.localPath ?? '').trim();
    if (path.isEmpty) return;
    if (_sidecarTrackId == item.id && _sidecarRich != null) return;
    String? raw;
    try {
      raw = _bridge.lyricsLoadSidecar(audioPath: path);
    } catch (error) {
      debugPrint('OmniMusic: lyrics sidecar skipped: ${_describeError(error)}');
      return;
    }
    if (!ref.mounted) return;
    if (state.current?.id != item.id) return;
    final parsed = RichLyrics.tryParse(raw);
    if (parsed == null || parsed.isEmpty) return;
    _sidecarTrackId = item.id;
    _sidecarRich = parsed;
    state = state.copyWith(richLyrics: parsed);
  }

  /// Rich lyrics for the current track: the sidecar (word-level) wins over the line-level
  /// fallback built from synced `LyricsBundle` lines.
  RichLyrics? _richForBundle(PlayerQueueItem? item, rust.LyricsBundle? bundle) {
    if (item != null && _sidecarTrackId == item.id && _sidecarRich != null) {
      return _sidecarRich;
    }
    final mainSynced = bundle?.lyrics?.synced ?? const <rust.LyricsLine>[];
    final synced = mainSynced.isNotEmpty
        ? mainSynced
        : (bundle?.translation?.synced ?? const <rust.LyricsLine>[]);
    return RichLyrics.fromSyncedLines(synced);
  }

  /// Stores user-requested AI translation lines (paired by index with the lyric rows).
  void setAiTranslation(List<String> lines) {
    final cleaned = List<String>.unmodifiable(lines);
    state = state.copyWith(
      aiTranslation: cleaned.isEmpty ? null : cleaned,
      clearAiTranslation: cleaned.isEmpty,
    );
  }

  Future<void> _loadLyricsForCurrent({
    required bool loadFromNetwork,
    String? translateTo,
  }) async {
    final item = state.current;
    final track = item?.track;
    final requestId = ++_lyricsRequestId;
    if (track == null) {
      if (!ref.mounted) return;
      final sidecar =
          item != null && _sidecarTrackId == item.id && _sidecarRich != null
          ? _sidecarRich
          : null;
      state = state.copyWith(
        clearLyrics: true,
        lyricsLoading: false,
        richLyrics: sidecar,
        clearRichLyrics: sidecar == null,
      );
      return;
    }
    final key = lyricsKeyFor(track);
    bool stale() => !ref.mounted || requestId != _lyricsRequestId;
    try {
      final db = ref.read(appDatabaseProvider);
      if (!loadFromNetwork) {
        final cached = await db.loadLyricsCache(key, translateTo: translateTo);
        if (stale()) return;
        final rich = _richForBundle(item, cached);
        state = state.copyWith(
          lyrics: cached,
          clearLyrics: cached == null,
          richLyrics: rich,
          clearRichLyrics: rich == null,
          lyricsError: null,
        );
        return;
      }
      state = state.copyWith(lyricsLoading: true, clearLyricsError: true);
      final cached = await db.loadLyricsCache(key, translateTo: translateTo);
      if (stale()) return;
      if (cached != null) {
        final rich = _richForBundle(item, cached);
        state = state.copyWith(
          lyrics: cached,
          richLyrics: rich,
          clearRichLyrics: rich == null,
          lyricsLoading: false,
          lyricsVisible: true,
        );
        return;
      }
      final (mode, proxyPort) = _route();
      final bundle = await _bridge.lyricsFetch(
        track: track,
        translateTo: translateTo,
        mode: mode,
        socksPort: proxyPort,
      );
      if (stale()) return;
      var resolved = bundle;
      if (bundle.lyrics == null &&
          bundle.translation == null &&
          translateTo == null) {
        final spotify = await _spotifyLyricsBundle(
          track,
          mode: mode,
          socksPort: proxyPort,
          previousAttempts: bundle.attempts,
        );
        if (stale()) return;
        if (spotify != null) resolved = spotify;
      }
      final lyrics = resolved.lyrics;
      final translation = resolved.translation;
      if (lyrics != null) {
        await db.saveLyricsCache(
          trackKey: key,
          trackId: track.id,
          title: track.title,
          artist: track.artists.isEmpty ? '' : track.artists.join(', '),
          payload: lyrics,
        );
      }
      if (translation != null && translateTo != null) {
        await db.saveLyricsTranslation(
          trackKey: key,
          targetLanguage: translateTo,
          provider: translation.provider,
          lines: translation.synced,
        );
      }
      if (stale()) return;
      final rich = _richForBundle(item, resolved);
      state = state.copyWith(
        lyrics: resolved,
        clearLyrics: lyrics == null && translation == null,
        richLyrics: rich,
        clearRichLyrics: rich == null,
        lyricsLoading: false,
        lyricsError: lyrics == null && translation == null
            ? 'Текст не найден'
            : null,
        lyricsVisible: true,
      );
    } catch (error) {
      if (stale()) return;
      state = state.copyWith(
        lyricsLoading: false,
        lyricsError: 'Текст: $error',
      );
    }
  }

  /// Spotify color-lyrics fallback for tracks carrying a `spotify` source hint.
  ///
  /// Returns `null` for non-Spotify tracks, a signed-out account or a payload without usable
  /// lines. Never throws: a Spotify failure must not replace the regular "text not found"
  /// outcome of the lyrics pipeline.
  Future<rust.LyricsBundle?> _spotifyLyricsBundle(
    rust.CanonicalTrack track, {
    required rust.VpnMode mode,
    int? socksPort,
    List<String> previousAttempts = const [],
  }) async {
    final spotifyId = (track.sourceHints['spotify'] ?? '').trim();
    if (spotifyId.isEmpty) return null;
    String? raw;
    try {
      raw = await _bridge.spotifyLyricsJson(
        trackId: spotifyId,
        mode: mode,
        socksPort: socksPort,
      );
    } catch (error) {
      debugPrint('OmniMusic: spotify lyrics skipped: ${_describeError(error)}');
      return null;
    }
    final payload = _parseSpotifyLyrics(raw);
    if (payload == null) return null;
    return rust.LyricsBundle(
      lyrics: payload,
      translation: null,
      attempts: [...previousAttempts, 'spotify'],
    );
  }

  /// Converts the Rust `spotify_lyrics_json` payload (`{synced, sync_type, language, lines}`)
  /// into a [rust.LyricsPayload]. Synced payloads keep their timestamps; unsynced ones fall
  /// back to a plain text block with no timed lines.
  static rust.LyricsPayload? _parseSpotifyLyrics(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (error) {
      debugPrint(
        'OmniMusic: spotify lyrics JSON skipped (${error.runtimeType})',
      );
      return null;
    }
    if (decoded is! Map) return null;
    final rawLines = decoded['lines'];
    if (rawLines is! List) return null;
    final entries = <({int startMs, String text})>[];
    for (final item in rawLines) {
      if (item is! Map) continue;
      final text = (item['words'] ?? '').toString().trim();
      if (text.isEmpty) continue;
      final start = _intOfValue(item['start_ms']);
      entries.add((startMs: start < 0 ? 0 : start, text: text));
    }
    if (entries.isEmpty) return null;
    final language = (decoded['language'] ?? '').toString().trim();
    final synced = decoded['synced'] == true;
    if (!synced) {
      return rust.LyricsPayload(
        provider: 'Spotify',
        plain: entries.map((entry) => entry.text).join('\n'),
        synced: const [],
        language: language.isEmpty ? null : language,
      );
    }
    return rust.LyricsPayload(
      provider: 'Spotify',
      plain: null,
      synced: [
        for (final entry in entries)
          rust.LyricsLine(
            timestampMs: BigInt.from(entry.startMs),
            text: entry.text,
          ),
      ],
      language: language.isEmpty ? null : language,
    );
  }

  static int _intOfValue(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim()) ?? 0;
    return 0;
  }

  /// Returns the active lyric line for [position] when synced lines are available.
  rust.LyricsLine? currentLyricLine(Duration position) {
    final bundle = state.lyrics;
    final lines = bundle?.translation?.synced.isNotEmpty == true
        ? bundle!.translation!.synced
        : (bundle?.lyrics?.synced ?? const <rust.LyricsLine>[]);
    if (lines.isEmpty) return null;
    final pos = position.inMilliseconds;
    rust.LyricsLine? active;
    for (final line in lines) {
      if (line.timestampMs.toInt() <= pos) {
        active = line;
      } else {
        break;
      }
    }
    return active;
  }

  // ---- Android Auto / MediaBrowser browse tree ----------------------------------------------
  static const _rootFolders = [
    (
      id: 'omnimusic/wave',
      title: 'Моя волна',
      subtitle: 'Локальная волна и вкусы',
    ),
    (id: 'omnimusic/library', title: 'Медиатека', subtitle: 'Треки'),
    (id: 'omnimusic/radio', title: 'Радио', subtitle: 'Сохранённые станции'),
    (
      id: 'omnimusic/smart_playlists',
      title: 'Smart-плейлисты',
      subtitle: 'Умные подборки',
    ),
  ];

  MediaItem _folderItem(String id, String title, {String? subtitle}) =>
      MediaItem(
        id: id,
        title: title,
        displayTitle: title,
        displaySubtitle: subtitle,
        playable: false,
        extras: const {'browsable': true},
      );

  MediaItem _mediaItemForQueueItem(PlayerQueueItem item) {
    final kind = switch (item.kind) {
      PlaybackKind.local => 'local',
      PlaybackKind.youtube => 'youtube',
      PlaybackKind.radio => 'radio',
      PlaybackKind.catalog => 'catalog',
      PlaybackKind.subsonic => 'subsonic',
      PlaybackKind.podcast => 'podcast',
    };
    final rawId = kind == 'radio' && item.id.startsWith('radio:')
        ? item.id.substring(6)
        : item.id;
    return MediaItem(
      id: 'omni:$kind:$rawId',
      title: item.title,
      artist: item.artists.join(', '),
      album: item.album,
      duration: item.duration,
      playable: true,
      extras: {
        'kind': kind,
        'id': rawId,
        'title': item.title,
        'artists': item.artists.join('\u0001'),
        'album': item.album ?? '',
        'durationMs': item.duration?.inMilliseconds ?? 0,
        'localPath': item.localPath ?? '',
        'youtubeId': item.youtubeId ?? '',
        'radioUrl': item.radioUrl ?? '',
        'codec': item.codecLabel ?? '',
        'bitrate': item.bitrateKbps ?? 0,
      },
    );
  }

  PlayerQueueItem? _queueItemFromMediaItem(MediaItem media) {
    final extras = media.extras ?? const <String, dynamic>{};
    final kind = extras['kind'] as String? ?? 'local';
    final artistsRaw = extras['artists'] as String? ?? '';
    final artists = artistsRaw.isEmpty
        ? <String>[]
        : artistsRaw.split('\u0001');
    final durationMs = (extras['durationMs'] as num?)?.toInt() ?? 0;
    final id = extras['id'] as String? ?? media.id;
    final title = extras['title'] as String? ?? media.title;
    final album = (extras['album'] as String?)?.isEmpty == true
        ? null
        : extras['album'] as String?;
    final duration = durationMs > 0
        ? Duration(milliseconds: durationMs)
        : media.duration;
    switch (kind) {
      case 'radio':
        return PlayerQueueItem(
          id: 'radio:$id',
          title: title,
          artists: artists.isEmpty ? const ['Интернет-радио'] : artists,
          album: album,
          kind: PlaybackKind.radio,
          radioUrl: extras['radioUrl'] as String?,
          codecLabel: extras['codec'] as String?,
          bitrateKbps: (extras['bitrate'] as num?)?.toInt(),
          sourceBadge: 'Радио',
          context: 'radio',
        );
      case 'podcast':
        return PlayerQueueItem(
          id: id,
          title: title,
          artists: artists.isEmpty ? const ['Подкаст'] : artists,
          album: album,
          kind: PlaybackKind.podcast,
          radioUrl: extras['radioUrl'] as String?,
          duration: duration,
          sourceBadge: 'Подкаст',
          context: 'podcast',
        );
      case 'youtube':
        return PlayerQueueItem(
          id: id,
          title: title,
          artists: artists,
          album: album,
          kind: PlaybackKind.youtube,
          youtubeId: extras['youtubeId'] as String?,
          duration: duration,
          sourceBadge: 'YouTube Music',
        );
      case 'local':
        return PlayerQueueItem(
          id: id,
          title: title,
          artists: artists,
          album: album,
          kind: PlaybackKind.local,
          localPath: extras['localPath'] as String?,
          duration: duration,
          sourceBadge: 'Локально',
          bitrateKbps: (extras['bitrate'] as num?)?.toInt(),
          codecLabel: extras['codec'] as String?,
        );
      default:
        return PlayerQueueItem(
          id: id,
          title: title,
          artists: artists,
          album: album,
          kind: PlaybackKind.catalog,
          youtubeId: (extras['youtubeId'] as String?)?.isEmpty == true
              ? null
              : extras['youtubeId'] as String?,
          duration: duration,
          sourceBadge: 'Каталог',
        );
    }
  }

  Future<List<MediaItem>> _browseChildren(
    String parentId,
    int page,
    int pageSize,
  ) async {
    final db = ref.read(appDatabaseProvider);
    final offset = page * pageSize;
    List<MediaItem> slice(List<MediaItem> items) {
      if (offset >= items.length) return const [];
      return items.skip(offset).take(pageSize).toList();
    }

    if (parentId == 'root' || parentId.isEmpty) {
      if (offset > 0) return const [];
      return [
        for (final f in _rootFolders)
          _folderItem(f.id, f.title, subtitle: f.subtitle),
      ];
    }
    if (parentId == 'omnimusic/wave' || parentId == 'omnimusic/library') {
      final tracks = await db.recentTracks(limit: 2000);
      final items = <MediaItem>[];
      for (final track in tracks) {
        final item = track.localPath != null && track.localPath!.isNotEmpty
            ? PlayerQueueItem.fromLocalTrack(track)
            : (track.sourceHints['youtube'] != null
                  ? PlayerQueueItem.fromYoutubeTrack(track)
                  : null);
        if (item != null) items.add(_mediaItemForQueueItem(item));
      }
      return slice(items);
    }
    if (parentId == 'omnimusic/radio') {
      final stations = await db.savedRadioStations();
      return slice([
        for (final s in stations)
          _mediaItemForQueueItem(
            PlayerQueueItem.fromRadio(
              id: s.id,
              name: s.name,
              streamUrl: s.streamUrl,
              countryCode: s.countryCode,
              codec: s.codec,
              bitrateKbps: s.bitrateKbps,
            ),
          ),
      ]);
    }
    if (parentId == 'omnimusic/smart_playlists') {
      final playlists = await db.playlists();
      return slice([
        for (final p in playlists.where((p) => p.isSmart))
          _folderItem(
            'omnimusic/playlist/${p.id}',
            p.name,
            subtitle: p.description,
          ),
      ]);
    }
    if (parentId.startsWith('omnimusic/playlist/')) {
      final playlistId = parentId.substring('omnimusic/playlist/'.length);
      final ids = await db.playlistTrackIds(playlistId);
      final tracks = await db.tracksByIds(ids);
      final byId = {for (final t in tracks) t.id: t};
      final items = <MediaItem>[];
      for (final id in ids) {
        final track = byId[id];
        if (track == null) continue;
        if (track.localPath != null && track.localPath!.isNotEmpty) {
          items.add(
            _mediaItemForQueueItem(PlayerQueueItem.fromLocalTrack(track)),
          );
        } else if (track.sourceHints['youtube'] != null) {
          items.add(
            _mediaItemForQueueItem(PlayerQueueItem.fromYoutubeTrack(track)),
          );
        }
      }
      return slice(items);
    }
    return const [];
  }

  Future<void> _playMediaItem(MediaItem media) async {
    final item = _queueItemFromMediaItem(media);
    if (item == null) return;
    await playItem(item);
  }

  Future<void> _playMediaId(String mediaId) async {
    const prefixes = ['omni:local:', 'omni:youtube:', 'omni:radio:'];
    String? kind;
    String? id;
    for (final prefix in prefixes) {
      if (mediaId.startsWith(prefix)) {
        kind = prefix.substring(5, prefix.length - 1);
        id = mediaId.substring(prefix.length);
        break;
      }
    }
    if (kind == null || id == null) return;
    if (kind == 'radio') {
      final stations = await ref.read(appDatabaseProvider).savedRadioStations();
      for (final station in stations) {
        if (station.id == id) {
          await playItem(
            PlayerQueueItem.fromRadio(
              id: station.id,
              name: station.name,
              streamUrl: station.streamUrl,
              countryCode: station.countryCode,
              codec: station.codec,
              bitrateKbps: station.bitrateKbps,
            ),
          );
          return;
        }
      }
      return;
    }
    final tracks = await ref.read(appDatabaseProvider).tracksByIds([id]);
    if (tracks.isEmpty) return;
    final track = tracks.first;
    if (kind == 'local') {
      await playItem(PlayerQueueItem.fromLocalTrack(track));
    } else if (kind == 'youtube') {
      await playItem(PlayerQueueItem.fromYoutubeTrack(track));
    }
  }

  Future<List<PlayerQueueItem>> _searchCatalog(String query) async {
    final trimmed = query.trim();
    final db = ref.read(appDatabaseProvider);
    final (mode, proxyPort) = _route();
    var tracks = <rust.CanonicalTrack>[];
    try {
      final response = await _bridge.catalogSearch(
        query: trimmed,
        limit: 10,
        mode: mode,
        socksPort: proxyPort,
        includeYtm: true,
      );
      tracks = response.tracks;
      if (tracks.isEmpty) {
        tracks = await _bridge.ytmSearch(
          query: trimmed,
          limit: 10,
          mode: mode,
          socksPort: proxyPort,
        );
      }
    } catch (error) {
      // Offline/blocked catalog search falls through to the local search cache below.
      debugPrint(
        'OmniMusic: catalog search failed, trying cache: ${_describeError(error)}',
      );
    }
    if (tracks.isEmpty) {
      try {
        // `track_search_cache` read path with TTL: stale entries are ignored.
        tracks = await db.searchCachedTracks(query: trimmed, limit: 10);
        if (tracks.isNotEmpty) {
          await db.pruneTrackSearchCache();
        }
      } catch (error) {
        debugPrint(
          'OmniMusic: search cache read skipped: ${_describeError(error)}',
        );
      }
    } else {
      unawaited(_rememberSearchTracks(db, tracks));
    }
    return [
      for (final t in tracks)
        t.localPath != null && t.localPath!.isNotEmpty
            ? PlayerQueueItem.fromLocalTrack(t, context: 'search')
            : PlayerQueueItem.fromCatalogTrack(t, context: 'search'),
    ];
  }

  Future<void> _rememberSearchTracks(
    AppDatabase db,
    List<rust.CanonicalTrack> tracks,
  ) async {
    try {
      for (final track in tracks.take(10)) {
        final artist = track.artists.isEmpty ? '' : track.artists.first;
        await db.saveTrackSearchCache(
          trackKey: _queueDedupeKey(track.title, track.artists),
          title: track.title,
          artist: artist,
        );
      }
    } catch (error) {
      debugPrint(
        'OmniMusic: search cache write skipped: ${_describeError(error)}',
      );
    }
  }

  Future<void> _playFromSearch(String query) async {
    if (query.trim().isEmpty) return;
    try {
      final items = await _searchCatalog(query);
      if (items.isEmpty) return;
      await playQueue(items, startIndex: 0);
    } catch (error) {
      // Android Auto search failure must not crash the media service.
      debugPrint(
        'OmniMusic: Android Auto search failed: ${_describeError(error)}',
      );
    }
  }

  /// Redacts stream URLs and keeps debug logs compact; never pass raw tokens or configs.
  static String _describeError(Object error) {
    final text = sanitizePlaybackError(error.toString()).trim();
    if (text.isEmpty) return error.runtimeType.toString();
    return text.length <= 200 ? text : '${text.substring(0, 200)}...';
  }

  Future<void> _handleCustomAction(String action) async {
    final item = state.current;
    final db = ref.read(appDatabaseProvider);
    switch (action) {
      case 'omni.like':
        if (item != null) {
          final key = _favoriteKeyFor(item);
          if (key != null) {
            await db.upsertTracks([?item.track]);
            final favorite = await db.toggleFavorite(key);
            if (state.current?.id == item.id) {
              state = state.copyWith(currentFavorite: favorite);
            }
          }
        }
        break;
      case 'omni.dislike':
        if (item != null) {
          final key = item.track?.id ?? item.id;
          await db.addBan('track', key, reason: 'dislike');
          await next();
        }
        break;
      case 'omni.wave':
        await _playWaveFromLibrary();
        break;
      case 'omni.rewind15':
        await seekBy(const Duration(seconds: -15));
        break;
      case 'omni.forward30':
        await seekBy(const Duration(seconds: 30));
        break;
      case 'omni.smart_replace':
        final current = item;
        final track = current?.track;
        if (current == null || track == null) break;
        try {
          final query =
              '${track.artists.isEmpty ? '' : track.artists.first} ${track.title}';
          final candidates = await _searchCatalog(query);
          final replacement = candidates
              .where((c) => c.id != current.id)
              .toList();
          if (replacement.isNotEmpty) {
            await playItem(replacement.first);
          }
        } catch (error) {
          // Keep the current track playing if no replacement is available.
          debugPrint(
            'OmniMusic: smart replace skipped: ${_describeError(error)}',
          );
        }
        break;
      default:
        break;
    }
  }

  Future<void> _playWaveFromLibrary() async {
    final db = ref.read(appDatabaseProvider);
    final tracks = await db.recentTracks(limit: 500);
    if (tracks.isEmpty) return;
    final favorites = (await db.favoriteTrackIds()).toSet();
    final profile = rust.TasteProfile(
      weights: await db.allTasteWeights(),
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    final history = await db.playHistory(limit: 200);
    final plan = _bridge.waveGenerate(
      config: const rust.WaveConfig(
        mood: rust.WaveMood.any,
        discoveryRatio: 0.3,
        vocalMode: rust.VocalMode.any,
        excludeArtists: [],
        historyWindowHours: 72,
      ),
      candidates: [
        for (final t in tracks)
          if (favorites.isEmpty ||
              favorites.contains(t.id) ||
              t.localPath != null)
            t,
      ],
      profile: profile,
      history: history,
      bannedKeys: await db.bannedWaveKeys(),
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    final items = [
      for (final t in plan.tracks)
        if (t.localPath != null && t.localPath!.isNotEmpty)
          PlayerQueueItem.fromLocalTrack(t, context: 'wave')
        else
          PlayerQueueItem.fromCatalogTrack(t, context: 'wave'),
    ];
    if (items.isNotEmpty) {
      await playQueue(items, startIndex: 0);
    }
  }
}

final playerControllerProvider =
    NotifierProvider<PlayerController, PlayerState>(PlayerController.new);
