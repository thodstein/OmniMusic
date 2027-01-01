import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../core/secret_store.dart';
import '../../src/rust/api.dart' as rust;
import '../library/local_library_controller.dart';
import '../player/player_controller.dart';
import '../vpn/vpn_controller.dart';

// ---- Validation helpers (shared by controllers, dialogs and tests) -------------------------

final RegExp _pluginSlugPattern = RegExp(
  r'^[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?$',
);
final RegExp _trustedKeyIdPattern = RegExp(r'^[A-Za-z0-9._-]{1,64}$');
final RegExp _hex64Pattern = RegExp(r'^[0-9a-fA-F]{64}$');
final RegExp _discordClientIdPattern = RegExp(r'^\d{10,25}$');

/// Lowercase plugin id slug accepted by the Rust plugin store (`a-z`, `0-9`, `-`, 1..=64).
bool isValidPluginSlug(String raw) => _pluginSlugPattern.hasMatch(raw.trim());

/// Trusted publisher key id (`[A-Za-z0-9._-]`, 1..=64), matching `is_valid_key_id` in Rust.
bool isValidTrustedKeyId(String raw) =>
    _trustedKeyIdPattern.hasMatch(raw.trim());

/// Returns a Russian error message when [raw] is not a 64-character hex ed25519 key.
String? trustedKeyHexError(String raw) {
  final hex = raw.replaceAll(RegExp(r'\s+'), '');
  if (hex.isEmpty) return 'Укажите публичный ключ (64 hex-символа)';
  if (!_hex64Pattern.hasMatch(hex)) {
    return 'Публичный ключ должен состоять из 64 hex-символов (32 байта ed25519)';
  }
  return null;
}

/// Normalizes a validated public key hex string (strips whitespace, lowercases).
String normalizeTrustedKeyHex(String raw) =>
    raw.replaceAll(RegExp(r'\s+'), '').toLowerCase();

/// Discord Application ID is a snowflake-like numeric id from the Developer Portal.
bool isValidDiscordClientId(String raw) =>
    _discordClientIdPattern.hasMatch(raw.trim());

String _describeError(Object error) {
  final text = error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.isEmpty) return error.runtimeType.toString();
  return text.length <= 240 ? text : '${text.substring(0, 240)}…';
}

Map<String, dynamic> _decodeMap(String raw, String label) {
  if (raw.trim().isEmpty) throw FormatException('$label: пустой ответ ядра');
  final Object? decoded = jsonDecode(raw);
  if (decoded is! Map) {
    throw FormatException('$label: ожидался JSON-объект');
  }
  return decoded.cast<String, dynamic>();
}

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

double? _asDouble(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim());
  return null;
}

// ---- Models --------------------------------------------------------------------------------

/// One entry of `<storageRoot>/plugins/trusted_keys.json`.
class TrustedPluginKey {
  const TrustedPluginKey({required this.id, required this.publicKeyHex});

  final String id;
  final String publicKeyHex;

  Map<String, dynamic> toJson() => {'id': id, 'public_key_hex': publicKeyHex};
}

/// Mirror of Rust `plugins::InstalledPlugin` JSON.
class PluginInfo {
  const PluginInfo({
    required this.id,
    required this.name,
    required this.version,
    required this.capabilities,
    required this.enabled,
    required this.signedBy,
    required this.installedAtMs,
    required this.path,
  });

  final String id;
  final String name;
  final String version;
  final List<String> capabilities;
  final bool enabled;
  final String signedBy;
  final int installedAtMs;
  final String path;

  factory PluginInfo.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString().trim();
    if (id.isEmpty) {
      throw const FormatException('Плагин: отсутствует id');
    }
    final rawCapabilities = json['capabilities'];
    final capabilities = rawCapabilities is List
        ? [for (final entry in rawCapabilities) entry.toString()]
        : const <String>[];
    return PluginInfo(
      id: id,
      name: (json['name'] ?? id).toString(),
      version: (json['version'] ?? '').toString(),
      capabilities: capabilities,
      enabled: json['enabled'] == true,
      signedBy: (json['signed_by'] ?? '').toString(),
      installedAtMs: _asInt(json['installed_at_ms']) ?? 0,
      path: (json['path'] ?? '').toString(),
    );
  }
}

/// Mirror of Rust `cast::CastDevice` (SSDP response).
class CastDeviceInfo {
  const CastDeviceInfo({
    required this.usn,
    required this.st,
    required this.location,
    this.cacheControl,
    this.server,
    this.address,
  });

  final String usn;
  final String st;
  final String location;
  final String? cacheControl;
  final String? server;
  final String? address;

  factory CastDeviceInfo.fromJson(Map<String, dynamic> json) {
    final location = (json['location'] ?? '').toString().trim();
    if (location.isEmpty) {
      throw const FormatException('Устройство DLNA: отсутствует location');
    }
    String? optional(String key) {
      final value = json[key];
      if (value == null) return null;
      final text = value.toString().trim();
      return text.isEmpty ? null : text;
    }

    return CastDeviceInfo(
      usn: (json['usn'] ?? '').toString(),
      st: (json['st'] ?? '').toString(),
      location: location,
      cacheControl: optional('cache_control'),
      server: optional('server'),
      address: optional('address'),
    );
  }
}

/// Mirror of Rust `cast::DeviceDescription`.
class CastDeviceDescription {
  const CastDeviceDescription({
    required this.location,
    required this.friendlyName,
    required this.manufacturer,
    required this.modelName,
    required this.udn,
    required this.deviceType,
  });

  final String location;
  final String friendlyName;
  final String manufacturer;
  final String modelName;
  final String udn;
  final String deviceType;

  factory CastDeviceDescription.fromJson(Map<String, dynamic> json) {
    return CastDeviceDescription(
      location: (json['location'] ?? '').toString(),
      friendlyName: (json['friendly_name'] ?? '').toString(),
      manufacturer: (json['manufacturer'] ?? '').toString(),
      modelName: (json['model_name'] ?? '').toString(),
      udn: (json['udn'] ?? '').toString(),
      deviceType: (json['device_type'] ?? '').toString(),
    );
  }
}

/// Mirror of Rust `cast::TransportInfo`.
class CastTransportInfo {
  const CastTransportInfo({
    required this.state,
    required this.status,
    this.mediaDuration,
    this.currentUri,
  });

  final String state;
  final String status;
  final String? mediaDuration;
  final String? currentUri;

  factory CastTransportInfo.fromJson(Map<String, dynamic> json) {
    String? optional(String key) {
      final value = json[key];
      if (value == null) return null;
      final text = value.toString().trim();
      return text.isEmpty ? null : text;
    }

    return CastTransportInfo(
      state: (json['state'] ?? '').toString(),
      status: (json['status'] ?? '').toString(),
      mediaDuration: optional('media_duration'),
      currentUri: optional('current_uri'),
    );
  }
}

// ---- State ---------------------------------------------------------------------------------

class PluginsState {
  const PluginsState({
    this.loading = false,
    this.busy = false,
    this.items = const [],
    this.trustedKeys = const [],
    this.error,
    this.info,
  });

  final bool loading;
  final bool busy;
  final List<PluginInfo> items;
  final List<TrustedPluginKey> trustedKeys;
  final String? error;
  final String? info;

  PluginsState copyWith({
    bool? loading,
    bool? busy,
    List<PluginInfo>? items,
    List<TrustedPluginKey>? trustedKeys,
    String? error,
    bool clearError = false,
    String? info,
    bool clearInfo = false,
  }) {
    return PluginsState(
      loading: loading ?? this.loading,
      busy: busy ?? this.busy,
      items: items ?? this.items,
      trustedKeys: trustedKeys ?? this.trustedKeys,
      error: clearError ? null : (error ?? this.error),
      info: clearInfo ? null : (info ?? this.info),
    );
  }
}

class CastState {
  const CastState({
    this.discovering = false,
    this.busy = false,
    this.devices = const [],
    this.selected,
    this.description,
    this.serverBaseUrl,
    this.serverPort,
    this.mediaUrl,
    this.mediaName,
    this.transport,
    this.volume,
    this.dialApps = const [],
    this.error,
    this.info,
  });

  final bool discovering;
  final bool busy;
  final List<CastDeviceInfo> devices;
  final CastDeviceInfo? selected;
  final CastDeviceDescription? description;
  final String? serverBaseUrl;
  final int? serverPort;
  final String? mediaUrl;
  final String? mediaName;
  final CastTransportInfo? transport;
  final int? volume;
  final List<String> dialApps;
  final String? error;
  final String? info;

  CastState copyWith({
    bool? discovering,
    bool? busy,
    List<CastDeviceInfo>? devices,
    CastDeviceInfo? selected,
    bool clearSelected = false,
    CastDeviceDescription? description,
    bool clearDescription = false,
    String? serverBaseUrl,
    int? serverPort,
    bool clearServer = false,
    String? mediaUrl,
    String? mediaName,
    bool clearMedia = false,
    CastTransportInfo? transport,
    bool clearTransport = false,
    int? volume,
    bool clearVolume = false,
    List<String>? dialApps,
    bool clearDialApps = false,
    String? error,
    bool clearError = false,
    String? info,
    bool clearInfo = false,
  }) {
    return CastState(
      discovering: discovering ?? this.discovering,
      busy: busy ?? this.busy,
      devices: devices ?? this.devices,
      selected: clearSelected ? null : (selected ?? this.selected),
      description: clearDescription ? null : (description ?? this.description),
      serverBaseUrl: clearServer ? null : (serverBaseUrl ?? this.serverBaseUrl),
      serverPort: clearServer ? null : (serverPort ?? this.serverPort),
      mediaUrl: clearMedia ? null : (mediaUrl ?? this.mediaUrl),
      mediaName: clearMedia ? null : (mediaName ?? this.mediaName),
      transport: clearTransport ? null : (transport ?? this.transport),
      volume: clearVolume ? null : (volume ?? this.volume),
      dialApps: clearDialApps ? const [] : (dialApps ?? this.dialApps),
      error: clearError ? null : (error ?? this.error),
      info: clearInfo ? null : (info ?? this.info),
    );
  }
}

class MpdUiState {
  const MpdUiState({
    this.loaded = false,
    this.enabled = false,
    this.running = false,
    this.configuredPort = 6600,
    this.boundPort,
    this.error,
    this.info,
  });

  final bool loaded;
  final bool enabled;
  final bool running;
  final int configuredPort;
  final int? boundPort;
  final String? error;
  final String? info;

  MpdUiState copyWith({
    bool? loaded,
    bool? enabled,
    bool? running,
    int? configuredPort,
    int? boundPort,
    bool clearBoundPort = false,
    String? error,
    bool clearError = false,
    String? info,
    bool clearInfo = false,
  }) {
    return MpdUiState(
      loaded: loaded ?? this.loaded,
      enabled: enabled ?? this.enabled,
      running: running ?? this.running,
      configuredPort: configuredPort ?? this.configuredPort,
      boundPort: clearBoundPort ? null : (boundPort ?? this.boundPort),
      error: clearError ? null : (error ?? this.error),
      info: clearInfo ? null : (info ?? this.info),
    );
  }
}

class ExtensionsState {
  const ExtensionsState({
    this.plugins = const PluginsState(),
    this.cast = const CastState(),
    this.mpd = const MpdUiState(),
  });

  final PluginsState plugins;
  final CastState cast;
  final MpdUiState mpd;

  ExtensionsState copyWith({
    PluginsState? plugins,
    CastState? cast,
    MpdUiState? mpd,
  }) {
    return ExtensionsState(
      plugins: plugins ?? this.plugins,
      cast: cast ?? this.cast,
      mpd: mpd ?? this.mpd,
    );
  }
}

// ---- Extensions controller ------------------------------------------------------------------

class ExtensionsController extends Notifier<ExtensionsState> {
  static const int defaultMpdPort = 6600;

  late CoreBridge _bridge;
  late SecretStore _secrets;
  late String _storageRoot;

  bool _initialized = false;
  bool _initializing = false;
  bool _mpdRunning = false;
  bool _mpdStopped = false;
  bool _mpdStarting = false;
  bool _mpdTickBusy = false;
  bool _castServerRunning = false;
  int _castOperation = 0;
  bool _dialRefreshActive = false;
  Timer? _mpdTimer;

  String get _pluginsDir => p.join(_storageRoot, 'plugins');
  String get _trustedKeysPath => p.join(_pluginsDir, 'trusted_keys.json');

  @override
  ExtensionsState build() {
    _bridge = ref.watch(coreBridgeProvider);
    _secrets = ref.watch(secretStoreProvider);
    _storageRoot = ref.watch(storageRootProvider);
    ref.onDispose(() {
      _mpdTimer?.cancel();
      _mpdTimer = null;
      if (_mpdRunning) {
        _mpdRunning = false;
        try {
          _bridge.mpdStop();
        } catch (error) {
          debugPrint(
            'OmniMusic: MPD dispose stop skipped: ${error.runtimeType}',
          );
        }
      }
      if (_castServerRunning) {
        _castServerRunning = false;
        unawaited(_stopCastServerQuietly());
      }
    });
    return const ExtensionsState();
  }

  void _setPlugins(PluginsState next) {
    if (!ref.mounted) return;
    state = state.copyWith(plugins: next);
  }

  void _setCast(CastState next) {
    if (!ref.mounted) return;
    state = state.copyWith(cast: next);
  }

  void _setMpd(MpdUiState next) {
    if (!ref.mounted) return;
    state = state.copyWith(mpd: next);
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    return (proxyPort == null ? rust.VpnMode.directOnly : vpn.mode, proxyPort);
  }

  /// Loads plugin/MPD settings and starts the app-wide Discord config once per route.
  Future<void> initialize() async {
    if (_initialized || _initializing) {
      // Re-entering the screen after [shutdownPage] restores the persisted MPD server.
      if (_initialized &&
          !_initializing &&
          state.mpd.enabled &&
          !state.mpd.running) {
        await startMpd(port: state.mpd.configuredPort);
      }
      return;
    }
    _initializing = true;
    try {
      await _initializePlugins();
      await _initializeMpd();
      unawaited(ref.read(discordConfigProvider.notifier).initialize());
    } finally {
      _initialized = true;
      _initializing = false;
    }
  }

  /// Releases page-scoped resources (MPD timer/server and cast media server) when the
  /// Extensions screen is closed. Persisted `mpd.enabled` stays set so the server starts
  /// again the next time the screen is opened.
  void shutdownPage() {
    _mpdTimer?.cancel();
    _mpdTimer = null;
    if (_mpdRunning) {
      _mpdRunning = false;
      try {
        _bridge.mpdStop();
      } catch (error) {
        debugPrint(
          'OmniMusic: MPD stop on leave skipped: ${error.runtimeType}',
        );
      }
      _setMpd(state.mpd.copyWith(running: false, clearBoundPort: true));
    }
    if (_castServerRunning) {
      _castServerRunning = false;
      unawaited(_stopCastServerQuietly());
      _setCast(
        state.cast.copyWith(
          clearServer: true,
          clearMedia: true,
          clearTransport: true,
          clearVolume: true,
        ),
      );
    }
  }

  // ---- Plugins -----------------------------------------------------------------------------

  Future<void> _initializePlugins() async {
    _setPlugins(
      state.plugins.copyWith(loading: true, clearError: true, clearInfo: true),
    );
    String? warning;
    try {
      final dir = Directory(_pluginsDir);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final loaded = await _readTrustedKeys();
      warning = loaded.warning;
      _configurePlugins(keys: loaded.keys);
      final items = _parsePluginList(_bridge.pluginsList());
      _setPlugins(
        state.plugins.copyWith(
          trustedKeys: loaded.keys,
          items: items,
          loading: false,
          clearError: true,
        ),
      );
    } catch (error) {
      _setPlugins(
        state.plugins.copyWith(
          loading: false,
          error: 'Плагины: ${_describeError(error)}',
        ),
      );
      return;
    }
    if (warning != null) {
      _setPlugins(state.plugins.copyWith(error: warning));
    }
  }

  void _configurePlugins({List<TrustedPluginKey>? keys}) {
    final (mode, socksPort) = _route();
    final payload = jsonEncode([
      for (final key in keys ?? state.plugins.trustedKeys) key.toJson(),
    ]);
    _bridge.pluginsConfigure(
      dataDir: _pluginsDir,
      trustedKeysJson: payload,
      mode: mode,
      socksPort: socksPort,
    );
  }

  Future<({List<TrustedPluginKey> keys, String? warning})>
  _readTrustedKeys() async {
    final file = File(_trustedKeysPath);
    if (!await file.exists()) {
      return (keys: const <TrustedPluginKey>[], warning: null);
    }
    final raw = await file.readAsString();
    if (raw.trim().isEmpty) {
      return (keys: const <TrustedPluginKey>[], warning: null);
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return (
        keys: const <TrustedPluginKey>[],
        warning: 'Файл доверенных ключей повреждён: это не JSON',
      );
    }
    if (decoded is! List) {
      return (
        keys: const <TrustedPluginKey>[],
        warning: 'Файл доверенных ключей должен содержать JSON-массив',
      );
    }
    final keys = <TrustedPluginKey>[];
    final problems = <String>[];
    for (final entry in decoded) {
      if (entry is! Map) {
        problems.add('запись не является объектом');
        continue;
      }
      final map = entry.cast<String, dynamic>();
      final id = (map['id'] ?? '').toString().trim();
      final hex = (map['public_key_hex'] ?? map['public_key'] ?? '').toString();
      if (!isValidTrustedKeyId(id)) {
        problems.add('некорректный id «$id»');
        continue;
      }
      if (trustedKeyHexError(hex) != null) {
        problems.add('некорректный ключ для «$id»');
        continue;
      }
      if (keys.any((key) => key.id == id)) {
        problems.add('повторяющийся id «$id»');
        continue;
      }
      keys.add(
        TrustedPluginKey(id: id, publicKeyHex: normalizeTrustedKeyHex(hex)),
      );
    }
    return (
      keys: keys,
      warning: problems.isEmpty
          ? null
          : 'Доверенные ключи: пропущены ${problems.join('; ')}',
    );
  }

  Future<void> _writeTrustedKeys(List<TrustedPluginKey> keys) async {
    final dir = Directory(_pluginsDir);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final payload = const JsonEncoder.withIndent('  ')
        .convert([for (final key in keys) key.toJson()]);
    await File(_trustedKeysPath).writeAsString('$payload\n', flush: true);
  }

  List<PluginInfo> _parsePluginList(String raw) {
    if (raw.trim().isEmpty) return const <PluginInfo>[];
    final Object? decoded = jsonDecode(raw);
    if (decoded is! List) {
      throw const FormatException('Список плагинов: ожидался JSON-массив');
    }
    final out = <PluginInfo>[];
    for (final entry in decoded) {
      if (entry is! Map) {
        throw const FormatException('Список плагинов: элемент не объект');
      }
      out.add(PluginInfo.fromJson(entry.cast<String, dynamic>()));
    }
    return out;
  }

  PluginInfo _parsePlugin(String raw) {
    return PluginInfo.fromJson(_decodeMap(raw, 'Плагин'));
  }

  Future<void> refreshPlugins() async {
    _setPlugins(
      state.plugins.copyWith(loading: true, clearError: true, clearInfo: true),
    );
    try {
      final items = _parsePluginList(_bridge.pluginsList());
      _setPlugins(state.plugins.copyWith(items: items, loading: false));
    } catch (error) {
      _setPlugins(
        state.plugins.copyWith(
          loading: false,
          error: 'Список плагинов: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> setPluginEnabled(String id, bool enabled) async {
    _setPlugins(
      state.plugins.copyWith(busy: true, clearError: true, clearInfo: true),
    );
    try {
      final updated = _parsePlugin(
        _bridge.pluginsSetEnabled(id: id, enabled: enabled),
      );
      final items = [
        for (final item in state.plugins.items)
          item.id == updated.id ? updated : item,
      ];
      if (!items.any((item) => item.id == updated.id)) items.add(updated);
      _setPlugins(
        state.plugins.copyWith(
          items: items,
          busy: false,
          info:
              'Плагин «${updated.name}» ${updated.enabled ? 'включён' : 'выключен'}',
        ),
      );
    } catch (error) {
      _setPlugins(
        state.plugins.copyWith(
          busy: false,
          error: 'Плагин «$id»: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> removePlugin(String id) async {
    _setPlugins(
      state.plugins.copyWith(busy: true, clearError: true, clearInfo: true),
    );
    try {
      _bridge.pluginsRemove(id: id);
      final items = _parsePluginList(_bridge.pluginsList());
      _setPlugins(
        state.plugins.copyWith(
          items: items,
          busy: false,
          info: 'Плагин «$id» удалён',
        ),
      );
    } catch (error) {
      _setPlugins(
        state.plugins.copyWith(
          busy: false,
          error: 'Удаление плагина: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> installPluginFromDirectory(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      _setPlugins(state.plugins.copyWith(error: 'Укажите папку с плагином'));
      return;
    }
    _setPlugins(
      state.plugins.copyWith(busy: true, clearError: true, clearInfo: true),
    );
    try {
      final installed = _parsePlugin(_bridge.pluginsInstallDir(path: trimmed));
      final items = _parsePluginList(_bridge.pluginsList());
      _setPlugins(
        state.plugins.copyWith(
          items: items,
          busy: false,
          info: 'Плагин «${installed.name}» ${installed.version} установлен',
        ),
      );
    } catch (error) {
      _setPlugins(
        state.plugins.copyWith(
          busy: false,
          error: 'Установка плагина: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> installPluginFromRepository({
    required String indexUrl,
    required String pluginId,
  }) async {
    final url = indexUrl.trim();
    final id = pluginId.trim();
    final uri = Uri.tryParse(url);
    if (url.isEmpty ||
        uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      _setPlugins(
        state.plugins.copyWith(
          error: 'URL индекса должен начинаться с http:// или https://',
        ),
      );
      return;
    }
    if (!isValidPluginSlug(id)) {
      _setPlugins(
        state.plugins.copyWith(
          error: 'ID плагина: строчные латинские буквы, цифры и дефис (1–64 символа)',
        ),
      );
      return;
    }
    _setPlugins(
      state.plugins.copyWith(busy: true, clearError: true, clearInfo: true),
    );
    try {
      final (mode, socksPort) = _route();
      final installed = _parsePlugin(
        await _bridge.pluginsInstallRepository(
          indexUrl: url,
          pluginId: id,
          mode: mode,
          socksPort: socksPort,
        ),
      );
      final items = _parsePluginList(_bridge.pluginsList());
      _setPlugins(
        state.plugins.copyWith(
          items: items,
          busy: false,
          info:
              'Плагин «${installed.name}» ${installed.version} установлен из репозитория',
        ),
      );
    } catch (error) {
      _setPlugins(
        state.plugins.copyWith(
          busy: false,
          error: 'Установка из репозитория: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<bool> addTrustedKey({
    required String id,
    required String publicKeyHex,
  }) async {
    final keyId = id.trim();
    if (!isValidTrustedKeyId(keyId)) {
      _setPlugins(
        state.plugins.copyWith(
          error:
              'ID ключа: латинские буквы, цифры, «.», «_», «-» (1–64 символа)',
        ),
      );
      return false;
    }
    final hexError = trustedKeyHexError(publicKeyHex);
    if (hexError != null) {
      _setPlugins(state.plugins.copyWith(error: hexError));
      return false;
    }
    final previous = state.plugins.trustedKeys;
    if (previous.any((key) => key.id == keyId)) {
      _setPlugins(
        state.plugins.copyWith(error: 'Доверенный ключ «$keyId» уже добавлен'),
      );
      return false;
    }
    final next = [
      ...previous,
      TrustedPluginKey(
        id: keyId,
        publicKeyHex: normalizeTrustedKeyHex(publicKeyHex),
      ),
    ];
    try {
      await _writeTrustedKeys(next);
      try {
        _configurePlugins(keys: next);
      } catch (error) {
        // The Rust key validation rejected the key: roll back the file and manager.
        await _writeTrustedKeys(previous);
        try {
          _configurePlugins(keys: previous);
        } catch (rollbackError) {
          debugPrint(
            'OmniMusic: plugin reconfigure rollback failed: ${rollbackError.runtimeType}',
          );
        }
        rethrow;
      }
      _setPlugins(
        state.plugins.copyWith(
          trustedKeys: next,
          clearError: true,
          info: 'Доверенный ключ «$keyId» добавлен',
        ),
      );
      return true;
    } catch (error) {
      _setPlugins(
        state.plugins.copyWith(
          error: 'Доверенный ключ: ${_describeError(error)}',
        ),
      );
      return false;
    }
  }

  Future<bool> removeTrustedKey(String id) async {
    final previous = state.plugins.trustedKeys;
    final next = previous.where((key) => key.id != id).toList();
    if (next.length == previous.length) return false;
    try {
      await _writeTrustedKeys(next);
      try {
        _configurePlugins(keys: next);
      } catch (error) {
        await _writeTrustedKeys(previous);
        try {
          _configurePlugins(keys: previous);
        } catch (rollbackError) {
          debugPrint(
            'OmniMusic: plugin reconfigure rollback failed: ${rollbackError.runtimeType}',
          );
        }
        rethrow;
      }
      _setPlugins(
        state.plugins.copyWith(
          trustedKeys: next,
          clearError: true,
          info: 'Доверенный ключ «$id» удалён',
        ),
      );
      return true;
    } catch (error) {
      _setPlugins(
        state.plugins.copyWith(
          error: 'Удаление ключа: ${_describeError(error)}',
        ),
      );
      return false;
    }
  }

  // ---- Cast / DLNA -------------------------------------------------------------------------

  List<CastDeviceInfo> _parseCastDevices(String raw) {
    if (raw.trim().isEmpty) return const <CastDeviceInfo>[];
    final Object? decoded = jsonDecode(raw);
    if (decoded is! List) {
      throw const FormatException('Поиск устройств: ожидался JSON-массив');
    }
    final out = <CastDeviceInfo>[];
    for (final entry in decoded) {
      if (entry is! Map) {
        throw const FormatException('Поиск устройств: элемент не объект');
      }
      out.add(CastDeviceInfo.fromJson(entry.cast<String, dynamic>()));
    }
    return out;
  }

  Future<void> discoverCastDevices({int timeoutMs = 3000}) async {
    _setCast(
      state.cast.copyWith(discovering: true, clearError: true, clearInfo: true),
    );
    try {
      final raw = await _bridge.castDiscover(timeoutMs: timeoutMs);
      final devices = _parseCastDevices(raw);
      final selected = state.cast.selected;
      final stillPresent =
          selected != null &&
          devices.any((device) => device.location == selected.location);
      final wasDialBusy = _dialRefreshActive;
      if (!stillPresent) {
        _castOperation++;
        _dialRefreshActive = false;
      }
      _setCast(
        state.cast.copyWith(
          devices: devices,
          discovering: false,
          clearSelected: !stillPresent,
          clearDescription: !stillPresent,
          clearDialApps: !stillPresent,
          busy: wasDialBusy && !stillPresent ? false : null,
          info: devices.isEmpty
              ? 'Устройства DLNA не найдены'
              : 'Найдено устройств: ${devices.length}',
        ),
      );
    } catch (error) {
      _setCast(
        state.cast.copyWith(
          discovering: false,
          error: 'Поиск устройств: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> selectCastDevice(CastDeviceInfo device) async {
    final changingDevice = state.cast.selected?.location != device.location;
    final wasDialBusy = _dialRefreshActive;
    if (changingDevice) {
      // Invalidate an in-flight DIAL refresh of the previously selected device and release
      // the busy flag it owned so the new device's actions are not blocked.
      _castOperation++;
      _dialRefreshActive = false;
    }
    _setCast(
      state.cast.copyWith(
        selected: device,
        clearDescription: true,
        clearDialApps: true,
        clearError: true,
        clearInfo: true,
        busy: changingDevice && wasDialBusy ? false : null,
      ),
    );
    try {
      final raw = await _bridge.castDeviceInfo(locationUrl: device.location);
      final description = CastDeviceDescription.fromJson(
        _decodeMap(raw, 'Описание устройства'),
      );
      if (!ref.mounted || state.cast.selected?.location != device.location) {
        return;
      }
      _setCast(
        state.cast.copyWith(
          description: description,
          info: description.friendlyName.isEmpty
              ? 'Устройство выбрано'
              : 'Устройство: ${description.friendlyName}',
        ),
      );
    } catch (error) {
      if (!ref.mounted || state.cast.selected?.location != device.location) {
        return;
      }
      _setCast(
        state.cast.copyWith(
          error: 'Описание устройства: ${_describeError(error)}',
        ),
      );
    }
  }

  List<String> _parseDialApps(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const <String>[];
    final Object? decoded = jsonDecode(trimmed);
    if (decoded is! List) {
      throw const FormatException('DIAL-приложения: ожидался JSON-массив');
    }
    final out = <String>[];
    for (final entry in decoded) {
      if (entry is! String) {
        throw const FormatException('DIAL-приложения: элемент не строка');
      }
      final name = entry.trim();
      if (name.isNotEmpty && !out.contains(name)) out.add(name);
    }
    return out;
  }

  /// Loads the DIAL application list of the selected device.
  Future<void> refreshDialApps() async {
    final device = state.cast.selected;
    if (device == null) {
      _dialRefreshActive = false;
      _setCast(
        state.cast.copyWith(error: 'Выберите устройство DLNA', busy: false),
      );
      return;
    }
    final operation = ++_castOperation;
    _dialRefreshActive = true;
    _setCast(
      state.cast.copyWith(busy: true, clearError: true, clearInfo: true),
    );
    bool stale() =>
        !ref.mounted ||
        operation != _castOperation ||
        state.cast.selected?.location != device.location;
    void releaseBusy() {
      if (operation != _castOperation) return;
      _dialRefreshActive = false;
      if (!ref.mounted) return;
      if (state.cast.busy) {
        _setCast(state.cast.copyWith(busy: false));
      }
    }

    try {
      final raw = await _bridge.castDialApps(locationUrl: device.location);
      final apps = _parseDialApps(raw);
      if (stale()) {
        releaseBusy();
        return;
      }
      _dialRefreshActive = false;
      _setCast(
        state.cast.copyWith(
          dialApps: apps,
          busy: false,
          info: apps.isEmpty
              ? 'DIAL-приложения не найдены'
              : 'DIAL-приложений: ${apps.length}',
        ),
      );
    } catch (error) {
      if (stale()) {
        releaseBusy();
        return;
      }
      _dialRefreshActive = false;
      _setCast(
        state.cast.copyWith(
          busy: false,
          error: 'DIAL-приложения: ${_describeError(error)}',
        ),
      );
    }
  }

  /// Launches [app] on the selected DIAL device with an optional plain-text payload.
  Future<void> launchDialApp(String app, {String? payload}) async {
    final device = state.cast.selected;
    if (device == null) {
      _setCast(state.cast.copyWith(error: 'Выберите устройство DLNA'));
      return;
    }
    final name = app.trim();
    if (name.isEmpty) {
      _setCast(state.cast.copyWith(error: 'Укажите DIAL-приложение'));
      return;
    }
    final trimmedPayload = payload?.trim();
    final launchPayload = trimmedPayload == null || trimmedPayload.isEmpty
        ? null
        : trimmedPayload;
    _setCast(
      state.cast.copyWith(busy: true, clearError: true, clearInfo: true),
    );
    try {
      final raw = await _bridge.castDialLaunch(
        locationUrl: device.location,
        app: name,
        payload: launchPayload,
      );
      final map = _decodeMap(raw, 'DIAL-запуск');
      if (map['ok'] != true) {
        throw const FormatException(
          'DIAL-запуск: устройство не подтвердило запуск',
        );
      }
      if (!ref.mounted) return;
      _setCast(
        state.cast.copyWith(
          busy: false,
          info: 'Запущено DIAL-приложение: $name',
        ),
      );
    } catch (error) {
      _setCast(
        state.cast.copyWith(
          busy: false,
          error: 'DIAL-запуск: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> startCastMediaServer() async {
    _setCast(
      state.cast.copyWith(busy: true, clearError: true, clearInfo: true),
    );
    try {
      final raw = await _bridge.castMediaServerStart(port: 0);
      final map = _decodeMap(raw, 'Каст-медиасервер');
      final port = _asInt(map['port']) ?? 0;
      final baseUrl = (map['base_url'] ?? '').toString().trim();
      if (port <= 0 || baseUrl.isEmpty) {
        throw const FormatException(
          'Каст-медиасервер: некорректный ответ ядра',
        );
      }
      _castServerRunning = true;
      _setCast(
        state.cast.copyWith(
          serverBaseUrl: baseUrl,
          serverPort: port,
          busy: false,
          info: 'Медиасервер запущен: $baseUrl',
        ),
      );
    } catch (error) {
      _setCast(
        state.cast.copyWith(
          busy: false,
          error: 'Медиасервер: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> stopCastMediaServer() async {
    _setCast(
      state.cast.copyWith(busy: true, clearError: true, clearInfo: true),
    );
    try {
      final stopped = await _bridge.castMediaServerStop();
      _castServerRunning = false;
      _setCast(
        state.cast.copyWith(
          busy: false,
          clearServer: true,
          clearMedia: true,
          info: stopped
              ? 'Медиасервер остановлен'
              : 'Медиасервер не был запущен',
        ),
      );
    } catch (error) {
      _setCast(
        state.cast.copyWith(
          busy: false,
          error: 'Медиасервер: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> _stopCastServerQuietly() async {
    try {
      await _bridge.castMediaServerStop();
    } catch (error) {
      debugPrint(
        'OmniMusic: cast media server stop skipped: ${error.runtimeType}',
      );
    }
  }

  Future<void> addCastLocalFile({
    required String name,
    required String path,
  }) async {
    final fileName = name.trim();
    final filePath = path.trim();
    if (fileName.isEmpty) {
      _setCast(state.cast.copyWith(error: 'Укажите имя файла для трансляции'));
      return;
    }
    if (filePath.isEmpty) {
      _setCast(
        state.cast.copyWith(error: 'Укажите путь к локальному аудиофайлу'),
      );
      return;
    }
    _setCast(
      state.cast.copyWith(busy: true, clearError: true, clearInfo: true),
    );
    try {
      final url = (await _bridge.castMediaServerAddFile(
        name: fileName,
        path: filePath,
      )).trim();
      if (url.isEmpty) {
        throw const FormatException('Медиасервер не вернул URL файла');
      }
      _setCast(
        state.cast.copyWith(
          mediaUrl: url,
          mediaName: fileName,
          busy: false,
          info: 'Файл доступен: $url',
        ),
      );
    } catch (error) {
      _setCast(
        state.cast.copyWith(
          busy: false,
          error: 'Файл для трансляции: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> addCastProxy({required String name, required String url}) async {
    final streamName = name.trim();
    final streamUrl = url.trim();
    if (streamName.isEmpty) {
      _setCast(state.cast.copyWith(error: 'Укажите имя потока для трансляции'));
      return;
    }
    final uri = Uri.tryParse(streamUrl);
    if (streamUrl.isEmpty ||
        uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      _setCast(
        state.cast.copyWith(
          error: 'URL потока должен начинаться с http:// или https://',
        ),
      );
      return;
    }
    _setCast(
      state.cast.copyWith(busy: true, clearError: true, clearInfo: true),
    );
    try {
      final lanUrl = (await _bridge.castMediaServerAddProxy(
        name: streamName,
        url: streamUrl,
      )).trim();
      if (lanUrl.isEmpty) {
        throw const FormatException('Медиасервер не вернул URL потока');
      }
      _setCast(
        state.cast.copyWith(
          mediaUrl: lanUrl,
          mediaName: streamName,
          busy: false,
          info: 'Поток доступен: $lanUrl',
        ),
      );
    } catch (error) {
      _setCast(
        state.cast.copyWith(
          busy: false,
          error: 'Поток для трансляции: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> playOnCastDevice() async {
    final cast = state.cast;
    final device = cast.selected;
    final uri = cast.mediaUrl?.trim();
    if (device == null) {
      _setCast(cast.copyWith(error: 'Выберите устройство DLNA'));
      return;
    }
    if (uri == null || uri.isEmpty) {
      _setCast(cast.copyWith(error: 'Сначала добавьте файл или поток'));
      return;
    }
    _setCast(cast.copyWith(busy: true, clearError: true, clearInfo: true));
    try {
      await _bridge.castControl(
        locationUrl: device.location,
        action: 'set_uri',
        argsJson: jsonEncode({'uri': uri}),
      );
      await _bridge.castControl(
        locationUrl: device.location,
        action: 'play',
        argsJson: '{}',
      );
      if (!ref.mounted) return;
      final label = state.cast.description?.friendlyName ?? device.location;
      _setCast(
        state.cast.copyWith(busy: false, info: 'Трансляция запущена: $label'),
      );
    } catch (error) {
      _setCast(
        state.cast.copyWith(
          busy: false,
          error: 'Трансляция: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> _runCastAction({
    required String action,
    String argsJson = '{}',
    String? successInfo,
  }) async {
    final device = state.cast.selected;
    if (device == null) {
      _setCast(state.cast.copyWith(error: 'Выберите устройство DLNA'));
      return;
    }
    _setCast(state.cast.copyWith(busy: true, clearError: true));
    try {
      await _bridge.castControl(
        locationUrl: device.location,
        action: action,
        argsJson: argsJson,
      );
      if (!ref.mounted) return;
      _setCast(
        state.cast.copyWith(
          busy: false,
          info: successInfo,
          clearInfo: successInfo == null,
        ),
      );
    } catch (error) {
      _setCast(
        state.cast.copyWith(
          busy: false,
          error: 'Cast $action: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> castPause() =>
      _runCastAction(action: 'pause', successInfo: 'Пауза на устройстве');

  Future<void> castStopPlayback() => _runCastAction(
    action: 'stop',
    successInfo: 'Воспроизведение на устройстве остановлено',
  );

  Future<void> castSeek(int seconds) {
    final target = seconds < 0 ? 0 : seconds;
    return _runCastAction(
      action: 'seek',
      argsJson: jsonEncode({'seconds': target}),
      successInfo: 'Перемотка: $target с',
    );
  }

  Future<void> refreshCastTransport() async {
    final device = state.cast.selected;
    if (device == null) {
      _setCast(state.cast.copyWith(error: 'Выберите устройство DLNA'));
      return;
    }
    _setCast(state.cast.copyWith(busy: true, clearError: true));
    try {
      final raw = await _bridge.castControl(
        locationUrl: device.location,
        action: 'transport_info',
        argsJson: '{}',
      );
      final transport = CastTransportInfo.fromJson(
        _decodeMap(raw, 'Состояние Cast'),
      );
      if (!ref.mounted) return;
      _setCast(state.cast.copyWith(transport: transport, busy: false));
    } catch (error) {
      _setCast(
        state.cast.copyWith(
          busy: false,
          error: 'Состояние Cast: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> castGetVolume() async {
    final device = state.cast.selected;
    if (device == null) {
      _setCast(state.cast.copyWith(error: 'Выберите устройство DLNA'));
      return;
    }
    _setCast(state.cast.copyWith(busy: true, clearError: true));
    try {
      final raw = await _bridge.castControl(
        locationUrl: device.location,
        action: 'volume',
        argsJson: '{}',
      );
      final map = _decodeMap(raw, 'Громкость Cast');
      final volume = _asInt(map['volume']);
      if (volume == null) {
        throw const FormatException('Устройство не сообщило громкость');
      }
      final clamped = volume.clamp(0, 100);
      if (!ref.mounted) return;
      _setCast(
        state.cast.copyWith(
          volume: clamped,
          busy: false,
          info: 'Громкость устройства: $clamped',
        ),
      );
    } catch (error) {
      _setCast(
        state.cast.copyWith(
          busy: false,
          error: 'Громкость Cast: ${_describeError(error)}',
        ),
      );
    }
  }

  Future<void> castSetVolume(int volume) async {
    final device = state.cast.selected;
    if (device == null) {
      _setCast(state.cast.copyWith(error: 'Выберите устройство DLNA'));
      return;
    }
    final value = volume.clamp(0, 100);
    _setCast(state.cast.copyWith(busy: true, clearError: true));
    try {
      await _bridge.castControl(
        locationUrl: device.location,
        action: 'volume',
        argsJson: jsonEncode({'set': value}),
      );
      if (!ref.mounted) return;
      _setCast(
        state.cast.copyWith(
          volume: value,
          busy: false,
          info: 'Громкость устройства: $value',
        ),
      );
    } catch (error) {
      _setCast(
        state.cast.copyWith(
          busy: false,
          error: 'Громкость Cast: ${_describeError(error)}',
        ),
      );
    }
  }

  // ---- MPD server --------------------------------------------------------------------------

  bool _isValidMpdPort(int port) => port >= 1024 && port <= 65535;

  Future<void> _initializeMpd() async {
    _setMpd(
      state.mpd.copyWith(loaded: false, clearError: true, clearInfo: true),
    );
    try {
      final enabledRaw = await _secrets.read('mpd.enabled');
      final portRaw = await _secrets.read('mpd.port');
      final enabled = enabledRaw == '1';
      final parsedPort = int.tryParse((portRaw ?? '').trim());
      final port = parsedPort != null && _isValidMpdPort(parsedPort)
          ? parsedPort
          : defaultMpdPort;
      final status = _decodeMap(_bridge.mpdStatusJson(), 'MPD статус');
      final runningNow = status['running'] == true;
      final statusPort = _asInt(status['port']) ?? 0;
      final hasBound = runningNow && statusPort > 0;
      _mpdRunning = runningNow;
      _setMpd(
        state.mpd.copyWith(
          loaded: true,
          enabled: enabled,
          configuredPort: port,
          running: runningNow,
          boundPort: hasBound ? statusPort : null,
          clearBoundPort: !hasBound,
        ),
      );
      if (enabled) {
        if (runningNow) {
          _startMpdTimer();
        } else {
          await startMpd(port: port);
        }
      } else if (runningNow) {
        _stopMpdQuietly();
        _setMpd(state.mpd.copyWith(running: false, clearBoundPort: true));
      }
    } catch (error) {
      _setMpd(
        state.mpd.copyWith(
          loaded: true,
          error: 'MPD: ${_describeError(error)}',
        ),
      );
    }
  }

  void _stopMpdQuietly() {
    _mpdTimer?.cancel();
    _mpdTimer = null;
    try {
      _bridge.mpdStop();
    } catch (error) {
      debugPrint('OmniMusic: MPD stop skipped: ${error.runtimeType}');
    }
    _mpdRunning = false;
  }

  void _startMpdTimer() {
    _mpdTimer?.cancel();
    _mpdTimer = Timer.periodic(const Duration(milliseconds: 400), (_) {
      unawaited(_mpdTick());
    });
  }

  Future<void> startMpd({int? port}) async {
    if (_mpdStarting) return;
    final effective = port ?? state.mpd.configuredPort;
    if (!_isValidMpdPort(effective)) {
      _setMpd(state.mpd.copyWith(error: 'Порт MPD: 1024–65535'));
      return;
    }
    _mpdStarting = true;
    _setMpd(state.mpd.copyWith(clearError: true, clearInfo: true));
    try {
      final raw = await _bridge.mpdStart(port: effective);
      final map = _decodeMap(raw, 'MPD');
      final bound = _asInt(map['port']) ?? 0;
      if (bound <= 0) {
        throw const FormatException('MPD не сообщил порт прослушивания');
      }
      _mpdRunning = true;
      _setMpd(
        state.mpd.copyWith(
          running: true,
          boundPort: bound,
          clearError: true,
          info: 'MPD запущен на 127.0.0.1:$bound',
        ),
      );
      _startMpdTimer();
    } catch (error) {
      _mpdRunning = false;
      _mpdTimer?.cancel();
      _mpdTimer = null;
      _setMpd(
        state.mpd.copyWith(
          running: false,
          clearBoundPort: true,
          error: 'MPD: ${_describeError(error)}',
        ),
      );
    } finally {
      _mpdStarting = false;
    }
  }

  Future<void> stopMpd() => setMpdEnabled(false);

  Future<void> setMpdEnabled(bool value) async {
    if (value == state.mpd.enabled && value == state.mpd.running) return;
    if (value) {
      final port = state.mpd.configuredPort;
      if (!_isValidMpdPort(port)) {
        _setMpd(state.mpd.copyWith(error: 'Порт MPD: 1024–65535'));
        return;
      }
      await _secrets.write('mpd.enabled', '1');
      _setMpd(
        state.mpd.copyWith(enabled: true, clearError: true, clearInfo: true),
      );
      await startMpd(port: port);
      if (ref.mounted && !state.mpd.running) {
        await _secrets.write('mpd.enabled', '0');
        _setMpd(state.mpd.copyWith(enabled: false));
      }
      return;
    }
    await _secrets.write('mpd.enabled', '0');
    _stopMpdQuietly();
    _setMpd(
      state.mpd.copyWith(
        enabled: false,
        running: false,
        clearBoundPort: true,
        clearError: true,
        info: 'MPD сервер остановлен',
      ),
    );
  }

  Future<void> setMpdPort(int port) async {
    if (!_isValidMpdPort(port)) {
      _setMpd(state.mpd.copyWith(error: 'Порт MPD: 1024–65535'));
      return;
    }
    await _secrets.write('mpd.port', '$port');
    if (!ref.mounted) return;
    final wasRunning = state.mpd.running;
    _setMpd(
      state.mpd.copyWith(
        configuredPort: port,
        clearError: true,
        clearInfo: true,
        info: wasRunning ? null : 'Порт MPD сохранён: $port',
      ),
    );
    if (wasRunning) {
      _stopMpdQuietly();
      await startMpd(port: port);
    }
  }

  void _setMpdError(String? message) {
    _setMpd(state.mpd.copyWith(error: message, clearError: message == null));
  }

  void _setMpdInfo(String message) {
    _setMpd(state.mpd.copyWith(error: null, clearError: true, info: message));
  }

  Future<void> _mpdTick() async {
    if (_mpdTickBusy || !ref.mounted) return;
    if (!state.mpd.enabled || !state.mpd.running) return;
    _mpdTickBusy = true;
    try {
      final player = ref.read(playerControllerProvider);
      if (player.audio.playing) _mpdStopped = false;
      await _bridge.mpdUpdateState(stateJson: _buildMpdStateJson(player));
      if (!ref.mounted) return;
      final rawCommands = _bridge.mpdPollCommands();
      final trimmed = rawCommands.trim();
      if (trimmed.isNotEmpty && trimmed != '[]') {
        await _applyMpdCommands(trimmed);
      }
    } catch (error) {
      _setMpdError('MPD: ${_describeError(error)}');
    } finally {
      _mpdTickBusy = false;
    }
  }

  String _buildMpdStateJson(PlayerState player) {
    final queue = <Map<String, dynamic>>[];
    for (var i = 0; i < player.queue.length; i++) {
      final item = player.queue[i];
      final duration = item.duration;
      queue.add({
        'id': i + 1,
        'file': _mpdFileFor(item),
        'title': item.title,
        'artist': item.artists.isEmpty ? null : item.artists.join(', '),
        'album': item.album,
        'duration_s': duration != null && duration.inSeconds > 0
            ? duration.inSeconds
            : null,
        'track': item.track?.trackNumber,
      });
    }
    final hasCurrent =
        player.currentIndex >= 0 && player.currentIndex < player.queue.length;
    final playing = hasCurrent && player.audio.playing;
    final playbackState = playing
        ? 'play'
        : ((!hasCurrent || _mpdStopped) ? 'stop' : 'pause');
    final elapsedMs = playbackState == 'stop'
        ? 0
        : player.audio.position.inMilliseconds;
    final volume = (player.volume.clamp(0.0, 1.0) * 100).floor().clamp(0, 100);
    final repeatMode = player.repeatMode;
    return jsonEncode({
      'state': playbackState,
      'volume': volume,
      'repeat': repeatMode != QueueRepeatMode.off,
      'random': player.shuffleEnabled,
      'single': repeatMode == QueueRepeatMode.one,
      'consume': player.consume,
      'current_index': hasCurrent ? player.currentIndex : null,
      'elapsed_s': elapsedMs <= 0 ? 0.0 : elapsedMs / 1000.0,
      'queue': queue,
    });
  }

  String _mpdFileFor(PlayerQueueItem item) {
    final localPath = item.localPath;
    if (localPath != null && localPath.trim().isNotEmpty) return localPath;
    if (item.kind == PlaybackKind.radio) {
      return item.id.startsWith('radio:') ? item.id : 'radio:${item.id}';
    }
    return 'omnimusic://track/${item.track?.id ?? item.id}';
  }

  Future<void> _applyMpdCommands(String raw) async {
    final Object? decoded = jsonDecode(raw);
    if (decoded is! List) {
      _setMpdError('MPD: команды должны быть JSON-массивом');
      return;
    }
    for (final entry in decoded) {
      if (entry is! Map) {
        _setMpdError('MPD: некорректная команда');
        continue;
      }
      final command = entry.cast<String, dynamic>();
      try {
        await _applyMpdCommand(command);
      } catch (error) {
        final name = (command['cmd'] ?? '').toString();
        _setMpdError('MPD $name: ${_describeError(error)}');
      }
    }
  }

  Future<void> _applyMpdCommand(Map<String, dynamic> command) async {
    final cmd = (command['cmd'] ?? '').toString().trim();
    switch (cmd) {
      case 'play':
        await _mpdPlay(_asInt(command['index']));
      case 'play_id':
        final id = _asInt(command['id']);
        if (id == null) {
          _setMpdError('MPD: play_id без корректного id');
          return;
        }
        await _mpdPlay(id - 1);
      case 'pause':
        await _mpdPause(command['value']);
      case 'stop':
        await _mpdStopPlayback();
      case 'next':
        _mpdStopped = false;
        await ref.read(playerControllerProvider.notifier).next();
      case 'previous':
        _mpdStopped = false;
        await ref.read(playerControllerProvider.notifier).previous();
      case 'seek':
        final index = _asInt(command['index']);
        final seconds = _asDouble(command['seconds']);
        if (index == null || seconds == null) {
          _setMpdError('MPD: некорректный seek');
          return;
        }
        await _mpdSeek(index, seconds);
      case 'seek_id':
        final id = _asInt(command['id']);
        final seconds = _asDouble(command['seconds']);
        if (id == null || seconds == null) {
          _setMpdError('MPD: некорректный seek_id');
          return;
        }
        await _mpdSeek(id - 1, seconds);
      case 'volume':
        final value = _asInt(command['value']);
        if (value == null) {
          _setMpdError('MPD: некорректная громкость');
          return;
        }
        final volume = value.clamp(0, 100);
        await ref
            .read(playerControllerProvider.notifier)
            .setVolume(volume / 100.0);
        _setMpdInfo('MPD: громкость $volume');
      case 'flags':
        _mpdApplyFlags(command);
      case 'shuffle':
        ref.read(playerControllerProvider.notifier).shuffleQueue();
      case 'delete':
        final index = _asInt(command['index']);
        if (index == null) {
          _setMpdError('MPD: некорректный delete');
          return;
        }
        await ref
            .read(playerControllerProvider.notifier)
            .removeFromQueue(index);
      case 'delete_id':
        final id = _asInt(command['id']);
        if (id == null) {
          _setMpdError('MPD: некорректный delete_id');
          return;
        }
        await ref
            .read(playerControllerProvider.notifier)
            .removeFromQueue(id - 1);
      case 'move':
        final from = _asInt(command['from']);
        final to = _asInt(command['to']);
        if (from == null || to == null) {
          _setMpdError('MPD: некорректный move');
          return;
        }
        final moved = ref
            .read(playerControllerProvider.notifier)
            .reorderQueue(from, to);
        if (!moved) {
          _setMpdError('MPD: не удалось переместить трек $from → $to');
        }
      case 'swap':
        final a = _asInt(command['a']);
        final b = _asInt(command['b']);
        if (a == null || b == null) {
          _setMpdError('MPD: некорректный swap');
          return;
        }
        _mpdSwap(a, b);
      case 'clear':
        _mpdStopped = false;
        await ref.read(playerControllerProvider.notifier).stop();
      case 'add':
        final uri = (command['uri'] ?? '').toString().trim();
        if (uri.isEmpty) {
          _setMpdError('MPD: пустой URI для add');
          return;
        }
        await _mpdAdd(uri);
      case 'update':
        await _mpdUpdateLibrary();
      default:
        _setMpdInfo('MPD: команда «$cmd» не поддерживается');
    }
  }

  Future<void> _mpdPlay(int? index) async {
    _mpdStopped = false;
    final controller = ref.read(playerControllerProvider.notifier);
    final snapshot = ref.read(playerControllerProvider);
    final queue = snapshot.queue;
    if (queue.isEmpty) {
      _setMpdInfo('MPD: очередь пуста');
      return;
    }
    if (index != null) {
      if (index < 0 || index >= queue.length) {
        _setMpdError('MPD: неверный индекс $index');
        return;
      }
      if (index == snapshot.currentIndex) {
        await controller.seek(Duration.zero);
        if (!ref.read(playerControllerProvider).audio.playing) {
          await controller.togglePlayPause();
        }
      } else {
        await controller.jumpTo(index);
      }
      return;
    }
    final current = snapshot.currentIndex;
    if (current < 0 || current >= queue.length) {
      await controller.jumpTo(0);
    } else if (!snapshot.audio.playing) {
      await controller.togglePlayPause();
    }
  }

  Future<void> _mpdPause(Object? value) async {
    final controller = ref.read(playerControllerProvider.notifier);
    final snapshot = ref.read(playerControllerProvider);
    final target = value is bool ? value : null;
    final playing = snapshot.audio.playing;
    final hasCurrent = snapshot.current != null;
    if (target == null) {
      if (!hasCurrent && snapshot.queue.isEmpty) {
        _setMpdInfo('MPD: очередь пуста');
        return;
      }
      await controller.togglePlayPause();
      _mpdStopped = false;
      return;
    }
    if (target && playing) {
      await controller.togglePlayPause();
      _mpdStopped = false;
      return;
    }
    if (!target && !playing) {
      if (!hasCurrent && snapshot.queue.isEmpty) {
        _setMpdInfo('MPD: очередь пуста');
        return;
      }
      await controller.togglePlayPause();
      _mpdStopped = false;
    }
  }

  Future<void> _mpdStopPlayback() async {
    _mpdStopped = true;
    final controller = ref.read(playerControllerProvider.notifier);
    final snapshot = ref.read(playerControllerProvider);
    if (snapshot.audio.playing) {
      await controller.togglePlayPause();
    }
    if (ref.read(playerControllerProvider).current != null) {
      await controller.seek(Duration.zero);
    }
  }

  Future<void> _mpdSeek(int index, double seconds) async {
    final controller = ref.read(playerControllerProvider.notifier);
    final snapshot = ref.read(playerControllerProvider);
    if (index < 0 || index >= snapshot.queue.length) {
      _setMpdError('MPD: неверный индекс $index');
      return;
    }
    _mpdStopped = false;
    var targetMs = seconds.isFinite ? (seconds * 1000).round() : 0;
    if (targetMs < 0) targetMs = 0;
    if (index != snapshot.currentIndex) {
      await controller.jumpTo(index);
    }
    final after = ref.read(playerControllerProvider);
    final itemDuration = after.queue[index].duration ?? Duration.zero;
    final total = after.audio.duration > Duration.zero
        ? after.audio.duration
        : itemDuration;
    if (total > Duration.zero && targetMs > total.inMilliseconds) {
      targetMs = total.inMilliseconds;
    }
    await controller.seek(Duration(milliseconds: targetMs));
  }

  void _mpdApplyFlags(Map<String, dynamic> command) {
    final controller = ref.read(playerControllerProvider.notifier);
    final repeat = command['repeat'] == true;
    final random = command['random'] == true;
    final single = command['single'] == true;
    final consume = command['consume'] == true;
    final mode = single
        ? QueueRepeatMode.one
        : (repeat ? QueueRepeatMode.all : QueueRepeatMode.off);
    controller.setRepeatMode(mode);
    final snapshot = ref.read(playerControllerProvider);
    if (random != snapshot.shuffleEnabled) {
      controller.toggleShuffle();
    }
    if (consume != snapshot.consume) {
      controller.setConsume(consume);
    }
  }

  void _mpdSwap(int a, int b) {
    if (a == b) return;
    final controller = ref.read(playerControllerProvider.notifier);
    final length = ref.read(playerControllerProvider).queue.length;
    if (a < 0 || b < 0 || a >= length || b >= length) {
      _setMpdError('MPD: неверный swap $a $b');
      return;
    }
    final lo = a < b ? a : b;
    final hi = a < b ? b : a;
    if (!controller.reorderQueue(lo, hi)) {
      _setMpdError('MPD: не удалось поменять местами $a и $b');
      return;
    }
    if (hi - 1 != lo && !controller.reorderQueue(hi - 1, lo)) {
      _setMpdError('MPD: не удалось поменять местами $a и $b');
    }
  }

  String? _localPathFromUri(String uri) {
    if (uri.startsWith('file://')) {
      try {
        return Uri.parse(uri).toFilePath();
      } catch (error) {
        debugPrint(
          'OmniMusic: MPD file URI parse skipped: ${error.runtimeType}',
        );
        return null;
      }
    }
    final parsed = Uri.tryParse(uri);
    if (parsed != null && parsed.hasScheme) return null;
    if (File(uri).existsSync()) return uri;
    return null;
  }

  Future<void> _mpdAdd(String uri) async {
    if (uri.startsWith('omnimusic://track/')) {
      final id = uri.substring('omnimusic://track/'.length).trim();
      if (id.isEmpty) {
        _setMpdError('MPD: пустой идентификатор трека');
        return;
      }
      try {
        final tracks = await ref.read(appDatabaseProvider).tracksByIds([id]);
        if (!ref.mounted) return;
        if (tracks.isEmpty) {
          _setMpdError('MPD: трек «$id» не найден в медиатеке');
          return;
        }
        final track = tracks.first;
        final item = track.localPath != null && track.localPath!.isNotEmpty
            ? PlayerQueueItem.fromLocalTrack(track, context: 'mpd')
            : PlayerQueueItem.fromCatalogTrack(track, context: 'mpd');
        ref.read(playerControllerProvider.notifier).addToQueue(item);
        _setMpdInfo('MPD: в очередь добавлен «${item.title}»');
      } catch (error) {
        _setMpdError('MPD add: ${_describeError(error)}');
      }
      return;
    }
    if (uri.startsWith('radio:')) {
      final stationId = uri.substring('radio:'.length).trim();
      try {
        final stations = await ref
            .read(appDatabaseProvider)
            .savedRadioStations();
        if (!ref.mounted) return;
        final matches = stations
            .where((station) => station.id == stationId)
            .toList();
        if (matches.isEmpty) {
          _setMpdError('MPD: радиостанция «$stationId» не сохранена');
          return;
        }
        final station = matches.first;
        ref
            .read(playerControllerProvider.notifier)
            .addToQueue(
              PlayerQueueItem.fromRadio(
                id: station.id,
                name: station.name,
                streamUrl: station.streamUrl,
                countryCode: station.countryCode,
                codec: station.codec,
                bitrateKbps: station.bitrateKbps,
              ),
            );
        _setMpdInfo('MPD: в очередь добавлена станция «${station.name}»');
      } catch (error) {
        _setMpdError('MPD add: ${_describeError(error)}');
      }
      return;
    }
    final localPath = _localPathFromUri(uri);
    if (localPath != null) {
      await _mpdAddLocalFile(localPath);
      return;
    }
    await _mpdAddSearchQuery(uri);
  }

  Future<void> _mpdAddLocalFile(String path) async {
    var title = p.basenameWithoutExtension(path);
    final artists = <String>[];
    String? album;
    Duration? duration;
    try {
      final raw = await _bridge.tagsReadJson(path: path);
      if (raw.trim().isNotEmpty) {
        final map = _decodeMap(raw, 'Теги файла');
        final tagTitle = (map['title'] ?? '').toString().trim();
        if (tagTitle.isNotEmpty) title = tagTitle;
        final artist = (map['artist'] ?? '').toString().trim();
        if (artist.isNotEmpty) artists.add(artist);
        final rawArtists = map['artists'];
        if (rawArtists is List) {
          for (final entry in rawArtists) {
            final name = entry.toString().trim();
            if (name.isNotEmpty && !artists.contains(name)) artists.add(name);
          }
        }
        final tagAlbum = (map['album'] ?? '').toString().trim();
        if (tagAlbum.isNotEmpty) album = tagAlbum;
        final durationMs = _asInt(map['duration_ms']);
        if (durationMs != null && durationMs > 0) {
          duration = Duration(milliseconds: durationMs);
        }
      }
    } catch (error) {
      // Tag reading is best-effort; the file name is used as the title fallback.
      debugPrint(
        'OmniMusic: MPD local tags read skipped: ${error.runtimeType}',
      );
    }
    if (!ref.mounted) return;
    final extension = p.extension(path).replaceFirst('.', '').toUpperCase();
    final item = PlayerQueueItem(
      id: 'mpd:local:${path.hashCode}',
      title: title,
      artists: artists.isEmpty ? const ['Локальный файл'] : artists,
      album: album,
      kind: PlaybackKind.local,
      localPath: path,
      codecLabel: extension.isEmpty ? null : extension,
      duration: duration,
      sourceBadge: 'MPD',
      context: 'mpd',
    );
    ref.read(playerControllerProvider.notifier).addToQueue(item);
    _setMpdInfo('MPD: в очередь добавлен файл «$title»');
  }

  Future<void> _mpdAddSearchQuery(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      _setMpdError('MPD: пустой запрос');
      return;
    }
    final (mode, socksPort) = _route();
    List<rust.CanonicalTrack> tracks = const <rust.CanonicalTrack>[];
    try {
      final response = await _bridge.catalogSearch(
        query: trimmed,
        limit: 5,
        mode: mode,
        socksPort: socksPort,
        includeYtm: true,
      );
      tracks = response.tracks;
      if (tracks.isEmpty) {
        tracks = await _bridge.ytmSearch(
          query: trimmed,
          limit: 5,
          mode: mode,
          socksPort: socksPort,
        );
      }
    } catch (error) {
      // Catalog search failures fall through to the explicit "not found" message.
      debugPrint(
        'OmniMusic: MPD add catalog search skipped: ${error.runtimeType}',
      );
    }
    if (!ref.mounted) return;
    if (tracks.isEmpty) {
      _setMpdError('MPD: по запросу «$trimmed» ничего не найдено');
      return;
    }
    final track = tracks.first;
    final item = track.localPath != null && track.localPath!.isNotEmpty
        ? PlayerQueueItem.fromLocalTrack(track, context: 'mpd')
        : PlayerQueueItem.fromCatalogTrack(track, context: 'mpd');
    ref.read(playerControllerProvider.notifier).addToQueue(item);
    _setMpdInfo('MPD: в очередь добавлен «${item.title}»');
  }

  Future<void> _mpdUpdateLibrary() async {
    final library = ref.read(localLibraryProvider);
    var root = (library.lastRoot ?? '').trim();
    if (root.isEmpty) root = _storageRoot.trim();
    if (root.isEmpty) {
      _setMpdInfo('MPD: папка медиатеки не задана');
      return;
    }
    await ref.read(localLibraryProvider.notifier).scanFolder(root);
    if (!ref.mounted) return;
    final updated = ref.read(localLibraryProvider);
    if (updated.error != null) {
      _setMpdError('MPD update: ${updated.error}');
    } else {
      _setMpdInfo('MPD: медиатека обновлена (${updated.tracks.length})');
    }
  }
}

final extensionsControllerProvider =
    NotifierProvider<ExtensionsController, ExtensionsState>(
      ExtensionsController.new,
    );

// ---- Discord Rich Presence (opt-in, app-wide) -----------------------------------------------

class DiscordConfigState {
  const DiscordConfigState({
    this.loaded = false,
    this.available = false,
    this.enabled = false,
    this.clientId = '',
    this.busy = false,
    this.error,
  });

  final bool loaded;
  final bool available;
  final bool enabled;
  final String clientId;
  final bool busy;
  final String? error;

  DiscordConfigState copyWith({
    bool? loaded,
    bool? available,
    bool? enabled,
    String? clientId,
    bool? busy,
    String? error,
    bool clearError = false,
  }) {
    return DiscordConfigState(
      loaded: loaded ?? this.loaded,
      available: available ?? this.available,
      enabled: enabled ?? this.enabled,
      clientId: clientId ?? this.clientId,
      busy: busy ?? this.busy,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class DiscordConfigController extends Notifier<DiscordConfigState> {
  late CoreBridge _bridge;
  late SecretStore _secrets;
  bool _loading = false;

  @override
  DiscordConfigState build() {
    _bridge = ref.watch(coreBridgeProvider);
    _secrets = ref.watch(secretStoreProvider);
    return const DiscordConfigState();
  }

  void _set(DiscordConfigState next) {
    if (!ref.mounted) return;
    state = next;
  }

  bool _probeAvailable() {
    try {
      return _bridge.discordAvailable();
    } catch (error) {
      debugPrint(
        'OmniMusic: Discord availability probe skipped: ${error.runtimeType}',
      );
      return false;
    }
  }

  Future<void> initialize() async {
    if (_loading || state.loaded) return;
    _loading = true;
    try {
      final storedId = (await _secrets.read('discord.client_id') ?? '').trim();
      final storedEnabled = await _secrets.read('discord.enabled');
      final available = _probeAvailable();
      final validId = isValidDiscordClientId(storedId);
      final wantsEnabled = storedEnabled == '1';
      if (!ref.mounted) return;
      _set(
        state.copyWith(
          loaded: true,
          available: available,
          clientId: validId ? storedId : '',
          enabled: false,
        ),
      );
      if (wantsEnabled && validId) {
        try {
          await _bridge.discordConfigure(clientId: storedId, enabled: true);
          _set(state.copyWith(enabled: true, clearError: true));
        } catch (error) {
          _set(
            state.copyWith(
              enabled: false,
              error: 'Discord: ${_describeError(error)}',
            ),
          );
        }
        return;
      }
      if (storedId.isNotEmpty && !validId) {
        _set(
          state.copyWith(error: 'Discord: сохранён неверный Application ID'),
        );
      } else if (wantsEnabled) {
        _set(state.copyWith(error: 'Discord: включён без Application ID'));
      }
    } catch (error) {
      _set(
        state.copyWith(
          loaded: true,
          error: 'Discord: ${_describeError(error)}',
        ),
      );
    } finally {
      _loading = false;
    }
  }

  Future<void> refreshAvailability() async {
    _set(state.copyWith(available: _probeAvailable()));
  }

  Future<void> setClientId(String raw) async {
    final trimmed = raw.trim();
    if (trimmed.isNotEmpty && !isValidDiscordClientId(trimmed)) {
      _set(
        state.copyWith(
          error: 'Application ID: 10–25 цифр из Discord Developer Portal',
        ),
      );
      return;
    }
    if (trimmed == state.clientId) {
      if (state.error != null) _set(state.copyWith(clearError: true));
      return;
    }
    try {
      if (trimmed.isEmpty) {
        await _secrets.delete('discord.client_id');
      } else {
        await _secrets.write('discord.client_id', trimmed);
      }
      if (!ref.mounted) return;
      if (state.enabled) {
        // The Rust IPC client is created per application id; recreate it on change.
        try {
          await _bridge.discordShutdown();
          if (trimmed.isEmpty) {
            await _secrets.write('discord.enabled', '0');
            _set(
              state.copyWith(
                clientId: '',
                enabled: false,
                error: 'Укажите Application ID для Discord Rich Presence',
              ),
            );
            return;
          }
          await _bridge.discordConfigure(clientId: trimmed, enabled: true);
          _set(state.copyWith(clientId: trimmed, clearError: true));
        } catch (error) {
          await _secrets.write('discord.enabled', '0');
          _set(
            state.copyWith(
              clientId: trimmed,
              enabled: false,
              error: 'Discord: ${_describeError(error)}',
            ),
          );
        }
        return;
      }
      _set(state.copyWith(clientId: trimmed, clearError: true));
    } catch (error) {
      _set(state.copyWith(error: 'Discord: ${_describeError(error)}'));
    }
  }

  Future<void> setEnabled(bool value) async {
    if (state.busy) return;
    if (value == state.enabled) return;
    if (value) {
      final id = state.clientId.trim();
      if (!isValidDiscordClientId(id)) {
        _set(
          state.copyWith(
            enabled: false,
            error: 'Укажите Application ID (10–25 цифр) перед включением',
          ),
        );
        return;
      }
      _set(state.copyWith(busy: true, clearError: true));
      try {
        await _bridge.discordConfigure(clientId: id, enabled: true);
        await _secrets.write('discord.enabled', '1');
        _set(
          state.copyWith(
            busy: false,
            enabled: true,
            available: _probeAvailable(),
            clearError: true,
          ),
        );
      } catch (error) {
        _set(
          state.copyWith(
            busy: false,
            enabled: false,
            error: 'Discord: ${_describeError(error)}',
          ),
        );
      }
      return;
    }
    _set(state.copyWith(busy: true, enabled: false, clearError: true));
    try {
      await _secrets.write('discord.enabled', '0');
    } catch (error) {
      _set(
        state.copyWith(busy: false, error: 'Discord: ${_describeError(error)}'),
      );
      return;
    }
    try {
      await _bridge.discordShutdown();
    } catch (error) {
      _set(
        state.copyWith(
          busy: false,
          enabled: false,
          error: 'Discord: ${_describeError(error)}',
        ),
      );
      return;
    }
    _set(
      state.copyWith(
        busy: false,
        enabled: false,
        available: _probeAvailable(),
        clearError: true,
      ),
    );
  }
}

final discordConfigProvider =
    NotifierProvider<DiscordConfigController, DiscordConfigState>(
      DiscordConfigController.new,
    );

/// App-wide bridge between the player and the opt-in Discord Rich Presence client.
///
/// Mounted once in [AppShell]. Never calls the Rust bridge while Discord presence is
/// disabled; playback updates are debounced (>= 2 s) and positions refresh every 15 s
/// while playing.
class DiscordPresenceSync extends ConsumerStatefulWidget {
  const DiscordPresenceSync({super.key});

  @override
  ConsumerState<DiscordPresenceSync> createState() =>
      _DiscordPresenceSyncState();
}

class _DiscordPresenceSyncState extends ConsumerState<DiscordPresenceSync> {
  static const Duration _debounce = Duration(seconds: 2);
  static const Duration _heartbeat = Duration(seconds: 15);

  Timer? _debounceTimer;
  Timer? _heartbeatTimer;
  bool _pushing = false;
  String? _lastSignature;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await ref.read(discordConfigProvider.notifier).initialize();
      if (!mounted) return;
      if (ref.read(discordConfigProvider).enabled) {
        _lastSignature = null;
        _onPlayerState(ref.read(playerControllerProvider));
      }
    });
  }

  @override
  void dispose() {
    _cancelTimers();
    super.dispose();
  }

  bool get _isActive {
    final config = ref.read(discordConfigProvider);
    return config.enabled && config.clientId.isNotEmpty;
  }

  void _cancelTimers() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  void _ensureHeartbeat() {
    if (_heartbeatTimer != null) return;
    _heartbeatTimer = Timer.periodic(_heartbeat, (_) {
      if (!mounted || !_isActive) return;
      final player = ref.read(playerControllerProvider);
      if (!player.audio.playing || player.current == null) return;
      unawaited(_pushNow());
    });
  }

  void _cancelHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  void _onPlayerState(PlayerState player) {
    if (!mounted || !_isActive) return;
    final item = player.current;
    if (item == null) {
      _debounceTimer?.cancel();
      _cancelHeartbeat();
      if (_lastSignature == 'idle') return;
      _lastSignature = 'idle';
      unawaited(_clearNow());
      return;
    }
    final playing = player.audio.playing;
    final signature =
        '${item.id}|$playing|${item.title}|${item.artists.join(',')}|${item.album ?? ''}';
    if (signature != _lastSignature) {
      _lastSignature = signature;
      _debounceTimer?.cancel();
      _debounceTimer = Timer(_debounce, () {
        if (mounted) unawaited(_pushNow());
      });
    }
    if (playing) {
      _ensureHeartbeat();
    } else {
      _cancelHeartbeat();
    }
  }

  Future<void> _clearNow() async {
    if (!mounted || !_isActive) return;
    if (_pushing) return;
    _pushing = true;
    try {
      await ref.read(coreBridgeProvider).discordClearActivity();
    } catch (error) {
      debugPrint('OmniMusic: Discord clear skipped: ${error.runtimeType}');
    } finally {
      _pushing = false;
    }
  }

  Future<void> _pushNow() async {
    if (!mounted || !_isActive) return;
    if (_pushing) {
      _debounceTimer?.cancel();
      _debounceTimer = Timer(const Duration(milliseconds: 400), () {
        if (mounted) unawaited(_pushNow());
      });
      return;
    }
    _pushing = true;
    try {
      final config = ref.read(discordConfigProvider);
      if (!config.enabled || config.clientId.isEmpty) return;
      final bridge = ref.read(coreBridgeProvider);
      final player = ref.read(playerControllerProvider);
      final item = player.current;
      if (item == null) {
        await bridge.discordClearActivity();
        return;
      }
      final positionMs = player.audio.position.inMilliseconds < 0
          ? 0
          : player.audio.position.inMilliseconds;
      var durationMs = player.audio.duration.inMilliseconds;
      if (durationMs <= 0) durationMs = item.duration?.inMilliseconds ?? 0;
      final cover = item.coverUrl;
      final artUrl = cover != null && cover.startsWith('https://')
          ? cover
          : null;
      await bridge.discordUpdatePlayback(
        title: item.title,
        artist: item.artists.join(', '),
        album: item.album ?? '',
        positionMs: positionMs,
        durationMs: durationMs,
        artUrl: artUrl,
        paused: !player.audio.playing,
      );
    } catch (error) {
      // Presence is non-critical; never interrupt playback and never log track metadata.
      debugPrint(
        'OmniMusic: Discord presence update skipped: ${error.runtimeType}',
      );
    } finally {
      _pushing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<DiscordConfigState>(discordConfigProvider, (previous, next) {
      final active = next.enabled && next.clientId.isNotEmpty;
      if (active) {
        final changed =
            previous?.enabled != true || previous?.clientId != next.clientId;
        if (changed) {
          _lastSignature = null;
          _onPlayerState(ref.read(playerControllerProvider));
        }
      } else {
        _cancelTimers();
        _lastSignature = null;
      }
    });
    ref.listen<PlayerState>(playerControllerProvider, (previous, next) {
      _onPlayerState(next);
    });
    return const SizedBox.shrink();
  }
}
