import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';

/// Service whose sign-in page is embedded in [WebLoginPage].
enum WebLoginTarget { deezer, qobuz, spotify, youtube }

/// Host suffixes each service may navigate to while signing in through the WebView.
///
/// The embedded login page must never reach arbitrary origins: only `https` URLs on these
/// hosts (or their subdomains) are allowed, everything else is blocked.
const Map<WebLoginTarget, List<String>> kWebLoginAllowedHosts =
    <WebLoginTarget, List<String>>{
      WebLoginTarget.deezer: <String>['deezer.com'],
      WebLoginTarget.qobuz: <String>['qobuz.com'],
      WebLoginTarget.spotify: <String>[
        'spotify.com',
        'spotifycdn.com',
        'scdn.co',
      ],
      WebLoginTarget.youtube: <String>[
        'google.com',
        'youtube.com',
        'gstatic.com',
        'googleusercontent.com',
        'googleapis.com',
      ],
    };

/// Allowed host suffixes for [target].
List<String> allowedWebLoginHosts(WebLoginTarget target) =>
    kWebLoginAllowedHosts[target] ?? const <String>[];

/// Whether [host] equals one of [allowedHosts] or is a subdomain of one.
///
/// Matching is case-insensitive and label-aware, so `notdeezer.com` and
/// `deezer.com.evil.example` never match the `deezer.com` suffix.
bool matchesAllowedWebLoginHost(String host, Iterable<String> allowedHosts) {
  final normalized = host.toLowerCase();
  if (normalized.isEmpty) return false;
  for (final allowed in allowedHosts) {
    final suffix = allowed.toLowerCase();
    if (suffix.isEmpty) continue;
    if (normalized == suffix || normalized.endsWith('.$suffix')) return true;
  }
  return false;
}

/// Whether [uri] may load inside the embedded web login for an [allowedHosts] allowlist.
///
/// Requires `https`, rejects embedded credentials (`https://user@host`) and non-default
/// ports, so `http:`, `file:`, `content:`, `javascript:`, `data:` and `intent:` URLs are
/// always rejected.
bool isAllowedWebLoginUri(Uri uri, Iterable<String> allowedHosts) {
  if (uri.scheme != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  if (uri.hasPort && uri.port != 443) return false;
  return matchesAllowedWebLoginHost(uri.host, allowedHosts);
}

/// Whether [uri] may load inside the embedded web login for [target].
bool isAllowedWebLoginNavigation(Uri uri, WebLoginTarget target) =>
    isAllowedWebLoginUri(uri, allowedWebLoginHosts(target));

/// Resolves which known service allowlist applies to a login [startUrl].
///
/// Returns `null` when the start URL host is not one of the known services.
WebLoginTarget? webLoginTargetForStartUrl(String startUrl) {
  final uri = Uri.tryParse(startUrl);
  if (uri == null) return null;
  for (final target in WebLoginTarget.values) {
    if (matchesAllowedWebLoginHost(uri.host, allowedWebLoginHosts(target))) {
      return target;
    }
  }
  return null;
}

/// Host allowlist that applies to the WebView opened at [startUrl].
///
/// Known services get their full allowlist; an unknown provider is restricted to the
/// exact host of [startUrl], so the WebView never opens to arbitrary origins.
List<String> webLoginAllowedHostsForStartUrl(String startUrl) {
  final target = webLoginTargetForStartUrl(startUrl);
  if (target != null) return allowedWebLoginHosts(target);
  final host = Uri.tryParse(startUrl)?.host.toLowerCase() ?? '';
  return host.isEmpty ? const <String>[] : <String>[host];
}

/// Whether the embedded WebView stack exists on the current platform.
bool webViewPlatformAvailable() {
  if (kIsWeb) return false;
  return Platform.isAndroid || Platform.isIOS;
}

/// Clears every cookie stored by the platform WebView.
///
/// Session cookies captured during login (Deezer `arl`, Spotify `sp_dc`, YouTube
/// `SAPISID`) must not linger in the persistent cookie store after login or logout.
/// No-op outside Android/iOS and when the cookie channel is unavailable (desktop, widget
/// tests); platform failures are ignored because a dirty cookie store must never abort
/// logout. Values are never read or logged here.
Future<void> clearWebLoginCookies() async {
  if (!webViewPlatformAvailable()) return;
  try {
    await WebViewCookieManager().clearCookies();
  } catch (_) {
    return;
  }
}

/// Read access to the browser session of [WebLoginPage]: cookies and page JavaScript.
///
/// Injected so the polling/extraction logic is testable without platform channels.
abstract class WebLoginProbe {
  /// Returns the raw `name=value; name=value` cookie header for [url], or `null`.
  Future<String?> cookiesFor(String url);

  /// Runs [script] inside the page and returns the raw platform result.
  Future<Object?> runJavaScript(String script);
}

/// Production probe backed by the Android cookie channel and the WebView controller.
class PlatformWebLoginProbe implements WebLoginProbe {
  PlatformWebLoginProbe(this.controller);

  /// Native cookie bridge registered in `MainActivity.kt`.
  static const MethodChannel cookieChannel = MethodChannel(
    'dev.thodstein.omnimusic/cookies',
  );

  final WebViewController controller;

  @override
  Future<String?> cookiesFor(String url) async {
    try {
      return await cookieChannel.invokeMethod<String>('getCookies', {
        'url': url,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('OmniMusic: web login cookie read skipped (${error.code})');
      return null;
    }
  }

  @override
  Future<Object?> runJavaScript(String script) async {
    try {
      return await controller.runJavaScriptReturningResult(script);
    } catch (error) {
      debugPrint('OmniMusic: web login script skipped (${error.runtimeType})');
      return null;
    }
  }
}

/// Decodes the JSON payload returned by `runJavaScriptReturningResult`.
///
/// Android returns JS strings JSON-encoded (wrapped in quotes), so a single extra
/// unwrap pass is applied. Returns `null` for anything that is not a JSON object.
Map<String, dynamic>? decodeJsJsonObject(Object? raw) {
  if (raw == null) return null;
  var text = raw.toString().trim();
  if (text.isEmpty) return null;
  for (var pass = 0; pass < 2; pass++) {
    if (text.isEmpty || text == 'null') return null;
    Object? decoded;
    var decodedOk = true;
    try {
      decoded = jsonDecode(text);
    } catch (error) {
      debugPrint(
        'OmniMusic: web login JS payload skipped (${error.runtimeType})',
      );
      decodedOk = false;
    }
    if (!decodedOk) return null;
    if (decoded is Map) {
      return {
        for (final entry in decoded.entries) entry.key.toString(): entry.value,
      };
    }
    if (decoded is String) {
      text = decoded.trim();
      continue;
    }
    return null;
  }
  return null;
}

/// Collects cookies for [urls] from the cookie manager with a `document.cookie`
/// fallback. Values never leave the caller and are never logged.
Future<Map<String, String>> readWebCookies(
  WebLoginProbe probe, {
  required List<String> urls,
}) async {
  final cookies = <String, String>{};

  void absorb(Object? header) {
    if (header is! String || header.trim().isEmpty) return;
    for (final part in header.split(';')) {
      final trimmed = part.trim();
      final index = trimmed.indexOf('=');
      if (index <= 0) continue;
      final name = trimmed.substring(0, index).trim();
      final value = trimmed.substring(index + 1).trim();
      if (name.isEmpty || value.isEmpty) continue;
      cookies.putIfAbsent(name, () => value);
    }
  }

  for (final url in urls) {
    absorb(await probe.cookiesFor(url));
  }
  final payload = decodeJsJsonObject(
    await probe.runJavaScript(
      '(function(){return JSON.stringify({cookie: document.cookie || ""});})()',
    ),
  );
  absorb(payload?['cookie']);
  return cookies;
}

/// JS probe used to read the Qobuz `user_auth_token` from page storage.
const String qobuzTokenProbeScript = r'''
(function () {
  var keys = ["user_auth_token", "userAuthToken"];
  function scan(storage) {
    if (!storage) return "";
    for (var i = 0; i < storage.length; i++) {
      var key = storage.key(i);
      if (!key) continue;
      var value = storage.getItem(key) || "";
      if (keys.indexOf(key) >= 0 && value) return value;
      if (value.indexOf("user_auth_token") >= 0) {
        try {
          var parsed = JSON.parse(value);
          if (parsed && parsed.user_auth_token) {
            return String(parsed.user_auth_token);
          }
        } catch (parseError) {
          var match = value.match(/"user_auth_token"\s*:\s*"([^"]+)"/);
          if (match && match[1]) return match[1];
        }
      }
    }
    return "";
  }
  var found = "";
  try {
    found = scan(window.localStorage) || scan(window.sessionStorage);
  } catch (storageError) {
    found = "";
  }
  if (!found) {
    try {
      var cookieMatch = document.cookie.match(/(?:^|;\s*)user_auth_token=([^;]+)/);
      if (cookieMatch && cookieMatch[1]) found = cookieMatch[1];
    } catch (cookieError) {
      found = "";
    }
  }
  return JSON.stringify({ token: found });
})()
''';

/// Extracts the Deezer `arl` cookie from the logged-in web session.
Future<Map<String, String>> extractDeezerArl(WebLoginProbe probe) async {
  final cookies = await readWebCookies(
    probe,
    urls: const [
      'https://www.deezer.com/',
      'https://deezer.com/',
      'https://www.deezer.com/login',
    ],
  );
  final arl = (cookies['arl'] ?? '').trim();
  if (arl.isEmpty) return const {};
  return {'arl': arl};
}

/// Extracts the Spotify web-player cookie pair (`sp_dc` required, `sp_key` optional).
Future<Map<String, String>> extractSpotifyCredentials(
  WebLoginProbe probe,
) async {
  final cookies = await readWebCookies(
    probe,
    urls: const ['https://open.spotify.com/', 'https://accounts.spotify.com/'],
  );
  final spDc = (cookies['sp_dc'] ?? '').trim();
  if (spDc.isEmpty) return const {};
  return {'sp_dc': spDc, 'sp_key': (cookies['sp_key'] ?? '').trim()};
}

/// Extracts the normalized YouTube Music cookie header (requires `SAPISID`).
Future<Map<String, String>> extractYoutubeCookie(WebLoginProbe probe) async {
  final cookies = await readWebCookies(
    probe,
    urls: const ['https://music.youtube.com/'],
  );
  if (cookies.isEmpty) return const {};
  final hasSapisid =
      (cookies['SAPISID'] ?? '').isNotEmpty ||
      (cookies['__Secure-3PAPISID'] ?? '').isNotEmpty;
  if (!hasSapisid) return const {};
  final header = cookies.entries
      .map((entry) => '${entry.key}=${entry.value}')
      .join('; ');
  return {'cookie': header};
}

/// Extracts the Qobuz `user_auth_token` from `localStorage`/`sessionStorage`/cookies.
Future<Map<String, String>> extractQobuzToken(WebLoginProbe probe) async {
  final payload = decodeJsJsonObject(
    await probe.runJavaScript(qobuzTokenProbeScript),
  );
  final rawToken = payload?['token'];
  final token = rawToken is String ? rawToken.trim() : '';
  if (token.isEmpty) return const {};
  return {'token': token};
}

/// Description of one manual credential field shown on the fallback login form.
class WebLoginManualField {
  const WebLoginManualField({
    required this.key,
    required this.label,
    this.hint,
    this.obscure = true,
    this.minLines = 1,
    this.maxLines = 1,
  });

  final String key;
  final String label;
  final String? hint;
  final bool obscure;
  final int minLines;
  final int maxLines;
}

/// Validates and stores the captured credentials; returns an error text or `null`.
typedef WebLoginSubmit = Future<String?> Function(Map<String, String> values);

/// Browser launcher override used by widget tests.
typedef WebLoginBrowserLauncher = Future<bool> Function(Uri uri);

/// WebView login screen with a manual fallback for desktop/tests.
///
/// On Android/iOS the page embeds a WebView, polls [extractor] while the user signs in and
/// submits the captured credentials through [onSubmit]. Everywhere else (and in widget tests
/// via [webViewAvailable]) it renders the manual form plus an optional "open in browser" action.
class WebLoginPage extends StatefulWidget {
  const WebLoginPage({
    super.key,
    required this.title,
    required this.startUrl,
    required this.extractor,
    required this.manualFields,
    required this.onSubmit,
    this.description,
    this.browserUrl,
    this.pollInterval = const Duration(seconds: 2),
    this.webViewAvailable,
    this.launchBrowser,
    this.probe,
  });

  final String title;

  /// URL loaded in the embedded WebView.
  final String startUrl;

  /// Polls the browser session and returns the credential map (empty while signed out).
  final WebLoginExtractor extractor;

  /// Manual fallback fields (also the only form when no WebView is available).
  final List<WebLoginManualField> manualFields;

  final WebLoginSubmit onSubmit;
  final String? description;

  /// Login page opened in the external browser from the fallback form.
  final String? browserUrl;

  final Duration pollInterval;

  /// Overrides platform detection for tests; `null` uses the real platform check.
  final bool? webViewAvailable;

  /// Overrides `url_launcher` for tests.
  final WebLoginBrowserLauncher? launchBrowser;

  /// Injected browser probe: when set, the page polls it instead of creating a WebView,
  /// so the polling loop is testable without platform channels.
  final WebLoginProbe? probe;

  @override
  State<WebLoginPage> createState() => _WebLoginPageState();
}

/// Extractor signature: returns field key → secret value, or an empty map while signed out.
typedef WebLoginExtractor = Future<Map<String, String>> Function(
  WebLoginProbe probe,
);

class _WebLoginPageState extends State<WebLoginPage> {
  final Map<String, TextEditingController> _fields = {};
  bool _useWebView = false;
  bool _busy = false;
  bool _polling = false;
  bool _finished = false;

  /// Raw Russian source messages that are translated with `context.tr` where rendered, so the
  /// page can also show provider errors coming from [WebLoginPage.onSubmit].
  String? _error;
  String _status = '';
  WebViewController? _controller;
  WebLoginProbe? _probe;
  Timer? _pollTimer;
  String? _rejectedSignature;

  /// Host suffix allowlist enforced for every main-frame WebView navigation.
  late final List<String> _allowedHosts;

  bool _cookiesCleared = false;

  @override
  void initState() {
    super.initState();
    for (final field in widget.manualFields) {
      _fields[field.key] = TextEditingController();
    }
    _allowedHosts = webLoginAllowedHostsForStartUrl(widget.startUrl);
    final injected = widget.probe;
    _useWebView =
        injected != null || (widget.webViewAvailable ?? _platformHasWebView());
    if (injected != null) {
      _probe = injected;
      _startPolling();
    } else if (_useWebView) {
      _initWebView();
    } else {
      _status = 'Введите данные вручную';
    }
  }

  static bool _platformHasWebView() {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  void _initWebView() {
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) => unawaited(_pollNow()),
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            final allowed =
                uri != null && isAllowedWebLoginUri(uri, _allowedHosts);
            return allowed
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.startUrl));
    _controller = controller;
    _probe = PlatformWebLoginProbe(controller);
    _startPolling();
  }

  /// Clears the WebView cookie store once, after the credentials were captured.
  Future<void> _clearWebViewCookies() async {
    if (_cookiesCleared || _controller == null) return;
    _cookiesCleared = true;
    await clearWebLoginCookies();
  }

  void _startPolling() {
    _status = 'Ожидание входа…';
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(widget.pollInterval, (_) => _pollNow());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _pollTimer = null;
    // Leaving the page (success or cancel) must not keep session cookies in the store.
    if (!_cookiesCleared && _controller != null) {
      _cookiesCleared = true;
      unawaited(clearWebLoginCookies());
    }
    for (final controller in _fields.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _pollNow() async {
    if (!mounted || _finished || _polling || _busy) return;
    final probe = _probe;
    if (probe == null) return;
    _polling = true;
    try {
      final values = await widget.extractor(probe);
      if (values.isEmpty || !mounted || _finished) return;
      final signature = _signatureOf(values);
      if (signature == _rejectedSignature) return;
      await _submit(values, signature: signature);
    } finally {
      _polling = false;
    }
  }

  /// Fingerprint of a rejected candidate so polling keeps waiting instead of hammering the
  /// core with the same value every tick. Never logged and kept only in memory.
  static String _signatureOf(Map<String, String> values) {
    final keys = values.keys.toList()..sort();
    return keys.map((key) => '$key=${values[key]}').join('&');
  }

  Future<void> _submit(Map<String, String> values, {String? signature}) async {
    if (_busy || _finished) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      error = await widget.onSubmit(values);
    } catch (failure) {
      error = _decodeError(failure);
    }
    if (!mounted) return;
    if (error == null) {
      _finished = true;
      _pollTimer?.cancel();
      _pollTimer = null;
      await _clearWebViewCookies();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = 'Вход выполнен';
      });
      Navigator.of(context).pop(true);
      return;
    }
    if (signature != null) _rejectedSignature = signature;
    setState(() {
      _busy = false;
      _error = error;
      _status = _useWebView ? 'Ожидание входа…' : 'Введите данные вручную';
    });
  }

  Future<void> _submitManual() async {
    final values = <String, String>{};
    for (final field in widget.manualFields) {
      values[field.key] = (_fields[field.key]?.text ?? '').trim();
    }
    await _submit(values);
  }

  Future<void> _openInBrowser() async {
    final rawUrl = widget.browserUrl;
    if (rawUrl == null || rawUrl.isEmpty) return;
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) {
      setState(() => _error = context.tr('Некорректная ссылка входа'));
      return;
    }
    bool opened;
    try {
      final launcher = widget.launchBrowser;
      opened = launcher != null
          ? await launcher(uri)
          : await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (failure) {
      if (!mounted) return;
      setState(
        () => _error = context.trArgs('Не удалось открыть браузер: {0}', [
          _decodeError(failure),
        ]),
      );
      return;
    }
    if (!mounted) return;
    if (!opened) {
      setState(
        () => _error = context.trArgs(
          'Не удалось открыть браузер — откройте вручную: {0}',
          [rawUrl],
        ),
      );
      return;
    }
    setState(() => _error = null);
  }

  static String _decodeError(Object error) {
    var message = error.toString().trim();
    var changed = true;
    while (changed) {
      changed = false;
      for (final prefix in const [
        'AnyhowException:',
        'Exception:',
        'StateError:',
        'Bad state:',
        'FormatException:',
      ]) {
        if (message.startsWith(prefix)) {
          message = message.substring(prefix.length).trim();
          changed = true;
        }
      }
    }
    return message.isEmpty ? 'неизвестная ошибка' : message;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(context.tr(widget.title))),
      body: SafeArea(
        child: _useWebView
            ? _buildWebViewBody(scheme)
            : _buildManualBody(scheme),
      ),
    );
  }

  Widget _buildWebViewBody(ColorScheme scheme) {
    final controller = _controller;
    return Column(
      children: [
        Expanded(
          child: controller == null
              ? Container(
                  key: const ValueKey('web-login-webview-placeholder'),
                  alignment: Alignment.center,
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.2),
                  child: Text(
                    context.tr('Ожидание входа в браузере…'),
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                )
              : WebViewWidget(
                  key: const ValueKey('web-login-webview'),
                  controller: controller,
                ),
        ),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(OmniSpace.md),
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
          child: _buildStatusBlock(scheme),
        ),
      ],
    );
  }

  Widget _buildManualBody(ColorScheme scheme) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(OmniSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if ((widget.description ?? '').isNotEmpty) ...[
            Text(
              context.tr(widget.description!),
              style: TextStyle(
                fontSize: 13,
                height: 1.4,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: OmniSpace.md),
          ],
          if ((widget.browserUrl ?? '').isNotEmpty) ...[
            OutlinedButton.icon(
              key: const ValueKey('web-login-browser'),
              onPressed: _busy ? null : _openInBrowser,
              icon: const Icon(Icons.open_in_browser_rounded, size: 18),
              label: Text(context.tr('Открыть в браузере')),
            ),
            const SizedBox(height: OmniSpace.md),
          ],
          for (final field in widget.manualFields) ...[
            TextField(
              key: ValueKey('web-login-field-${field.key}'),
              controller: _fields[field.key],
              // Flutter forbids obscured multiline fields; multiline input stays visible.
              obscureText: field.obscure && field.maxLines == 1,
              minLines: field.minLines,
              maxLines: field.maxLines,
              decoration: InputDecoration(
                isDense: true,
                labelText: context.tr(field.label),
                hintText: field.hint == null ? null : context.tr(field.hint!),
              ),
            ),
            const SizedBox(height: OmniSpace.sm),
          ],
          const SizedBox(height: OmniSpace.xs),
          FilledButton.icon(
            key: const ValueKey('web-login-manual-submit'),
            onPressed: _busy ? null : _submitManual,
            icon: const Icon(Icons.login_rounded, size: 18),
            label: Text(context.tr('Сохранить')),
          ),
          const SizedBox(height: OmniSpace.md),
          _buildStatusBlock(scheme),
        ],
      ),
    );
  }

  Widget _buildStatusBlock(ColorScheme scheme) {
    final error = _error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (_busy) ...[
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: OmniSpace.sm),
            ],
            Expanded(
              child: Text(
                context.tr(_status),
                key: const ValueKey('web-login-status'),
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
        if (error != null) ...[
          const SizedBox(height: OmniSpace.xs),
          Text(
            context.tr(error),
            key: const ValueKey('web-login-error'),
            style: TextStyle(fontSize: 12, color: scheme.error),
          ),
        ],
      ],
    );
  }
}
