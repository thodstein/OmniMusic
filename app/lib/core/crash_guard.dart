import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Local Crash Guard: captures Flutter framework errors, uncaught async errors and (through the Rust
/// bridge) Rust panic reports into plain-text files for the diagnostics screen.
class CrashGuard {
  CrashGuard._();

  static String? _logDir;

  static String? get logDir => _logDir;

  /// Installs Flutter error handlers writing reports into [dirPath].
  static Future<void> install(String dirPath) async {
    _logDir = dirPath;
    await Directory(dirPath).create(recursive: true);
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      unawaited(
        writeReport(
          dirPath,
          source: 'flutter',
          error: details.exceptionAsString(),
          stack: details.stack?.toString() ?? '',
          context: details.library ?? details.context?.toString() ?? '',
        ),
      );
      previousOnError?.call(details);
    };
    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      unawaited(
        writeReport(
          dirPath,
          source: 'platform',
          error: error.toString(),
          stack: stack.toString(),
        ),
      );
      return true;
    };
  }

  /// Writes one crash report and returns its path. Never throws.
  static Future<String?> writeReport(
    String dirPath, {
    required String source,
    required String error,
    String stack = '',
    String context = '',
  }) async {
    try {
      final dir = Directory(dirPath);
      await dir.create(recursive: true);
      final now = DateTime.now().toUtc();
      final stamp = now.millisecondsSinceEpoch;
      final file = File(
        '${dir.path}${Platform.pathSeparator}crash-$stamp-$source.log',
      );
      final body = StringBuffer()
        ..writeln('OmniMusic crash report')
        ..writeln('when_utc: ${now.toIso8601String()}')
        ..writeln('source: $source')
        ..writeln('context: $context')
        ..writeln('error: $error')
        ..writeln('stack:')
        ..writeln(stack.isEmpty ? '(empty)' : stack);
      await file.writeAsString(body.toString(), flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// Records an uncaught error from `runZonedGuarded`.
  static void recordZoneError(Object error, StackTrace stack) {
    final dir = _logDir;
    if (dir == null) return;
    unawaited(
      writeReport(
        dir,
        source: 'zone',
        error: error.toString(),
        stack: stack.toString(),
      ),
    );
  }
}
