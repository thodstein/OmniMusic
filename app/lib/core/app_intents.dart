import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Command-line arguments forwarded by the Windows runner (`project.set_dart_entrypoint_arguments`).
final startupArgsProvider = Provider<List<String>>((ref) => const []);

/// Pending search query requested through a deep link or CLI `--search`.
class PendingSearchController extends Notifier<String?> {
  @override
  String? build() => null;

  void setQuery(String? query) => state = query;
  void consume() => state = null;
}

final pendingSearchQueryProvider =
    NotifierProvider<PendingSearchController, String?>(
      PendingSearchController.new,
    );

/// Parsed OmniMusic deep link / CLI action.
sealed class OmniIntentAction {
  const OmniIntentAction();
}

class OmniPlayIntent extends OmniIntentAction {
  const OmniPlayIntent({
    required this.url,
    required this.title,
    this.kind = 'radio',
  });
  final String url;
  final String title;
  final String kind;
}

class OmniSearchIntent extends OmniIntentAction {
  const OmniSearchIntent(this.query);
  final String query;
}

class OmniNavigateIntent extends OmniIntentAction {
  const OmniNavigateIntent(this.route);
  final String route;
}

class OmniNextIntent extends OmniIntentAction {
  const OmniNextIntent();
}

class OmniHudIntent extends OmniIntentAction {
  const OmniHudIntent({required this.enabled});
  final bool enabled;
}

class OmniPairIntent extends OmniIntentAction {
  const OmniPairIntent({
    required this.addr,
    required this.port,
    this.pairingJson,
  });
  final String addr;
  final int port;

  /// Optional LAN pairing payload JSON carried by the pairing QR code.
  final String? pairingJson;
}

class OmniAlarmIntent extends OmniIntentAction {
  const OmniAlarmIntent(this.id);
  final String id;
}

const _audioExtensions = {
  '.mp3',
  '.flac',
  '.wav',
  '.aiff',
  '.aif',
  '.opus',
  '.ogg',
  '.m4a',
  '.aac',
  '.alac',
};

bool _isAudioFile(String path) {
  final lower = path.toLowerCase();
  return _audioExtensions.any(lower.endsWith);
}

/// Decodes the base64url-encoded LAN pairing payload from a `omnimusic://pair` URI.
/// Returns `null` when the value is missing or not valid base64/UTF-8.
String? _decodePairingParam(String? raw) {
  final text = (raw ?? '').trim();
  if (text.isEmpty) return null;
  try {
    final padded = text.padRight(text.length + (4 - text.length % 4) % 4, '=');
    final decoded = utf8.decode(base64Url.decode(padded));
    final trimmed = decoded.trim();
    return trimmed.isEmpty ? null : trimmed;
  } catch (_) {
    return null;
  }
}

/// Parses `omnimusic://...` URIs used by Android intents, App Shortcuts and QR pairing payloads.
OmniIntentAction? parseOmniUri(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final uri = Uri.tryParse(text);
  if (uri == null || uri.scheme != 'omnimusic') return null;
  final host = uri.host.toLowerCase();
  switch (host) {
    case 'play':
      final url = uri.queryParameters['url']?.trim();
      if (url == null || url.isEmpty) return null;
      final kind = uri.queryParameters['kind'] ?? 'radio';
      if (kind == 'local') {
        if (!url.startsWith('file://')) return null;
        final parsed = Uri.tryParse(url);
        if (parsed == null) return null;
        final path = parsed.toFilePath();
        if (!_isAudioFile(path)) return null;
      } else if (!(url.startsWith('http://') || url.startsWith('https://'))) {
        return null;
      }
      return OmniPlayIntent(
        url: url,
        title: uri.queryParameters['title'] ?? 'OmniMusic',
        kind: kind,
      );
    case 'search':
      final query = uri.queryParameters['q'] ?? uri.queryParameters['query'];
      if (query == null || query.trim().isEmpty) return null;
      return OmniSearchIntent(query.trim());
    case 'pair':
      final addr = uri.queryParameters['addr'] ?? '';
      final port = int.tryParse(uri.queryParameters['port'] ?? '') ?? 8765;
      if (addr.isEmpty) return null;
      return OmniPairIntent(
        addr: addr,
        port: port,
        pairingJson: _decodePairingParam(
          uri.queryParameters['pairing'] ?? uri.queryParameters['p'],
        ),
      );
    case 'alarm':
      return OmniAlarmIntent(uri.queryParameters['id'] ?? '');
    case 'wave':
      return const OmniNavigateIntent('/wave');
    case 'library':
      return const OmniNavigateIntent('/');
    case 'radio':
      return const OmniNavigateIntent('/radio-tools');
    case 'tools':
      return const OmniNavigateIntent('/tools');
    case 'sync':
      return const OmniNavigateIntent('/sync');
    case 'settings':
      return const OmniNavigateIntent('/settings');
    default:
      return null;
  }
}

/// Parses Windows CLI arguments (`--play URL`, `--next`, `--search QUERY`, `--hud`).
List<OmniIntentAction> parseCliArgs(List<String> args) {
  final actions = <OmniIntentAction>[];
  for (var i = 0; i < args.length; i++) {
    final arg = args[i].trim();
    if (arg == '--play' && i + 1 < args.length) {
      final url = args[++i].trim();
      final uri = Uri.tryParse(url);
      final title = uri?.queryParameters['title'] ?? 'OmniMusic';
      final isLocal =
          uri != null && uri.scheme == 'file' && _isAudioFile(uri.toFilePath());
      final isRemote =
          uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
      if (isLocal || isRemote) {
        actions.add(
          OmniPlayIntent(
            url: url,
            title: title,
            kind: isLocal ? 'local' : 'radio',
          ),
        );
      }
    } else if (arg == '--next') {
      actions.add(const OmniNextIntent());
    } else if (arg == '--search' && i + 1 < args.length) {
      actions.add(OmniSearchIntent(args[++i]));
    } else if (arg == '--hud') {
      actions.add(const OmniHudIntent(enabled: true));
    } else if (arg.startsWith('omnimusic://')) {
      final action = parseOmniUri(arg);
      if (action != null) actions.add(action);
    }
  }
  return actions;
}
