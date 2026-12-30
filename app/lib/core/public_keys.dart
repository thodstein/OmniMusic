/// Public application identifiers bundled with OmniMusic so online features work
/// out of the box (Last.fm scrobbling and AcoustID recognition).
///
/// These are public app credentials (the same ones are shipped by F-Droid and
/// open-source clients such as Metrolist and Harmony). They are NOT user secrets,
/// NOT session keys and NOT OAuth tokens: user account credentials (Last.fm
/// username/password/session key, ListenBrainz token) are stored only in
/// `flutter_secure_storage`. The values here can be overridden in Settings.
class PublicKeys {
  const PublicKeys._();

  /// Last.fm public API key used to sign API calls.
  static const String lastFmApiKey = 'b78b45822bf96da886e41623cd85a280';

  /// Last.fm public shared secret paired with [lastFmApiKey].
  static const String lastFmApiSecret = '2194dc94997f0d60e65266c8fb832095';

  /// AcoustID application key used for fingerprint lookups.
  static const String acoustidApplicationKey = 'ytsV9dEEIa';
}
