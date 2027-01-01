import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/theme.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/radio/radio_catalog.dart';
import 'package:omnimusic/features/settings/accounts_controller.dart';
import 'package:omnimusic/features/settings/accounts_settings_section.dart';
import 'package:omnimusic/features/settings/sources_controller.dart';
import 'package:omnimusic/features/settings/web_login_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';
import 'support/harness.dart';

const _validQobuzEmail = 'q@example.com';
const _validQobuzAppId = '123456789';
const _validQobuzAppSecret = '0123456789abcdef0123456789abcdef';

Future<Harness> _createHarness(FakeCoreBridge bridge) async {
  final tempDir = Directory.systemTemp.createTempSync(
    'omnimusic-accounts-widget-test-',
  );
  final migrations = <String, String>{};
  for (final entity in Directory('../shared/db_migrations').listSync()) {
    if (entity is File && entity.path.endsWith('.sql')) {
      migrations[p.basename(entity.path)] = entity.readAsStringSync();
    }
  }
  final (db, _) = await AppDatabase.open(
    p.join(tempDir.path, 'omnimusic.sqlite'),
    parseMigrations(migrations),
    backupDir: p.join(tempDir.path, 'backups'),
  );
  final radioJson = File('../assets/radio_stations_fallback.json')
      .readAsStringSync();
  return Harness(
    bridge: bridge,
    engine: FakeAudioEngine(),
    secrets: FakeVpnSecretStore(),
    db: db,
    tempDir: tempDir,
    radio: parseRadioCatalog(radioJson),
  );
}

rust.CanonicalTrack _remoteTrack(
  String id,
  String title, {
  required String hintKey,
  required String hintValue,
}) {
  return rust.CanonicalTrack(
    id: id,
    title: title,
    artists: const ['Artist'],
    album: 'Album',
    durationMs: BigInt.from(180000),
    isExplicit: false,
    hasCleanVersion: false,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: 1700000000000,
    sourceHints: {hintKey: hintValue},
  );
}

/// Fake Rust facade for accounts, Deezer library and the source registry used by the
/// Deezer login form entry point.
class _AccountsFakeBridge extends FakeCoreBridge {
  // Accounts runtime mirror.
  bool spotifyConfigured = false;
  String? spotifyDisplayName;
  String? spotifyUserId;
  String? spotifyError;
  bool youtubeConfigured = false;
  String? youtubeName;
  String? youtubePhotoUrl;
  String? youtubeError;

  String? spotifyLoginError;
  String? youtubeLoginError;

  // Sources / Deezer session mirror.
  bool deezerLoggedIn = false;
  String? deezerLoginError;
  String? qobuzTokenError;

  // Library payloads.
  List<rust.CanonicalTrack> spotifySaved = const [];
  List<rust.CanonicalTrack> spotifyPlaylistTracksResult = const [];
  List<rust.CanonicalTrack> spotifyRecommendationTracks = const [];
  String spotifyPlaylistsRaw = '[]';

  List<rust.CanonicalTrack> youtubeLiked = const [];
  List<rust.CanonicalTrack> youtubePlaylistTracksResult = const [];
  List<rust.CanonicalTrack> youtubeHistoryTracks = const [];
  String youtubePlaylistsRaw = '[]';

  List<rust.CanonicalTrack> deezerFavorites = const [];
  List<rust.CanonicalTrack> deezerPlaylistTracks = const [];
  String deezerPlaylistsRaw = '[]';

  // Recorded calls.
  final List<Map<String, Object?>> accountsConfigureCalls = [];
  final List<Map<String, Object?>> spotifyLoginCalls = [];
  final List<Map<String, Object?>> spotifySavedCalls = [];
  final List<Map<String, Object?>> spotifyPlaylistTracksCalls = [];
  final List<Map<String, Object?>> spotifySetSavedCalls = [];
  final List<Map<String, Object?>> spotifyRecommendationCalls = [];
  final List<Map<String, Object?>> youtubeLoginCalls = [];
  final List<Map<String, Object?>> youtubeSetLikedCalls = [];
  final List<Map<String, Object?>> youtubePlaylistTracksCalls = [];
  final List<Map<String, Object?>> deezerFavoriteCalls = [];
  final List<Map<String, Object?>> deezerSetFavoriteCalls = [];
  final List<Map<String, Object?>> deezerCreatePlaylistCalls = [];
  final List<Map<String, Object?>> deezerAddToPlaylistCalls = [];
  final List<Map<String, Object?>> deezerRemoveFromPlaylistCalls = [];
  final List<Map<String, Object?>> deezerPlaylistTracksCalls = [];
  final List<Map<String, Object?>> deezerLoginCalls = [];
  final List<Map<String, Object?>> qobuzTokenCalls = [];
  final List<Map<String, Object?>> sourcesConfigureCalls = [];
  int spotifyLogoutCalls = 0;
  int youtubeLogoutCalls = 0;
  int deezerLogoutCalls = 0;
  int qobuzLogoutCalls = 0;
  int accountsStatusCalls = 0;
  int sourcesStatusCalls = 0;

  // ---- accounts ---------------------------------------------------------------------------

  @override
  Future<String> accountsConfigure({
    required String spotifySpDc,
    required String spotifySpKey,
    required String youtubeCookie,
  }) async {
    accountsConfigureCalls.add({
      'spotifySpDc': spotifySpDc,
      'spotifySpKey': spotifySpKey,
      'youtubeCookie': youtubeCookie,
    });
    spotifyConfigured = spotifySpDc.trim().isNotEmpty;
    youtubeConfigured = youtubeCookie.trim().isNotEmpty;
    return accountsStatusJson();
  }

  @override
  String accountsStatusJson() {
    accountsStatusCalls++;
    return jsonEncode({
      'spotify': {
        'configured': spotifyConfigured,
        'display_name': spotifyDisplayName,
        'user_id': spotifyUserId,
        'error': spotifyError,
      },
      'youtube': {
        'configured': youtubeConfigured,
        'name': youtubeName,
        'photo_url': youtubePhotoUrl,
        'error': youtubeError,
      },
    });
  }

  @override
  Future<String> spotifyLogin({
    required String spDc,
    required String spKey,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    spotifyLoginCalls.add({
      'spDc': spDc,
      'spKey': spKey,
      'mode': mode,
      'socksPort': socksPort,
    });
    if (spotifyLoginError != null) {
      spotifyError = spotifyLoginError;
      throw Exception(spotifyLoginError);
    }
    spotifyConfigured = true;
    spotifyDisplayName = 'Spotify Tester';
    spotifyUserId = 'sp-user-1';
    spotifyError = null;
    return jsonEncode({
      'id': 'sp-user-1',
      'display_name': 'Spotify Tester',
      'email': 'sp@example.com',
    });
  }

  @override
  String spotifyLogout() {
    spotifyLogoutCalls++;
    spotifyConfigured = false;
    spotifyDisplayName = null;
    spotifyUserId = null;
    spotifyError = null;
    return accountsStatusJson();
  }

  @override
  Future<String> spotifyProfile({
    required rust.VpnMode mode,
    int? socksPort,
  }) async => jsonEncode({
    'id': 'sp-user-1',
    'display_name': 'Spotify Tester',
    'email': 'sp@example.com',
    'image_url': 'https://i.scdn.co/image/avatar',
  });

  @override
  Future<List<rust.CanonicalTrack>> spotifySavedTracks({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    spotifySavedCalls.add({
      'limit': limit,
      'mode': mode,
      'socksPort': socksPort,
    });
    return spotifySaved;
  }

  @override
  Future<String> spotifyPlaylistsJson({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => spotifyPlaylistsRaw;

  @override
  Future<List<rust.CanonicalTrack>> spotifyPlaylistTracks({
    required String playlistId,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    spotifyPlaylistTracksCalls.add({
      'playlistId': playlistId,
      'limit': limit,
      'mode': mode,
      'socksPort': socksPort,
    });
    return spotifyPlaylistTracksResult;
  }

  @override
  Future<List<rust.CanonicalTrack>> spotifyRecommendations({
    required List<String> seedTracks,
    required List<String> seedArtists,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    spotifyRecommendationCalls.add({
      'seedTracks': seedTracks,
      'seedArtists': seedArtists,
      'limit': limit,
      'mode': mode,
      'socksPort': socksPort,
    });
    return spotifyRecommendationTracks;
  }

  @override
  Future<void> spotifySetSaved({
    required String trackId,
    required bool saved,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    spotifySetSavedCalls.add({
      'trackId': trackId,
      'saved': saved,
      'mode': mode,
      'socksPort': socksPort,
    });
  }

  // ---- YouTube ----------------------------------------------------------------------------

  @override
  Future<String> youtubeLogin({
    required String cookie,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    youtubeLoginCalls.add({
      'cookie': cookie,
      'mode': mode,
      'socksPort': socksPort,
    });
    if (youtubeLoginError != null) {
      youtubeError = youtubeLoginError;
      throw Exception(youtubeLoginError);
    }
    youtubeConfigured = true;
    youtubeName = 'YT Tester';
    youtubePhotoUrl = 'https://yt3.googleusercontent.com/photo';
    youtubeError = null;
    return jsonEncode({
      'name': 'YT Tester',
      'photo_url': 'https://yt3.googleusercontent.com/photo',
    });
  }

  @override
  String youtubeLogout() {
    youtubeLogoutCalls++;
    youtubeConfigured = false;
    youtubeName = null;
    youtubePhotoUrl = null;
    youtubeError = null;
    return accountsStatusJson();
  }

  @override
  Future<String> youtubeProfile({
    required rust.VpnMode mode,
    int? socksPort,
  }) async => jsonEncode({
    'name': 'YT Tester Refreshed',
    'photo_url': 'https://yt3.googleusercontent.com/photo',
  });

  @override
  Future<List<rust.CanonicalTrack>> youtubeLikedSongs({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => youtubeLiked;

  @override
  Future<String> youtubePlaylistsJson({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => youtubePlaylistsRaw;

  @override
  Future<List<rust.CanonicalTrack>> youtubePlaylistTracks({
    required String playlistId,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    youtubePlaylistTracksCalls.add({'playlistId': playlistId, 'limit': limit});
    return youtubePlaylistTracksResult;
  }

  @override
  Future<List<rust.CanonicalTrack>> youtubeHistory({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => youtubeHistoryTracks;

  @override
  Future<void> youtubeSetLiked({
    required String videoId,
    required bool liked,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    youtubeSetLikedCalls.add({
      'videoId': videoId,
      'liked': liked,
      'mode': mode,
      'socksPort': socksPort,
    });
  }

  // ---- Deezer library ---------------------------------------------------------------------

  @override
  Future<List<rust.CanonicalTrack>> deezerFetchFavorites({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    deezerFavoriteCalls.add({
      'limit': limit,
      'mode': mode,
      'socksPort': socksPort,
    });
    return deezerFavorites;
  }

  @override
  Future<String> deezerFetchPlaylistsJson({
    required rust.VpnMode mode,
    int? socksPort,
  }) async => deezerPlaylistsRaw;

  @override
  Future<List<rust.CanonicalTrack>> deezerFetchPlaylistTracks({
    required String playlistId,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    deezerPlaylistTracksCalls.add({'playlistId': playlistId, 'limit': limit});
    return deezerPlaylistTracks;
  }

  @override
  Future<void> deezerSetFavorite({
    required String trackId,
    required bool liked,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    deezerSetFavoriteCalls.add({
      'trackId': trackId,
      'liked': liked,
      'mode': mode,
      'socksPort': socksPort,
    });
  }

  @override
  Future<String> deezerCreatePlaylist({
    required String title,
    required List<String> trackIds,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    deezerCreatePlaylistCalls.add({
      'title': title,
      'trackIds': trackIds,
      'mode': mode,
      'socksPort': socksPort,
    });
    return '777000';
  }

  @override
  Future<void> deezerAddToPlaylist({
    required String playlistId,
    required List<String> trackIds,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    deezerAddToPlaylistCalls.add({
      'playlistId': playlistId,
      'trackIds': trackIds,
      'mode': mode,
      'socksPort': socksPort,
    });
  }

  @override
  Future<void> deezerRemoveFromPlaylist({
    required String playlistId,
    required List<String> trackIds,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    deezerRemoveFromPlaylistCalls.add({
      'playlistId': playlistId,
      'trackIds': trackIds,
      'mode': mode,
      'socksPort': socksPort,
    });
  }

  // ---- sources (Deezer / Qobuz login entry points) -----------------------------------------

  @override
  Future<String> sourcesConfigure({
    required String qobuzToken,
    required String qobuzEmail,
    required String qobuzAppId,
    required String qobuzAppSecret,
    required String monochromeSession,
    required String monochromeServersJson,
    required String deezerArl,
  }) async {
    sourcesConfigureCalls.add({'deezerArl': deezerArl});
    return sourcesStatusJson();
  }

  @override
  String sourcesStatusJson() {
    sourcesStatusCalls++;
    return jsonEncode({
      'deezer': {
        'logged_in': deezerLoggedIn,
        'name': deezerLoggedIn ? 'Test User' : null,
        'offer': deezerLoggedIn ? 'PREMIUM' : null,
        'premium': deezerLoggedIn,
        'error': null,
      },
      'qobuz': {'configured': qobuzConfigured, 'email': qobuzEmail},
      'monochrome': {'configured': false, 'servers': const []},
      'jiosaavn': {'enabled': true},
      'soundcloud': {'enabled': true},
      'bandcamp': {'enabled': true},
      'relays': {'count': 2},
      'preview': {'enabled': true},
    });
  }

  bool qobuzConfigured = false;
  String? qobuzEmail;

  @override
  Future<String> deezerLogin({
    required String arl,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    deezerLoginCalls.add({'arl': arl, 'mode': mode, 'socksPort': socksPort});
    if (deezerLoginError != null) throw Exception(deezerLoginError);
    deezerLoggedIn = true;
    return jsonEncode({'name': 'Test User', 'offer': 'PREMIUM'});
  }

  @override
  String deezerLogout() {
    deezerLogoutCalls++;
    deezerLoggedIn = false;
    return sourcesStatusJson();
  }

  @override
  Future<String> qobuzLoginToken({
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    qobuzTokenCalls.add({'token': token, 'mode': mode, 'socksPort': socksPort});
    if (qobuzTokenError != null) throw Exception(qobuzTokenError);
    qobuzConfigured = true;
    qobuzEmail = _validQobuzEmail;
    return jsonEncode({
      'token': 'qobuz-issued-token',
      'email': _validQobuzEmail,
      'app_id': _validQobuzAppId,
      'app_secret': _validQobuzAppSecret,
    });
  }

  @override
  String qobuzLogout() {
    qobuzLogoutCalls++;
    qobuzConfigured = false;
    qobuzEmail = null;
    return sourcesStatusJson();
  }
}

ProviderContainer _container({
  required _AccountsFakeBridge bridge,
  required FakeSecretStore secrets,
  FakeVpnSecretStore? vpnSecrets,
}) {
  final container = ProviderContainer(
    overrides: [
      coreBridgeProvider.overrideWithValue(bridge),
      secretStoreProvider.overrideWithValue(secrets),
      vpnSecretStoreProvider.overrideWithValue(
        vpnSecrets ?? FakeVpnSecretStore(),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

ProviderContainer _dbContainer(Harness h) {
  final container = ProviderContainer(overrides: h.overrides());
  addTearDown(container.dispose);
  return container;
}

class _FakeProbe implements WebLoginProbe {
  _FakeProbe({this.cookies = const {}, this.jsResult});

  final Map<String, String?> cookies;
  final Object? jsResult;
  final List<String> requestedUrls = [];
  final List<String> scripts = [];

  @override
  Future<String?> cookiesFor(String url) async {
    requestedUrls.add(url);
    return cookies[url];
  }

  @override
  Future<Object?> runJavaScript(String script) async {
    scripts.add(script);
    return jsResult;
  }
}

/// Hosts [WebLoginPage] behind a button so `Navigator.pop` can be observed.
class _LoginLauncher extends StatelessWidget {
  const _LoginLauncher({required this.builder, required this.onResult});

  final WidgetBuilder builder;
  final void Function(bool? result) onResult;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          key: const ValueKey('open-login'),
          onPressed: () async {
            final result = await Navigator.of(context)
                .push<bool>(MaterialPageRoute<bool>(builder: builder));
            onResult(result);
          },
          child: const Text('Открыть'),
        ),
      ),
    );
  }
}

Widget _sectionApp() {
  return MaterialApp(
    theme: OmniTheme.dark(),
    home: const Scaffold(
      body: SingleChildScrollView(child: AccountsSettingsSection()),
    ),
  );
}

Future<void> _tap(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AccountsStatus.parse', () {
    test('parses spotify and youtube sections', () {
      final status = AccountsStatus.parse(
        jsonEncode({
          'spotify': {
            'configured': true,
            'display_name': 'Spotify Tester',
            'user_id': 'sp-user-1',
            'error': null,
          },
          'youtube': {
            'configured': true,
            'name': 'YT Tester',
            'photo_url': 'https://yt3.googleusercontent.com/photo',
            'error': null,
          },
        }),
      );
      expect(status.spotifyConfigured, isTrue);
      expect(status.spotifyDisplayName, 'Spotify Tester');
      expect(status.spotifyUserId, 'sp-user-1');
      expect(status.spotifyError, isNull);
      expect(status.youtubeConfigured, isTrue);
      expect(status.youtubeName, 'YT Tester');
      expect(status.youtubePhotoUrl, 'https://yt3.googleusercontent.com/photo');
      expect(status.youtubeError, isNull);
    });

    test('keeps provider errors and treats empty maps as signed out', () {
      final status = AccountsStatus.parse(
        jsonEncode({
          'spotify': {
            'configured': false,
            'display_name': null,
            'user_id': null,
            'error': 'Spotify: cookie истёк',
          },
          'youtube': {
            'configured': false,
            'name': null,
            'photo_url': null,
            'error': 'YouTube: нет SAPISID',
          },
        }),
      );
      expect(status.spotifyConfigured, isFalse);
      expect(status.spotifyError, 'Spotify: cookie истёк');
      expect(status.youtubeError, 'YouTube: нет SAPISID');

      final empty = AccountsStatus.parse('{}');
      expect(empty.spotifyConfigured, isFalse);
      expect(empty.youtubeConfigured, isFalse);
      expect(empty.spotifyError, isNull);
    });

    test('malformed payload yields a signed-out status', () {
      final broken = AccountsStatus.parse('not json');
      expect(broken.spotifyConfigured, isFalse);
      expect(broken.youtubeConfigured, isFalse);
      expect(AccountsStatus.parse('').spotifyConfigured, isFalse);
      expect(AccountsStatus.parse('[1,2]').spotifyConfigured, isFalse);
    });
  });

  group('parseRemotePlaylists', () {
    test('parses Deezer (title) and Spotify/YouTube (name) entries', () {
      final deezer = parseRemotePlaylists(
        jsonEncode([
          {
            'id': '5100',
            'title': 'Road Trip',
            'description': 'Drive',
            'track_count': 12,
            'owner': 'Test User',
            'public': true,
          },
        ]),
      );
      expect(deezer.single.id, '5100');
      expect(deezer.single.name, 'Road Trip');
      expect(deezer.single.trackCount, 12);
      expect(deezer.single.owner, 'Test User');

      final spotify = parseRemotePlaylists(
        jsonEncode([
          {'id': 'sp-1', 'name': 'Discover Weekly', 'track_count': 30},
          {'id': 'sp-1', 'name': 'Duplicate id'},
          {'id': '', 'name': 'Missing id'},
          {'id': 'sp-2', 'name': 'Daily Mix 1', 'track_count': null},
        ]),
      );
      expect(spotify.map((playlist) => playlist.id), ['sp-1', 'sp-2']);
      expect(spotify.first.name, 'Discover Weekly');
      expect(spotify.first.trackCount, 30);
    });

    test('malformed or non-array payloads yield an empty list', () {
      expect(parseRemotePlaylists(''), isEmpty);
      expect(parseRemotePlaylists('oops'), isEmpty);
      expect(parseRemotePlaylists('{"id":"1"}'), isEmpty);
    });
  });

  group('Web login extractors', () {
    test(
      'extractDeezerArl reads the arl cookie from the cookie manager',
      () async {
        final probe = _FakeProbe(
          cookies: {
            'https://www.deezer.com/':
                'dzr_uniq_id=abc; arl=arl-value-1; sid=1',
          },
        );
        final values = await extractDeezerArl(probe);
        expect(values, {'arl': 'arl-value-1'});
        expect(probe.requestedUrls.first, 'https://www.deezer.com/');
      },
    );

    test(
      'extractDeezerArl falls back to document.cookie and skips without arl',
      () async {
        final probe = _FakeProbe(
          jsResult: jsonEncode({'cookie': 'arl=arl-js-1; other=1'}),
        );
        expect(await extractDeezerArl(probe), {'arl': 'arl-js-1'});

        final signedOut = _FakeProbe(jsResult: jsonEncode({'cookie': 'sid=1'}));
        expect(await extractDeezerArl(signedOut), isEmpty);
      },
    );

    test('extractQobuzToken parses JSON payloads including double-encoded Android results', () async {
      final probe = _FakeProbe(jsResult: jsonEncode({'token': 'qobuz-tok-1'}));
      final values = await extractQobuzToken(probe);
      expect(values, {'token': 'qobuz-tok-1'});
      expect(probe.scripts.single, contains('user_auth_token'));
      expect(probe.scripts.single, contains('localStorage'));
      expect(probe.scripts.single, contains('sessionStorage'));
      expect(probe.scripts.single, contains('document.cookie'));

      final quoted = _FakeProbe(
        jsResult: jsonEncode(jsonEncode({'token': 'qobuz-tok-2'})),
      );
      expect(await extractQobuzToken(quoted), {'token': 'qobuz-tok-2'});

      final empty = _FakeProbe(jsResult: jsonEncode({'token': ''}));
      expect(await extractQobuzToken(empty), isEmpty);
    });

    test(
      'extractSpotifyCredentials needs sp_dc and keeps sp_key optional',
      () async {
        final probe = _FakeProbe(
          cookies: {
            'https://open.spotify.com/': 'sp_dc=sp-dc-1; sp_key=sp-key-1',
          },
        );
        expect(await extractSpotifyCredentials(probe), {
          'sp_dc': 'sp-dc-1',
          'sp_key': 'sp-key-1',
        });

        final noKey = _FakeProbe(
          cookies: {'https://accounts.spotify.com/': 'sp_dc=sp-dc-2'},
        );
        expect(await extractSpotifyCredentials(noKey), {
          'sp_dc': 'sp-dc-2',
          'sp_key': '',
        });

        final signedOut = _FakeProbe(
          cookies: {'https://open.spotify.com/': 'sp_key=only-key'},
        );
        expect(await extractSpotifyCredentials(signedOut), isEmpty);
      },
    );

    test(
      'extractYoutubeCookie requires SAPISID and normalizes the header',
      () async {
        final probe = _FakeProbe(
          cookies: {
            'https://music.youtube.com/':
                'SID=sid-1; SAPISID=sapisid-1; HSID=hsid-1',
          },
        );
        final values = await extractYoutubeCookie(probe);
        expect(values, {'cookie': 'SID=sid-1; SAPISID=sapisid-1; HSID=hsid-1'});

        final withoutSapisid = _FakeProbe(
          cookies: {'https://music.youtube.com/': 'SID=sid-1; HSID=hsid-1'},
        );
        expect(await extractYoutubeCookie(withoutSapisid), isEmpty);
      },
    );

    test('decodeJsJsonObject rejects non-objects', () {
      expect(decodeJsJsonObject(null), isNull);
      expect(decodeJsJsonObject('null'), isNull);
      expect(decodeJsJsonObject('oops'), isNull);
      expect(decodeJsJsonObject('"plain string"'), isNull);
      expect(decodeJsJsonObject('{"a":1}'), {'a': 1});
    });
  });

  group('WebLoginPage manual fallback', () {
    Future<bool?> openPage(
      WidgetTester tester, {
      required WidgetBuilder builder,
      required Map<String, String> entries,
    }) async {
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: OmniTheme.dark(),
          home: _LoginLauncher(
            builder: builder,
            onResult: (value) => result = value,
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-login')));
      await tester.pumpAndSettle();
      for (final entry in entries.entries) {
        await tester.enterText(
          find.byKey(ValueKey('web-login-field-${entry.key}')),
          entry.value,
        );
      }
      await tester.tap(find.byKey(const ValueKey('web-login-manual-submit')));
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('Deezer ARL manual entry submits the value and pops', (
      tester,
    ) async {
      Map<String, String>? captured;
      final result = await openPage(
        tester,
        entries: const {'arl': 'arl-manual-1'},
        builder: (_) => WebLoginPage(
          title: 'Вход в Deezer',
          startUrl: 'https://www.deezer.com/login',
          browserUrl: 'https://www.deezer.com/login',
          webViewAvailable: false,
          extractor: extractDeezerArl,
          manualFields: const [
            WebLoginManualField(key: 'arl', label: 'ARL cookie Deezer'),
          ],
          onSubmit: (values) async {
            captured = values;
            return null;
          },
        ),
      );
      expect(captured, {'arl': 'arl-manual-1'});
      expect(result, isTrue);
      expect(find.byType(WebLoginPage), findsNothing);
    });

    testWidgets('Qobuz token manual entry submits the value and pops', (
      tester,
    ) async {
      Map<String, String>? captured;
      final result = await openPage(
        tester,
        entries: const {'token': 'qobuz-token-manual'},
        builder: (_) => WebLoginPage(
          title: 'Вход в Qobuz',
          startUrl: 'https://play.qobuz.com/login',
          webViewAvailable: false,
          extractor: extractQobuzToken,
          manualFields: const [
            WebLoginManualField(
              key: 'token',
              label: 'Токен Qobuz (user_auth_token)',
            ),
          ],
          onSubmit: (values) async {
            captured = values;
            return null;
          },
        ),
      );
      expect(captured, {'token': 'qobuz-token-manual'});
      expect(result, isTrue);
    });

    testWidgets('YouTube cookie manual entry submits the value and pops', (
      tester,
    ) async {
      Map<String, String>? captured;
      final result = await openPage(
        tester,
        entries: const {'cookie': 'SAPISID=abc; SID=def'},
        builder: (_) => WebLoginPage(
          title: 'Вход в YouTube Music',
          startUrl: 'https://accounts.google.com/ServiceLogin',
          webViewAvailable: false,
          extractor: extractYoutubeCookie,
          manualFields: const [
            WebLoginManualField(
              key: 'cookie',
              label: 'Cookie YouTube Music',
              obscure: false,
            ),
          ],
          onSubmit: (values) async {
            captured = values;
            return null;
          },
        ),
      );
      expect(captured, {'cookie': 'SAPISID=abc; SID=def'});
      expect(result, isTrue);
    });

    testWidgets('webview polling submits captured cookies and pops', (
      tester,
    ) async {
      final probe = _FakeProbe(
        cookies: {'https://www.deezer.com/': 'arl=arl-poll-1'},
      );
      Map<String, String>? captured;
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: OmniTheme.dark(),
          home: _LoginLauncher(
            builder: (_) => WebLoginPage(
              title: 'Вход в Deezer',
              startUrl: 'https://www.deezer.com/login',
              probe: probe,
              pollInterval: const Duration(seconds: 30),
              extractor: extractDeezerArl,
              manualFields: const [],
              onSubmit: (values) async {
                captured = values;
                return null;
              },
            ),
            onResult: (value) => result = value,
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-login')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('web-login-webview-placeholder')),
        findsOneWidget,
      );
      expect(captured, isNull);
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(captured, {'arl': 'arl-poll-1'});
      expect(result, isTrue);
      expect(find.byType(WebLoginPage), findsNothing);
    });

    testWidgets('webview polling retries only after the candidate changes', (
      tester,
    ) async {
      final probe = _FakeProbe(
        cookies: {'https://www.deezer.com/': 'arl=arl-bad'},
      );
      final attempts = <String>[];
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: OmniTheme.dark(),
          home: _LoginLauncher(
            builder: (_) => WebLoginPage(
              title: 'Вход в Deezer',
              startUrl: 'https://www.deezer.com/login',
              probe: probe,
              pollInterval: const Duration(milliseconds: 10),
              extractor: extractDeezerArl,
              manualFields: const [],
              onSubmit: (values) async {
                attempts.add(values['arl'] ?? '');
                return values['arl'] == 'arl-good' ? null : 'Deezer: ARL истёк';
              },
            ),
            onResult: (value) => result = value,
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-login')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump();

      expect(attempts, ['arl-bad']);
      expect(result, isNull);
      expect(find.byType(WebLoginPage), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('web-login-error'))).data,
        'Deezer: ARL истёк',
      );

      // The same rejected value must not be resubmitted on later ticks.
      await tester.pump(const Duration(milliseconds: 40));
      expect(attempts, ['arl-bad']);

      probe.cookies['https://www.deezer.com/'] = 'arl=arl-good';
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pumpAndSettle();
      expect(attempts, ['arl-bad', 'arl-good']);
      expect(result, isTrue);
    });

    testWidgets('multiline manual field stays visible and submits its value', (
      tester,
    ) async {
      Map<String, String>? captured;
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: OmniTheme.dark(),
          home: _LoginLauncher(
            builder: (_) => WebLoginPage(
              title: 'Вход в YouTube Music',
              startUrl: 'https://accounts.google.com/ServiceLogin',
              webViewAvailable: false,
              extractor: extractYoutubeCookie,
              manualFields: const [
                WebLoginManualField(
                  key: 'cookie',
                  label: 'Cookie YouTube Music',
                  minLines: 2,
                  maxLines: 3,
                ),
              ],
              onSubmit: (values) async {
                captured = values;
                return null;
              },
            ),
            onResult: (value) => result = value,
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-login')));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('web-login-field-cookie')),
      );
      expect(field.obscureText, isFalse);
      await tester.enterText(
        find.byKey(const ValueKey('web-login-field-cookie')),
        'SAPISID=abc; SID=def',
      );
      await tester.tap(find.byKey(const ValueKey('web-login-manual-submit')));
      await tester.pumpAndSettle();
      expect(captured, {'cookie': 'SAPISID=abc; SID=def'});
      expect(result, isTrue);
    });

    testWidgets('validation error keeps the form open and shows the message', (
      tester,
    ) async {
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: OmniTheme.dark(),
          home: _LoginLauncher(
            builder: (_) => WebLoginPage(
              title: 'Вход в Deezer',
              startUrl: 'https://www.deezer.com/login',
              webViewAvailable: false,
              extractor: extractDeezerArl,
              manualFields: const [
                WebLoginManualField(key: 'arl', label: 'ARL cookie Deezer'),
              ],
              onSubmit: (values) async => 'Deezer: ARL истёк',
            ),
            onResult: (value) => result = value,
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-login')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('web-login-field-arl')),
        'bad-arl',
      );
      await tester.tap(find.byKey(const ValueKey('web-login-manual-submit')));
      await tester.pumpAndSettle();

      expect(find.byType(WebLoginPage), findsOneWidget);
      expect(result, isNull);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('web-login-error'))).data,
        'Deezer: ARL истёк',
      );
    });

    testWidgets(
      'open-in-browser button uses the injected launcher and reports failure',
      (tester) async {
        Uri? opened;
        await tester.pumpWidget(
          MaterialApp(
            theme: OmniTheme.dark(),
            home: WebLoginPage(
              title: 'Вход в Deezer',
              startUrl: 'https://www.deezer.com/login',
              browserUrl: 'https://www.deezer.com/login',
              webViewAvailable: false,
              extractor: extractDeezerArl,
              manualFields: const [
                WebLoginManualField(key: 'arl', label: 'ARL cookie Deezer'),
              ],
              launchBrowser: (uri) async {
                opened = uri;
                return false;
              },
              onSubmit: (values) async => null,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('web-login-browser')));
        await tester.pumpAndSettle();
        expect(opened, Uri.parse('https://www.deezer.com/login'));
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('web-login-error')))
              .data,
          contains('Не удалось открыть браузер'),
        );
      },
    );

    testWidgets('open-in-browser button launches the URL on success', (
      tester,
    ) async {
      Uri? opened;
      await tester.pumpWidget(
        MaterialApp(
          theme: OmniTheme.dark(),
          home: WebLoginPage(
            title: 'Вход в Spotify',
            startUrl: 'https://accounts.spotify.com/login',
            browserUrl: 'https://accounts.spotify.com/login',
            webViewAvailable: false,
            extractor: extractSpotifyCredentials,
            manualFields: const [
              WebLoginManualField(key: 'sp_dc', label: 'sp_dc cookie'),
            ],
            launchBrowser: (uri) async {
              opened = uri;
              return true;
            },
            onSubmit: (values) async => null,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('web-login-browser')));
      await tester.pumpAndSettle();
      expect(opened, Uri.parse('https://accounts.spotify.com/login'));
      expect(find.byKey(const ValueKey('web-login-error')), findsNothing);
    });
  });

  group('SourcesController login form entry points', () {
    test(
      'loginDeezerFromForm validates through the bridge and stores the ARL',
      () async {
        final bridge = _AccountsFakeBridge();
        final secrets = FakeSecretStore();
        final container = _container(bridge: bridge, secrets: secrets);
        final controller = container.read(sourcesControllerProvider.notifier);
        await controller.ensureLoaded();

        final error = await controller.loginDeezerFromForm('  arl-form-1  ');
        expect(error, isNull);
        expect(bridge.deezerLoginCalls.single['arl'], 'arl-form-1');
        expect(secrets.values[SourceSecretKeys.deezerArl], 'arl-form-1');
        final state = container.read(sourcesControllerProvider);
        expect(state.deezerLoggedIn, isTrue);
        expect(state.error, isNull);
      },
    );

    test('loginDeezerFromForm error does not persist the ARL', () async {
      final bridge = _AccountsFakeBridge()..deezerLoginError = 'ARL истёк';
      final secrets = FakeSecretStore();
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(sourcesControllerProvider.notifier);
      await controller.ensureLoaded();
      await controller.logoutDeezer();

      final error = await controller.loginDeezerFromForm('arl-bad');
      expect(error, 'Deezer: ARL истёк');
      expect(secrets.values.containsKey(SourceSecretKeys.deezerArl), isFalse);
    });

    test(
      'loginQobuzTokenFromForm persists issued credentials on success',
      () async {
        final bridge = _AccountsFakeBridge();
        final secrets = FakeSecretStore();
        final container = _container(bridge: bridge, secrets: secrets);
        final controller = container.read(sourcesControllerProvider.notifier);
        await controller.ensureLoaded();

        final error = await controller.loginQobuzTokenFromForm(
          '  qobuz-user-token ',
        );
        expect(error, isNull);
        expect(bridge.qobuzTokenCalls.single['token'], 'qobuz-user-token');
        expect(
          secrets.values[SourceSecretKeys.qobuzToken],
          'qobuz-issued-token',
        );
        expect(secrets.values[SourceSecretKeys.qobuzEmail], _validQobuzEmail);
        expect(secrets.values[SourceSecretKeys.qobuzAppId], _validQobuzAppId);
        expect(
          secrets.values[SourceSecretKeys.qobuzAppSecret],
          _validQobuzAppSecret,
        );
        expect(
          container.read(sourcesControllerProvider).qobuzConfigured,
          isTrue,
        );
      },
    );

    test(
      'loginQobuzTokenFromForm error does not persist credentials',
      () async {
        final bridge = _AccountsFakeBridge()
          ..qobuzTokenError = 'Токен Qobuz отклонён';
        final secrets = FakeSecretStore();
        final container = _container(bridge: bridge, secrets: secrets);
        final controller = container.read(sourcesControllerProvider.notifier);
        await controller.ensureLoaded();

        final error = await controller.loginQobuzTokenFromForm('bad-token');
        expect(error, 'Qobuz: Токен Qobuz отклонён');
        expect(
          secrets.values.containsKey(SourceSecretKeys.qobuzToken),
          isFalse,
        );
      },
    );
  });

  group('AccountsController credentials', () {
    test(
      'load reads secrets, configures the runtime and applies the status',
      () async {
        final bridge = _AccountsFakeBridge();
        final secrets = FakeSecretStore();
        secrets.values.addAll({
          AccountSecretKeys.spotifySpDc: '  sp-dc-value  ',
          AccountSecretKeys.spotifySpKey: 'sp-key-value',
          AccountSecretKeys.youtubeCookie: 'SAPISID=abc; SID=def',
        });
        final container = _container(bridge: bridge, secrets: secrets);
        final controller = container.read(accountsControllerProvider.notifier);

        await controller.load();

        expect(bridge.accountsConfigureCalls.single, {
          'spotifySpDc': 'sp-dc-value',
          'spotifySpKey': 'sp-key-value',
          'youtubeCookie': 'SAPISID=abc; SID=def',
        });
        final state = container.read(accountsControllerProvider);
        expect(state.loaded, isTrue);
        expect(state.busy, isFalse);
        expect(state.error, isNull);
        expect(state.status.spotifyConfigured, isTrue);
        expect(state.status.youtubeConfigured, isTrue);
        expect(bridge.accountsStatusCalls, greaterThanOrEqualTo(1));
      },
    );

    test('load passes empty strings for unset providers', () async {
      final bridge = _AccountsFakeBridge();
      final container = _container(bridge: bridge, secrets: FakeSecretStore());
      final controller = container.read(accountsControllerProvider.notifier);
      await controller.load();
      expect(bridge.accountsConfigureCalls.single, {
        'spotifySpDc': '',
        'spotifySpKey': '',
        'youtubeCookie': '',
      });
      final state = container.read(accountsControllerProvider);
      expect(state.status.spotifyConfigured, isFalse);
      expect(state.status.youtubeConfigured, isFalse);
      expect(state.error, isNull);
    });

    test(
      'load drops poisoned secrets with a warning instead of leaking them',
      () async {
        final bridge = _AccountsFakeBridge();
        final secrets = FakeSecretStore();
        secrets.values.addAll({
          AccountSecretKeys.spotifySpDc: 'bad value with spaces',
          AccountSecretKeys.spotifySpKey: 'bad\nkey',
          AccountSecretKeys.youtubeCookie: 'SAPISID=abc\nSID=def',
        });
        final container = _container(bridge: bridge, secrets: secrets);
        final controller = container.read(accountsControllerProvider.notifier);
        await controller.load();

        expect(bridge.accountsConfigureCalls.single, {
          'spotifySpDc': '',
          'spotifySpKey': '',
          'youtubeCookie': '',
        });
        final error = container.read(accountsControllerProvider).error;
        expect(
          error,
          contains('Spotify sp_dc: сохранённое значение повреждено'),
        );
        expect(
          error,
          contains('Spotify sp_key: сохранённое значение повреждено'),
        );
        expect(error, contains('YouTube cookie: сохранённый cookie повреждён'));
        expect(error, isNot(contains('bad value with spaces')));
      },
    );

    test('ensureLoaded loads only once', () async {
      final bridge = _AccountsFakeBridge();
      final container = _container(bridge: bridge, secrets: FakeSecretStore());
      final controller = container.read(accountsControllerProvider.notifier);
      await controller.ensureLoaded();
      await controller.ensureLoaded();
      expect(bridge.accountsConfigureCalls, hasLength(1));
    });

    test('loginSpotify validates, persists and refreshes the status', () async {
      final bridge = _AccountsFakeBridge();
      final secrets = FakeSecretStore();
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.loginSpotify('  sp-dc-1  ', ' sp-key-1 ');

      expect(bridge.spotifyLoginCalls.single, {
        'spDc': 'sp-dc-1',
        'spKey': 'sp-key-1',
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      expect(secrets.values[AccountSecretKeys.spotifySpDc], 'sp-dc-1');
      expect(secrets.values[AccountSecretKeys.spotifySpKey], 'sp-key-1');
      final state = container.read(accountsControllerProvider);
      expect(state.error, isNull);
      expect(state.status.spotifyConfigured, isTrue);
      expect(state.status.spotifyDisplayName, 'Spotify Tester');
      expect(state.info, 'Spotify: вход выполнен');
    });

    test(
      'loginSpotify error keeps secrets untouched and reports the error',
      () async {
        final bridge = _AccountsFakeBridge()
          ..spotifyLoginError = 'Неверный sp_dc';
        final secrets = FakeSecretStore();
        final container = _container(bridge: bridge, secrets: secrets);
        final controller = container.read(accountsControllerProvider.notifier);

        await controller.loginSpotify('sp-dc-bad', 'sp-key-bad');

        expect(bridge.spotifyLoginCalls.single['spDc'], 'sp-dc-bad');
        expect(
          secrets.values.containsKey(AccountSecretKeys.spotifySpDc),
          isFalse,
        );
        expect(
          secrets.values.containsKey(AccountSecretKeys.spotifySpKey),
          isFalse,
        );
        final state = container.read(accountsControllerProvider);
        expect(state.error, 'Spotify: Неверный sp_dc');
        expect(state.status.spotifyConfigured, isFalse);
        expect(state.info, isNull);
      },
    );

    test(
      'loginSpotify rejects empty or malformed sp_dc without calling the core',
      () async {
        final bridge = _AccountsFakeBridge();
        final container = _container(
          bridge: bridge,
          secrets: FakeSecretStore(),
        );
        final controller = container.read(accountsControllerProvider.notifier);

        await controller.loginSpotify('   ', '');
        expect(
          container.read(accountsControllerProvider).error,
          'Spotify: укажите sp_dc cookie',
        );
        await controller.loginSpotify('sp dc', '');
        expect(
          container.read(accountsControllerProvider).error,
          'Spotify: значение cookie содержит недопустимые символы',
        );
        expect(bridge.spotifyLoginCalls, isEmpty);
      },
    );

    test('loginSpotify without sp_key removes a stale stored sp_key', () async {
      final bridge = _AccountsFakeBridge();
      final secrets = FakeSecretStore();
      secrets.values[AccountSecretKeys.spotifySpKey] = 'old-key';
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.loginSpotify('sp-dc-2', '');
      expect(secrets.values[AccountSecretKeys.spotifySpDc], 'sp-dc-2');
      expect(
        secrets.values.containsKey(AccountSecretKeys.spotifySpKey),
        isFalse,
      );
    });

    test('loginSpotifyFromForm returns the error message or null', () async {
      final bridge = _AccountsFakeBridge()
        ..spotifyLoginError = 'Неверный sp_dc';
      final container = _container(bridge: bridge, secrets: FakeSecretStore());
      final controller = container.read(accountsControllerProvider.notifier);
      expect(
        await controller.loginSpotifyFromForm(spDc: 'dc', spKey: ''),
        'Spotify: Неверный sp_dc',
      );
      bridge.spotifyLoginError = null;
      expect(
        await controller.loginSpotifyFromForm(spDc: 'dc', spKey: ''),
        isNull,
      );
    });

    test('logoutSpotify clears secrets and status', () async {
      final bridge = _AccountsFakeBridge()
        ..spotifyConfigured = true
        ..spotifyDisplayName = 'Spotify Tester';
      final secrets = FakeSecretStore();
      secrets.values.addAll({
        AccountSecretKeys.spotifySpDc: 'dc',
        AccountSecretKeys.spotifySpKey: 'key',
      });
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.logoutSpotify();

      expect(bridge.spotifyLogoutCalls, 1);
      expect(
        secrets.values.containsKey(AccountSecretKeys.spotifySpDc),
        isFalse,
      );
      expect(
        secrets.values.containsKey(AccountSecretKeys.spotifySpKey),
        isFalse,
      );
      final state = container.read(accountsControllerProvider);
      expect(state.status.spotifyConfigured, isFalse);
      expect(state.info, 'Spotify: выход выполнен');
    });

    test('refreshSpotifyProfile loads e-mail and display name', () async {
      final bridge = _AccountsFakeBridge()..spotifyConfigured = true;
      final container = _container(bridge: bridge, secrets: FakeSecretStore());
      final controller = container.read(accountsControllerProvider.notifier);
      await controller.load();
      await controller.refreshSpotifyProfile();
      final state = container.read(accountsControllerProvider);
      expect(state.spotifyEmail, 'sp@example.com');
      expect(state.spotifyImageUrl, 'https://i.scdn.co/image/avatar');
      expect(state.info, 'Spotify: Spotify Tester · sp@example.com');
    });

    test('loginYoutube validates, persists and refreshes the status', () async {
      final bridge = _AccountsFakeBridge();
      final secrets = FakeSecretStore();
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.loginYoutube('SAPISID=abc; SID=def');

      expect(bridge.youtubeLoginCalls.single['cookie'], 'SAPISID=abc; SID=def');
      expect(
        secrets.values[AccountSecretKeys.youtubeCookie],
        'SAPISID=abc; SID=def',
      );
      final state = container.read(accountsControllerProvider);
      expect(state.error, isNull);
      expect(state.status.youtubeConfigured, isTrue);
      expect(state.status.youtubeName, 'YT Tester');
      expect(state.info, 'YouTube: вход выполнен');
    });

    test('loginYoutube error does not store the cookie', () async {
      final bridge = _AccountsFakeBridge()
        ..youtubeLoginError = 'YouTube: нет SAPISID';
      final secrets = FakeSecretStore();
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.loginYoutube('SID=sid-1');

      expect(bridge.youtubeLoginCalls.single['cookie'], 'SID=sid-1');
      expect(
        secrets.values.containsKey(AccountSecretKeys.youtubeCookie),
        isFalse,
      );
      final state = container.read(accountsControllerProvider);
      expect(state.error, 'YouTube: нет SAPISID');
      expect(state.info, isNull);
    });

    test('loginYoutube rejects multi-line or empty cookies without calling the core', () async {
      final bridge = _AccountsFakeBridge();
      final container = _container(bridge: bridge, secrets: FakeSecretStore());
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.loginYoutube('   ');
      expect(
        container.read(accountsControllerProvider).error,
        'YouTube: вставьте cookie из браузера',
      );
      await controller.loginYoutube('SAPISID=abc\nSID=def');
      expect(
        container.read(accountsControllerProvider).error,
        contains('cookie должен быть одной строкой'),
      );
      expect(bridge.youtubeLoginCalls, isEmpty);
    });

    test('loginYoutubeFromForm returns the error message or null', () async {
      final bridge = _AccountsFakeBridge()
        ..youtubeLoginError = 'YouTube: отказ';
      final container = _container(bridge: bridge, secrets: FakeSecretStore());
      final controller = container.read(accountsControllerProvider.notifier);
      expect(
        await controller.loginYoutubeFromForm('SAPISID=abc'),
        'YouTube: отказ',
      );
      bridge.youtubeLoginError = null;
      expect(await controller.loginYoutubeFromForm('SAPISID=abc'), isNull);
    });

    test('logoutYoutube clears the stored cookie and status', () async {
      final bridge = _AccountsFakeBridge()..youtubeConfigured = true;
      final secrets = FakeSecretStore();
      secrets.values[AccountSecretKeys.youtubeCookie] = 'SAPISID=abc';
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.logoutYoutube();

      expect(bridge.youtubeLogoutCalls, 1);
      expect(
        secrets.values.containsKey(AccountSecretKeys.youtubeCookie),
        isFalse,
      );
      final state = container.read(accountsControllerProvider);
      expect(state.status.youtubeConfigured, isFalse);
      expect(state.info, 'YouTube: выход выполнен');
    });

    test('every logout clears WebView cookies without a platform plugin and still succeeds', () async {
      final bridge = _AccountsFakeBridge()
        ..spotifyConfigured = true
        ..youtubeConfigured = true
        ..deezerLoggedIn = true
        ..qobuzConfigured = true;
      final secrets = FakeSecretStore();
      secrets.values.addAll({
        AccountSecretKeys.spotifySpDc: 'dc',
        AccountSecretKeys.spotifySpKey: 'key',
        AccountSecretKeys.youtubeCookie: 'SAPISID=abc',
        SourceSecretKeys.deezerArl: 'arl-1',
        SourceSecretKeys.qobuzToken: 'qobuz-token',
        SourceSecretKeys.qobuzEmail: _validQobuzEmail,
        SourceSecretKeys.qobuzAppId: _validQobuzAppId,
        SourceSecretKeys.qobuzAppSecret: _validQobuzAppSecret,
      });
      final container = _container(bridge: bridge, secrets: secrets);
      final accounts = container.read(accountsControllerProvider.notifier);
      final sources = container.read(sourcesControllerProvider.notifier);

      await accounts.logoutSpotify();
      expect(
        container.read(accountsControllerProvider).info,
        'Spotify: выход выполнен',
      );
      expect(
        container.read(accountsControllerProvider).status.spotifyConfigured,
        isFalse,
      );
      await accounts.logoutYoutube();
      expect(
        container.read(accountsControllerProvider).info,
        'YouTube: выход выполнен',
      );
      expect(
        container.read(accountsControllerProvider).status.youtubeConfigured,
        isFalse,
      );
      await sources.logoutDeezer();
      expect(
        container.read(sourcesControllerProvider).info,
        'Deezer: выход выполнен',
      );
      expect(container.read(sourcesControllerProvider).deezerLoggedIn, isFalse);
      await sources.logoutQobuz();
      expect(
        container.read(sourcesControllerProvider).info,
        'Qobuz: выход выполнен',
      );
      expect(
        container.read(sourcesControllerProvider).qobuzConfigured,
        isFalse,
      );

      expect(container.read(accountsControllerProvider).error, isNull);
      expect(container.read(sourcesControllerProvider).error, isNull);
      expect(secrets.values, isEmpty);
    });

    test('refreshYoutubeProfile reports the account name', () async {
      final bridge = _AccountsFakeBridge()..youtubeConfigured = true;
      final container = _container(bridge: bridge, secrets: FakeSecretStore());
      final controller = container.read(accountsControllerProvider.notifier);
      await controller.load();
      await controller.refreshYoutubeProfile();
      expect(
        container.read(accountsControllerProvider).info,
        'YouTube: YT Tester Refreshed',
      );
    });
  });

  group('AccountsController library imports', () {
    test('importSpotifySaved stores tracks in a local playlist', () async {
      final bridge = _AccountsFakeBridge()
        ..spotifySaved = [
          _remoteTrack('sp-1', 'One', hintKey: 'spotify', hintValue: 'sp-1'),
          _remoteTrack('sp-2', 'Two', hintKey: 'spotify', hintValue: 'sp-2'),
        ];
      final h = await _createHarness(bridge);
      addTearDown(h.dispose);
      final container = _dbContainer(h);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.importSpotifySaved();

      expect(bridge.spotifySavedCalls.single, {
        'limit': 100,
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      final state = container.read(accountsControllerProvider);
      expect(state.error, isNull);
      expect(state.spotifySavedTracks, hasLength(2));
      expect(state.spotifySavedLikedIds, {'sp-1', 'sp-2'});
      expect(state.info, 'Spotify: импортировано 2 треков');

      final playlists = await h.db.playlists();
      final imported = playlists.singleWhere(
        (playlist) => playlist.name == 'Лайки Spotify',
      );
      final ids = await h.db.playlistTrackIds(imported.id);
      expect(ids, ['sp-1', 'sp-2']);
      expect(await h.db.tracksByIds(ids), hasLength(2));
    });

    test('loadSpotifyPlaylists parses playlists and importSpotifyPlaylist imports tracks', () async {
      final bridge = _AccountsFakeBridge()
        ..spotifyPlaylistsRaw = jsonEncode([
          {'id': 'sp-pl-1', 'name': 'Discover Weekly', 'track_count': 30},
        ])
        ..spotifyPlaylistTracksResult = [
          _remoteTrack('sp-10', 'Ten', hintKey: 'spotify', hintValue: 'sp-10'),
        ];
      final h = await _createHarness(bridge);
      addTearDown(h.dispose);
      final container = _dbContainer(h);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.loadSpotifyPlaylists();
      var state = container.read(accountsControllerProvider);
      expect(state.spotifyPlaylists.single.name, 'Discover Weekly');
      expect(state.info, 'Spotify: плейлистов — 1');

      await controller.importSpotifyPlaylist(
        playlistId: 'sp-pl-1',
        name: 'Discover Weekly',
      );
      expect(bridge.spotifyPlaylistTracksCalls.single, {
        'playlistId': 'sp-pl-1',
        'limit': 200,
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      state = container.read(accountsControllerProvider);
      expect(state.info, 'Spotify: «Discover Weekly» — импортировано 1 треков');
      final playlists = await h.db.playlists();
      expect(
        playlists.any((playlist) => playlist.name == 'Discover Weekly'),
        isTrue,
      );
    });

    test(
      'loadSpotifyRecommendations without Spotify seeds reports a clear error',
      () async {
        final bridge = _AccountsFakeBridge();
        final h = await _createHarness(bridge);
        addTearDown(h.dispose);
        final container = _dbContainer(h);
        final controller = container.read(accountsControllerProvider.notifier);

        await controller.loadSpotifyRecommendations();

        final state = container.read(accountsControllerProvider);
        expect(bridge.spotifyRecommendationCalls, isEmpty);
        expect(state.error, contains('Рекомендации Spotify:'));
        expect(state.error, contains('нет локальных треков Spotify'));
      },
    );

    test(
      'loadSpotifyRecommendations uses imported Spotify tracks as seeds',
      () async {
        final bridge = _AccountsFakeBridge()
          ..spotifySaved = [
            _remoteTrack(
              'sp-1',
              'One',
              hintKey: 'spotify',
              hintValue: 'sp-seed',
            ),
          ]
          ..spotifyRecommendationTracks = [
            _remoteTrack('sp-9', 'Rec', hintKey: 'spotify', hintValue: 'sp-9'),
          ];
        final h = await _createHarness(bridge);
        addTearDown(h.dispose);
        final container = _dbContainer(h);
        final controller = container.read(accountsControllerProvider.notifier);

        await controller.importSpotifySaved();
        await controller.loadSpotifyRecommendations();

        expect(bridge.spotifyRecommendationCalls.single, {
          'seedTracks': ['sp-seed'],
          'seedArtists': <String>[],
          'limit': 50,
          'mode': rust.VpnMode.directOnly,
          'socksPort': null,
        });
        final state = container.read(accountsControllerProvider);
        expect(state.error, isNull);
        expect(state.info, 'Spotify: рекомендаций — 1');
        final playlists = await h.db.playlists();
        expect(
          playlists.any((playlist) => playlist.name == 'Рекомендации Spotify'),
          isTrue,
        );
      },
    );

    test(
      'setSpotifySaved calls the bridge and toggles the liked set',
      () async {
        final bridge = _AccountsFakeBridge()
          ..spotifySaved = [
            _remoteTrack('sp-1', 'One', hintKey: 'spotify', hintValue: 'sp-1'),
          ];
        final h = await _createHarness(bridge);
        addTearDown(h.dispose);
        final container = _dbContainer(h);
        final controller = container.read(accountsControllerProvider.notifier);

        await controller.importSpotifySaved();
        await controller.setSpotifySaved(trackId: 'sp-1', saved: false);
        expect(bridge.spotifySetSavedCalls.single, {
          'trackId': 'sp-1',
          'saved': false,
          'mode': rust.VpnMode.directOnly,
          'socksPort': null,
        });
        expect(
          container.read(accountsControllerProvider).spotifySavedLikedIds,
          isEmpty,
        );

        await controller.setSpotifySaved(trackId: 'sp-1', saved: true);
        expect(
          container.read(accountsControllerProvider).spotifySavedLikedIds,
          {'sp-1'},
        );
        expect(
          container.read(accountsControllerProvider).info,
          'Spotify: трек добавлен в избранное',
        );
      },
    );

    test('importDeezerFavorites creates a local playlist and setDeezerFavorite toggles', () async {
      final bridge = _AccountsFakeBridge()
        ..deezerFavorites = [
          _remoteTrack('dz-1', 'Fav One', hintKey: 'deezer', hintValue: '1001'),
        ];
      final h = await _createHarness(bridge);
      addTearDown(h.dispose);
      final container = _dbContainer(h);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.importDeezerFavorites();

      expect(bridge.deezerFavoriteCalls.single, {
        'limit': 100,
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      var state = container.read(accountsControllerProvider);
      expect(state.error, isNull);
      expect(state.deezerFavoriteLikedIds, {'1001'});
      expect(state.info, 'Deezer: импортировано 1 треков');
      final playlists = await h.db.playlists();
      final imported = playlists.singleWhere(
        (playlist) => playlist.name == 'Избранное Deezer',
      );
      expect(await h.db.playlistTrackIds(imported.id), ['dz-1']);

      await controller.setDeezerFavorite(trackId: '1001', liked: false);
      expect(bridge.deezerSetFavoriteCalls.single, {
        'trackId': '1001',
        'liked': false,
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      state = container.read(accountsControllerProvider);
      expect(state.deezerFavoriteLikedIds, isEmpty);
      expect(state.info, 'Deezer: трек убран из избранного');
    });

    test('Deezer playlist load, import and writes call the bridge with cleaned ids', () async {
      final bridge = _AccountsFakeBridge()
        ..deezerPlaylistsRaw = jsonEncode([
          {'id': '5100', 'title': 'Road Trip', 'track_count': 3},
        ])
        ..deezerPlaylistTracks = [
          _remoteTrack('dz-2', 'Trip', hintKey: 'deezer', hintValue: '2002'),
        ];
      final h = await _createHarness(bridge);
      addTearDown(h.dispose);
      final container = _dbContainer(h);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.loadDeezerPlaylists();
      var state = container.read(accountsControllerProvider);
      expect(state.deezerPlaylists.single.id, '5100');
      expect(state.deezerPlaylists.single.name, 'Road Trip');
      expect(state.info, 'Deezer: плейлистов — 1');

      await controller.importDeezerPlaylist(
        playlistId: '5100',
        name: 'Road Trip',
      );
      expect(bridge.deezerPlaylistTracksCalls.single, {
        'playlistId': '5100',
        'limit': 200,
      });
      state = container.read(accountsControllerProvider);
      expect(state.info, 'Deezer: «Road Trip» — импортировано 1 треков');
      final playlists = await h.db.playlists();
      expect(playlists.any((playlist) => playlist.name == 'Road Trip'), isTrue);

      await controller.createDeezerPlaylist(
        title: '  Road Trip  ',
        trackIds: const [' 101 ', '102', '101', ''],
      );
      expect(bridge.deezerCreatePlaylistCalls.single, {
        'title': 'Road Trip',
        'trackIds': ['101', '102'],
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      state = container.read(accountsControllerProvider);
      expect(state.info, 'Deezer: плейлист «Road Trip» создан (id 777000)');

      await controller.addToDeezerPlaylist(
        playlistId: ' 5100 ',
        trackIds: const ['101', '102'],
      );
      expect(bridge.deezerAddToPlaylistCalls.single, {
        'playlistId': '5100',
        'trackIds': ['101', '102'],
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });

      await controller.removeFromDeezerPlaylist(
        playlistId: '5100',
        trackIds: const ['102'],
      );
      expect(bridge.deezerRemoveFromPlaylistCalls.single, {
        'playlistId': '5100',
        'trackIds': ['102'],
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      state = container.read(accountsControllerProvider);
      expect(state.info, 'Deezer: удалено треков — 1');
    });

    test(
      'Deezer playlist writes reject missing ids without calling the bridge',
      () async {
        final bridge = _AccountsFakeBridge();
        final h = await _createHarness(bridge);
        addTearDown(h.dispose);
        final container = _dbContainer(h);
        final controller = container.read(accountsControllerProvider.notifier);

        await controller.createDeezerPlaylist(title: '  ', trackIds: const []);
        expect(
          container.read(accountsControllerProvider).error,
          'Создание плейлиста Deezer: укажите название плейлиста',
        );
        await controller.addToDeezerPlaylist(
          playlistId: '5100',
          trackIds: const [],
        );
        expect(
          container.read(accountsControllerProvider).error,
          'Добавление в плейлист Deezer: укажите id треков Deezer',
        );
        await controller.removeFromDeezerPlaylist(
          playlistId: '  ',
          trackIds: const ['1'],
        );
        expect(
          container.read(accountsControllerProvider).error,
          'Удаление из плейлиста Deezer: укажите id плейлиста Deezer',
        );
        expect(bridge.deezerCreatePlaylistCalls, isEmpty);
        expect(bridge.deezerAddToPlaylistCalls, isEmpty);
        expect(bridge.deezerRemoveFromPlaylistCalls, isEmpty);
      },
    );

    test('importYoutubeLikedSongs keeps the list and setYoutubeLiked removes the unlike', () async {
      final bridge = _AccountsFakeBridge()
        ..youtubeLiked = [
          _remoteTrack('yt-a', 'Alpha', hintKey: 'youtube', hintValue: 'vid-a'),
          _remoteTrack('yt-b', 'Beta', hintKey: 'youtube', hintValue: 'vid-b'),
        ];
      final h = await _createHarness(bridge);
      addTearDown(h.dispose);
      final container = _dbContainer(h);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.importYoutubeLikedSongs();

      var state = container.read(accountsControllerProvider);
      expect(state.error, isNull);
      expect(state.youtubeLikedTracks, hasLength(2));
      expect(state.youtubeLikedIds, {'vid-a', 'vid-b'});
      expect(state.info, 'YouTube: импортировано 2 треков');
      final playlists = await h.db.playlists();
      final imported = playlists.singleWhere(
        (playlist) => playlist.name == 'Лайки YouTube',
      );
      expect(await h.db.playlistTrackIds(imported.id), ['yt-a', 'yt-b']);

      await controller.setYoutubeLiked(videoId: 'vid-a', liked: false);

      expect(bridge.youtubeSetLikedCalls.single, {
        'videoId': 'vid-a',
        'liked': false,
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      state = container.read(accountsControllerProvider);
      expect(state.youtubeLikedIds, {'vid-b'});
      expect(state.youtubeLikedTracks.map((track) => track.id), ['yt-b']);
      expect(state.info, 'YouTube: лайк убран');
    });

    test('YouTube playlists and history import into local playlists', () async {
      final bridge = _AccountsFakeBridge()
        ..youtubePlaylistsRaw = jsonEncode([
          {'id': 'PL-1', 'name': 'Mix', 'track_count': 2},
        ])
        ..youtubePlaylistTracksResult = [
          _remoteTrack(
            'yt-p1',
            'Playlist Track',
            hintKey: 'youtube',
            hintValue: 'vid-p1',
          ),
        ]
        ..youtubeHistoryTracks = [
          _remoteTrack(
            'yt-h1',
            'History Track',
            hintKey: 'youtube',
            hintValue: 'vid-h1',
          ),
        ];
      final h = await _createHarness(bridge);
      addTearDown(h.dispose);
      final container = _dbContainer(h);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.loadYoutubePlaylists();
      var state = container.read(accountsControllerProvider);
      expect(state.youtubePlaylists.single.name, 'Mix');
      expect(state.info, 'YouTube: плейлистов — 1');

      await controller.importYoutubePlaylist(playlistId: 'PL-1', name: 'Mix');
      expect(bridge.youtubePlaylistTracksCalls.single, {
        'playlistId': 'PL-1',
        'limit': 200,
      });
      state = container.read(accountsControllerProvider);
      expect(state.info, 'YouTube: «Mix» — импортировано 1 треков');

      await controller.importYoutubeHistory();
      state = container.read(accountsControllerProvider);
      expect(state.info, 'YouTube: импортировано 1 треков');
      final playlists = await h.db.playlists();
      expect(playlists.any((playlist) => playlist.name == 'Mix'), isTrue);
      expect(
        playlists.any((playlist) => playlist.name == 'История YouTube'),
        isTrue,
      );
    });

    test(
      're-importing Spotify saved songs reuses tracks and the local playlist',
      () async {
        final bridge = _AccountsFakeBridge()
          ..spotifySaved = [
            _remoteTrack(
              'sp-run1-1',
              'One',
              hintKey: 'spotify',
              hintValue: 'sp-1',
            ),
            _remoteTrack(
              'sp-run1-2',
              'Two',
              hintKey: 'spotify',
              hintValue: 'sp-2',
            ),
          ];
        final h = await _createHarness(bridge);
        addTearDown(h.dispose);
        final container = _dbContainer(h);
        final controller = container.read(accountsControllerProvider.notifier);

        await controller.importSpotifySaved();
        final firstPlaylist = (await h.db.playlists()).singleWhere(
          (playlist) => playlist.name == 'Лайки Spotify',
        );
        expect(await h.db.playlistTrackIds(firstPlaylist.id), [
          'sp-run1-1',
          'sp-run1-2',
        ]);

        // The bridge mints fresh UUIDs on every fetch: the second import must still reuse
        // the stored rows, append the new track and keep a single playlist.
        bridge.spotifySaved = [
          _remoteTrack(
            'sp-run2-1',
            'One',
            hintKey: 'spotify',
            hintValue: 'sp-1',
          ),
          _remoteTrack(
            'sp-run2-2',
            'Two',
            hintKey: 'spotify',
            hintValue: 'sp-2',
          ),
          _remoteTrack(
            'sp-run2-3',
            'Three',
            hintKey: 'spotify',
            hintValue: 'sp-3',
          ),
        ];
        await controller.importSpotifySaved();

        final playlists = await h.db.playlists();
        expect(
          playlists.where((playlist) => playlist.name == 'Лайки Spotify'),
          hasLength(1),
        );
        expect(await h.db.playlistTrackIds(firstPlaylist.id), [
          'sp-run1-1',
          'sp-run1-2',
          'sp-run2-3',
        ]);
        final library = await h.db.allTracksWithFeatures();
        expect(library.tracks.map((track) => track.id).toSet(), {
          'sp-run1-1',
          'sp-run1-2',
          'sp-run2-3',
        });
        expect(
          library.tracks
              .singleWhere((track) => track.id == 'sp-run1-1')
              .sourceHints['spotify'],
          'sp-1',
        );
      },
    );

    test('re-importing Deezer and YouTube libraries keeps one playlist and no duplicates', () async {
      final bridge = _AccountsFakeBridge()
        ..deezerPlaylistTracks = [
          _remoteTrack('dz-run1', 'Trip', hintKey: 'deezer', hintValue: '2002'),
        ]
        ..youtubeLiked = [
          _remoteTrack(
            'yt-run1',
            'Alpha',
            hintKey: 'youtube',
            hintValue: 'vid-a',
          ),
        ];
      final h = await _createHarness(bridge);
      addTearDown(h.dispose);
      final container = _dbContainer(h);
      final controller = container.read(accountsControllerProvider.notifier);

      await controller.importDeezerPlaylist(
        playlistId: '5100',
        name: 'Road Trip',
      );
      await controller.importYoutubeLikedSongs();
      final before = await h.db.playlists();
      final deezerPlaylist = before.singleWhere(
        (playlist) => playlist.name == 'Road Trip',
      );
      final youtubePlaylist = before.singleWhere(
        (playlist) => playlist.name == 'Лайки YouTube',
      );

      bridge.deezerPlaylistTracks = [
        _remoteTrack('dz-run2', 'Trip', hintKey: 'deezer', hintValue: '2002'),
      ];
      bridge.youtubeLiked = [
        _remoteTrack(
          'yt-run2',
          'Alpha',
          hintKey: 'youtube',
          hintValue: 'vid-a',
        ),
      ];
      await controller.importDeezerPlaylist(
        playlistId: '5100',
        name: 'Road Trip',
      );
      await controller.importYoutubeLikedSongs();

      expect(await h.db.playlistTrackIds(deezerPlaylist.id), ['dz-run1']);
      expect(await h.db.playlistTrackIds(youtubePlaylist.id), ['yt-run1']);
      final playlists = await h.db.playlists();
      expect(playlists, hasLength(2));
      final library = await h.db.allTracksWithFeatures();
      expect(library.tracks.map((track) => track.id).toSet(), {
        'dz-run1',
        'yt-run1',
      });
    });

    test('import creates a new playlist when only a smart playlist shares the name', () async {
      final bridge = _AccountsFakeBridge()
        ..spotifySaved = [
          _remoteTrack('sp-1', 'One', hintKey: 'spotify', hintValue: 'sp-1'),
        ];
      final h = await _createHarness(bridge);
      addTearDown(h.dispose);
      final container = _dbContainer(h);
      final controller = container.read(accountsControllerProvider.notifier);
      final smartId = await h.db.createPlaylist(
        name: 'Лайки Spotify',
        isSmart: true,
        smartRulesJson: '{"rules":[]}',
      );

      await controller.importSpotifySaved();

      final playlists = await h.db.playlists();
      final imported = playlists.singleWhere(
        (playlist) => playlist.name == 'Лайки Spotify' && !playlist.isSmart,
      );
      expect(imported.id, isNot(smartId));
      expect(await h.db.playlistTrackIds(imported.id), ['sp-1']);
      expect(await h.db.playlistTrackIds(smartId), isEmpty);
    });
  });

  group('AccountsSettingsSection', () {
    testWidgets(
      'renders statuses, hides Deezer library and toggles listen log',
      (tester) async {
        final bridge = _AccountsFakeBridge();
        final h = (await tester.runAsync(() => _createHarness(bridge)))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        await tester.pumpWidget(
          ProviderScope(overrides: h.overrides(), child: _sectionApp()),
        );
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('accounts-spotify-status')),
              )
              .data,
          'Не подключён — лайки и плейлисты Spotify недоступны',
        );
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('accounts-youtube-status')),
              )
              .data,
          'Не подключён — лайки и плейлисты YouTube Music недоступны',
        );
        expect(
          find.byKey(const ValueKey('accounts-deezer-import-favorites')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('accounts-deezer-status')),
          findsOneWidget,
        );

        final container = ProviderScope.containerOf(
          tester.element(find.byType(AccountsSettingsSection)),
        );
        expect(container.read(appSettingsProvider).deezerListenLog, isFalse);
        await _tap(tester, 'settings-deezer-listen-log');
        expect(container.read(appSettingsProvider).deezerListenLog, isTrue);
        await _tap(tester, 'settings-deezer-listen-log');
        expect(container.read(appSettingsProvider).deezerListenLog, isFalse);
      },
    );

    testWidgets('manual Spotify save persists sp_dc and updates the status', (
      tester,
    ) async {
      final bridge = _AccountsFakeBridge();
      final h = (await tester.runAsync(() => _createHarness(bridge)))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: _sectionApp()),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('accounts-spotify-sp-dc')),
        'sp-dc-manual',
      );
      await _tap(tester, 'accounts-spotify-save');

      expect(bridge.spotifyLoginCalls.single['spDc'], 'sp-dc-manual');
      expect(
        h.secrets.secrets.values[AccountSecretKeys.spotifySpDc],
        'sp-dc-manual',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('accounts-spotify-status')))
            .data,
        'Подключён: Spotify Tester',
      );
      expect(find.byKey(const ValueKey('accounts-info')), findsOneWidget);
    });

    testWidgets(
      'manual YouTube save persists the cookie and updates the status',
      (tester) async {
        final bridge = _AccountsFakeBridge();
        final h = (await tester.runAsync(() => _createHarness(bridge)))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        await tester.pumpWidget(
          ProviderScope(overrides: h.overrides(), child: _sectionApp()),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('accounts-youtube-cookie')),
          'SAPISID=abc; SID=def',
        );
        await _tap(tester, 'accounts-youtube-save');

        expect(
          bridge.youtubeLoginCalls.single['cookie'],
          'SAPISID=abc; SID=def',
        );
        expect(
          h.secrets.secrets.values[AccountSecretKeys.youtubeCookie],
          'SAPISID=abc; SID=def',
        );
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('accounts-youtube-status')),
              )
              .data,
          'Подключён: YT Tester',
        );
        expect(
          find.byKey(const ValueKey('accounts-youtube-profile-info')),
          findsOneWidget,
        );
      },
    );

    testWidgets('Deezer library actions appear when Deezer is connected', (
      tester,
    ) async {
      final bridge = _AccountsFakeBridge();
      final h = (await tester.runAsync(() => _createHarness(bridge)))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      h.secrets.secrets.values[SourceSecretKeys.deezerArl] = 'arl-1';
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: _sectionApp()),
      );
      await tester.pumpAndSettle();

      expect(bridge.deezerLoginCalls.single['arl'], 'arl-1');
      expect(
        find.byKey(const ValueKey('accounts-deezer-import-favorites')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('accounts-deezer-status')))
            .data,
        'Deezer подключён — библиотека доступна',
      );

      // An empty favorites answer surfaces the error banner without touching the database.
      await _tap(tester, 'accounts-deezer-import-favorites');
      expect(bridge.deezerFavoriteCalls.single['limit'], 100);
      expect(
        find.textContaining(
          'Избранное Deezer: в аккаунте нет избранных треков',
        ),
        findsOneWidget,
      );
    });
  });
}
