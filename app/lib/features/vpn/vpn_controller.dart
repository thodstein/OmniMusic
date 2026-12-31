import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/core_bridge.dart';
import '../../core/vpn_secret_store.dart';
import '../../src/rust/api.dart' as rust;

class VpnUiState {
  const VpnUiState({
    required this.status,
    this.mode = rust.VpnMode.auto,
    this.port = 10808,
    this.nodes = const [],
    this.subscriptionUrl = '',
    this.hasSavedNodes = false,
    this.busy = false,
    this.initialized = false,
    this.error,
  });

  final rust.VpnStatus status;
  final rust.VpnMode mode;
  final int port;
  final List<rust.VpnNodeSummary> nodes;
  final String subscriptionUrl;
  final bool hasSavedNodes;
  final bool busy;
  final bool initialized;
  final String? error;

  bool get isRunning => status.state == rust.VpnState.running;
  bool get isStarting => status.state == rust.VpnState.starting;
  int? get activePort => isRunning ? status.proxyPort : null;

  VpnUiState copyWith({
    rust.VpnStatus? status,
    rust.VpnMode? mode,
    int? port,
    List<rust.VpnNodeSummary>? nodes,
    String? subscriptionUrl,
    bool? hasSavedNodes,
    bool? busy,
    bool? initialized,
    String? error,
    bool clearError = false,
  }) {
    return VpnUiState(
      status: status ?? this.status,
      mode: mode ?? this.mode,
      port: port ?? this.port,
      nodes: nodes ?? this.nodes,
      subscriptionUrl: subscriptionUrl ?? this.subscriptionUrl,
      hasSavedNodes: hasSavedNodes ?? this.hasSavedNodes,
      busy: busy ?? this.busy,
      initialized: initialized ?? this.initialized,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class VpnController extends Notifier<VpnUiState> {
  static const MethodChannel _nativeChannel = MethodChannel(
    'dev.thodstein.omnimusic/native',
  );

  late CoreBridge _bridge;
  late VpnSecretStore _secrets;
  String? _savedPayload;
  bool _busy = false;

  @override
  VpnUiState build() {
    _bridge = ref.watch(coreBridgeProvider);
    _secrets = ref.watch(vpnSecretStoreProvider);
    rust.VpnStatus initial;
    try {
      initial = _bridge.vpnStatus();
    } catch (_) {
      initial = _fallbackStatus();
    }
    return VpnUiState(status: initial);
  }

  rust.VpnStatus _fallbackStatus() {
    return rust.VpnStatus(
      state: rust.VpnState.stopped,
      mode: rust.VpnMode.auto,
      proxyHost: '127.0.0.1',
      proxyPort: 0,
      nodeCount: BigInt.zero,
    );
  }

  Future<void> initialize() async {
    if (state.initialized || _busy) return;
    _busy = true;
    state = state.copyWith(busy: true, clearError: true);
    try {
      final storedMode = await _secrets.readMode();
      final storedPort = await _secrets.readPort();
      final storedNodes = await _secrets.readNodes();
      final subscription = await _secrets.readSubscriptionUrl() ?? '';
      final mode = _modeFromString(storedMode) ?? rust.VpnMode.auto;
      final port = storedPort ?? 10808;
      _savedPayload = storedNodes;

      String? binaryPath;
      if (Platform.isAndroid) {
        try {
          final nativeDir = await _nativeChannel.invokeMethod<String>(
            'nativeLibraryDir',
          );
          if (nativeDir != null && nativeDir.isNotEmpty) {
            binaryPath = '$nativeDir/libsingbox.so';
          }
        } catch (error) {
          debugPrint('OmniMusic: nativeLibraryDir lookup failed: $error');
        }
        // Android has no writable system temp dir: sing-box config/log live in app cache.
        try {
          final cacheDir = await getTemporaryDirectory();
          _bridge.vpnSetTempDir(cacheDir.path);
        } catch (error) {
          debugPrint('OmniMusic: VPN temp dir lookup failed: $error');
        }
      } else if (Platform.isWindows) {
        binaryPath = _bridge.vpnResolveBinary();
      }

      rust.VpnStatus status = _bridge.vpnStatus();
      String? error;
      try {
        status = await _bridge.vpnInitialize(binaryPath: binaryPath);
      } catch (e) {
        error = e.toString();
      }
      var nodes = <rust.VpnNodeSummary>[];
      if (storedNodes != null && storedNodes.trim().isNotEmpty) {
        try {
          nodes = await _bridge.vpnSetNodes(storedNodes);
          status = _bridge.vpnStatus();
        } catch (e) {
          error = e.toString();
        }
      } else {
        try {
          nodes = _bridge.vpnNodes();
        } catch (error) {
          // Node list refresh is best-effort; keep the previous snapshot.
          debugPrint('OmniMusic: VPN nodes refresh skipped: $error');
        }
      }
      state = state.copyWith(
        status: status,
        mode: mode,
        port: port,
        nodes: nodes,
        subscriptionUrl: subscription,
        hasSavedNodes: storedNodes != null && storedNodes.trim().isNotEmpty,
        initialized: true,
        busy: false,
        error: error,
      );
    } catch (e) {
      state = state.copyWith(
        busy: false,
        initialized: true,
        error: e.toString(),
      );
    } finally {
      _busy = false;
    }
  }

  Future<void> setMode(rust.VpnMode mode) async {
    await _secrets.writeMode(_modeToString(mode));
    final wasRunning = state.isRunning;
    state = state.copyWith(mode: mode, clearError: true);
    if (wasRunning) {
      // Restart the loopback proxy so sing-box picks up the new routing mode. DIRECT stops
      // the proxy instead of trying to start it (the sidecar never runs in DirectOnly).
      await toggle();
      if (mode != rust.VpnMode.directOnly &&
          state.status.state == rust.VpnState.stopped) {
        await toggle();
      }
    }
  }

  Future<void> setPort(int port) async {
    if (port < 1024 || port > 65535) {
      state = state.copyWith(error: 'Порт должен быть в диапазоне 1024–65535');
      return;
    }
    await _secrets.writePort(port);
    state = state.copyWith(port: port, clearError: true);
  }

  Future<void> toggle() async {
    if (_busy) return;
    _busy = true;
    state = state.copyWith(busy: true, clearError: true);
    try {
      if (!state.initialized) {
        _busy = false;
        await initialize();
        _busy = true;
        state = state.copyWith(busy: true);
      }
      final currentlyActive =
          state.status.state == rust.VpnState.running ||
          state.status.state == rust.VpnState.starting;
      rust.VpnStatus status;
      if (currentlyActive) {
        status = await _bridge.vpnStop();
      } else {
        status = await _bridge.vpnStart(
          mode: state.mode,
          port: state.port,
          nodePayload: _savedPayload,
        );
      }
      var nodes = state.nodes;
      try {
        nodes = _bridge.vpnNodes();
      } catch (error) {
        // Node list refresh is best-effort; keep the previous snapshot.
        debugPrint('OmniMusic: VPN nodes refresh skipped: $error');
      }
      state = state.copyWith(
        status: status,
        nodes: nodes,
        busy: false,
        error: status.state == rust.VpnState.error ? status.lastError : null,
        clearError:
            status.state != rust.VpnState.error && status.lastError == null,
      );
    } catch (e) {
      rust.VpnStatus status;
      try {
        status = _bridge.vpnStatus();
      } catch (_) {
        status = state.status;
      }
      state = state.copyWith(status: status, busy: false, error: e.toString());
    } finally {
      _busy = false;
    }
  }

  Future<void> saveNodes(String payload, {String? subscriptionUrl}) async {
    if (!state.initialized) {
      await initialize();
    }
    final trimmed = payload.trim();
    if (trimmed.isEmpty) {
      state = state.copyWith(error: 'Вставьте ссылки узлов или sing-box JSON');
      return;
    }
    state = state.copyWith(busy: true, clearError: true);
    try {
      final nodes = await _bridge.vpnSetNodes(trimmed);
      await _secrets.writeNodes(trimmed);
      _savedPayload = trimmed;
      if (subscriptionUrl != null) {
        final url = subscriptionUrl.trim();
        await _secrets.writeSubscriptionUrl(url);
        state = state.copyWith(subscriptionUrl: url);
      }
      state = state.copyWith(
        nodes: nodes,
        hasSavedNodes: true,
        busy: false,
        status: _bridge.vpnStatus(),
        clearError: true,
      );
    } catch (e) {
      state = state.copyWith(busy: false, error: e.toString());
    }
  }

  /// Refreshes a subscription (if configured), measures node latency, picks the fastest node and
  /// restarts the proxy when it was running.
  Future<void> refreshAndSelectFastest() async {
    if (!state.initialized) {
      await initialize();
    }
    if (_busy) return;
    final url = state.subscriptionUrl.trim();
    if (url.isEmpty && state.nodes.isEmpty) {
      state = state.copyWith(
        error: 'Укажите URL подписки или сохраните список узлов',
      );
      return;
    }
    _busy = true;
    final wasRunning = state.isRunning;
    state = state.copyWith(busy: true, clearError: true);
    try {
      var nodes = state.nodes;
      if (url.isNotEmpty) {
        final payload = await _bridge.vpnFetchSubscription(url);
        await _secrets.writeNodes(payload);
        _savedPayload = payload;
        nodes = await _bridge.vpnSetNodes(payload);
        state = state.copyWith(hasSavedNodes: true);
      }
      final fastest = await _bridge.vpnSelectFastestNode();
      nodes = _bridge.vpnNodes();
      var status = _bridge.vpnStatus();
      if (wasRunning) {
        await _bridge.vpnStop();
        status = await _bridge.vpnStart(
          mode: state.mode,
          port: state.port,
          nodePayload: null,
        );
      }
      if (nodes.isEmpty) {
        try {
          nodes = _bridge.vpnNodes();
        } catch (error) {
          // Node list load is best-effort; the caller still gets the status.
          debugPrint('OmniMusic: VPN nodes load skipped: $error');
        }
      }
      state = state.copyWith(
        nodes: nodes,
        status: status,
        busy: false,
        error: fastest == null
            ? 'Ни один узел не ответил на проверку задержки'
            : null,
        clearError: fastest != null,
      );
    } catch (e) {
      _busy = false;
      rust.VpnStatus status;
      try {
        status = _bridge.vpnStatus();
      } catch (_) {
        status = state.status;
      }
      state = state.copyWith(status: status, busy: false, error: e.toString());
    } finally {
      _busy = false;
    }
  }

  Future<void> refreshStatus() async {
    try {
      final nodes = _bridge.vpnNodes();
      final status = _bridge.vpnStatus();
      state = state.copyWith(status: status, nodes: nodes, busy: false);
    } catch (error) {
      // Status polling is best-effort; the next poll refreshes the state.
      debugPrint('OmniMusic: VPN status refresh skipped: $error');
    }
  }

  static String _modeToString(rust.VpnMode mode) {
    switch (mode) {
      case rust.VpnMode.auto:
        return 'auto';
      case rust.VpnMode.vpnOnly:
        return 'vpnOnly';
      case rust.VpnMode.directOnly:
        return 'directOnly';
    }
  }

  static rust.VpnMode? _modeFromString(String? value) {
    switch (value) {
      case 'auto':
        return rust.VpnMode.auto;
      case 'vpnOnly':
        return rust.VpnMode.vpnOnly;
      case 'directOnly':
        return rust.VpnMode.directOnly;
      default:
        return null;
    }
  }
}

final vpnControllerProvider = NotifierProvider<VpnController, VpnUiState>(
  VpnController.new,
);
