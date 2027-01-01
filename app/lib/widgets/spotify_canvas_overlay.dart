import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/app_settings.dart';
import '../core/core_bridge.dart';
import '../features/vpn/vpn_controller.dart';
import '../src/rust/api.dart' as rust;

/// Key of the active Spotify Canvas video layer.
const ValueKey<String> spotifyCanvasVideoKey = ValueKey('spotify-canvas-video');

/// Key of the generative/cover fallback layer shown whenever no Canvas video plays.
const ValueKey<String> spotifyCanvasFallbackKey = ValueKey(
  'spotify-canvas-fallback',
);

/// One running Canvas video owned by [SpotifyCanvasOverlay].
///
/// Implementations are strictly decorative: muted, looped and without any controls.
abstract class CanvasVideoSession {
  /// Builds the video surface; expected to fill the available space.
  Widget build(BuildContext context);

  /// Emits when playback failed fatally; the overlay then disposes this session and falls
  /// back to the generative background.
  Stream<void> get errors => const Stream<void>.empty();

  /// Releases every native resource. Must be idempotent and must never throw.
  Future<void> dispose();
}

/// Creates a [CanvasVideoSession] for a resolved Canvas video [url].
///
/// Overridden in widget tests with a fake so no native media_kit backend is required.
typedef CanvasVideoBuilder = CanvasVideoSession Function(String url);

/// Opens [url] in a muted, endlessly looping media_kit [Player].
CanvasVideoSession createMediaKitCanvasVideoSession(String url) =>
    _MediaKitCanvasVideoSession(url);

/// Default video factory used by [SpotifyCanvasOverlay]; tests override this provider.
final canvasVideoBuilderProvider = Provider<CanvasVideoBuilder>(
  (ref) => createMediaKitCanvasVideoSession,
);

/// Decorative Spotify Canvas layer for Now Playing.
///
/// When `AppSettings.canvasArt` is enabled and the current track carries a Spotify id
/// (`CanonicalTrack.sourceHints['spotify']`), the overlay resolves the Canvas video URL through
/// the core bridge and plays it muted in a loop, filling the Now Playing background. Every
/// failure (disabled setting, non-Spotify track, bridge/network error, empty URL, playback
/// error) silently keeps the generative/cover fallback instead of crashing or leaking a player.
///
/// The whole widget never intercepts pointer events, so playback controls keep working.
class SpotifyCanvasOverlay extends ConsumerStatefulWidget {
  const SpotifyCanvasOverlay({
    super.key,
    required this.spotifyId,
    required this.trackKey,
    this.videoBuilder,
  });

  /// Spotify track id from `CanonicalTrack.sourceHints['spotify']`; empty disables Canvas.
  final String? spotifyId;

  /// Identity of the current queue item; changing it cancels the previous load and video.
  final String? trackKey;

  /// Optional builder override; defaults to [canvasVideoBuilderProvider].
  final CanvasVideoBuilder? videoBuilder;

  @override
  ConsumerState<SpotifyCanvasOverlay> createState() =>
      _SpotifyCanvasOverlayState();
}

class _SpotifyCanvasOverlayState extends ConsumerState<SpotifyCanvasOverlay> {
  /// `trackKey + spotifyId` tuple that the current request/session belongs to, or null when
  /// Canvas is inactive. Prevents redundant bridge calls and duplicate sessions.
  String? _activeKey;

  /// Monotonic token that invalidates in-flight bridge resolutions after a track switch.
  int _generation = 0;

  CanvasVideoSession? _session;
  StreamSubscription<void>? _errorSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _sync();
    });
  }

  @override
  void didUpdateWidget(covariant SpotifyCanvasOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spotifyId != widget.spotifyId ||
        oldWidget.trackKey != widget.trackKey) {
      _sync();
    }
  }

  @override
  void dispose() {
    _generation++;
    _activeKey = null;
    _teardown();
    super.dispose();
  }

  /// VPN route used for the bridge call, matching the other players' controllers.
  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    return (
      proxyPort == null ? rust.VpnMode.directOnly : rust.VpnMode.auto,
      proxyPort,
    );
  }

  void _teardown() {
    unawaited(_errorSub?.cancel());
    _errorSub = null;
    final session = _session;
    _session = null;
    if (session != null) unawaited(session.dispose());
  }

  /// Reconciles the desired Canvas state with the currently playing video.
  void _sync() {
    if (!mounted) return;
    final spotifyId = (widget.spotifyId ?? '').trim();
    final enabled =
        spotifyId.isNotEmpty && ref.read(appSettingsProvider).canvasArt;
    final key = enabled ? '${widget.trackKey ?? ''}\u0000$spotifyId' : null;
    if (key == _activeKey) return;
    _activeKey = key;
    final generation = ++_generation;
    final hadVideo = _session != null;
    _teardown();
    if (hadVideo) setState(() {});
    if (key == null) return;
    unawaited(_resolve(spotifyId, generation));
  }

  Future<void> _resolve(String spotifyId, int generation) async {
    String? rawUrl;
    try {
      final (mode, socksPort) = _route();
      rawUrl = await ref
          .read(coreBridgeProvider)
          .spotifyCanvasUrl(
            trackId: spotifyId,
            mode: mode,
            socksPort: socksPort,
          );
    } catch (_) {
      // Network/decryption failures are expected offline: stay on the fallback background.
      rawUrl = null;
    }
    if (!mounted || generation != _generation) return;
    final url = rawUrl?.trim() ?? '';
    if (url.isEmpty) {
      _replaceSession(null);
      return;
    }
    CanvasVideoSession? session;
    try {
      final CanvasVideoBuilder? override = widget.videoBuilder;
      final CanvasVideoBuilder builder =
          override ?? ref.read(canvasVideoBuilderProvider);
      session = builder(url);
    } catch (_) {
      // A failing native player must never surface in the UI.
      session = null;
    }
    if (!mounted || generation != _generation) {
      if (session != null) unawaited(session.dispose());
      return;
    }
    _replaceSession(session);
  }

  void _replaceSession(CanvasVideoSession? session) {
    _teardown();
    if (session == null) {
      if (mounted) setState(() {});
      return;
    }
    _session = session;
    try {
      _errorSub = session.errors.listen(
        (_) => _handleSessionError(session),
        onError: (_) => _handleSessionError(session),
      );
    } catch (_) {
      // A broken error channel must not break the decorative layer.
    }
    if (mounted) setState(() {});
  }

  void _handleSessionError(CanvasVideoSession session) {
    if (!mounted || !identical(_session, session)) return;
    _teardown();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final canvasArt = ref.watch(
      appSettingsProvider.select((settings) => settings.canvasArt),
    );
    ref.listen<bool>(
      appSettingsProvider.select((settings) => settings.canvasArt),
      (previous, next) => _sync(),
    );
    final session = _session;
    if (!canvasArt || session == null) {
      // Transparent marker: the generative CanvasArtBackground / blurred cover rendered by
      // AmbientArtworkBackground stays visible underneath untouched.
      return const IgnorePointer(
        key: spotifyCanvasFallbackKey,
        child: SizedBox.expand(),
      );
    }
    return IgnorePointer(
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: Opacity(
            opacity: 0.55,
            child: ClipRect(
              child: KeyedSubtree(
                key: spotifyCanvasVideoKey,
                child: session.build(context),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Muted, looped media_kit implementation of [CanvasVideoSession].
class _MediaKitCanvasVideoSession implements CanvasVideoSession {
  _MediaKitCanvasVideoSession(this._url) {
    final player = Player(
      configuration: const PlayerConfiguration(
        muted: true,
        title: 'OmniMusic Canvas',
      ),
    );
    _player = player;
    _controller = VideoController(player);
    unawaited(_start());
  }

  final String _url;
  late final Player _player;
  late final VideoController _controller;
  bool _disposed = false;

  @override
  Stream<void> get errors => _player.stream.error.map<void>((_) {});

  Future<void> _start() async {
    try {
      await _player.setVolume(0.0);
      await _player.setPlaylistMode(PlaylistMode.single);
      if (_disposed) return;
      await _player.open(Media(_url), play: true);
    } catch (_) {
      // Decorative playback: failures keep the generative fallback visible.
    }
  }

  @override
  Widget build(BuildContext context) {
    return Video(
      controller: _controller,
      controls: NoVideoControls,
      fit: BoxFit.cover,
      fill: Colors.transparent,
      wakelock: false,
      pauseUponEnteringBackgroundMode: true,
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      await _player.dispose();
    } catch (_) {
      // Teardown is best-effort; player errors must never reach the UI.
    }
  }
}
