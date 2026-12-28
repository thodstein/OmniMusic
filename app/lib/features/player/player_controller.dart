import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../audio/audio_engine.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';

enum PlaybackKind { local, youtube, radio, catalog, subsonic }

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
        (track.sourceHints.keys.isEmpty
            ? 'Каталог'
            : track.sourceHints.keys.first);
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
  });

  final List<PlayerQueueItem> queue;
  final int currentIndex;
  final AudioSnapshot audio;
  final double volume;
  final bool loading;
  final String? error;
  final int? sleepEndsAtMs;
  final bool sleepAfterTrack;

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
    );
  }
}

class _PlaySession {
  _PlaySession({
    required this.item,
    required this.startedAtMs,
    required this.durationMs,
  });

  final PlayerQueueItem item;
  final int startedAtMs;
  final int durationMs;
  bool finalized = false;
}

class PlayerController extends Notifier<PlayerState> {
  late AudioEngine _engine;
  late CoreBridge _bridge;
  StreamSubscription<AudioSnapshot>? _subscription;
  int _playGeneration = 0;
  int _lastCompletedGeneration = -1;
  _PlaySession? _session;
  Timer? _sleepTimer;
  int _lastPositionSaveMs = 0;

  @override
  PlayerState build() {
    _engine = ref.watch(audioEngineProvider);
    _bridge = ref.watch(coreBridgeProvider);
    _subscription?.cancel();
    _subscription = _engine.snapshots.listen(_onAudioSnapshot);
    ref.onDispose(() {
      _subscription?.cancel();
      _sleepTimer?.cancel();
    });
    _engine.setSkipCallbacks(next, previous);
    return PlayerState(audio: _engine.snapshot);
  }

  void _onAudioSnapshot(AudioSnapshot snapshot) {
    state = state.copyWith(audio: snapshot);
    final item = state.current;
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

  Future<void> _onCompleted() async {
    await _finalizeSession(completed: true);
    if (state.sleepAfterTrack) {
      await _engine.pause();
      _clearSleep();
      return;
    }
    if (state.queue.isNotEmpty && state.currentIndex + 1 < state.queue.length) {
      await next();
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
    final index = startIndex.clamp(0, items.length - 1);
    state = state.copyWith(
      queue: List.unmodifiable(items),
      currentIndex: index,
      clearError: true,
    );
    await _playCurrent();
  }

  Future<void> _playCurrent() async {
    final item = state.current;
    if (item == null) return;
    final generation = ++_playGeneration;
    _lastCompletedGeneration = -1;
    state = state.copyWith(loading: true, clearError: true);
    try {
      var request = await _resolve(item);
      if (generation != _playGeneration) return;
      request = await _maybeResume(item, request);
      if (generation != _playGeneration) return;
      state = state.copyWith(loading: false);
      await _engine.play(request);
      _session = _PlaySession(
        item: item,
        startedAtMs: DateTime.now().millisecondsSinceEpoch,
        durationMs: item.duration?.inMilliseconds ?? 0,
      );
    } catch (error) {
      if (generation != _playGeneration) return;
      state = state.copyWith(loading: false, error: error.toString());
    }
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
      );
    } catch (_) {
      return request;
    }
  }

  Future<void> _savePosition(String trackId, AudioSnapshot snapshot) async {
    if (snapshot.duration <= Duration.zero) return;
    try {
      final db = ref.read(appDatabaseProvider);
      await db.savePosition(
        trackId,
        snapshot.position.inMilliseconds,
        snapshot.duration.inMilliseconds,
      );
    } catch (_) {
      // Resume-position persistence is best-effort and must never break playback.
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
        return PlaybackRequest(
          uri: url,
          title: item.title,
          artists: item.artists,
          album: item.album,
          sourceId: 'radio',
          bitrateKbps: item.bitrateKbps,
          codecLabel: item.codecLabel,
        );
    }
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    final mode = proxyPort == null
        ? rust.VpnMode.directOnly
        : rust.VpnMode.auto;
    return (mode, proxyPort);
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
    } catch (_) {
      // History/taste persistence is best-effort when DB is unavailable.
    }
  }

  Future<void> togglePlayPause() async {
    final item = state.current;
    if (item == null) {
      if (state.queue.isNotEmpty) {
        state = state.copyWith(currentIndex: 0);
        await _playCurrent();
      }
      return;
    }
    final audio = _engine.snapshot;
    if (audio.playing) {
      await _engine.pause();
    } else if (audio.completed) {
      await _engine.seek(Duration.zero);
      await _engine.resume();
    } else {
      await _engine.resume();
    }
  }

  Future<void> next() async {
    if (state.queue.isEmpty) return;
    await _finalizeSession(completed: false);
    final nextIndex = state.currentIndex + 1;
    if (nextIndex >= state.queue.length) {
      await _engine.stop();
      return;
    }
    state = state.copyWith(currentIndex: nextIndex, clearError: true);
    await _playCurrent();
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
    final clamped = volume.clamp(0.0, 1.0);
    state = state.copyWith(volume: clamped.toDouble());
    await _engine.setVolume(clamped.toDouble());
  }

  /// Sleep timer: pauses playback after [duration] of playback session time.
  void setSleepTimer(Duration duration, {bool afterCurrentTrack = false}) {
    _sleepTimer?.cancel();
    if (afterCurrentTrack) {
      state = state.copyWith(clearSleep: true, sleepAfterTrack: true);
      return;
    }
    final ends = DateTime.now().add(duration).millisecondsSinceEpoch;
    state = state.copyWith(sleepEndsAtMs: ends, sleepAfterTrack: false);
    _sleepTimer = Timer(duration, () async {
      await _engine.pause();
      _clearSleep();
    });
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _clearSleep();
  }

  void _clearSleep() {
    state = state.copyWith(clearSleep: true);
  }

  /// Inserts [item] right after the current track (Play Next).
  void playNext(PlayerQueueItem item) {
    final queue = List<PlayerQueueItem>.of(state.queue);
    final insertAt = queue.isEmpty
        ? 0
        : (state.currentIndex + 1).clamp(0, queue.length);
    queue.insert(insertAt, item);
    state = state.copyWith(queue: List.unmodifiable(queue));
  }

  /// Appends [item] to the end of the queue (Play Later).
  void addToQueue(PlayerQueueItem item) {
    final queue = List<PlayerQueueItem>.of(state.queue)..add(item);
    state = state.copyWith(queue: List.unmodifiable(queue));
  }

  void appendQueue(List<PlayerQueueItem> items) {
    if (items.isEmpty) return;
    final queue = List<PlayerQueueItem>.of(state.queue)..addAll(items);
    state = state.copyWith(queue: List.unmodifiable(queue));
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

  Future<void> stop() async {
    _playGeneration++;
    await _finalizeSession(completed: false);
    await _engine.stop();
    state = state.copyWith(
      queue: const [],
      currentIndex: -1,
      audio: const AudioSnapshot(),
      clearError: true,
    );
  }
}

final playerControllerProvider =
    NotifierProvider<PlayerController, PlayerState>(PlayerController.new);
