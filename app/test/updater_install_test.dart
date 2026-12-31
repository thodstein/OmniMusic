import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/updater/update_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

class _RecordingUpdaterBridge extends FakeCoreBridge {
  String? checkedManifest;
  String? checkedRepo;
  String? downloadedSha;
  String? preparedZip;
  String? preparedInstallDir;
  int launchCalls = 0;

  @override
  Future<rust.UpdateCheck> updaterCheck({
    required String repo,
    String? manifestUrl,
    required String currentVersion,
    required String platform,
    required rust.VpnMode mode,
    int? socksPort,
  }) {
    checkedManifest = manifestUrl;
    checkedRepo = repo;
    return super.updaterCheck(
      repo: repo,
      manifestUrl: manifestUrl,
      currentVersion: currentVersion,
      platform: platform,
      mode: mode,
      socksPort: socksPort,
    );
  }

  @override
  Future<rust.UpdateDownload> updaterDownload({
    required String url,
    required String expectedSha256,
    required String destPath,
    required rust.VpnMode mode,
    int? socksPort,
  }) {
    downloadedSha = expectedSha256;
    return super.updaterDownload(
      url: url,
      expectedSha256: expectedSha256,
      destPath: destPath,
      mode: mode,
      socksPort: socksPort,
    );
  }

  @override
  String updaterPrepareWindows({
    required String zipPath,
    required String installDir,
    required String scriptPath,
  }) {
    preparedZip = zipPath;
    preparedInstallDir = installDir;
    return super.updaterPrepareWindows(
      zipPath: zipPath,
      installDir: installDir,
      scriptPath: scriptPath,
    );
  }

  @override
  void updaterLaunchWindowsScript({required String scriptPath}) {
    launchCalls += 1;
    super.updaterLaunchWindowsScript(scriptPath: scriptPath);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'updater checks latest.json, verifies SHA-256 and launches installer',
    () async {
      final dir = Directory.systemTemp.createTempSync('omni-updater-test-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = _RecordingUpdaterBridge();
      final platform = FakePlatformServices();
      final container = ProviderContainer(
        overrides: [
          coreBridgeProvider.overrideWithValue(bridge),
          vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
          storageRootProvider.overrideWithValue(dir.path),
          platformServicesProvider.overrideWithValue(platform),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(updateControllerProvider.notifier);
      final check = await controller.check();
      expect(check, isNotNull);
      expect(check!.updateAvailable, isTrue);
      expect(bridge.checkedManifest, kUpdateManifestUrl);
      expect(bridge.checkedRepo, kUpdateRepo);

      // The download destination must exist when the controller starts the installer.
      final updatesDir = Directory(p.join(dir.path, 'updates'))
        ..createSync(recursive: true);
      for (final name in const ['omnimusic-0.2.0.apk', 'omnimusic-0.2.0.zip']) {
        File(p.join(updatesDir.path, name)).writeAsBytesSync(const [1, 2, 3]);
      }

      final result = await controller.downloadAndInstall();
      expect(bridge.downloadedSha, isNotNull);
      expect(result, anyOf('started', 'windows_restarting'));
      if (Platform.isWindows) {
        expect(result, 'windows_restarting');
        expect(bridge.preparedZip, isNotNull);
        expect(bridge.preparedInstallDir, isNotNull);
        expect(bridge.launchCalls, 1);
      }
      expect(container.read(updateControllerProvider).error, isNull);
    },
  );

  test('update check exposes errors instead of throwing', () async {
    final container = ProviderContainer(
      overrides: [
        coreBridgeProvider.overrideWithValue(_FailingUpdaterBridge()),
        vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
        storageRootProvider.overrideWithValue(Directory.systemTemp.path),
        platformServicesProvider.overrideWithValue(FakePlatformServices()),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(updateControllerProvider.notifier);
    final check = await controller.check();
    expect(check, isNull);
    expect(
      container.read(updateControllerProvider).error,
      contains('network down'),
    );

    final silent = await controller.check(silent: true);
    expect(silent, isNull);
    expect(container.read(updateControllerProvider).error, isNull);
  });
}

class _FailingUpdaterBridge extends FakeCoreBridge {
  @override
  Future<rust.UpdateCheck> updaterCheck({
    required String repo,
    String? manifestUrl,
    required String currentVersion,
    required String platform,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    throw StateError('network down');
  }
}
