import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/app.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/theme.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/settings/settings_page.dart';
import 'package:omnimusic/features/shell/app_shell.dart';

import 'support/fakes.dart';
import 'support/harness.dart';

const _nativeChannelName = 'dev.thodstein.omnimusic/native';
const _nativeChannel = MethodChannel(_nativeChannelName);

Future<void> _sendNativeCallback(String method, Object? arguments) async {
  final message = const StandardMethodCodec().encodeMethodCall(
    MethodCall(method, arguments),
  );
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(_nativeChannelName, message, (_) {});
}

class _RecordingActions implements DesktopPlaybackActions {
  final List<String> calls = [];

  @override
  Future<void> togglePlayPause() async => calls.add('toggle_play_pause');

  @override
  Future<void> next() async => calls.add('next');

  @override
  Future<void> previous() async => calls.add('previous');

  @override
  Future<void> stop() async => calls.add('stop');
}

class _ThrowingActions implements DesktopPlaybackActions {
  @override
  Future<void> togglePlayPause() async => throw StateError('boom');

  @override
  Future<void> next() async => throw StateError('boom');

  @override
  Future<void> previous() async => throw StateError('boom');

  @override
  Future<void> stop() async => throw StateError('boom');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ChannelPlatformServices Windows shell channel', () {
    test(
      'forwards desktop methods with arguments to the native channel',
      () async {
        final calls = <MethodCall>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(_nativeChannel, (call) async {
          calls.add(call);
          return null;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(_nativeChannel, null),
        );

        final services = ChannelPlatformServices(isWindows: true);
        addTearDown(services.dispose);

        await services.setTrayEnabled(true);
        await services.setCloseToTray(true);
        await services.setGlobalMediaKeys(true);
        await services.setHudClickThrough(false);
        await services.showMainWindow();

        expect(calls.map((c) => c.method).toList(), [
          'setTrayEnabled',
          'setCloseToTray',
          'setGlobalMediaKeys',
          'setHudClickThrough',
          'showMainWindow',
        ]);
        expect(calls[0].arguments, {'enabled': true});
        expect(calls[1].arguments, {'enabled': true});
        expect(calls[2].arguments, {'enabled': true});
        expect(calls[3].arguments, {'enabled': false});
        expect(calls[4].arguments, isNull);
      },
    );

    test('is a no-op for desktop methods on non-Windows hosts', () async {
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_nativeChannel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(_nativeChannel, null),
      );

      final services = ChannelPlatformServices(isWindows: false);
      addTearDown(services.dispose);

      await services.setTrayEnabled(true);
      await services.setCloseToTray(true);
      await services.setGlobalMediaKeys(true);
      await services.setHudClickThrough(true);
      await services.showMainWindow();

      expect(calls, isEmpty);
      expect(await services.mediaKeyEvents.toList(), isEmpty);
      expect(await services.trayActions.toList(), isEmpty);
    });

    test(
      'swallows missing plugin and native errors without throwing',
      () async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final services = ChannelPlatformServices(isWindows: true);
        addTearDown(services.dispose);

        // No mock handler registered: MissingPluginException internally.
        await expectLater(services.setTrayEnabled(true), completes);
        await expectLater(services.showMainWindow(), completes);

        // Native failures (e.g. hotkeys already owned by another app).
        messenger.setMockMethodCallHandler(_nativeChannel, (call) async {
          if (call.method == 'setGlobalMediaKeys') {
            throw PlatformException(
              code: 'hotkey_unavailable',
              message: 'Failed to register global media hotkeys',
            );
          }
          return null;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(_nativeChannel, null),
        );

        await expectLater(services.setGlobalMediaKeys(true), completes);
        await expectLater(services.setCloseToTray(true), completes);
      },
    );

    test('delivers native media keys and tray actions to listeners', () async {
      final services = ChannelPlatformServices(isWindows: true);
      addTearDown(services.dispose);
      final keys = <String>[];
      final actions = <String>[];
      final keySub = services.mediaKeyEvents.listen(keys.add);
      final actionSub = services.trayActions.listen(actions.add);
      addTearDown(keySub.cancel);
      addTearDown(actionSub.cancel);

      await _sendNativeCallback('mediaKey', 'play_pause');
      await _sendNativeCallback('mediaKey', 'next');
      await _sendNativeCallback('mediaKey', 'unknown-key');
      await _sendNativeCallback('trayAction', 'show');
      await _sendNativeCallback('trayAction', 'prev');
      await _sendNativeCallback('trayAction', 42);
      await pumpEventQueue();

      expect(keys, ['play_pause', 'next']);
      expect(actions, ['show', 'prev']);
    });

    test('buffers callbacks that arrive before the first listener', () async {
      final services = ChannelPlatformServices(isWindows: true);
      addTearDown(services.dispose);

      await _sendNativeCallback('mediaKey', 'play_pause');
      await _sendNativeCallback('trayAction', 'next');

      final keys = <String>[];
      final actions = <String>[];
      final keySub = services.mediaKeyEvents.listen(keys.add);
      final actionSub = services.trayActions.listen(actions.add);
      addTearDown(keySub.cancel);
      addTearDown(actionSub.cancel);
      await pumpEventQueue();

      expect(keys, ['play_pause']);
      expect(actions, ['next']);
    });
  });

  group('DesktopIntegrationBridge', () {
    test('maps tray and media-key events to playback actions', () async {
      final platform = FakePlatformServices();
      addTearDown(platform.dispose);
      final actions = _RecordingActions();
      final bridge = DesktopIntegrationBridge(platform, actions)..start();
      addTearDown(bridge.dispose);

      platform.mediaKeyController.add('play_pause');
      platform.mediaKeyController.add('next');
      platform.mediaKeyController.add('prev');
      platform.mediaKeyController.add('stop');
      await pumpEventQueue();
      expect(actions.calls, ['toggle_play_pause', 'next', 'previous', 'stop']);

      platform.trayActionController.add('play_pause');
      platform.trayActionController.add('next');
      platform.trayActionController.add('prev');
      // Handled natively by the Windows shell, never forwarded to the player.
      platform.trayActionController.add('show');
      platform.trayActionController.add('quit');
      platform.mediaKeyController.add('unknown');
      await pumpEventQueue();

      expect(actions.calls, [
        'toggle_play_pause',
        'next',
        'previous',
        'stop',
        'toggle_play_pause',
        'next',
        'previous',
      ]);
    });

    test('contains failing actions and stops after dispose', () async {
      final platform = FakePlatformServices();
      addTearDown(platform.dispose);
      final bridge = DesktopIntegrationBridge(platform, _ThrowingActions())
        ..start();

      await expectLater(bridge.handleMediaKey('play_pause'), completes);
      await expectLater(bridge.handleTrayAction('next'), completes);
      await expectLater(bridge.handleMediaKey('unknown'), completes);
      await expectLater(bridge.handleTrayAction('unknown'), completes);

      final actions = _RecordingActions();
      final disposableBridge = DesktopIntegrationBridge(platform, actions)
        ..start();
      await disposableBridge.dispose();
      platform.mediaKeyController.add('play_pause');
      platform.trayActionController.add('play_pause');
      await pumpEventQueue();
      expect(actions.calls, isEmpty);
    });
  });

  group('AppSettings desktop integration toggles', () {
    test('default to off and round-trip through JSON', () {
      const defaults = AppSettingsState();
      expect(defaults.closeToTray, isFalse);
      expect(defaults.globalMediaKeys, isFalse);
      expect(defaults.hudClickThrough, isFalse);

      final next = defaults.copyWith(
        closeToTray: true,
        globalMediaKeys: true,
        hudClickThrough: true,
      );
      final decoded = AppSettingsState.fromJson(
        (jsonDecode(jsonEncode(next.toJson())) as Map).cast<String, dynamic>(),
      );
      expect(decoded.closeToTray, isTrue);
      expect(decoded.globalMediaKeys, isTrue);
      expect(decoded.hudClickThrough, isTrue);

      final legacy = AppSettingsState.fromJson(const <String, dynamic>{});
      expect(legacy.closeToTray, isFalse);
      expect(legacy.globalMediaKeys, isFalse);
      expect(legacy.hudClickThrough, isFalse);
    });
  });

  testWidgets('settings switches persist and notify the platform', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));

    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: MaterialApp(theme: OmniTheme.dark(), home: const SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
    final scrollable = find.byType(Scrollable).first;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SettingsPage)),
    );

    Future<void> reveal(Key key) async {
      await tester.scrollUntilVisible(
        find.byKey(key),
        300,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(key));
      await tester.pumpAndSettle();
    }

    await reveal(const ValueKey('settings-close-to-tray'));
    await tester.tap(find.byKey(const ValueKey('settings-close-to-tray')));
    await tester.pumpAndSettle();
    expect(container.read(appSettingsProvider).closeToTray, isTrue);
    expect(h.platform.closeToTray, isTrue);
    expect(h.platform.trayEnabled, isTrue);

    await reveal(const ValueKey('settings-global-media-keys'));
    await tester.tap(find.byKey(const ValueKey('settings-global-media-keys')));
    await tester.pumpAndSettle();
    expect(container.read(appSettingsProvider).globalMediaKeys, isTrue);
    expect(h.platform.globalMediaKeys, isTrue);

    await reveal(const ValueKey('settings-hud-click-through'));
    await tester.tap(find.byKey(const ValueKey('settings-hud-click-through')));
    await tester.pumpAndSettle();
    expect(container.read(appSettingsProvider).hudClickThrough, isTrue);
    expect(h.platform.hudClickThrough, isTrue);

    final raw = await tester.runAsync(() => h.db.getSetting('app.settings'));
    expect(raw, isNotNull);
    final stored = AppSettingsState.fromJson(
      (jsonDecode(raw!) as Map).cast<String, dynamic>(),
    );
    expect(stored.closeToTray, isTrue);
    expect(stored.globalMediaKeys, isTrue);
    expect(stored.hudClickThrough, isTrue);

    // Turning close-to-tray off removes the tray icon again.
    await reveal(const ValueKey('settings-close-to-tray'));
    await tester.tap(find.byKey(const ValueKey('settings-close-to-tray')));
    await tester.pumpAndSettle();
    expect(container.read(appSettingsProvider).closeToTray, isFalse);
    expect(h.platform.closeToTray, isFalse);
    expect(h.platform.trayEnabled, isFalse);
  });

  testWidgets('app shell applies persisted desktop settings and handles '
      'tray and media-key events', (tester) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    await tester.runAsync(
      () => h.db.setSetting(
        'app.settings',
        jsonEncode(
          const AppSettingsState(
            closeToTray: true,
            globalMediaKeys: true,
            hudClickThrough: true,
          ).toJson(),
        ),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    // Persisted desktop settings reach the native shell on startup.
    expect(h.platform.closeToTray, isTrue);
    expect(h.platform.trayEnabled, isTrue);
    expect(h.platform.globalMediaKeys, isTrue);
    expect(h.platform.hudClickThrough, isTrue);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AppShell)),
    );
    await tester.runAsync(() async {
      await container
          .read(playerControllerProvider.notifier)
          .playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
    });
    await tester.pumpAndSettle();
    expect(h.engine.snapshot.playing, isTrue);

    Future<void> emit(
      StreamController<String> controller,
      String action,
    ) async {
      await tester.runAsync(() async {
        controller.add(action);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pumpAndSettle();
    }

    // Tray "Play / Pause" pauses the current track.
    await emit(h.platform.trayActionController, 'play_pause');
    expect(h.engine.snapshot.playing, isFalse);

    // A global play/pause hotkey resumes it.
    await emit(h.platform.mediaKeyController, 'play_pause');
    expect(h.engine.snapshot.playing, isTrue);

    // Tray "Show" is handled natively and does not disturb playback.
    await emit(h.platform.trayActionController, 'show');
    expect(h.engine.snapshot.playing, isTrue);

    // A global stop hotkey stops playback and clears the queue.
    await emit(h.platform.mediaKeyController, 'stop');
    expect(container.read(playerControllerProvider).queue, isEmpty);
    expect(h.engine.snapshot.playing, isFalse);
  });
}
