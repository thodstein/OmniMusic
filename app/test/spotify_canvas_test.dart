import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/player/player_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:omnimusic/widgets/spotify_canvas_overlay.dart';

import 'support/fakes.dart';
import 'support/harness.dart';

const _canvasVideoKey = ValueKey('spotify-canvas-video');
const _canvasFallbackKey = ValueKey('spotify-canvas-fallback');

rust.VpnStatus _runningVpnStatus(int proxyPort) => rust.VpnStatus(
  state: rust.VpnState.running,
  mode: rust.VpnMode.auto,
  proxyHost: '127.0.0.1',
  proxyPort: proxyPort,
  nodeCount: BigInt.zero,
);

/// Bridge fake that records `spotifyCanvasUrl` calls and can hold responses to simulate
/// slow network resolution during rapid track changes.
class _CanvasBridge extends FakeCoreBridge {
  int canvasCalls = 0;
  String? lastCanvasTrackId;
  rust.VpnMode? lastCanvasMode;
  int? lastCanvasSocksPort;
  String? canvasUrl;
  Object? canvasError;
  bool holdCanvas = false;
  final List<Completer<String?>> pendingCanvas = [];

  @override
  Future<String?> spotifyCanvasUrl({
    required String trackId,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    canvasCalls++;
    lastCanvasTrackId = trackId;
    lastCanvasMode = mode;
    lastCanvasSocksPort = socksPort;
    final failure = canvasError;
    if (failure != null) throw failure;
    if (holdCanvas) {
      final completer = Completer<String?>();
      pendingCanvas.add(completer);
      return completer.future;
    }
    return canvasUrl;
  }
}

class _FakeCanvasSession implements CanvasVideoSession {
  _FakeCanvasSession(this.url);

  final String url;
  final StreamController<void> _errors = StreamController<void>.broadcast();
  int disposeCalls = 0;

  void emitError() {
    if (!_errors.isClosed) _errors.add(null);
  }

  @override
  Stream<void> get errors => _errors.stream;

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      key: ValueKey('fake-canvas-video-$url'),
      child: const ColoredBox(color: Color(0xFF101010)),
    );
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    if (!_errors.isClosed) await _errors.close();
  }
}

class _FakeCanvasVideoBuilder {
  final List<String> built = [];
  final List<_FakeCanvasSession> sessions = [];
  Object? error;

  CanvasVideoSession build(String url) {
    final failure = error;
    if (failure != null) throw failure;
    final session = _FakeCanvasSession(url);
    built.add(url);
    sessions.add(session);
    return session;
  }
}

class _CanvasSettingsController extends AppSettingsController {
  _CanvasSettingsController(this._initialCanvasArt);

  final bool _initialCanvasArt;

  @override
  AppSettingsState build() =>
      AppSettingsState(canvasArt: _initialCanvasArt, animationsEnabled: false);

  void setCanvasArtValue(bool enabled) {
    state = state.copyWith(canvasArt: enabled);
  }
}

class _TrackProps {
  const _TrackProps(this.spotifyId, this.trackKey);

  final String? spotifyId;
  final String? trackKey;
}

class _OverlayHarness {
  _OverlayHarness({
    required this.bridge,
    required this.builder,
    required this.props,
    required this.settings,
  });

  final _CanvasBridge bridge;
  final _FakeCanvasVideoBuilder builder;
  final ValueNotifier<_TrackProps> props;
  final _CanvasSettingsController settings;
}

Future<_OverlayHarness> _pumpOverlay(
  WidgetTester tester, {
  required _CanvasBridge bridge,
  required _FakeCanvasVideoBuilder builder,
  required bool canvasArt,
  String? spotifyId = 'spotify-1',
  String? trackKey = 'catalog:track-1',
  CanvasVideoBuilder? explicitBuilder,
  bool overrideProviderBuilder = true,
}) async {
  final props = ValueNotifier<_TrackProps>(_TrackProps(spotifyId, trackKey));
  addTearDown(props.dispose);
  final overrides = <Override>[
    coreBridgeProvider.overrideWithValue(bridge),
    vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
    appSettingsProvider.overrideWith(
      () => _CanvasSettingsController(canvasArt),
    ),
    if (overrideProviderBuilder)
      canvasVideoBuilderProvider.overrideWithValue(builder.build),
  ];
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        home: ValueListenableBuilder<_TrackProps>(
          valueListenable: props,
          builder: (context, value, _) => Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                SpotifyCanvasOverlay(
                  spotifyId: value.spotifyId,
                  trackKey: value.trackKey,
                  videoBuilder: explicitBuilder,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(SpotifyCanvasOverlay)),
  );
  final settings = container.read(appSettingsProvider.notifier);
  return _OverlayHarness(
    bridge: bridge,
    builder: builder,
    props: props,
    settings: settings as _CanvasSettingsController,
  );
}

rust.CanonicalTrack _spotifyTrack({
  String id = 'spotify-canvas-track',
  String spotifyId = 'spotify-canvas-id',
}) {
  return rust.CanonicalTrack(
    id: id,
    title: 'Canvas Track',
    artists: const ['Daft Punk'],
    album: 'Random Access Memories',
    durationMs: BigInt.from(240000),
    isExplicit: false,
    hasCleanVersion: false,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: 1700000000000,
    sourceHints: {'spotify': spotifyId},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SpotifyCanvasOverlay', () {
    testWidgets('does not call the bridge when canvasArt is disabled', (
      tester,
    ) async {
      final bridge = _CanvasBridge()
        ..canvasUrl = 'https://cdn.example.org/canvas.mp4';
      final builder = _FakeCanvasVideoBuilder();
      await _pumpOverlay(
        tester,
        bridge: bridge,
        builder: builder,
        canvasArt: false,
      );

      expect(bridge.canvasCalls, 0);
      expect(builder.built, isEmpty);
      expect(find.byKey(_canvasVideoKey), findsNothing);
      expect(find.byKey(_canvasFallbackKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('does not call the bridge when the track has no Spotify id', (
      tester,
    ) async {
      final bridge = _CanvasBridge()
        ..canvasUrl = 'https://cdn.example.org/canvas.mp4';
      final builder = _FakeCanvasVideoBuilder();
      await _pumpOverlay(
        tester,
        bridge: bridge,
        builder: builder,
        canvasArt: true,
        spotifyId: null,
      );

      expect(bridge.canvasCalls, 0);
      expect(builder.built, isEmpty);
      expect(find.byKey(_canvasVideoKey), findsNothing);
      expect(find.byKey(_canvasFallbackKey), findsOneWidget);

      // A blank hint behaves like an absent one.
      final harness = await _pumpOverlay(
        tester,
        bridge: bridge,
        builder: builder,
        canvasArt: true,
        spotifyId: '   ',
      );
      expect(harness.bridge.canvasCalls, 0);
      expect(find.byKey(_canvasVideoKey), findsNothing);
      expect(find.byKey(_canvasFallbackKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('null or blank Canvas URL keeps the fallback visible', (
      tester,
    ) async {
      final bridge = _CanvasBridge()..canvasUrl = null;
      final builder = _FakeCanvasVideoBuilder();
      await _pumpOverlay(
        tester,
        bridge: bridge,
        builder: builder,
        canvasArt: true,
        spotifyId: 'spotify-null-url',
      );

      expect(bridge.canvasCalls, 1);
      expect(bridge.lastCanvasTrackId, 'spotify-null-url');
      expect(bridge.lastCanvasMode, rust.VpnMode.directOnly);
      expect(bridge.lastCanvasSocksPort, isNull);
      expect(builder.built, isEmpty);
      expect(find.byKey(_canvasVideoKey), findsNothing);
      expect(find.byKey(_canvasFallbackKey), findsOneWidget);

      final blankBridge = _CanvasBridge()..canvasUrl = '   ';
      final blankBuilder = _FakeCanvasVideoBuilder();
      await _pumpOverlay(
        tester,
        bridge: blankBridge,
        builder: blankBuilder,
        canvasArt: true,
        spotifyId: 'spotify-blank-url',
      );
      expect(blankBridge.canvasCalls, 1);
      expect(blankBuilder.built, isEmpty);
      expect(find.byKey(_canvasVideoKey), findsNothing);
      expect(find.byKey(_canvasFallbackKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('resolved URL plays the video through the injected builder', (
      tester,
    ) async {
      const url = 'https://cdn.example.org/canvas/1.mp4';
      final bridge = _CanvasBridge()..canvasUrl = url;
      final builder = _FakeCanvasVideoBuilder();
      await _pumpOverlay(
        tester,
        bridge: bridge,
        builder: builder,
        canvasArt: true,
        spotifyId: 'spotify-track-id',
        trackKey: 'catalog:track-42',
      );

      expect(bridge.canvasCalls, 1);
      expect(bridge.lastCanvasTrackId, 'spotify-track-id');
      expect(builder.built, [url]);
      expect(find.byKey(_canvasVideoKey), findsOneWidget);
      expect(
        find.byKey(const ValueKey('fake-canvas-video-$url')),
        findsOneWidget,
      );
      expect(find.byKey(_canvasFallbackKey), findsNothing);
      expect(tester.takeException(), isNull);

      // The video is decorative: wrapped in IgnorePointer so taps pass through.
      expect(
        find.ancestor(
          of: find.byKey(_canvasVideoKey),
          matching: find.byType(IgnorePointer),
        ),
        findsWidgets,
      );
    });

    testWidgets('explicit videoBuilder parameter overrides the provider', (
      tester,
    ) async {
      const url = 'https://cdn.example.org/canvas/explicit.mp4';
      final bridge = _CanvasBridge()..canvasUrl = url;
      final builder = _FakeCanvasVideoBuilder();
      await _pumpOverlay(
        tester,
        bridge: bridge,
        builder: builder,
        canvasArt: true,
        spotifyId: 'spotify-explicit',
        explicitBuilder: builder.build,
        overrideProviderBuilder: false,
      );

      expect(bridge.canvasCalls, 1);
      expect(builder.built, [url]);
      expect(find.byKey(_canvasVideoKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('uses the VPN proxy route when the VPN is running', (
      tester,
    ) async {
      final bridge = _CanvasBridge()
        ..status = _runningVpnStatus(10999)
        ..canvasUrl = null;
      final builder = _FakeCanvasVideoBuilder();
      await _pumpOverlay(
        tester,
        bridge: bridge,
        builder: builder,
        canvasArt: true,
        spotifyId: 'spotify-vpn',
      );

      expect(bridge.canvasCalls, 1);
      expect(bridge.lastCanvasMode, rust.VpnMode.auto);
      expect(bridge.lastCanvasSocksPort, 10999);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'track change ignores the stale response and plays the new one',
      (tester) async {
        final bridge = _CanvasBridge()..holdCanvas = true;
        final builder = _FakeCanvasVideoBuilder();
        final harness = await _pumpOverlay(
          tester,
          bridge: bridge,
          builder: builder,
          canvasArt: true,
          spotifyId: 'spotify-a',
          trackKey: 'catalog:a',
        );

        expect(bridge.canvasCalls, 1);
        expect(bridge.pendingCanvas, hasLength(1));
        final stale = bridge.pendingCanvas[0];

        // Rapid skip to the next track while the first request is still in flight.
        harness.props.value = const _TrackProps('spotify-b', 'catalog:b');
        await tester.pump();
        await tester.pump();
        expect(bridge.canvasCalls, 2);
        expect(bridge.lastCanvasTrackId, 'spotify-b');
        expect(bridge.pendingCanvas, hasLength(2));
        final fresh = bridge.pendingCanvas[1];

        // The stale answer arrives late and must be ignored.
        stale.complete('https://cdn.example.org/canvas/stale.mp4');
        await tester.pump();
        await tester.pump();
        expect(builder.built, isEmpty);
        expect(find.byKey(_canvasVideoKey), findsNothing);
        expect(find.byKey(_canvasFallbackKey), findsOneWidget);

        // Only the current track's URL is played.
        fresh.complete('https://cdn.example.org/canvas/fresh.mp4');
        await tester.pump();
        await tester.pump();
        expect(builder.built, ['https://cdn.example.org/canvas/fresh.mp4']);
        expect(find.byKey(_canvasVideoKey), findsOneWidget);
        expect(
          find.byKey(
            const ValueKey(
              'fake-canvas-video-https://cdn.example.org/canvas/fresh.mp4',
            ),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'track change disposes the running video and restarts loading',
      (tester) async {
        const firstUrl = 'https://cdn.example.org/canvas/first.mp4';
        const secondUrl = 'https://cdn.example.org/canvas/second.mp4';
        final bridge = _CanvasBridge()..canvasUrl = firstUrl;
        final builder = _FakeCanvasVideoBuilder();
        final harness = await _pumpOverlay(
          tester,
          bridge: bridge,
          builder: builder,
          canvasArt: true,
          spotifyId: 'spotify-first',
          trackKey: 'catalog:first',
        );

        expect(builder.built, [firstUrl]);
        expect(find.byKey(_canvasVideoKey), findsOneWidget);
        final firstSession = builder.sessions.single;
        expect(firstSession.disposeCalls, 0);

        // Next track: the previous session is torn down at once; the new request is pending.
        bridge.holdCanvas = true;
        harness.props.value = const _TrackProps(
          'spotify-second',
          'catalog:second',
        );
        await tester.pump();
        await tester.pump();

        expect(firstSession.disposeCalls, 1);
        expect(find.byKey(_canvasVideoKey), findsNothing);
        expect(find.byKey(_canvasFallbackKey), findsOneWidget);
        expect(bridge.canvasCalls, 2);
        expect(bridge.pendingCanvas, hasLength(1));

        bridge.pendingCanvas.single.complete(secondUrl);
        await tester.pump();
        await tester.pump();
        expect(builder.built, [firstUrl, secondUrl]);
        expect(builder.sessions.last.disposeCalls, 0);
        expect(find.byKey(_canvasVideoKey), findsOneWidget);
        expect(
          find.byKey(const ValueKey('fake-canvas-video-$secondUrl')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('disabling canvasArt disposes the video and shows fallback', (
      tester,
    ) async {
      const url = 'https://cdn.example.org/canvas/toggle.mp4';
      final bridge = _CanvasBridge()..canvasUrl = url;
      final builder = _FakeCanvasVideoBuilder();
      final harness = await _pumpOverlay(
        tester,
        bridge: bridge,
        builder: builder,
        canvasArt: true,
        spotifyId: 'spotify-toggle',
      );

      expect(find.byKey(_canvasVideoKey), findsOneWidget);
      final session = builder.sessions.single;

      harness.settings.setCanvasArtValue(false);
      await tester.pump();
      await tester.pump();

      expect(session.disposeCalls, 1);
      expect(find.byKey(_canvasVideoKey), findsNothing);
      expect(find.byKey(_canvasFallbackKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('bridge errors do not crash and keep the fallback', (
      tester,
    ) async {
      final bridge = _CanvasBridge()
        ..canvasError = StateError('offline: no Canvas endpoint');
      final builder = _FakeCanvasVideoBuilder();
      await _pumpOverlay(
        tester,
        bridge: bridge,
        builder: builder,
        canvasArt: true,
        spotifyId: 'spotify-error',
      );

      expect(bridge.canvasCalls, 1);
      expect(builder.built, isEmpty);
      expect(find.byKey(_canvasVideoKey), findsNothing);
      expect(find.byKey(_canvasFallbackKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('video builder failures do not crash and keep the fallback', (
      tester,
    ) async {
      final bridge = _CanvasBridge()
        ..canvasUrl = 'https://cdn.example.org/canvas/broken.mp4';
      final builder = _FakeCanvasVideoBuilder()
        ..error = StateError('media_kit unavailable');
      await _pumpOverlay(
        tester,
        bridge: bridge,
        builder: builder,
        canvasArt: true,
        spotifyId: 'spotify-builder-error',
      );

      expect(bridge.canvasCalls, 1);
      expect(find.byKey(_canvasVideoKey), findsNothing);
      expect(find.byKey(_canvasFallbackKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a playback error disposes the session and falls back', (
      tester,
    ) async {
      const url = 'https://cdn.example.org/canvas/flaky.mp4';
      final bridge = _CanvasBridge()..canvasUrl = url;
      final builder = _FakeCanvasVideoBuilder();
      await _pumpOverlay(
        tester,
        bridge: bridge,
        builder: builder,
        canvasArt: true,
        spotifyId: 'spotify-flaky',
      );

      expect(find.byKey(_canvasVideoKey), findsOneWidget);
      final session = builder.sessions.single;
      session.emitError();
      await tester.pump();
      await tester.pump();

      expect(session.disposeCalls, 1);
      expect(find.byKey(_canvasVideoKey), findsNothing);
      expect(find.byKey(_canvasFallbackKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Now Playing plays Canvas for the current Spotify track', (
    tester,
  ) async {
    final base = (await tester.runAsync(createHarness))!;
    const url = 'https://cdn.example.org/canvas/now-playing.mp4';
    final bridge = _CanvasBridge()..canvasUrl = url;
    final h = Harness(
      bridge: bridge,
      engine: base.engine,
      secrets: base.secrets,
      db: base.db,
      tempDir: base.tempDir,
      radio: base.radio,
      platform: base.platform,
    );
    addTearDown(() async => tester.runAsync(h.dispose));
    final builder = _FakeCanvasVideoBuilder();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...h.overrides(),
          canvasVideoBuilderProvider.overrideWithValue(builder.build),
        ],
        child: const MaterialApp(home: PlayerPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(bridge.canvasCalls, 0);
    expect(find.byKey(_canvasVideoKey), findsNothing);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(PlayerPage)),
    );
    await tester.runAsync(() async {
      await container
          .read(appSettingsProvider.notifier)
          .update(
            const AppSettingsState(canvasArt: true, animationsEnabled: false),
          );
    });
    await tester.runAsync(() async {
      await container
          .read(playerControllerProvider.notifier)
          .playItem(PlayerQueueItem.fromCatalogTrack(_spotifyTrack()));
    });
    await tester.pumpAndSettle();

    expect(bridge.canvasCalls, 1);
    expect(bridge.lastCanvasTrackId, 'spotify-canvas-id');
    expect(builder.built, [url]);
    expect(find.byKey(_canvasVideoKey), findsOneWidget);
    expect(find.byKey(_canvasFallbackKey), findsNothing);
    expect(find.text('Canvas Track'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
