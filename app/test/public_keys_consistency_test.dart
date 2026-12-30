import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/public_keys.dart';

/// Guards the embedded public app credentials against drift: the Dart constants used by the
/// Flutter UI must match `config/public_keys.json`, the single source embedded into the Rust
/// core (`core_models::public_keys`).
void main() {
  test('Dart public key constants match config/public_keys.json', () {
    final file = File('../config/public_keys.json');
    expect(
      file.existsSync(),
      isTrue,
      reason: 'config/public_keys.json must be present in the repository root',
    );
    final config = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final lastfm = config['lastfm'] as Map<String, dynamic>;
    final acoustid = config['acoustid'] as Map<String, dynamic>;
    expect(PublicKeys.lastFmApiKey, lastfm['api_key']);
    expect(PublicKeys.lastFmApiSecret, lastfm['api_secret']);
    expect(PublicKeys.acoustidApplicationKey, acoustid['application_key']);
    // The file must stay a public-key catalog: no user secret fields.
    for (final section in [lastfm, acoustid]) {
      for (final key in section.keys) {
        final lower = key.toLowerCase();
        expect(lower.contains('token'), isFalse, reason: key);
        expect(lower.contains('password'), isFalse, reason: key);
        expect(lower.contains('session'), isFalse, reason: key);
      }
    }
  });
}
