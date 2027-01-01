import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/features/extensions/extensions_controller.dart';

import 'support/fakes.dart';

const String _deviceA = 'http://192.168.1.20:8008/ssdp/device-desc.xml';
const String _deviceB = 'http://192.168.1.21:8008/ssdp/device-desc.xml';

class _DialBridge extends FakeCoreBridge {
  List<Map<String, Object?>> devices = [
    const {
      'usn': 'uuid:dial-tv-a::urn:dial-multiscreen-org:service:dial:1',
      'st': 'urn:dial-multiscreen-org:service:dial:1',
      'location': _deviceA,
    },
    const {
      'usn': 'uuid:dial-tv-b::urn:dial-multiscreen-org:service:dial:1',
      'st': 'urn:dial-multiscreen-org:service:dial:1',
      'location': _deviceB,
    },
  ];
  final List<Completer<String>> dialWaiters = [];

  @override
  Future<String> castDiscover({int timeoutMs = 3000}) async =>
      jsonEncode(devices);

  @override
  Future<String> castDeviceInfo({required String locationUrl}) async =>
      jsonEncode({
        'location': locationUrl,
        'friendly_name': locationUrl == _deviceA
            ? 'Living Room TV'
            : 'Kitchen TV',
        'manufacturer': 'Example Corp',
        'model_name': 'Dial-1',
        'udn': locationUrl == _deviceA ? 'uuid:dial-tv-a' : 'uuid:dial-tv-b',
        'device_type': 'urn:dial-multiscreen-org:device:dial:1',
      });

  @override
  Future<String> castDialApps({required String locationUrl}) {
    final completer = Completer<String>();
    dialWaiters.add(completer);
    return completer.future;
  }
}

Future<(ProviderContainer, _DialBridge, Directory)> _createEnv() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-dial-busy-');
  final bridge = _DialBridge();
  final container = ProviderContainer(
    overrides: [
      coreBridgeProvider.overrideWithValue(bridge),
      secretStoreProvider.overrideWithValue(FakeSecretStore()),
      storageRootProvider.overrideWithValue(dir.path),
    ],
  );
  return (container, bridge, dir);
}

Future<void> _waitFor(
  bool Function() predicate, {
  String reason = 'condition',
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timeout waiting for $reason');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'refreshDialApps resets busy after completion and exposes parsed apps',
    () async {
      final (container, bridge, dir) = await _createEnv();
      addTearDown(() {
        container.dispose();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final controller = container.read(extensionsControllerProvider.notifier);
      await controller.discoverCastDevices(timeoutMs: 50);
      final deviceA = container
          .read(extensionsControllerProvider)
          .cast
          .devices
          .firstWhere((d) => d.location == _deviceA);
      await controller.selectCastDevice(deviceA);

      final refresh = controller.refreshDialApps();
      await _waitFor(
        () => bridge.dialWaiters.length == 1,
        reason: 'dial apps request started',
      );
      expect(container.read(extensionsControllerProvider).cast.busy, isTrue);
      bridge.dialWaiters.single.complete(jsonEncode(['YouTube', 'Netflix']));
      await refresh;
      final cast = container.read(extensionsControllerProvider).cast;
      expect(cast.busy, isFalse);
      expect(cast.dialApps, ['YouTube', 'Netflix']);
      expect(cast.info, contains('2'));
      expect(cast.error, isNull);
    },
  );

  test('selecting another device mid-refresh releases the stale busy flag and discards old apps', () async {
    final (container, bridge, dir) = await _createEnv();
    addTearDown(() {
      container.dispose();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final controller = container.read(extensionsControllerProvider.notifier);
    await controller.discoverCastDevices(timeoutMs: 50);
    final devices = container.read(extensionsControllerProvider).cast.devices;
    final deviceA = devices.firstWhere((d) => d.location == _deviceA);
    final deviceB = devices.firstWhere((d) => d.location == _deviceB);
    await controller.selectCastDevice(deviceA);

    final refresh = controller.refreshDialApps();
    await _waitFor(
      () => bridge.dialWaiters.length == 1,
      reason: 'dial apps request started',
    );
    expect(container.read(extensionsControllerProvider).cast.busy, isTrue);

    await controller.selectCastDevice(deviceB);
    var cast = container.read(extensionsControllerProvider).cast;
    expect(cast.selected?.location, _deviceB);
    expect(cast.busy, isFalse);
    expect(cast.dialApps, isEmpty);

    bridge.dialWaiters.single.complete(jsonEncode(['StaleApp']));
    await refresh;
    cast = container.read(extensionsControllerProvider).cast;
    expect(cast.selected?.location, _deviceB);
    expect(cast.busy, isFalse);
    expect(cast.dialApps, isEmpty);
  });

  test(
    'discovery that clears the selection releases stale dial busy',
    () async {
      final (container, bridge, dir) = await _createEnv();
      addTearDown(() {
        container.dispose();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final controller = container.read(extensionsControllerProvider.notifier);
      await controller.discoverCastDevices(timeoutMs: 50);
      final deviceA = container
          .read(extensionsControllerProvider)
          .cast
          .devices
          .firstWhere((d) => d.location == _deviceA);
      await controller.selectCastDevice(deviceA);

      final refresh = controller.refreshDialApps();
      await _waitFor(
        () => bridge.dialWaiters.length == 1,
        reason: 'dial apps request started',
      );
      expect(container.read(extensionsControllerProvider).cast.busy, isTrue);

      bridge.devices = const [];
      await controller.discoverCastDevices(timeoutMs: 50);
      var cast = container.read(extensionsControllerProvider).cast;
      expect(cast.selected, isNull);
      expect(cast.busy, isFalse);

      bridge.dialWaiters.single.complete(jsonEncode(['StaleApp']));
      await refresh;
      cast = container.read(extensionsControllerProvider).cast;
      expect(cast.selected, isNull);
      expect(cast.busy, isFalse);
      expect(cast.dialApps, isEmpty);
    },
  );

  test('refreshDialApps failure resets busy and surfaces the error; no selection resets stale busy', () async {
    final (container, bridge, dir) = await _createEnv();
    addTearDown(() {
      container.dispose();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final controller = container.read(extensionsControllerProvider.notifier);
    await controller.discoverCastDevices(timeoutMs: 50);
    final deviceA = container
        .read(extensionsControllerProvider)
        .cast
        .devices
        .firstWhere((d) => d.location == _deviceA);
    await controller.selectCastDevice(deviceA);

    final refresh = controller.refreshDialApps();
    await _waitFor(
      () => bridge.dialWaiters.length == 1,
      reason: 'dial apps request started',
    );
    bridge.dialWaiters.single.completeError(StateError('device unreachable'));
    await refresh;
    var cast = container.read(extensionsControllerProvider).cast;
    expect(cast.busy, isFalse);
    expect(cast.error, contains('DIAL-приложения'));
    expect(cast.error, contains('unreachable'));

    // Without a selected device the refresh returns early and leaves busy false.
    bridge.devices = const [];
    await controller.discoverCastDevices(timeoutMs: 50);
    await controller.refreshDialApps();
    cast = container.read(extensionsControllerProvider).cast;
    expect(cast.selected, isNull);
    expect(cast.busy, isFalse);
    expect(cast.error, contains('Выберите устройство DLNA'));
  });
}
