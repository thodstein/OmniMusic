import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:smtc_windows/smtc_windows.dart';

import '../src/rust/api.dart' as rust;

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
  });

  final bool playing;
  final bool buffering;
  final bool completed;
  final Duration position;
  final Duration duration;
  final String? error;
  final String? detectedFormat;
  final int? detectedSampleRateHz;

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
    );
  }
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
}

/// Playback backend boundary. Production uses [MediaKitAudioEngine]; widget tests can inject a fake.
abstract class AudioEngine {
  AudioSnapshot get snapshot;
  Stream<AudioSnapshot> get snapshots;

  Future<void> initialize();
  Future<void> play(PlaybackRequest request);
  Future<void> pause();
  Future<void> resume();
  Future<void> seek(Duration position);
  Future<void> stop();
  Future<void> setVolume(double volume);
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

  Future<void> dispose();
}

/// media_kit (libmpv) playback engine with Android MediaSession (`audio_service`) and
/// Windows System Media Transport Controls (`smtc_windows`).
class MediaKitAudioEngine implements AudioEngine {
  MediaKitAudioEngine() : _player = Player();

  final Player _player;
  final StreamController<AudioSnapshot> _snapshots =
      StreamController<AudioSnapshot>.broadcast();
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
  Timer? _fadeTimer;
  bool _initialized = false;
  bool _swallowCompleted = false;
  int _playGeneration = 0;
  OmniMusicAudioHandler? _handler;
  SMTCWindows? _smtc;
  Future<void> Function()? _onNext;
  Future<void> Function()? _onPrevious;

  @override
  AudioSnapshot get snapshot => _snapshot;

  @override
  Stream<AudioSnapshot> get snapshots => _snapshots.stream;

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
        if (error.trim().isNotEmpty) {
          _emit(
            _snapshot.copyWith(error: error, playing: false, buffering: false),
          );
        }
      }),
    ]);

    if (Platform.isAndroid) {
      await _initAndroidAudioService();
    } else if (Platform.isWindows) {
      await _initWindowsSmtc();
    }
  }

  Future<void> _initAndroidAudioService() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
    } catch (error) {
      debugPrint('OmniMusic: audio_session configuration skipped: $error');
    }
    try {
      _handler = await AudioService.init(
        builder: () => OmniMusicAudioHandler(this),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'dev.thodstein.omnimusic.playback',
          androidNotificationChannelName: 'OmniMusic playback',
          androidNotificationOngoing: true,
          androidStopForegroundOnPause: true,
          androidNotificationIcon: 'mipmap/ic_launcher',
        ),
      );
    } catch (error) {
      debugPrint('OmniMusic: audio_service unavailable: $error');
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
      debugPrint('OmniMusic: Windows SMTC unavailable: $error');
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
        debugPrint('OmniMusic: SMTC update failed: $error');
      }
    }
  }

  @override
  Future<void> play(PlaybackRequest request) async {
    final generation = ++_playGeneration;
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
        debugPrint('OmniMusic: SMTC metadata update failed: $error');
      }
    }

    try {
      final media = Media(
        request.uri,
        httpHeaders: request.headers.isEmpty ? null : request.headers,
      );
      await _player.open(media, play: true);
      if (generation != _playGeneration) return;
      if (request.startPosition > Duration.zero) {
        await _player.seek(request.startPosition);
      }
      _emit(_snapshot.copyWith(error: null, clearError: true));
    } catch (error) {
      _emit(
        _snapshot.copyWith(
          error: error.toString(),
          playing: false,
          buffering: false,
        ),
      );
    }
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> resume() => _player.play();

  @override
  Future<void> seek(Duration position) async {
    final end = _cueEnd;
    if (end != null && position >= end) {
      _swallowCompleted = true;
      await _player.pause();
      await _player.seek(end);
      _emit(_snapshot.copyWith(position: end, playing: false));
      return;
    }
    await _player.seek(position);
  }

  @override
  Future<void> stop() async {
    _cueEnd = null;
    await _player.stop();
    _emit(const AudioSnapshot());
    final smtc = _smtc;
    if (smtc != null) {
      try {
        await smtc.setPlaybackStatus(PlaybackStatus.stopped);
      } catch (_) {
        // SMTC is best-effort; playback state is already stopped.
      }
    }
  }

  @override
  Future<void> setVolume(double volume) {
    _baseVolume = volume.clamp(0.0, 1.0);
    return _player.setVolume(_baseVolume * _fadeFactor * 100.0);
  }

  void _startFadeIn() {
    _fadeTimer?.cancel();
    final ms = _dspConfig?.crossfadeMs ?? 0;
    if (ms <= 0) {
      _fadeFactor = 1.0;
      unawaited(_player.setVolume(_baseVolume * 100.0));
      return;
    }
    _fadeFactor = 0.0;
    const stepMs = 40;
    final steps = (ms / stepMs).ceil().clamp(1, 400);
    var step = 0;
    _fadeTimer = Timer.periodic(const Duration(milliseconds: stepMs), (timer) {
      step++;
      _fadeFactor = (step / steps).clamp(0.0, 1.0);
      unawaited(_player.setVolume(_baseVolume * _fadeFactor * 100.0));
      if (step >= steps) {
        timer.cancel();
        _fadeFactor = 1.0;
      }
    });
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
    _fadeTimer?.cancel();
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    try {
      await _player.dispose();
    } catch (_) {
      // Player may already be disposed during hot restart.
    }
    _handler?.disposeHandler();
    final smtc = _smtc;
    _smtc = null;
    if (smtc != null) {
      try {
        await smtc.dispose();
      } catch (_) {
        // SMTC plugin may already be gone during shutdown.
      }
    }
    await _snapshots.close();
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

  void setMediaItem(PlaybackRequest request) {
    mediaItem.add(
      MediaItem(
        id: request.uri,
        title: request.title,
        artist: request.artists.isEmpty
            ? 'Unknown artist'
            : request.artists.join(', '),
        album: request.album ?? '',
        artUri: request.coverUrl == null
            ? null
            : Uri.tryParse(request.coverUrl!),
        duration: request.duration,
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
