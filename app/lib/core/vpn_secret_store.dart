import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Secret material for the in-app VPN is kept exclusively in Android Keystore / Windows Credential
/// Manager via flutter_secure_storage — never in SQLite, logs, or plain files.
abstract class VpnSecretStore {
  Future<String?> readNodes();
  Future<void> writeNodes(String value);
  Future<void> deleteNodes();
  Future<String?> readSubscriptionUrl();
  Future<void> writeSubscriptionUrl(String value);
  Future<String?> readMode();
  Future<void> writeMode(String value);
  Future<int?> readPort();
  Future<void> writePort(int value);
}

class FlutterVpnSecretStore implements VpnSecretStore {
  FlutterVpnSecretStore([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static const _nodesKey = 'omnimusic.vpn.nodes';
  static const _subscriptionKey = 'omnimusic.vpn.subscription-url';
  static const _modeKey = 'omnimusic.vpn.mode';
  static const _portKey = 'omnimusic.vpn.port';

  @override
  Future<String?> readNodes() => _storage.read(key: _nodesKey);

  @override
  Future<void> writeNodes(String value) =>
      _storage.write(key: _nodesKey, value: value);

  @override
  Future<void> deleteNodes() => _storage.delete(key: _nodesKey);

  @override
  Future<String?> readSubscriptionUrl() => _storage.read(key: _subscriptionKey);

  @override
  Future<void> writeSubscriptionUrl(String value) =>
      _storage.write(key: _subscriptionKey, value: value);

  @override
  Future<String?> readMode() => _storage.read(key: _modeKey);

  @override
  Future<void> writeMode(String value) =>
      _storage.write(key: _modeKey, value: value);

  @override
  Future<int?> readPort() async {
    final raw = await _storage.read(key: _portKey);
    return raw == null ? null : int.tryParse(raw);
  }

  @override
  Future<void> writePort(int value) =>
      _storage.write(key: _portKey, value: value.toString());
}

final vpnSecretStoreProvider = Provider<VpnSecretStore>(
  (ref) => FlutterVpnSecretStore(),
);
