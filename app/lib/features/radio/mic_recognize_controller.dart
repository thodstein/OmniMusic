import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/public_keys.dart';
import '../../core/secret_store.dart';
import '../../src/rust/api.dart' as rust;
import '../player/player_controller.dart';
import '../vpn/vpn_controller.dart';
import 'mic_recognize_recorder.dart';

/// Resolves a Chromaprint fingerprint through AcoustID using the shared key precedence:
/// secure storage (`acoustid.key`) > app settings > bundled public application key.
class AcoustIdRecognizer {
  AcoustIdRecognizer(this._ref);

  final Ref _ref;

  Future<Map<String, dynamic>?> lookup({
    required String fingerprint,
    required int durationS,
  }) async {
    final cleanFp = fingerprint.trim();
    if (cleanFp.isEmpty) return null;
    final bridge = _ref.read(coreBridgeProvider);
    final secrets = _ref.read(secretStoreProvider);
    var key = (await secrets.read('acoustid.key'))?.trim() ?? '';
    if (key.isEmpty) {
      key = _ref.read(appSettingsProvider).acoustidKey.trim();
    }
    if (key.isEmpty) {
      key = PublicKeys.acoustidApplicationKey;
    }
    final userKey = (await secrets.read('acoustid.user_key'))?.trim() ?? '';
    final vpn = _ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    final mode = proxyPort == null
        ? rust.VpnMode.directOnly
        : rust.VpnMode.auto;
    final raw = await bridge.acoustidLookupJsonWithUserKey(
      fingerprint: cleanFp,
      durationS: durationS < 1 ? 1 : durationS,
      clientKey: key,
      userKey: userKey,
      mode: mode,
      socksPort: proxyPort,
    );
    final matches = (jsonDecode(raw) as List)
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
    if (matches.isEmpty) return null;
    final best = Map<String, dynamic>.from(matches.first);
    final artists = (best['artists'] as List? ?? const [])
        .map((a) => a.toString())
        .join(', ');
    best['artist_text'] = artists;
    return best;
  }
}

final acoustidRecognizerProvider = Provider<AcoustIdRecognizer>(
  (ref) => AcoustIdRecognizer(ref),
);

final micRecorderProvider = Provider<MicRecorder>((ref) => DeviceMicRecorder());

/// Recording window before auto-stop; overridable in widget tests.
final micRecognizeMaxSecondsProvider = Provider<int>((ref) => 10);

enum MicRecognizePhase { idle, recording, processing, matched, error }

class MicRecognizeState {
  const MicRecognizeState({
    this.phase = MicRecognizePhase.idle,
    this.elapsedMs = 0,
    this.maxSeconds = 10,
    this.amplitudeDb,
    this.level = 0,
    this.result,
    this.error,
    this.playBusy = false,
  });

  final MicRecognizePhase phase;
  final int elapsedMs;
  final int maxSeconds;
  final double? amplitudeDb;
  final double level;
  final Map<String, dynamic>? result;
  final String? error;
  final bool playBusy;

  double get elapsedSeconds => elapsedMs / 1000.0;

  double get remainingSeconds => ((maxSeconds * 1000 - elapsedMs) / 1000.0)
      .clamp(0.0, maxSeconds.toDouble());

  String get resultTitle => (result?['title'] ?? '').toString().trim();

  String get resultArtists {
    final text = (result?['artist_text'] ?? '').toString().trim();
    if (text.isNotEmpty) return text;
    final artists = result?['artists'];
    if (artists is List) {
      return artists
          .map((a) => a.toString().trim())
          .where((a) => a.isNotEmpty)
          .join(', ');
    }
    return artists?.toString() ?? '';
  }

  String get resultAlbum {
    final map = result;
    if (map == null) return '';
    return (map['album'] ?? map['release'] ?? '').toString().trim();
  }

  String get resultScoreText {
    final score = result?['score'];
    if (score is num) {
      if (score == score.roundToDouble()) return score.toStringAsFixed(0);
      return score.toStringAsFixed(2);
    }
    return score?.toString() ?? '';
  }

  MicRecognizeState copyWith({
    MicRecognizePhase? phase,
    int? elapsedMs,
    int? maxSeconds,
    double? amplitudeDb,
    bool clearAmplitude = false,
    double? level,
    Map<String, dynamic>? result,
    bool clearResult = false,
    String? error,
    bool clearError = false,
    bool? playBusy,
  }) => MicRecognizeState(
    phase: phase ?? this.phase,
    elapsedMs: elapsedMs ?? this.elapsedMs,
    maxSeconds: maxSeconds ?? this.maxSeconds,
    amplitudeDb: clearAmplitude ? null : (amplitudeDb ?? this.amplitudeDb),
    level: level ?? this.level,
    result: clearResult ? null : (result ?? this.result),
    error: clearError ? null : (error ?? this.error),
    playBusy: playBusy ?? this.playBusy,
  );
}

class MicRecognizeController extends Notifier<MicRecognizeState> {
  static const int tickMs = 100;
  static const int sampleRate = DeviceMicRecorder.sampleRate;
  static const int bytesPerSample = DeviceMicRecorder.bytesPerSample;

  /// One second of mono 16-bit PCM at [sampleRate]; shorter recordings are rejected.
  static const int minPcmBytes = sampleRate * bytesPerSample;

  late MicRecorder _recorder;
  late CoreBridge _bridge;
  late AcoustIdRecognizer _recognizer;
  Timer? _timer;
  int _elapsedMs = 0;
  int _maxSeconds = 10;
  int _operation = 0;
  bool _sampling = false;
  bool _stopping = false;

  @override
  MicRecognizeState build() {
    _recorder = ref.read(micRecorderProvider);
    _bridge = ref.read(coreBridgeProvider);
    _recognizer = ref.read(acoustidRecognizerProvider);
    _maxSeconds = ref.read(micRecognizeMaxSecondsProvider).clamp(1, 60);
    ref.onDispose(() {
      _timer?.cancel();
      _timer = null;
      _operation++;
      unawaited(_disposeRecorder(_recorder));
    });
    return MicRecognizeState(maxSeconds: _maxSeconds);
  }

  Future<void> _disposeRecorder(MicRecorder recorder) async {
    try {
      await recorder.dispose();
    } catch (_) {
      // Recorder teardown is best-effort on provider disposal.
    }
  }

  /// Starts microphone capture; never throws, failures land in [MicRecognizeState.error].
  Future<void> start() async {
    if (state.phase == MicRecognizePhase.recording ||
        state.phase == MicRecognizePhase.processing) {
      return;
    }
    final op = ++_operation;
    _timer?.cancel();
    _timer = null;
    _elapsedMs = 0;
    _stopping = false;
    _sampling = false;
    state = state.copyWith(
      phase: MicRecognizePhase.recording,
      elapsedMs: 0,
      maxSeconds: _maxSeconds,
      clearAmplitude: true,
      level: 0,
      clearResult: true,
      clearError: true,
      playBusy: false,
    );
    try {
      final allowed = await _recorder.hasPermission();
      if (!ref.mounted || op != _operation) return;
      if (!allowed) {
        _fail(
          'Нет доступа к микрофону. Разрешите запись звука в настройках устройства.',
        );
        return;
      }
      await _recorder.start();
      if (!ref.mounted || op != _operation) {
        // Cancelled while the recorder was starting: tear down the session.
        try {
          await _recorder.cancel();
        } catch (_) {
          // Best-effort cleanup of a superseded start.
        }
        return;
      }
      _startTimer();
    } catch (error) {
      if (!ref.mounted || op != _operation) return;
      _fail(_friendlyError(error, 'Не удалось начать запись с микрофона'));
    }
  }

  /// Stops capture, fingerprints the PCM with built-in Chromaprint and looks it up on AcoustID.
  Future<void> stopAndRecognize() async {
    if (state.phase != MicRecognizePhase.recording || _stopping) return;
    _stopping = true;
    _timer?.cancel();
    _timer = null;
    final op = ++_operation;
    state = state.copyWith(
      phase: MicRecognizePhase.processing,
      elapsedMs: _elapsedMs,
      clearError: true,
      level: 0,
    );
    try {
      Uint8List pcm;
      try {
        pcm = await _recorder.stop();
      } catch (error) {
        if (ref.mounted && op == _operation) {
          _fail(
            _friendlyError(error, 'Не удалось остановить запись с микрофона'),
          );
        }
        return;
      }
      if (!ref.mounted || op != _operation) return;
      if (pcm.isEmpty || pcm.length < minPcmBytes) {
        final minSeconds = minPcmBytes ~/ (sampleRate * bytesPerSample);
        _fail(
          'Запись слишком короткая для распознавания — нужно не менее $minSeconds с музыки.',
        );
        return;
      }
      if (pcm.length.isOdd) {
        _fail('Запись повреждена: некорректный размер PCM (16 бит).');
        return;
      }
      final computedDurationS = (pcm.length ~/ (sampleRate * bytesPerSample))
          .clamp(1, 3600);
      String fpRaw;
      try {
        fpRaw = await _bridge.micFingerprintPcmJson(
          pcmLeBytes: pcm,
          sampleRate: sampleRate,
        );
      } catch (error) {
        if (ref.mounted && op == _operation) {
          _fail('Chromaprint: $error');
        }
        return;
      }
      if (!ref.mounted || op != _operation) return;
      Map<String, dynamic> fpMap;
      try {
        fpMap = (jsonDecode(fpRaw) as Map).cast<String, dynamic>();
      } catch (error) {
        _fail('Chromaprint: некорректный ответ ($error)');
        return;
      }
      final fingerprint = (fpMap['fingerprint'] ?? '').toString().trim();
      if (fingerprint.isEmpty) {
        _fail('Chromaprint: не удалось вычислить фингерпринт записи');
        return;
      }
      final durationS =
          ((fpMap['duration_s'] as num?)?.round() ?? computedDurationS).clamp(
            1,
            3600,
          );
      Map<String, dynamic>? match;
      try {
        match = await _recognizer.lookup(
          fingerprint: fingerprint,
          durationS: durationS,
        );
      } catch (error) {
        if (ref.mounted && op == _operation) {
          _fail('AcoustID: ${_friendlyError(error, 'ошибка запроса')}');
        }
        return;
      }
      if (!ref.mounted || op != _operation) return;
      if (match == null) {
        _fail(
          'AcoustID: совпадений не найдено. Попробуйте записать громче и ближе.',
        );
        return;
      }
      final artists = (match['artist_text'] ?? '').toString();
      state = state.copyWith(
        phase: MicRecognizePhase.matched,
        result: {...match, 'artist_text': artists},
        clearError: true,
        clearAmplitude: true,
        level: 0,
      );
    } catch (error) {
      if (ref.mounted && op == _operation) {
        _fail('Распознавание: ${_friendlyError(error, 'сбой')}');
      }
    } finally {
      _stopping = false;
    }
  }

  /// Cancels recording/processing and resets the card to idle.
  Future<void> cancel() async {
    final wasActive =
        state.phase == MicRecognizePhase.recording ||
        state.phase == MicRecognizePhase.processing;
    _operation++;
    _timer?.cancel();
    _timer = null;
    _stopping = false;
    _sampling = false;
    _elapsedMs = 0;
    if (wasActive) {
      try {
        await _recorder.cancel();
      } catch (_) {
        // Cancelling the recorder is best-effort; UI still resets.
      }
    }
    if (!ref.mounted) return;
    state = MicRecognizeState(maxSeconds: _maxSeconds);
  }

  /// Aborts an in-flight capture or recognition when the radio tools screen closes.
  ///
  /// The provider is shared across screens, so [Ref.onDispose] never runs when the
  /// card leaves the tree. Unlike [cancel], this never touches [state] once the
  /// provider is disposed, which makes it safe to fire from a widget `dispose()`.
  Future<void> abortOnDispose() async {
    if (!ref.mounted) return;
    final phase = state.phase;
    if (phase != MicRecognizePhase.recording &&
        phase != MicRecognizePhase.processing) {
      return;
    }
    _operation++;
    _timer?.cancel();
    _timer = null;
    _stopping = false;
    _sampling = false;
    _elapsedMs = 0;
    try {
      await _recorder.cancel();
    } catch (_) {
      // Recorder teardown is best-effort once the card leaves the tree.
    }
    if (!ref.mounted) return;
    state = MicRecognizeState(maxSeconds: _maxSeconds);
  }

  /// Finds the recognized track in the catalogs and starts playback.
  Future<void> playMatched() async {
    final result = state.result;
    if (result == null || state.playBusy) return;
    final title = (result['title'] ?? '').toString().trim();
    if (title.isEmpty) {
      state = state.copyWith(
        error: 'Нет названия распознанного трека для поиска',
      );
      return;
    }
    final rawArtists = result['artist_text'] ?? result['artists'];
    final artists = rawArtists is List
        ? rawArtists
              .map((a) => a.toString().trim())
              .where((a) => a.isNotEmpty)
              .toList()
        : rawArtists
              .toString()
              .split(',')
              .map((a) => a.trim())
              .where((a) => a.isNotEmpty)
              .toList();
    final query = artists.isEmpty ? title : '$title ${artists.first}';
    state = state.copyWith(playBusy: true, clearError: true);
    try {
      final vpn = ref.read(vpnControllerProvider);
      final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
      final mode = proxyPort == null
          ? rust.VpnMode.directOnly
          : rust.VpnMode.auto;
      var results = (await _bridge.catalogSearch(
        query: query,
        limit: 5,
        mode: mode,
        socksPort: proxyPort,
        includeYtm: true,
      )).tracks;
      if (results.isEmpty) {
        results = await _bridge.ytmSearch(
          query: query,
          limit: 5,
          mode: mode,
          socksPort: proxyPort,
        );
      }
      if (!ref.mounted) return;
      if (results.isEmpty) {
        state = state.copyWith(
          playBusy: false,
          error: 'Трек «$title» не найден в каталогах',
        );
        return;
      }
      final track = results.first;
      final item = (track.localPath != null && track.localPath!.isNotEmpty)
          ? PlayerQueueItem.fromLocalTrack(track, context: 'mic')
          : PlayerQueueItem.fromCatalogTrack(track, context: 'mic');
      await ref.read(playerControllerProvider.notifier).playItem(item);
      if (!ref.mounted) return;
      state = state.copyWith(playBusy: false, clearError: true);
    } catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(
        playBusy: false,
        error: 'Воспроизведение: ${_friendlyError(error, 'ошибка')}',
      );
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(
      const Duration(milliseconds: tickMs),
      (_) => _onTick(),
    );
  }

  void _onTick() {
    if (!ref.mounted) {
      _timer?.cancel();
      return;
    }
    if (state.phase != MicRecognizePhase.recording) return;
    _elapsedMs += tickMs;
    final maxMs = _maxSeconds * 1000;
    final clamped = _elapsedMs > maxMs ? maxMs : _elapsedMs;
    _elapsedMs = clamped;
    state = state.copyWith(elapsedMs: clamped);
    unawaited(_sampleAmplitude());
    if (clamped >= maxMs && !_stopping) {
      unawaited(stopAndRecognize());
    }
  }

  Future<void> _sampleAmplitude() async {
    if (_sampling) return;
    _sampling = true;
    try {
      final amp = await _recorder.amplitude();
      if (!ref.mounted || state.phase != MicRecognizePhase.recording) return;
      if (amp == null || amp.isNaN || amp.isInfinite) {
        state = state.copyWith(clearAmplitude: true, level: 0);
        return;
      }
      final normalized = ((amp + 60.0) / 60.0).clamp(0.0, 1.0).toDouble();
      state = state.copyWith(amplitudeDb: amp, level: normalized);
    } catch (_) {
      // Input metering is optional on platforms without level support.
    } finally {
      _sampling = false;
    }
  }

  void _fail(String message) {
    _timer?.cancel();
    _timer = null;
    _stopping = false;
    state = state.copyWith(
      phase: MicRecognizePhase.error,
      error: message,
      clearResult: true,
      clearAmplitude: true,
      level: 0,
      playBusy: false,
    );
  }

  String _friendlyError(Object error, String fallback) {
    if (error is MicRecorderException) return error.message;
    final text = error.toString();
    final lower = text.toLowerCase();
    if (lower.contains('permission') ||
        lower.contains('denied') ||
        lower.contains('not allowed')) {
      return 'Нет доступа к микрофону. Разрешите запись звука в настройках устройства.';
    }
    if (lower.contains('no microphone') ||
        lower.contains('not found') ||
        lower.contains('unavailable')) {
      return 'Микрофон недоступен: проверьте подключение устройства.';
    }
    return '$fallback: $text';
  }
}

final micRecognizeControllerProvider =
    NotifierProvider<MicRecognizeController, MicRecognizeState>(
      MicRecognizeController.new,
    );
