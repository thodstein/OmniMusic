import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/features/settings/web_login_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('matchesAllowedWebLoginHost', () {
    test('matches exact hosts and subdomains case-insensitively', () {
      expect(
        matchesAllowedWebLoginHost('deezer.com', const ['deezer.com']),
        isTrue,
      );
      expect(
        matchesAllowedWebLoginHost('www.deezer.com', const ['deezer.com']),
        isTrue,
      );
      expect(
        matchesAllowedWebLoginHost('WWW.DEEZER.COM', const ['deezer.com']),
        isTrue,
      );
      expect(
        matchesAllowedWebLoginHost('deezer.com', const ['DEEZER.COM']),
        isTrue,
      );
    });

    test('never matches lookalike or unrelated suffixes', () {
      expect(
        matchesAllowedWebLoginHost('notdeezer.com', const ['deezer.com']),
        isFalse,
      );
      expect(
        matchesAllowedWebLoginHost('evil-deezer.com', const ['deezer.com']),
        isFalse,
      );
      expect(
        matchesAllowedWebLoginHost('deezer.com.evil.example', const [
          'deezer.com',
        ]),
        isFalse,
      );
      expect(matchesAllowedWebLoginHost('', const ['deezer.com']), isFalse);
      expect(matchesAllowedWebLoginHost('deezer.com', const ['']), isFalse);
      expect(
        matchesAllowedWebLoginHost('deezer.com', const <String>[]),
        isFalse,
      );
    });
  });

  group('isAllowedWebLoginNavigation', () {
    test('Deezer allows only https deezer.com hosts', () {
      for (final url in const [
        'https://www.deezer.com/login',
        'https://deezer.com/',
        'https://connect.deezer.com/oauth/auth.php',
        'https://WWW.DEEZER.COM/login/email',
        'https://www.deezer.com:443/login',
      ]) {
        expect(
          isAllowedWebLoginNavigation(Uri.parse(url), WebLoginTarget.deezer),
          isTrue,
          reason: url,
        );
      }
      for (final url in const [
        'http://www.deezer.com/login',
        'https://evil-deezer.com/login',
        'https://deezer.com.evil.example/login',
        'https://notdeezer.com/login',
        'https://user@deezer.com/login',
        'https://www.deezer.com@evil.example/login',
        'https://www.deezer.com:8443/login',
        'file:///etc/passwd',
        'javascript:alert(1)',
        'data:text/html,<h1>login</h1>',
        'content://com.example.provider/secret',
        'intent://www.deezer.com/#Intent;end',
        'https://qobuz.com/login',
        'https://open.spotify.com/',
      ]) {
        expect(
          isAllowedWebLoginNavigation(Uri.parse(url), WebLoginTarget.deezer),
          isFalse,
          reason: url,
        );
      }
    });

    test('Qobuz allows only https qobuz.com hosts', () {
      for (final url in const [
        'https://play.qobuz.com/login',
        'https://www.qobuz.com/',
        'https://qobuz.com/signin',
      ]) {
        expect(
          isAllowedWebLoginNavigation(Uri.parse(url), WebLoginTarget.qobuz),
          isTrue,
          reason: url,
        );
      }
      for (final url in const [
        'http://play.qobuz.com/login',
        'https://qobuz.com.evil.example/login',
        'https://notqobuz.com/login',
        'https://user:pass@play.qobuz.com/login',
        'https://www.deezer.com/login',
        'javascript:alert(document.cookie)',
      ]) {
        expect(
          isAllowedWebLoginNavigation(Uri.parse(url), WebLoginTarget.qobuz),
          isFalse,
          reason: url,
        );
      }
    });

    test('Spotify allows spotify.com, spotifycdn.com and scdn.co', () {
      for (final url in const [
        'https://accounts.spotify.com/login',
        'https://open.spotify.com/',
        'https://spotify.com/',
        'https://accounts.spotifycdn.com/',
        'https://i.scdn.co/image/cover',
        'https://scdn.co/',
      ]) {
        expect(
          isAllowedWebLoginNavigation(Uri.parse(url), WebLoginTarget.spotify),
          isTrue,
          reason: url,
        );
      }
      for (final url in const [
        'https://spotify.com.evil.example/login',
        'https://notspotify.com/login',
        'https://spotify.link/abc',
        'https://evilscdn.co/image',
        'https://user@accounts.spotify.com/login',
        'http://accounts.spotify.com/login',
        'https://accounts.google.com/ServiceLogin',
      ]) {
        expect(
          isAllowedWebLoginNavigation(Uri.parse(url), WebLoginTarget.spotify),
          isFalse,
          reason: url,
        );
      }
    });

    test('YouTube allows the Google login origins only', () {
      for (final url in const [
        'https://accounts.google.com/ServiceLogin',
        'https://accounts.google.com/ServiceLogin?continue=https%3A%2F%2Fmusic.youtube.com%2F',
        'https://music.youtube.com/',
        'https://www.youtube.com/',
        'https://www.googleapis.com/',
        'https://fonts.gstatic.com/',
        'https://yt3.googleusercontent.com/photo',
        'https://consent.google.com/ml',
      ]) {
        expect(
          isAllowedWebLoginNavigation(Uri.parse(url), WebLoginTarget.youtube),
          isTrue,
          reason: url,
        );
      }
      for (final url in const [
        'http://accounts.google.com/ServiceLogin',
        'https://google.com.evil.example/',
        'https://notgoogle.com/',
        'https://youtube.com.evil.example/',
        'https://googleusercontent.com.evil.example/',
        'https://user@accounts.google.com/ServiceLogin',
        'https://accounts.google.com:8443/ServiceLogin',
        'javascript:alert(document.cookie)',
        'about:blank',
        'chrome://settings',
        'https://www.deezer.com/login',
      ]) {
        expect(
          isAllowedWebLoginNavigation(Uri.parse(url), WebLoginTarget.youtube),
          isFalse,
          reason: url,
        );
      }
    });
  });

  group('webLoginTargetForStartUrl', () {
    test('maps each service login URL to its allowlist', () {
      expect(
        webLoginTargetForStartUrl('https://www.deezer.com/login'),
        WebLoginTarget.deezer,
      );
      expect(
        webLoginTargetForStartUrl('https://play.qobuz.com/login'),
        WebLoginTarget.qobuz,
      );
      expect(
        webLoginTargetForStartUrl('https://accounts.spotify.com/login'),
        WebLoginTarget.spotify,
      );
      expect(
        webLoginTargetForStartUrl(
          'https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube'
          '&passive=true&continue=https%3A%2F%2Fmusic.youtube.com%2F',
        ),
        WebLoginTarget.youtube,
      );
      expect(webLoginTargetForStartUrl('https://example.com/login'), isNull);
      expect(webLoginTargetForStartUrl(''), isNull);
      expect(webLoginTargetForStartUrl('not a url'), isNull);
    });

    test('unknown providers fall back to their own host only', () {
      expect(
        webLoginAllowedHostsForStartUrl('https://login.example.com/signin'),
        const ['login.example.com'],
      );
      expect(webLoginAllowedHostsForStartUrl(''), isEmpty);
      expect(
        webLoginAllowedHostsForStartUrl('https://www.deezer.com/login'),
        allowedWebLoginHosts(WebLoginTarget.deezer),
      );
    });
  });

  group('clearWebLoginCookies', () {
    test(
      'completes without touching the cookie channel on non-WebView hosts',
      () async {
        // flutter test runs on the desktop host, where no WebView cookie manager exists:
        // the helper must resolve quietly instead of throwing MissingPluginException.
        expect(webViewPlatformAvailable(), isFalse);
        await expectLater(clearWebLoginCookies(), completes);
        await expectLater(clearWebLoginCookies(), completes);
      },
    );
  });
}
