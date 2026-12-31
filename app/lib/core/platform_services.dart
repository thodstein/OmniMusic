import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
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

  /// Global media-key presses forwarded by the native Windows shell:
  /// `play_pause`, `next`, `prev` or `stop`.
  Stream<String> get mediaKeyEvents => const Stream<String>.empty();

  /// System tray menu actions forwarded by the native Windows shell:
  /// `show`, `play_pause`, `next`, `prev` or `quit`.
  Stream<String> get trayActions => const Stream<String>.empty();

  /// Creates or removes the Windows system tray icon.
  Future<void> setTrayEnabled(bool enabled) async {}

  /// Controls whether closing the main window hides it to the tray.
  Future<void> setCloseToTray(bool enabled) async {}

  /// Registers or unregisters the global media-key hotkeys (Windows).
  Future<void> setGlobalMediaKeys(bool enabled) async {}

  /// Makes the Mini-HUD click-through (`WS_EX_LAYERED | WS_EX_TRANSPARENT`).
  Future<void> setHudClickThrough(bool enabled) async {}

  /// Restores, shows and foregrounds the main window (tray / single-instance glue).
  Future<void> showMainWindow() async {}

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

/// Buffers native callbacks that arrive before the first listener subscribes and
/// fans them out to every current listener (broadcast).
class _CallbackEventBus<T> {
  final List<T> _pending = <T>[];
  late final StreamController<T> _controller = StreamController<T>.broadcast(
    onListen: _flush,
  );

  /// Maximum number of callbacks kept while nobody is listening yet.
  static const int _maxPending = 32;

  Stream<T> get stream => _controller.stream;

  void add(T event) {
    if (_controller.isClosed) return;
    if (_controller.hasListener) {
      _controller.add(event);
      return;
    }
    if (_pending.length >= _maxPending) _pending.removeAt(0);
    _pending.add(event);
  }

  void _flush() {
    if (_pending.isEmpty) return;
    final queued = List<T>.of(_pending);
    _pending.clear();
    for (final event in queued) {
      if (_controller.isClosed) break;
      _controller.add(event);
    }
  }

  Future<void> close() async {
    _pending.clear();
    await _controller.close();
  }
}

/// Android implementation over the `dev.thodstein.omnimusic/native` MethodChannel and
/// EventChannels; Windows implementation over `dev.thodstein.omnimusic/desktop` for the
/// HUD plus `dev.thodstein.omnimusic/native` for tray, hotkeys and click-through HUD.
class ChannelPlatformServices implements PlatformServices {
  /// [isWindows] overrides the host platform probe so Windows behaviour (native
  /// desktop channel calls and callbacks) is testable on any host OS.
  ChannelPlatformServices({bool? isWindows})
    : _isWindows = isWindows ?? Platform.isWindows {
    if (_isWindows) {
      try {
        _native.setMethodCallHandler(_handleNativeCallback);
        _handlerRegistered = true;
      } catch (error) {
        // Pure unit tests may construct services before the Flutter binding exists.
        debugPrint('OmniMusic: native callback handler deferred: $error');
      }
    }
  }

  static const _native = MethodChannel('dev.thodstein.omnimusic/native');
  static const _desktop = MethodChannel('dev.thodstein.omnimusic/desktop');
  static const _proximity = EventChannel('dev.thodstein.omnimusic/proximity');
  static const _shake = EventChannel('dev.thodstein.omnimusic/shake');
  static const _deeplinks = EventChannel('dev.thodstein.omnimusic/deeplinks');

  static const _mediaKeyActions = {'play_pause', 'next', 'prev', 'stop'};
  static const _trayActionNames = {
    'show',
    'play_pause',
    'next',
    'prev',
    'quit',
  };

  final bool _isWindows;
  final _CallbackEventBus<String> _mediaKeys = _CallbackEventBus<String>();
  final _CallbackEventBus<String> _trayActions = _CallbackEventBus<String>();
  bool _disposed = false;
  bool _handlerRegistered = false;

  /// Handles callbacks the Windows runner sends on `dev.thodstein.omnimusic/native`.
  Future<Object?> _handleNativeCallback(MethodCall call) async {
    switch (call.method) {
      case 'mediaKey':
        final action = _callbackAction(call.arguments);
        if (action != null && _mediaKeyActions.contains(action)) {
          _mediaKeys.add(action);
        } else {
          debugPrint('OmniMusic: ignored unknown native media key callback');
        }
      case 'trayAction':
        final action = _callbackAction(call.arguments);
        if (action != null && _trayActionNames.contains(action)) {
          _trayActions.add(action);
        } else {
          debugPrint('OmniMusic: ignored unknown native tray callback');
        }
      default:
        debugPrint('OmniMusic: unhandled native callback ${call.method}');
    }
    return null;
  }

  /// Native callbacks carry the action as a plain string or `{'action': ...}`.
  String? _callbackAction(Object? arguments) {
    if (arguments is String) return arguments;
    if (arguments is Map) {
      final action = arguments['action'];
      if (action is String) return action;
    }
    return null;
  }

  Future<void> _invoke(String method, [dynamic arguments]) async {
    try {
      if (Platform.isAndroid) {
        await _native.invokeMethod(method, arguments);
      } else if (_isWindows) {
        await _desktop.invokeMethod(method, arguments);
      }
    } catch (_) {
      // Platform glue is optional (e.g. tests, unsupported host); never crash playback.
    }
  }

  /// Invokes a Windows desktop-shell method on `dev.thodstein.omnimusic/native`.
  ///
  /// Unsupported hosts are a no-op. Missing native handlers (older runner or
  /// headless test host) and native `PlatformException`s (for example hotkeys
  /// already owned by another app) are logged and swallowed so playback is
  /// never interrupted.
  Future<void> _invokeWindows(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    if (!_isWindows) return;
    try {
      await _native.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      debugPrint('OmniMusic: native desktop method $method is unavailable');
    } on PlatformException catch (error) {
      debugPrint(
        'OmniMusic: native desktop method $method failed (${error.code})',
      );
    }
  }

  /// Releases the native callback handler and stream controllers.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_handlerRegistered) {
      _handlerRegistered = false;
      try {
        _native.setMethodCallHandler(null);
      } catch (error) {
        debugPrint('OmniMusic: native handler cleanup skipped: $error');
      }
    }
    unawaited(_mediaKeys.close());
    unawaited(_trayActions.close());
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
    if (!_isWindows) return;
    try {
      await _desktop.invokeMethod('setHud', {'enabled': enabled});
    } catch (_) {
      // Desktop HUD is optional when the runner predates the channel.
    }
  }

  @override
  Stream<String> get mediaKeyEvents =>
      _isWindows ? _mediaKeys.stream : const Stream<String>.empty();

  @override
  Stream<String> get trayActions =>
      _isWindows ? _trayActions.stream : const Stream<String>.empty();

  @override
  Future<void> setTrayEnabled(bool enabled) =>
      _invokeWindows('setTrayEnabled', {'enabled': enabled});

  @override
  Future<void> setCloseToTray(bool enabled) =>
      _invokeWindows('setCloseToTray', {'enabled': enabled});

  @override
  Future<void> setGlobalMediaKeys(bool enabled) =>
      _invokeWindows('setGlobalMediaKeys', {'enabled': enabled});

  @override
  Future<void> setHudClickThrough(bool enabled) =>
      _invokeWindows('setHudClickThrough', {'enabled': enabled});

  @override
  Future<void> showMainWindow() => _invokeWindows('showMainWindow');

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

/// Playback commands triggered by the desktop shell (tray menu and global media keys).
abstract class DesktopPlaybackActions {
  Future<void> togglePlayPause();
  Future<void> next();
  Future<void> previous();
  Future<void> stop();
}

/// Routes native desktop callbacks (`mediaKey`, `trayAction`) to playback actions.
///
/// Unknown or failing actions are logged and never propagate into the UI layer.
class DesktopIntegrationBridge {
  /// [platform] supplies native callbacks; [actions] receives playback commands.
  DesktopIntegrationBridge(this._platform, this._actions);

  final PlatformServices _platform;
  final DesktopPlaybackActions _actions;
  StreamSubscription<String>? _mediaKeySub;
  StreamSubscription<String>? _trayActionSub;
  bool _started = false;

  /// Subscribes to native events. Calling it again is a no-op.
  void start() {
    if (_started) return;
    _started = true;
    _mediaKeySub = _platform.mediaKeyEvents.listen(
      (action) => unawaited(handleMediaKey(action)),
      onError: (Object error) => debugPrint(
        'OmniMusic: media key stream failed (${error.runtimeType})',
      ),
    );
    _trayActionSub = _platform.trayActions.listen(
      (action) => unawaited(handleTrayAction(action)),
      onError: (Object error) => debugPrint(
        'OmniMusic: tray action stream failed (${error.runtimeType})',
      ),
    );
  }

  Future<void> handleMediaKey(String action) async {
    try {
      switch (action) {
        case 'play_pause':
          await _actions.togglePlayPause();
        case 'next':
          await _actions.next();
        case 'prev':
          await _actions.previous();
        case 'stop':
          await _actions.stop();
        default:
          debugPrint('OmniMusic: unknown media key action "$action"');
      }
    } catch (error) {
      debugPrint('OmniMusic: media key action failed (${error.runtimeType})');
    }
  }

  Future<void> handleTrayAction(String action) async {
    try {
      switch (action) {
        case 'play_pause':
          await _actions.togglePlayPause();
        case 'next':
          await _actions.next();
        case 'prev':
          await _actions.previous();
        // `show` is handled natively (window restore) and `quit` terminates the app.
        case 'show':
        case 'quit':
          break;
        default:
          debugPrint('OmniMusic: unknown tray action "$action"');
      }
    } catch (error) {
      debugPrint('OmniMusic: tray action failed (${error.runtimeType})');
    }
  }

  Future<void> dispose() async {
    _started = false;
    await _mediaKeySub?.cancel();
    _mediaKeySub = null;
    await _trayActionSub?.cancel();
    _trayActionSub = null;
  }
}

final platformServicesProvider = Provider<PlatformServices>((ref) {
  final services = ChannelPlatformServices();
  ref.onDispose(services.dispose);
  return services;
});
