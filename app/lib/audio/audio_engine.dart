import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:smtc_windows/smtc_windows.dart';

import '../src/rust/api.dart' as rust;

final RegExp _playbackUrlPattern = RegExp(
  r'''https?://[^\s\)\]"'<>]+''',
  caseSensitive: false,
);

/// Redacts signed stream URLs from engine errors before they reach the UI/logs: googlevideo links
/// carry the client IP and signature query parameters and must not be persisted or shown.
String sanitizePlaybackError(String message) {
  return message.replaceAllMapped(_playbackUrlPattern, (match) {
    final raw = match.group(0) ?? '';
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) return '<url>';
    return '${uri.scheme}://${uri.host}/…';
  });
}

/// Pure volume-envelope math used by the playback engine for crossfade (track switch) and
/// micro-fade (pause/resume/seek/switch) transitions. Kept free of any libmpv dependency so the
/// curve and clamping rules are unit-testable.
class CrossfadeEnvelope {
  CrossfadeEnvelope._();

  /// Upper bound for the configured crossfade (0–12 s).
  static const int maxCrossfadeMs = 12000;

  /// Micro-fades are deliberately very short so they only remove clicks.
  static const int minMicroFadeMs = 5;
  static const int maxMicroFadeMs = 30;

  /// Timer tick used by the crossfade ramp.
  static const int timerStepMs = 20;

  /// Clamps a configured crossfade to 0–12000 ms; 0 means gapless (no fade).
  static int effectiveCrossfadeMs(int configuredMs) {
    if (configuredMs <= 0) return 0;
    return configuredMs > maxCrossfadeMs ? maxCrossfadeMs : configuredMs;
  }

  /// Clamps a configured micro-fade to 5–30 ms; 0 disables it.
  static int effectiveMicroFadeMs(int configuredMs) {
    if (configuredMs <= 0) return 0;
    if (configuredMs < minMicroFadeMs) return minMicroFadeMs;
    if (configuredMs > maxMicroFadeMs) return maxMicroFadeMs;
    return configuredMs;
  }

  /// Number of equal timer steps for [durationMs] using [stepMs].
  static int stepsFor(int durationMs, {int stepMs = timerStepMs}) {
    if (durationMs <= 0) return 0;
    final safeStep = stepMs <= 0 ? timerStepMs : stepMs;
    final raw = (durationMs / safeStep).ceil();
    return raw.clamp(1, 600);
  }

  /// Linear fade-in multiplier: 0 at 0 ms, 1 at [durationMs] and beyond.
  static double fadeIn(int elapsedMs, int durationMs) {
    if (durationMs <= 0) return 1.0;
    if (elapsedMs <= 0) return 0.0;
    if (elapsedMs >= durationMs) return 1.0;
    return elapsedMs / durationMs;
  }

  /// Linear fade-out multiplier: 1 at 0 ms, 0 at [durationMs] and beyond.
  static double fadeOut(int elapsedMs, int durationMs) {
    if (durationMs <= 0) return 0.0;
    if (elapsedMs <= 0) return 1.0;
    if (elapsedMs >= durationMs) return 0.0;
    return 1.0 - (elapsedMs / durationMs);
  }

  /// Multiplier for discrete step [step] of [totalSteps]; used by the engine timer.
  static double stepFactor({
    required int step,
    required int totalSteps,
    required bool fadeIn,
  }) {
    if (totalSteps <= 0) return fadeIn ? 1.0 : 0.0;
    final progress = (step / totalSteps).clamp(0.0, 1.0);
    return fadeIn ? progress : 1.0 - progress;
  }
}

/// Immutable playback state surfaced to the UI layer.
class AudioSnapshot {
  const AudioSnapshot({
    this.playing = false,
    this.buffering = false,
    this.completed = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.error,
    this.detectedFormat,
    this.detectedSampleRateHz,
    this.icyTitle,
  });

  final bool playing;
  final bool buffering;
  final bool completed;
  final Duration position;
  final Duration duration;
  final String? error;
  final String? detectedFormat;
  final int? detectedSampleRateHz;

  /// Live ICY / stream metadata title reported by the player backend (radio streams).
  final String? icyTitle;

  AudioSnapshot copyWith({
    bool? playing,
    bool? buffering,
    bool? completed,
    Duration? position,
    Duration? duration,
    String? error,
    bool clearError = false,
    String? detectedFormat,
    int? detectedSampleRateHz,
    String? icyTitle,
    bool clearIcyTitle = false,
  }) {
    return AudioSnapshot(
      playing: playing ?? this.playing,
      buffering: buffering ?? this.buffering,
      completed: completed ?? this.completed,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      error: clearError ? null : (error ?? this.error),
      detectedFormat: detectedFormat ?? this.detectedFormat,
      detectedSampleRateHz: detectedSampleRateHz ?? this.detectedSampleRateHz,
      icyTitle: clearIcyTitle ? null : (icyTitle ?? this.icyTitle),
    );
  }
}

/// Extracts a live stream title from the raw `metadata` / `media-title` property reported by
/// libmpv. Handles JSON objects, `key: value` lines and `key=value` lines; returns `null` when
/// no non-empty title is present.
String? extractIcyTitle(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  String? pick(Map<dynamic, dynamic> map) {
    for (final key in const [
      'icy-title',
      'icy_title',
      'StreamTitle',
      'streamtitle',
      'title',
      'Title',
    ]) {
      final value = map[key];
      if (value != null && value.toString().trim().isNotEmpty) {
        return value.toString().trim();
      }
    }
    return null;
  }

  if (text.startsWith('{')) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        final found = pick(decoded);
        if (found != null) return found;
      }
    } catch (_) {
      // Not JSON; fall through to the line-based formats below.
    }
  }
  for (final line in text.split(RegExp(r'[\r\n]+'))) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final sepColon = trimmed.indexOf(':');
    final sepEq = trimmed.indexOf('=');
    int sep;
    if (sepColon <= 0) {
      sep = sepEq;
    } else if (sepEq <= 0) {
      sep = sepColon;
    } else {
      sep = sepColon < sepEq ? sepColon : sepEq;
    }
    if (sep <= 0) continue;
    final key = trimmed.substring(0, sep).trim().toLowerCase();
    final value = trimmed.substring(sep + 1).trim();
    if (value.isEmpty) continue;
    if (key == 'icy-title' ||
        key == 'icy_title' ||
        key == 'streamtitle' ||
        key == 'title' ||
        key == 'media-title') {
      return value;
    }
  }
  // A single bare line without a key is treated as the title only when it looks like a
  // "Artist - Title" pair or a plain station title.
  if (!text.contains('\n') && !text.contains(':')) {
    return text;
  }
  return null;
}

/// One playback request produced by resolving a local/CUE/YTM/radio source.
class PlaybackRequest {
  const PlaybackRequest({
    required this.uri,
    required this.title,
    required this.artists,
    this.album,
    this.coverUrl,
    this.sourceId = 'local',
    this.bitrateKbps,
    this.codecLabel,
    this.duration,
    this.startPosition = Duration.zero,
    this.endPosition,
    this.headers = const {},
    this.skipRanges = const [],
    this.proxyUrl,
  });

  final String uri;
  final String title;
  final List<String> artists;
  final String? album;
  final String? coverUrl;
  final String sourceId;
  final int? bitrateKbps;
  final String? codecLabel;
  final Duration? duration;
  final Duration startPosition;

  /// Virtual CUE tracks stop at [endPosition] inside the shared image.
  final Duration? endPosition;
  final Map<String, String> headers;

  /// SponsorBlock non-music segments to skip during playback.
  final List<rust.TimeRange> skipRanges;

  /// Optional loopback HTTP proxy URL (`http://127.0.0.1:<port>`) passed to libmpv's
  /// `http-proxy` option. The sing-box sidecar exposes a `mixed` inbound that accepts HTTP
  /// CONNECT, so an `http://` URL is required (not `socks5://`).
  final String? proxyUrl;
}

/// Audio focus / interruption event emitted by the platform audio session.
class AudioInterruption {
  const AudioInterruption({
    required this.begin,
    this.duckHint = false,
    this.noisy = false,
  });

  /// True when the interruption starts; false when the other app/call releases focus.
  final bool begin;

  /// Android asked us to lower the volume (short notification/duck) instead of pausing.
  final bool duckHint;

  /// Headphones were unplugged / Bluetooth disconnected (pause immediately).
  final bool noisy;
}

/// Playback backend boundary. Production uses [MediaKitAudioEngine]; widget tests can inject a fake.
abstract class AudioEngine {
  AudioSnapshot get snapshot;
  Stream<AudioSnapshot> get snapshots;
  Stream<AudioInterruption> get interruptions =>
      const Stream<AudioInterruption>.empty();

  Future<void> initialize();
  Future<void> play(PlaybackRequest request);

  /// Updates the artwork shown in the media session/notification without restarting playback
  /// (e.g. after the Android cover cache produced a content:// URI).
  Future<void> updateArtwork(PlaybackRequest request) async {}

  Future<void> pause();
  Future<void> resume();
  Future<void> seek(Duration position);
  Future<void> stop();
  Future<void> setVolume(double volume);

  /// Applies a temporary volume multiplier for ducking (1.0 restores full volume).
  Future<void> setDuckFactor(double factor) async {}

  void setSkipCallbacks(
    Future<void> Function()? onNext,
    Future<void> Function()? onPrevious,
  );

  /// Applies the DSP chain produced by the Rust core to the underlying player.
  Future<void> applyDsp({
    required rust.DspConfig config,
    required String filter,
    required List<String> properties,
  }) async {}

  /// Android Auto browse-tree provider (paginated children per parent id).
  void setBrowseCallback(
    Future<List<MediaItem>> Function(
      String parentMediaId,
      int page,
      int pageSize,
    )?
    callback,
  ) {}

  void setMediaItemCallbacks({
    Future<void> Function(MediaItem item)? onPlayMediaItem,
    Future<void> Function(String mediaId)? onPlayFromMediaId,
    Future<void> Function(String query)? onSearch,
    Future<void> Function(String action)? onCustomAction,
  }) {}

  Future<void> dispose();
}

/// Optional engine capability: fade the currently playing track out before switching tracks.
/// Engines without it simply switch immediately (gapless).
abstract class CrossfadeCapable {
  Future<void> fadeOutForSwitch();
}

/// media_kit (libmpv) playback engine with Android MediaSession (`audio_service`) and
/// Windows System Media Transport Controls (`smtc_windows`).
class MediaKitAudioEngine implements AudioEngine, CrossfadeCapable {
  MediaKitAudioEngine() : _player = Player();

  final Player _player;
  final StreamController<AudioSnapshot> _snapshots =
      StreamController<AudioSnapshot>.broadcast();
  final StreamController<AudioInterruption> _interruptions =
      StreamController<AudioInterruption>.broadcast();
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  AudioSnapshot _snapshot = const AudioSnapshot();
  AudioSnapshot _lastServiceSnapshot = const AudioSnapshot();
  Duration? _cueEnd;
  List<rust.TimeRange> _skipRanges = const [];
  rust.TimeRange? _abLoop;
  rust.DspConfig? _dspConfig;
  double? _lastSkipEndMs;
  double _baseVolume = 1.0;
  double _fadeFactor = 1.0;
  double _microFactor = 1.0;
  double _duckFactor = 1.0;
  Timer? _fadeTimer;
  Timer? _microTimer;
  Timer? _icyTimer;
  bool _icyPollBusy = false;
  Completer<void>? _fadeCompleter;
  Completer<bool>? _microCompleter;
  int _fadeToken = 0;
  int _microToken = 0;
  bool _initialized = false;
  bool _swallowCompleted = false;
  int _playGeneration = 0;
  String? _errorDuringOpen;
  OmniMusicAudioHandler? _handler;
  AudioSession? _audioSession;
  SMTCWindows? _smtc;
  Future<void> Function()? _onNext;
  Future<void> Function()? _onPrevious;
  Future<List<MediaItem>> Function(
    String parentMediaId,
    int page,
    int pageSize,
  )?
  _onBrowse;
  Future<void> Function(MediaItem item)? _onPlayMediaItem;
  Future<void> Function(String mediaId)? _onPlayFromMediaId;
  Future<void> Function(String query)? _onSearch;
  Future<void> Function(String action)? _onCustomAction;

  /// Android Auto browse-tree provider (4 root nodes, paginated children).
  @override
  void setBrowseCallback(
    Future<List<MediaItem>> Function(
      String parentMediaId,
      int page,
      int pageSize,
    )?
    callback,
  ) {
    _onBrowse = callback;
    _handler?.browseCallback = callback;
  }

  @override
  void setMediaItemCallbacks({
    Future<void> Function(MediaItem item)? onPlayMediaItem,
    Future<void> Function(String mediaId)? onPlayFromMediaId,
    Future<void> Function(String query)? onSearch,
    Future<void> Function(String action)? onCustomAction,
  }) {
    _onPlayMediaItem = onPlayMediaItem;
    _onPlayFromMediaId = onPlayFromMediaId;
    _onSearch = onSearch;
    _onCustomAction = onCustomAction;
    _applyHandlerCallbacks();
  }

  void _applyHandlerCallbacks() {
    final handler = _handler;
    if (handler == null) return;
    handler
      ..browseCallback = _onBrowse
      ..playMediaItemCallback = _onPlayMediaItem
      ..playFromMediaIdCallback = _onPlayFromMediaId
      ..searchCallback = _onSearch
      ..customActionCallback = _onCustomAction;
  }

  @override
  AudioSnapshot get snapshot => _snapshot;

  @override
  Stream<AudioSnapshot> get snapshots => _snapshots.stream;

  @override
  Stream<AudioInterruption> get interruptions => _interruptions.stream;

  @override
  void setSkipCallbacks(
    Future<void> Function()? onNext,
    Future<void> Function()? onPrevious,
  ) {
    _onNext = onNext;
    _onPrevious = onPrevious;
  }

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    _subscriptions.addAll([
      _player.stream.playing.listen(
        (playing) => _emit(_snapshot.copyWith(playing: playing)),
      ),
      _player.stream.buffering.listen(
        (buffering) => _emit(_snapshot.copyWith(buffering: buffering)),
      ),
      _player.stream.completed.listen((completed) {
        if (completed && !_swallowCompleted) {
          _emit(_snapshot.copyWith(completed: true, playing: false));
        }
      }),
      _player.stream.position.listen(_onPosition),
      _player.stream.duration.listen(
        (duration) => _emit(_snapshot.copyWith(duration: duration)),
      ),
      _player.stream.audioParams.listen((params) {
        _emit(
          _snapshot.copyWith(
            detectedFormat: params.format,
            detectedSampleRateHz: params.sampleRate,
          ),
        );
      }),
      _player.stream.error.listen((error) {
        final message = sanitizePlaybackError(error).trim();
        if (message.isNotEmpty) {
          _errorDuringOpen = message;
          _emit(
            _snapshot.copyWith(
              error: message,
              playing: false,
              buffering: false,
            ),
          );
        }
      }),
    ]);

    if (Platform.isAndroid) {
      await _initAndroidAudioService();
    } else if (Platform.isWindows) {
      await _initWindowsSmtc();
    }
    _icyTimer = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => unawaited(_pollIcyMetadata()),
    );
  }

  /// Polls libmpv's live stream metadata (`metadata` map with `icy-title`, then `media-title`)
  /// while playing. The UI layer records new titles into `now_playing_log` for radio items.
  Future<void> _pollIcyMetadata() async {
    if (_icyPollBusy || !_snapshot.playing) return;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    _icyPollBusy = true;
    try {
      var title = extractIcyTitle(await platform.getProperty('metadata'));
      title ??= extractIcyTitle(await platform.getProperty('media-title'));
      final trimmed = title?.trim();
      if (trimmed != null &&
          trimmed.isNotEmpty &&
          trimmed != _snapshot.icyTitle) {
        _emit(_snapshot.copyWith(icyTitle: trimmed));
      }
    } catch (error) {
      debugPrint(
        'OmniMusic: ICY metadata poll skipped: '
        '${sanitizePlaybackError(error.toString())}',
      );
    } finally {
      _icyPollBusy = false;
    }
  }

  Future<void> _initAndroidAudioService() async {
    try {
      await const MethodChannel('dev.thodstein.omnimusic/native')
          .invokeMethod<bool>('requestNotificationPermission');
    } catch (error) {
      // Notification permission is optional for playback; the media session still works.
      debugPrint(
        'OmniMusic: notification permission request skipped: '
        '${sanitizePlaybackError(error.toString())}',
      );
    }
    try {
      final session = await AudioSession.instance;
      _audioSession = session;
      await session.configure(const AudioSessionConfiguration.music());
      _subscriptions.add(
        session.interruptionEventStream.listen((event) {
          final duckHint = event.type == AudioInterruptionType.duck;
          if (!_interruptions.isClosed) {
            _interruptions.add(
              AudioInterruption(begin: event.begin, duckHint: duckHint),
            );
          }
        }),
      );
      _subscriptions.add(
        session.becomingNoisyEventStream.listen((_) {
          if (!_interruptions.isClosed) {
            _interruptions.add(
              const AudioInterruption(begin: true, noisy: true),
            );
          }
        }),
      );
    } catch (error) {
      debugPrint(
        'OmniMusic: audio_session configuration skipped: '
        '${sanitizePlaybackError(error.toString())}',
      );
    }
    try {
      _handler = await AudioService.init(
        builder: () => OmniMusicAudioHandler(this),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'dev.thodstein.omnimusic.playback',
          androidNotificationChannelName: 'OmniMusic playback',
          androidNotificationOngoing: true,
          androidStopForegroundOnPause: true,
          androidNotificationIcon: 'drawable/ic_stat_omni',
        ),
      );
      _applyHandlerCallbacks();
    } catch (error) {
      debugPrint(
        'OmniMusic: audio_service unavailable: '
        '${sanitizePlaybackError(error.toString())}',
      );
      _handler = null;
    }
  }

  Future<void> _initWindowsSmtc() async {
    try {
      await SMTCWindows.initialize();
      final smtc = SMTCWindows(
        status: PlaybackStatus.stopped,
        metadata: const MusicMetadata(title: 'OmniMusic', artist: 'Ready'),
        timeline: const PlaybackTimeline(
          startTimeMs: 0,
          endTimeMs: 0,
          positionMs: 0,
        ),
        config: const SMTCConfig(
          playEnabled: true,
          pauseEnabled: true,
          nextEnabled: true,
          prevEnabled: true,
          stopEnabled: true,
          fastForwardEnabled: false,
          rewindEnabled: false,
        ),
      );
      _smtc = smtc;
      _subscriptions.add(
        smtc.buttonPressStream.listen((button) async {
          switch (button) {
            case PressedButton.play:
              await resume();
            case PressedButton.pause:
              await pause();
            case PressedButton.next:
              await _onNext?.call();
            case PressedButton.previous:
              await _onPrevious?.call();
            case PressedButton.stop:
              await stop();
            default:
              break;
          }
        }),
      );
    } catch (error) {
      debugPrint(
        'OmniMusic: Windows SMTC unavailable: '
        '${sanitizePlaybackError(error.toString())}',
      );
      _smtc = null;
    }
  }

  void _onPosition(Duration position) {
    final ab = _abLoop;
    if (ab != null && ab.endMs > ab.startMs) {
      final endMs = ab.endMs.toInt();
      final startMs = ab.startMs.toInt();
      if (position.inMilliseconds >= endMs) {
        unawaited(_player.seek(Duration(milliseconds: startMs)));
        return;
      }
    }
    final posMs = position.inMilliseconds.toDouble();
    if (_lastSkipEndMs != null && posMs > _lastSkipEndMs! + 1500) {
      _lastSkipEndMs = null;
    }
    if (_lastSkipEndMs == null) {
      for (final range in _skipRanges) {
        final start = range.startMs.toInt();
        final end = range.endMs.toInt();
        if (end > start &&
            position.inMilliseconds >= start &&
            position.inMilliseconds < end) {
          _lastSkipEndMs = end.toDouble();
          unawaited(_player.seek(Duration(milliseconds: end)));
          return;
        }
      }
    }
    final end = _cueEnd;
    if (end != null && position >= end) {
      _swallowCompleted = true;
      unawaited(_player.pause());
      _emit(_snapshot.copyWith(position: end, completed: true, playing: false));
      return;
    }
    _emit(_snapshot.copyWith(position: position));
  }

  void _emit(AudioSnapshot next) {
    _snapshot = next;
    if (!_snapshots.isClosed) {
      _snapshots.add(next);
    }
    _syncPlatformControls(force: false);
  }

  void _syncPlatformControls({required bool force}) {
    final last = _lastServiceSnapshot;
    final changed =
        force ||
        last.playing != _snapshot.playing ||
        last.buffering != _snapshot.buffering ||
        last.completed != _snapshot.completed ||
        last.duration != _snapshot.duration ||
        (_snapshot.position - last.position).abs() >
            const Duration(milliseconds: 900);
    if (!changed) return;
    _lastServiceSnapshot = _snapshot;

    final smtc = _smtc;
    if (smtc != null) {
      try {
        smtc.setPlaybackStatus(
          _snapshot.playing
              ? PlaybackStatus.playing
              : (_snapshot.completed
                    ? PlaybackStatus.stopped
                    : PlaybackStatus.paused),
        );
        smtc.updateTimeline(
          PlaybackTimeline(
            startTimeMs: 0,
            endTimeMs: _snapshot.duration.inMilliseconds,
            positionMs: _snapshot.position.inMilliseconds,
          ),
        );
      } catch (error) {
        debugPrint(
          'OmniMusic: SMTC update failed: '
          '${sanitizePlaybackError(error.toString())}',
        );
      }
    }
  }

  @override
  Future<void> play(PlaybackRequest request) async {
    final generation = ++_playGeneration;
    _errorDuringOpen = null;
    _cueEnd = request.endPosition;
    _skipRanges = request.skipRanges;
    _lastSkipEndMs = null;
    _swallowCompleted = false;
    _startFadeIn();
    _emit(
      AudioSnapshot(
        playing: false,
        buffering: true,
        duration: request.duration ?? Duration.zero,
        position: request.startPosition,
      ),
    );
    // A new request starts with fresh live metadata; stale ICY titles must not leak across tracks.

    final handler = _handler;
    if (handler != null) {
      handler.setMediaItem(request);
    }
    final smtc = _smtc;
    if (smtc != null) {
      try {
        await smtc.updateMetadata(
          MusicMetadata(
            title: request.title,
            artist: request.artists.isEmpty
                ? 'Unknown artist'
                : request.artists.join(', '),
            album: request.album ?? 'OmniMusic',
            albumArtist: request.artists.isEmpty ? null : request.artists.first,
            thumbnail: request.coverUrl,
          ),
        );
      } catch (error) {
        debugPrint(
          'OmniMusic: SMTC metadata update failed: '
          '${sanitizePlaybackError(error.toString())}',
        );
      }
    }

    try {
      try {
        await _audioSession?.setActive(true);
      } catch (error) {
        // Audio focus is best-effort; playback continues if the session cannot be activated.
        debugPrint(
          'OmniMusic: audio focus activation skipped: '
          '${sanitizePlaybackError(error.toString())}',
        );
      }
      final platform = _player.platform;
      final proxyUrl = request.proxyUrl;
      if (proxyUrl != null) {
        if (platform is! NativePlayer) {
          _emit(
            _snapshot.copyWith(
              error: 'VPN proxy is unavailable for the media backend',
              playing: false,
              buffering: false,
            ),
          );
          return;
        }
        if (!proxyUrl.startsWith('http://') &&
            !proxyUrl.startsWith('https://')) {
          _emit(
            _snapshot.copyWith(
              error:
                  'Unsupported media proxy URL (expected http://): $proxyUrl',
              playing: false,
              buffering: false,
            ),
          );
          return;
        }
        try {
          // libmpv expects an HTTP proxy URL; sing-box `mixed` accepts HTTP CONNECT.
          await platform.setProperty('http-proxy', proxyUrl);
        } catch (error) {
          // Never fall back to a direct connection while VPN is expected to route the stream.
          _emit(
            _snapshot.copyWith(
              error: 'Cannot apply VPN proxy to media backend: $error',
              playing: false,
              buffering: false,
            ),
          );
          return;
        }
      } else if (platform is NativePlayer) {
        try {
          await platform.setProperty('http-proxy', '');
        } catch (error) {
          // Optional on older libmpv builds.
          debugPrint(
            'OmniMusic: clearing libmpv http-proxy skipped: '
            '${sanitizePlaybackError(error.toString())}',
          );
        }
      }
      final media = Media(
        request.uri,
        httpHeaders: request.headers.isEmpty ? null : request.headers,
      );
      await _player.open(media, play: true);
      if (generation != _playGeneration) return;
      // A libmpv error may arrive while `open` is still awaited; never clear it.
      if (_errorDuringOpen != null) return;
      if (request.startPosition > Duration.zero) {
        await _player.seek(request.startPosition);
      }
      if (generation != _playGeneration) return;
      if (_errorDuringOpen == null) {
        _emit(_snapshot.copyWith(error: null, clearError: true));
      }
    } catch (error) {
      if (generation != _playGeneration) return;
      final safeError = sanitizePlaybackError(error.toString());
      _errorDuringOpen = safeError;
      _emit(
        _snapshot.copyWith(error: safeError, playing: false, buffering: false),
      );
    }
  }

  @override
  Future<void> updateArtwork(PlaybackRequest request) async {
    _handler?.setMediaItem(request);
  }

  int _microFadeDurationMs() =>
      CrossfadeEnvelope.effectiveMicroFadeMs(_dspConfig?.microFadeMs ?? 0);

  @override
  Future<void> fadeOutForSwitch() async {
    final durationMs = CrossfadeEnvelope.effectiveCrossfadeMs(
      _dspConfig?.crossfadeMs ?? 0,
    );
    if (durationMs <= 0 || !_snapshot.playing) return;
    _cancelCrossfadeTimer();
    final token = _fadeToken;
    final completer = Completer<void>();
    _fadeCompleter = completer;
    final startFactor = _fadeFactor <= 0 ? 1.0 : _fadeFactor.clamp(0.0, 1.0);
    final steps = CrossfadeEnvelope.stepsFor(durationMs);
    var step = 0;
    _fadeFactor = startFactor;
    _fadeTimer = Timer.periodic(
      const Duration(milliseconds: CrossfadeEnvelope.timerStepMs),
      (timer) {
        if (token != _fadeToken) {
          timer.cancel();
          return;
        }
        step++;
        _fadeFactor =
            startFactor *
            CrossfadeEnvelope.stepFactor(
              step: step,
              totalSteps: steps,
              fadeIn: false,
            );
        unawaited(_applyVolume());
        if (step >= steps) {
          timer.cancel();
          _fadeTimer = null;
          _fadeFactor = 0.0;
          if (identical(_fadeCompleter, completer)) _fadeCompleter = null;
          if (!completer.isCompleted) completer.complete();
        }
      },
    );
    await completer.future;
  }

  @override
  Future<void> pause() async {
    final microMs = _microFadeDurationMs();
    if (microMs > 0 && _snapshot.playing) {
      final start = _microFactor <= 0 ? 1.0 : _microFactor;
      final completed = await _runMicroFade(
        from: start,
        to: 0.0,
        durationMs: microMs,
      );
      if (!completed) return;
    }
    await _player.pause();
    if (microMs > 0) {
      _microFactor = 1.0;
      unawaited(_applyVolume());
    }
  }

  @override
  Future<void> resume() async {
    final microMs = _microFadeDurationMs();
    if (microMs > 0) {
      _cancelMicroFadeTimer();
      _microFactor = 0.0;
      await _applyVolume();
      await _player.play();
      unawaited(_runMicroFade(from: 0.0, to: 1.0, durationMs: microMs));
      return;
    }
    await _player.play();
  }

  @override
  Future<void> seek(Duration position) async {
    final microMs = _microFadeDurationMs();
    final wasPlaying = _snapshot.playing;
    if (microMs > 0 && wasPlaying) {
      final start = _microFactor <= 0 ? 1.0 : _microFactor;
      final completed = await _runMicroFade(
        from: start,
        to: 0.0,
        durationMs: microMs,
      );
      if (!completed) return;
    }
    final end = _cueEnd;
    if (end != null && position >= end) {
      _swallowCompleted = true;
      await _player.pause();
      await _player.seek(end);
      if (microMs > 0) {
        _microFactor = 1.0;
        unawaited(_applyVolume());
      }
      _emit(_snapshot.copyWith(position: end, playing: false));
      return;
    }
    await _player.seek(position);
    if (microMs > 0 && wasPlaying) {
      unawaited(_runMicroFade(from: 0.0, to: 1.0, durationMs: microMs));
    }
  }

  @override
  Future<void> stop() async {
    _cueEnd = null;
    _cancelCrossfadeTimer();
    _cancelMicroFadeTimer();
    _fadeFactor = 1.0;
    _microFactor = 1.0;
    await _player.stop();
    try {
      await _audioSession?.setActive(false);
    } catch (error) {
      // Audio focus release is best-effort during stop; playback is already stopped.
      debugPrint(
        'OmniMusic: audio session release failed: '
        '${sanitizePlaybackError(error.toString())}',
      );
    }
    _emit(const AudioSnapshot());
    final smtc = _smtc;
    if (smtc != null) {
      try {
        await smtc.setPlaybackStatus(PlaybackStatus.stopped);
      } catch (error) {
        // SMTC is best-effort; playback state is already stopped.
        debugPrint(
          'OmniMusic: SMTC stop update skipped: '
          '${sanitizePlaybackError(error.toString())}',
        );
      }
    }
  }

  Future<void> _applyVolume() => _player.setVolume(
    _baseVolume * _fadeFactor * _microFactor * _duckFactor * 100.0,
  );

  @override
  Future<void> setVolume(double volume) {
    _baseVolume = volume.clamp(0.0, 1.0);
    return _applyVolume();
  }

  @override
  Future<void> setDuckFactor(double factor) {
    _duckFactor = factor.clamp(0.0, 1.0);
    return _applyVolume();
  }

  void _cancelCrossfadeTimer() {
    _fadeTimer?.cancel();
    _fadeTimer = null;
    final pending = _fadeCompleter;
    _fadeCompleter = null;
    if (pending != null && !pending.isCompleted) pending.complete();
    _fadeToken++;
  }

  void _cancelMicroFadeTimer() {
    _microTimer?.cancel();
    _microTimer = null;
    final pending = _microCompleter;
    _microCompleter = null;
    if (pending != null && !pending.isCompleted) pending.complete(false);
    _microToken++;
  }

  /// Runs a short linear micro-fade from [from] to [to]. Returns true when the fade ran to
  /// completion; false when a newer fade/play/pause superseded it.
  Future<bool> _runMicroFade({
    required double from,
    required double to,
    required int durationMs,
  }) async {
    _microTimer?.cancel();
    _microTimer = null;
    final pending = _microCompleter;
    _microCompleter = null;
    if (pending != null && !pending.isCompleted) pending.complete(false);
    final token = ++_microToken;
    if (durationMs <= 0) {
      _microFactor = to;
      await _applyVolume();
      return true;
    }
    final completer = Completer<bool>();
    _microCompleter = completer;
    final stepMs = durationMs <= CrossfadeEnvelope.maxMicroFadeMs ? 5 : 20;
    final steps = CrossfadeEnvelope.stepsFor(durationMs, stepMs: stepMs);
    var step = 0;
    _microFactor = from;
    unawaited(_applyVolume());
    _microTimer = Timer.periodic(Duration(milliseconds: stepMs), (timer) {
      if (token != _microToken) {
        timer.cancel();
        return;
      }
      step++;
      final t = (step / steps).clamp(0.0, 1.0);
      _microFactor = from + (to - from) * t;
      unawaited(_applyVolume());
      if (step >= steps) {
        timer.cancel();
        _microTimer = null;
        _microFactor = to;
        unawaited(_applyVolume());
        if (identical(_microCompleter, completer)) _microCompleter = null;
        if (!completer.isCompleted) completer.complete(true);
      }
    });
    return completer.future;
  }

  void _startFadeIn() {
    _cancelCrossfadeTimer();
    _cancelMicroFadeTimer();
    _fadeFactor = 1.0;
    _microFactor = 1.0;
    final crossfadeMs = CrossfadeEnvelope.effectiveCrossfadeMs(
      _dspConfig?.crossfadeMs ?? 0,
    );
    if (crossfadeMs > 0) {
      _fadeFactor = 0.0;
      unawaited(_applyVolume());
      final token = _fadeToken;
      final steps = CrossfadeEnvelope.stepsFor(crossfadeMs);
      var step = 0;
      _fadeTimer = Timer.periodic(
        const Duration(milliseconds: CrossfadeEnvelope.timerStepMs),
        (timer) {
          if (token != _fadeToken) {
            timer.cancel();
            return;
          }
          step++;
          _fadeFactor = CrossfadeEnvelope.stepFactor(
            step: step,
            totalSteps: steps,
            fadeIn: true,
          );
          unawaited(_applyVolume());
          if (step >= steps) {
            timer.cancel();
            _fadeTimer = null;
            _fadeFactor = 1.0;
            unawaited(_applyVolume());
          }
        },
      );
      return;
    }
    final microMs = _microFadeDurationMs();
    if (microMs > 0) {
      unawaited(_runMicroFade(from: 0.0, to: 1.0, durationMs: microMs));
      return;
    }
    unawaited(_applyVolume());
  }

  @override
  Future<void> applyDsp({
    required rust.DspConfig config,
    required String filter,
    required List<String> properties,
  }) async {
    _dspConfig = config;
    _abLoop = config.abLoop;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    if (filter.isEmpty) {
      await platform.setProperty('af', '');
    } else {
      await platform.setProperty('af', filter);
    }
    for (final entry in properties) {
      final idx = entry.indexOf('=');
      if (idx <= 0) continue;
      final key = entry.substring(0, idx);
      final value = entry.substring(idx + 1);
      if (key == 'af') continue;
      await platform.setProperty(key, value);
    }
    final device = config.outputDeviceId;
    if (device != null && device.isNotEmpty) {
      await platform.setProperty('audio-device', device);
    }
  }

  Future<void> seekRelative(Duration delta) async {
    final target = _snapshot.position + delta;
    final clamped = target < Duration.zero
        ? Duration.zero
        : (target > _snapshot.duration ? _snapshot.duration : target);
    await seek(clamped);
  }

  Future<void> skipNext() async {
    await _onNext?.call();
  }

  Future<void> skipPrevious() async {
    await _onPrevious?.call();
  }

  @override
  Future<void> dispose() async {
    _cancelCrossfadeTimer();
    _cancelMicroFadeTimer();
    _icyTimer?.cancel();
    _icyTimer = null;
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    try {
      await _player.dispose();
    } catch (error) {
      // Player may already be disposed during hot restart.
      debugPrint(
        'OmniMusic: player dispose skipped: '
        '${sanitizePlaybackError(error.toString())}',
      );
    }
    _handler?.disposeHandler();
    final smtc = _smtc;
    _smtc = null;
    if (smtc != null) {
      try {
        await smtc.dispose();
      } catch (error) {
        // SMTC plugin may already be gone during shutdown.
        debugPrint(
          'OmniMusic: SMTC dispose skipped: '
          '${sanitizePlaybackError(error.toString())}',
        );
      }
    }
    try {
      await _audioSession?.setActive(false);
    } catch (error) {
      // Audio focus release on shutdown is best-effort.
      debugPrint(
        'OmniMusic: audio session shutdown failed: '
        '${sanitizePlaybackError(error.toString())}',
      );
    }
    await _snapshots.close();
    await _interruptions.close();
  }
}

/// Android MediaSession / foreground-service handler (GMS-free, AndroidX Media3-backed by audio_service).
class OmniMusicAudioHandler extends BaseAudioHandler with SeekHandler {
  OmniMusicAudioHandler(this._engine) {
    _subscriptions.add(
      _engine.snapshots.listen((snapshot) {
        syncState(
          playing: snapshot.playing,
          buffering: snapshot.buffering,
          position: snapshot.position,
          duration: snapshot.duration,
        );
      }),
    );
  }

  final MediaKitAudioEngine _engine;
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  Future<List<MediaItem>> Function(
    String parentMediaId,
    int page,
    int pageSize,
  )?
  browseCallback;
  Future<void> Function(MediaItem item)? playMediaItemCallback;
  Future<void> Function(String mediaId)? playFromMediaIdCallback;
  Future<void> Function(String query)? searchCallback;
  Future<void> Function(String action)? customActionCallback;

  void setMediaItem(PlaybackRequest request) {
    final art = request.coverUrl == null
        ? null
        : Uri.tryParse(request.coverUrl!);
    // Use an opaque MediaItem id/extras: never expose stream URLs or filesystem paths through
    // the exported MediaBrowserService / Android Auto client.
    mediaItem.add(
      MediaItem(
        id: 'omni:now:${request.title.hashCode}',
        title: request.title,
        artist: request.artists.isEmpty
            ? 'Unknown artist'
            : request.artists.join(', '),
        album: request.album ?? '',
        artUri: art != null && (art.scheme == 'content' || art.scheme == 'file')
            ? art
            : null,
        duration: request.duration,
        extras: {'sourceId': request.sourceId},
      ),
    );
  }

  void syncState({
    required bool playing,
    required bool buffering,
    required Duration position,
    required Duration duration,
  }) {
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
          MediaControl.custom(
            androidIcon: 'drawable/ic_omni_like',
            label: 'Like',
            name: 'omni.like',
          ),
          MediaControl.custom(
            androidIcon: 'drawable/ic_omni_dislike',
            label: 'Dislike',
            name: 'omni.dislike',
          ),
          MediaControl.custom(
            androidIcon: 'drawable/ic_omni_wave',
            label: 'Wave',
            name: 'omni.wave',
          ),
          MediaControl.custom(
            androidIcon: 'drawable/ic_omni_rewind15',
            label: '-15s',
            name: 'omni.rewind15',
          ),
          MediaControl.custom(
            androidIcon: 'drawable/ic_omni_forward30',
            label: '+30s',
            name: 'omni.forward30',
          ),
          MediaControl.custom(
            androidIcon: 'drawable/ic_omni_replace',
            label: 'Smart Replace',
            name: 'omni.smart_replace',
          ),
        ],
        systemActions: const {MediaAction.seek},
        androidCompactActionIndices: const [0, 1, 2],
        processingState: buffering
            ? AudioProcessingState.buffering
            : (duration > Duration.zero
                  ? AudioProcessingState.ready
                  : AudioProcessingState.idle),
        playing: playing,
        updatePosition: position,
        speed: 1.0,
      ),
    );
  }

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async {
    final page = (options?['page'] as num?)?.toInt() ?? 0;
    final pageSize = (options?['pageSize'] as num?)?.toInt() ?? 50;
    final callback = browseCallback;
    if (callback != null) {
      return callback(parentMediaId, page, pageSize.clamp(1, 50));
    }
    return const [];
  }

  @override
  Future<void> playMediaItem(MediaItem mediaItem) async {
    await playMediaItemCallback?.call(mediaItem);
  }

  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async {
    await playFromMediaIdCallback?.call(mediaId);
  }

  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    await searchCallback?.call(query);
  }

  @override
  Future<dynamic> customAction(
    String name, [
    Map<String, dynamic>? extras,
  ]) async {
    await customActionCallback?.call(name);
    return null;
  }

  @override
  Future<void> play() => _engine.resume();

  @override
  Future<void> pause() => _engine.pause();

  @override
  Future<void> seek(Duration position) => _engine.seek(position);

  @override
  Future<void> stop() async {
    await _engine.stop();
    await super.stop();
  }

  @override
  Future<void> skipToNext() => _engine.skipNext();

  @override
  Future<void> skipToPrevious() => _engine.skipPrevious();

  void disposeHandler() {
    for (final sub in _subscriptions) {
      unawaited(sub.cancel());
    }
    _subscriptions.clear();
  }
}
