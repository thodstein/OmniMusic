import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// User-facing recorder failure; [message] is already localized for the radio tools UI.
class MicRecorderException implements Exception {
  const MicRecorderException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Testable microphone recorder boundary used by the microphone recognition controller.
abstract class MicRecorder {
  /// Checks and, when needed, requests microphone access.
  Future<bool> hasPermission();

  /// Starts capturing mono 16-bit PCM at [DeviceMicRecorder.sampleRate] Hz.
  Future<void> start();

  /// Stops capture and returns the raw little-endian PCM bytes (temp file removed).
  Future<Uint8List> stop();

  /// Aborts capture without returning audio and removes the temp file.
  Future<void> cancel();

  /// Releases native recorder resources.
  Future<void> dispose();

  /// Current input level in dBFS, or `null` when the platform cannot meter input.
  Future<double?> amplitude();
}

/// Production recorder backed by the `record` package (`AudioEncoder.pcm16bits`).
///
/// The platform [AudioRecorder] is created lazily so building the radio tools UI never
/// touches native audio plugins until the user actually starts recording.
class DeviceMicRecorder implements MicRecorder {
  DeviceMicRecorder({
    AudioRecorder? recorder,
    Future<Directory> Function()? tempDirProvider,
  }) : _injected = recorder,
       _tempDirProvider = tempDirProvider ?? getTemporaryDirectory;

  /// Sample rate shared with the core fingerprinting bridge.
  static const int sampleRate = 44100;

  /// Mono 16-bit PCM.
  static const int bytesPerSample = 2;

  static const RecordConfig _config = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: sampleRate,
    numChannels: 1,
    autoGain: true,
    echoCancel: false,
    noiseSuppress: false,
  );

  final AudioRecorder? _injected;
  final Future<Directory> Function() _tempDirProvider;
  AudioRecorder? _active;
  String? _path;
  bool _started = false;

  AudioRecorder get _recorder => _active ??= _injected ?? AudioRecorder();

  @override
  Future<bool> hasPermission() async {
    try {
      return await _recorder.hasPermission();
    } catch (error) {
      throw MicRecorderException(_permissionMessage(error));
    }
  }

  @override
  Future<void> start() async {
    try {
      final dir = await _tempDirProvider();
      final path = p.join(
        dir.path,
        'mic_recognize_${DateTime.now().millisecondsSinceEpoch}.pcm',
      );
      await _recorder.start(_config, path: path);
      _path = path;
      _started = true;
    } catch (error) {
      _path = null;
      _started = false;
      throw MicRecorderException(
        'Не удалось начать запись с микрофона: ${_describe(error)}',
      );
    }
  }

  @override
  Future<Uint8List> stop() async {
    final started = _started;
    _started = false;
    final expected = _path;
    _path = null;
    String? outPath;
    try {
      if (started) {
        outPath = await _recorder.stop();
      }
      final path = (outPath == null || outPath.isEmpty) ? expected : outPath;
      if (path == null || path.isEmpty) {
        throw const MicRecorderException('Микрофон не вернул файл записи');
      }
      final file = File(path);
      if (!await file.exists()) {
        throw const MicRecorderException('Файл записи с микрофона не найден');
      }
      return await file.readAsBytes();
    } on MicRecorderException {
      rethrow;
    } catch (error) {
      throw MicRecorderException(
        'Не удалось остановить запись с микрофона: ${_describe(error)}',
      );
    } finally {
      await _deleteTempFiles([expected, outPath]);
    }
  }

  @override
  Future<void> cancel() async {
    final wasStarted = _started;
    final expected = _path;
    _started = false;
    _path = null;
    try {
      if (wasStarted) await _recorder.cancel();
    } catch (_) {
      // Cancellation is best-effort; the temp file is still cleaned below.
    } finally {
      await _deleteTempFiles([expected]);
    }
  }

  @override
  Future<void> dispose() async {
    final wasStarted = _started;
    final expected = _path;
    final recorder = _active;
    _started = false;
    _path = null;
    _active = null;
    try {
      if (wasStarted && recorder != null) await recorder.cancel();
    } catch (_) {
      // Ignore cancel errors during teardown.
    }
    try {
      if (recorder != null) await recorder.dispose();
    } catch (_) {
      // Ignore platform dispose errors during teardown.
    }
    await _deleteTempFiles([expected]);
  }

  @override
  Future<double?> amplitude() async {
    if (!_started) return null;
    try {
      final level = await _recorder.getAmplitude();
      final current = level.current;
      if (current.isNaN || current.isInfinite) return null;
      return current.clamp(-60.0, 0.0).toDouble();
    } catch (_) {
      // Not all platforms expose input metering; the UI tolerates a missing level.
      return null;
    }
  }

  Future<void> _deleteTempFiles(List<String?> paths) async {
    for (final path in paths) {
      if (path == null || path.isEmpty) continue;
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {
        // Temp cleanup is best-effort.
      }
    }
  }

  String _permissionMessage(Object error) {
    final text = error.toString();
    final lower = text.toLowerCase();
    if (lower.contains('denied') ||
        lower.contains('permission') ||
        lower.contains('not allowed') ||
        lower.contains('access')) {
      return 'Нет доступа к микрофону. Разрешите запись звука в настройках устройства.';
    }
    return 'Не удалось проверить доступ к микрофону: $text';
  }

  String _describe(Object error) {
    final text = error.toString();
    final lower = text.toLowerCase();
    if (lower.contains('permission') || lower.contains('denied')) {
      return 'нет разрешения на запись звука';
    }
    if (lower.contains('no microphone') ||
        lower.contains('not found') ||
        lower.contains('unavailable') ||
        lower.contains('device')) {
      return 'микрофон недоступен: $text';
    }
    return text;
  }
}
