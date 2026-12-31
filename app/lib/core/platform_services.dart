import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A static/dynamic home-screen shortcut entry.
class AppShortcutEntry {
  const AppShortcutEntry({
    required this.id,
    required this.shortLabel,
    required this.longLabel,
    required this.deepLink,
  });
  final String id;
  final String shortLabel;
  final String longLabel;
  final String deepLink;
}

/// Native platform glue (Android widgets/shortcuts/alarms/PiP/sensors, Windows HUD).
///
/// All methods are best-effort no-ops on unsupported platforms; tests inject a fake.
abstract class PlatformServices {
  Future<void> updateWidget({
    required String title,
    required String artist,
    required bool playing,
    String? coverUrl,
  }) async {}

  Future<void> setDynamicShortcuts(List<AppShortcutEntry> shortcuts) async {}

  Future<void> scheduleAlarm({
    required String id,
    required String label,
    required int hour,
    required int minute,
    int daysMask = 127,
    String? payload,
  }) async {}

  Future<void> cancelAlarm(String id) async {}

  Future<void> enterPictureInPicture() async {}

  Future<bool> isCarMode() async => false;

  Future<void> setVolumeKeyControls(bool enabled) async {}

  Stream<bool> get proximityNear => const Stream<bool>.empty();

  Stream<void> get shakeEvents => const Stream<void>.empty();

  Stream<String> get deepLinks => const Stream<String>.empty();

  Future<String?> initialDeepLink() async => null;

  /// Switches the desktop window into a compact always-on-top HUD (or restores it).
  Future<void> setDesktopHud({required bool enabled}) async {}

  /// Stores cover bytes in the app-private artwork cache and returns a `content://` URI
  /// (Android) or null when unavailable.
  Future<String?> cacheArtwork({
    required Uint8List bytes,
    required String id,
  }) async => null;

  /// Starts the Android package installer for a verified APK.
  /// Returns `started`, `permission_required` (unknown-sources access missing) or `unsupported`.
  Future<String> installAndroidUpdate(String path) async => 'unsupported';

  /// Opens the Android "install unknown apps" permission screen for this app.
  Future<void> openInstallPermissionSettings() async {}
}

/// Android implementation over the `dev.thodstein.omnimusic/native` MethodChannel and
/// EventChannels; Windows implementation over `dev.thodstein.omnimusic/desktop`.
class ChannelPlatformServices implements PlatformServices {
  ChannelPlatformServices();

  static const _native = MethodChannel('dev.thodstein.omnimusic/native');
  static const _desktop = MethodChannel('dev.thodstein.omnimusic/desktop');
  static const _proximity = EventChannel('dev.thodstein.omnimusic/proximity');
  static const _shake = EventChannel('dev.thodstein.omnimusic/shake');
  static const _deeplinks = EventChannel('dev.thodstein.omnimusic/deeplinks');

  Future<void> _invoke(String method, [dynamic arguments]) async {
    try {
      if (Platform.isAndroid) {
        await _native.invokeMethod(method, arguments);
      } else if (Platform.isWindows) {
        await _desktop.invokeMethod(method, arguments);
      }
    } catch (_) {
      // Platform glue is optional (e.g. tests, unsupported host); never crash playback.
    }
  }

  @override
  Future<void> updateWidget({
    required String title,
    required String artist,
    required bool playing,
    String? coverUrl,
  }) => _invoke('updateWidget', {
    'title': title,
    'artist': artist,
    'playing': playing,
    'coverUrl': coverUrl ?? '',
  });

  @override
  Future<void> setDynamicShortcuts(List<AppShortcutEntry> shortcuts) =>
      _invoke('setDynamicShortcuts', [
        for (final s in shortcuts)
          {
            'id': s.id,
            'shortLabel': s.shortLabel,
            'longLabel': s.longLabel,
            'deepLink': s.deepLink,
          },
      ]);

  @override
  Future<void> scheduleAlarm({
    required String id,
    required String label,
    required int hour,
    required int minute,
    int daysMask = 127,
    String? payload,
  }) => _invoke('scheduleAlarm', {
    'id': id,
    'label': label,
    'hour': hour,
    'minute': minute,
    'daysMask': daysMask,
    'payload': payload ?? '',
  });

  @override
  Future<void> cancelAlarm(String id) => _invoke('cancelAlarm', {'id': id});

  @override
  Future<void> enterPictureInPicture() => _invoke('enterPictureInPicture');

  @override
  Future<bool> isCarMode() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _native.invokeMethod<bool>('isCarMode') ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> setVolumeKeyControls(bool enabled) =>
      _invoke('setVolumeKeyControls', {'enabled': enabled});

  @override
  Stream<bool> get proximityNear => Platform.isAndroid
      ? _proximity.receiveBroadcastStream().map((event) => event == true)
      : const Stream<bool>.empty();

  @override
  Stream<void> get shakeEvents => Platform.isAndroid
      ? _shake.receiveBroadcastStream().map((_) {})
      : const Stream<void>.empty();

  @override
  Stream<String> get deepLinks => Platform.isAndroid
      ? _deeplinks
            .receiveBroadcastStream()
            .map((event) => event?.toString() ?? '')
            .where((event) => event.isNotEmpty)
      : const Stream<String>.empty();

  @override
  Future<String?> initialDeepLink() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _native.invokeMethod<String>('initialDeepLink');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> setDesktopHud({required bool enabled}) async {
    if (!Platform.isWindows) return;
    try {
      await _desktop.invokeMethod('setHud', {'enabled': enabled});
    } catch (_) {
      // Desktop HUD is optional when the runner predates the channel.
    }
  }

  @override
  Future<String?> cacheArtwork({
    required Uint8List bytes,
    required String id,
  }) async {
    if (!Platform.isAndroid || bytes.isEmpty) return null;
    try {
      return await _native.invokeMethod<String>('cacheArtwork', {
        'id': id,
        'bytes': bytes,
      });
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String> installAndroidUpdate(String path) async {
    if (!Platform.isAndroid) return 'unsupported';
    try {
      return await _native.invokeMethod<String>('installUpdate', {
            'path': path,
          }) ??
          'unsupported';
    } catch (_) {
      return 'unsupported';
    }
  }

  @override
  Future<void> openInstallPermissionSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _native.invokeMethod<void>('openInstallPermissionSettings');
    } catch (_) {
      // Best-effort: the user can open the permission screen manually.
    }
  }
}

final platformServicesProvider = Provider<PlatformServices>(
  (ref) => ChannelPlatformServices(),
);
