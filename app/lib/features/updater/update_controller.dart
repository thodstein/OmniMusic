import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/core_bridge.dart';
import '../../core/platform_services.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';

/// Canonical manifest published with every GitHub Release (`latest.json` carries SHA-256 for
/// both platform assets, unlike the GitHub API response).
const String kUpdateManifestUrl =
    'https://github.com/thodstein/OmniMusic/releases/latest/download/latest.json';

/// Default GitHub repository used for release notes / fallback checks.
const String kUpdateRepo = 'thodstein/OmniMusic';

class UpdateState {
  const UpdateState({
    this.checking = false,
    this.busy = false,
    this.check,
    this.download,
    this.message,
    this.error,
    this.pendingInstallPath,
    this.dismissedVersion,
  });

  final bool checking;
  final bool busy;
  final rust.UpdateCheck? check;
  final rust.UpdateDownload? download;
  final String? message;
  final String? error;

  /// Android APK path waiting for the "install unknown apps" permission to be granted.
  final String? pendingInstallPath;

  /// Version the user chose to postpone in this session.
  final String? dismissedVersion;

  UpdateState copyWith({
    bool? checking,
    bool? busy,
    rust.UpdateCheck? check,
    rust.UpdateDownload? download,
    String? message,
    String? error,
    bool clearError = false,
    String? pendingInstallPath,
    bool clearPendingInstall = false,
    String? dismissedVersion,
  }) {
    return UpdateState(
      checking: checking ?? this.checking,
      busy: busy ?? this.busy,
      check: check ?? this.check,
      download: download ?? this.download,
      message: message ?? this.message,
      error: clearError ? null : (error ?? this.error),
      pendingInstallPath: clearPendingInstall
          ? null
          : (pendingInstallPath ?? this.pendingInstallPath),
      dismissedVersion: dismissedVersion ?? this.dismissedVersion,
    );
  }
}

class UpdateController extends Notifier<UpdateState> {
  @override
  UpdateState build() => const UpdateState();

  String get _platform => Platform.isAndroid ? 'android' : 'windows';

  Future<rust.UpdateCheck?> check({
    bool silent = false,
    String? manifestUrl,
    String? repo,
  }) async {
    if (state.checking || state.busy) return state.check;
    state = state.copyWith(checking: true, clearError: true);
    try {
      final bridge = ref.read(coreBridgeProvider);
      final vpn = ref.read(vpnControllerProvider);
      final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
      final mode = proxyPort == null ? rust.VpnMode.directOnly : vpn.mode;
      final result = await bridge.updaterCheck(
        repo: (repo == null || repo.trim().isEmpty) ? kUpdateRepo : repo.trim(),
        manifestUrl: (manifestUrl == null || manifestUrl.trim().isEmpty)
            ? kUpdateManifestUrl
            : manifestUrl.trim(),
        currentVersion: bridge.coreVersion(),
        platform: _platform,
        mode: mode,
        socksPort: proxyPort,
      );
      state = state.copyWith(checking: false, check: result);
      return result;
    } catch (error) {
      state = state.copyWith(
        checking: false,
        error: silent ? null : error.toString(),
      );
      return null;
    }
  }

  /// Downloads the update, verifies SHA-256 and starts the platform installer.
  /// Returns `started`, `permission_required`, `windows_restarting` or an error string.
  Future<String?> downloadAndInstall() async {
    final check = state.check;
    final url = check?.platformAssetUrl;
    final sha = check?.platformSha256;
    if (check == null || !check.updateAvailable || url == null || sha == null) {
      return 'no_update';
    }
    if (state.busy) return null;
    state = state.copyWith(
      busy: true,
      message: 'Скачиваем обновление…',
      clearError: true,
    );
    try {
      final bridge = ref.read(coreBridgeProvider);
      final vpn = ref.read(vpnControllerProvider);
      final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
      final mode = proxyPort == null ? rust.VpnMode.directOnly : vpn.mode;
      final fileName = url.split('/').last.split('?').first;
      final dest = p.join(ref.read(storageRootProvider), 'updates', fileName);
      final download = await bridge.updaterDownload(
        url: url,
        expectedSha256: sha,
        destPath: dest,
        mode: mode,
        socksPort: proxyPort,
      );
      if (!download.verified) {
        throw StateError('SHA-256 скачанного файла не совпал');
      }
      state = state.copyWith(
        download: download,
        message: 'Файл проверен по SHA-256. Запускаем установку…',
      );
      final result = await installDownloaded(download);
      state = state.copyWith(busy: false);
      return result;
    } catch (error) {
      state = state.copyWith(busy: false, error: error.toString());
      return 'error: $error';
    }
  }

  /// Installs an already downloaded & SHA-verified update package.
  Future<String> installDownloaded(rust.UpdateDownload download) async {
    if (!download.verified) {
      return 'error: пакет не прошёл проверку SHA-256';
    }
    if (!File(download.path).existsSync()) {
      return 'error: файл обновления не найден: ${download.path}';
    }
    if (Platform.isWindows) {
      final bridge = ref.read(coreBridgeProvider);
      final installDir = File(Platform.resolvedExecutable).parent.path;
      final scriptPath = p.join(
        ref.read(storageRootProvider),
        'updates',
        'apply-update.ps1',
      );
      final prepared = bridge.updaterPrepareWindows(
        zipPath: download.path,
        installDir: installDir,
        scriptPath: scriptPath,
      );
      bridge.updaterLaunchWindowsScript(scriptPath: prepared);
      state = state.copyWith(
        message: 'Приложение закроется и перезапустится с новой версией…',
      );
      if (Platform.environment['FLUTTER_TEST'] != 'true') {
        // The PowerShell script waits for this process to exit, then swaps files and relaunches.
        Timer(const Duration(milliseconds: 700), () => exit(0));
      }
      return 'windows_restarting';
    }
    final platform = ref.read(platformServicesProvider);
    final result = await platform.installAndroidUpdate(download.path);
    switch (result) {
      case 'permission_required':
        state = state.copyWith(
          pendingInstallPath: download.path,
          message:
              'Разрешите установку обновлений для OmniMusic в настройках Android — '
              'после возврата установка продолжится автоматически.',
        );
        await platform.openInstallPermissionSettings();
        return result;
      case 'started':
        state = state.copyWith(
          clearPendingInstall: true,
          message: 'Открыт системный установщик. Подтвердите обновление.',
        );
        return result;
      default:
        state = state.copyWith(
          error: 'Не удалось запустить установщик Android ($result)',
        );
        return result;
    }
  }

  /// Retries the pending Android installation after the user returns from the permission screen.
  Future<void> retryPendingInstall() async {
    final path = state.pendingInstallPath;
    if (path == null || !Platform.isAndroid) return;
    if (!File(path).existsSync()) {
      state = state.copyWith(
        clearPendingInstall: true,
        error:
            'Файл обновления больше не существует, скачайте обновление заново',
      );
      return;
    }
    final platform = ref.read(platformServicesProvider);
    final result = await platform.installAndroidUpdate(path);
    if (result == 'started') {
      state = state.copyWith(
        clearPendingInstall: true,
        message: 'Открыт системный установщик. Подтвердите обновление.',
      );
    } else if (result == 'permission_required') {
      state = state.copyWith(message: 'Разрешение на установку ещё не выдано');
    } else {
      state = state.copyWith(
        clearPendingInstall: true,
        error: 'Не удалось запустить установщик Android ($result)',
      );
    }
  }

  void dismiss(String version) {
    state = state.copyWith(dismissedVersion: version);
  }

  void clearError() => state = state.copyWith(clearError: true);
}

final updateControllerProvider =
    NotifierProvider<UpdateController, UpdateState>(UpdateController.new);

/// Convenience used by settings: installs a verified download through the controller logic.
Future<String> installUpdatePackage(
  WidgetRef ref,
  rust.UpdateDownload download,
) {
  return ref
      .read(updateControllerProvider.notifier)
      .installDownloaded(download);
}
