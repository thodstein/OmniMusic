import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/app.dart';
import 'package:omnimusic/features/diagnostics/diagnostics_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;

import 'support/fakes.dart';
import 'support/harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'app shell renders navigation and VPN toggle starts/stops proxy',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async {
        await tester.runAsync(h.dispose);
      });
      h.bridge.nodes = [
        const rust.VpnNodeSummary(
          id: 'node-1',
          label: 'Test Node',
          protocol: 'vless',
          host: 'vpn.example.org',
          port: 443,
        ),
      ];
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
      );
      await tester.pumpAndSettle();

      expect(find.text('OmniMusic'), findsOneWidget);
      expect(find.text('Моя волна'), findsWidgets);
      expect(find.text('Волна'), findsWidgets);
      expect(find.text('Поиск'), findsWidgets);
      expect(find.text('Медиатека'), findsWidgets);
      expect(find.text('Радио'), findsWidgets);
      final vpnToggle = find.byKey(const ValueKey('vpn-toggle'));
      expect(
        find.descendant(
          of: vpnToggle,
          matching: find.byIcon(Icons.shield_outlined),
        ),
        findsOneWidget,
      );

      await tester.tap(vpnToggle);
      await tester.pumpAndSettle();
      expect(h.bridge.startCalls, 1);
      expect(h.bridge.lastStartMode, rust.VpnMode.auto);
      expect(h.bridge.status.state, rust.VpnState.running);
      expect(
        find.descendant(
          of: vpnToggle,
          matching: find.byIcon(Icons.shield_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: vpnToggle, matching: find.text('42 мс')),
        findsOneWidget,
      );

      await tester.tap(vpnToggle);
      await tester.pumpAndSettle();
      expect(h.bridge.stopCalls, 1);
      expect(h.bridge.status.state, rust.VpnState.stopped);
      expect(
        find.descendant(
          of: vpnToggle,
          matching: find.byIcon(Icons.shield_outlined),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'VPN toggle without configured nodes opens VPN page instead of starting proxy',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async {
        await tester.runAsync(h.dispose);
      });
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('vpn-toggle')));
      await tester.pumpAndSettle();
      expect(h.bridge.startCalls, 0);
      expect(
        find.textContaining('без узла зарубежные источники недоступны'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'search calls YTM bridge, shows results and plays resolved audio',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async {
        await tester.runAsync(h.dispose);
      });
      h.bridge.searchResults = [ytTrack()];
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.search_rounded).first);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('search-field')),
        'Daft Punk',
      );
      await tester.tap(find.byKey(const ValueKey('search-submit')));
      await tester.pumpAndSettle();

      expect(h.bridge.searchCalls, 1);
      expect(h.bridge.lastSearchQuery, 'Daft Punk');
      expect(h.bridge.lastSearchMode, rust.VpnMode.directOnly);
      expect(h.bridge.lastSearchSocksPort, isNull);
      expect(find.text('Around The World'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('search-result-yt-1')));
      await tester.pumpAndSettle();
      expect(h.bridge.resolveCalls, 1);
      expect(h.bridge.lastResolveVideoId, 'K0HSD_i2DvA');
      expect(h.bridge.lastResolveMode, rust.VpnMode.directOnly);
      expect(h.engine.requests, hasLength(1));
      expect(h.engine.requests.single.uri, contains('videoplayback'));
      expect(h.engine.requests.single.headers['User-Agent'], 'OmniMusic/test');
      expect(find.byKey(const ValueKey('mini-player')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('mini-play-pause')));
      await tester.pumpAndSettle();
      expect(h.engine.snapshot.playing, isFalse);
    },
  );

  testWidgets(
    'library scan persists tracks and plays CUE virtual slice with bounds',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async {
        await tester.runAsync(h.dispose);
      });
      const imagePath = r'D:\Music\Discovery.flac';
      final cueTrack = rust.CanonicalTrack(
        id: 'cue-track-1',
        title: 'Cue Track 1',
        artists: const ['Daft Punk'],
        album: 'Discovery',
        trackNumber: 1,
        durationMs: BigInt.from(179000),
        isExplicit: false,
        hasCleanVersion: false,
        localPath: imagePath,
        cacheStatus: rust.CacheStatus.downloaded,
        bitrateKbps: 900,
        container: 'flac',
        codec: rust.AudioCodec.flac,
        addedAtMs: 1700000000000,
        sourceHints: const {'local': 'Discovery.flac'},
        cue: rust.CueSlice(
          cuePath: r'D:\Music\Discovery.cue',
          trackNumber: 1,
          index00Ms: BigInt.zero,
          index01Ms: BigInt.from(121),
          endMs: BigInt.from(300000),
          fileName: 'Discovery.flac',
        ),
      );
      h.bridge.scanReport = rust.LocalScanReport(
        root: r'D:\Music',
        audioFiles: BigInt.one,
        cueSheets: BigInt.one,
        tracks: [cueTrack],
        issues: const [],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(picker: () async => r'D:\Music'),
          child: const OmniMusicApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.library_music_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('Локальная медиатека'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('library-pick-folder')));
      await tester.pumpAndSettle();

      expect(h.bridge.scanCalls, 1);
      expect(h.bridge.lastScanRoot, r'D:\Music');
      expect(await h.db.countTracks(), 1);
      expect(find.text('Cue Track 1'), findsOneWidget);
      expect(find.text('CUE 1'), findsOneWidget);

      await tester.tap(find.text('Cue Track 1'));
      await tester.pumpAndSettle();
      expect(h.engine.requests, hasLength(1));
      final request = h.engine.requests.single;
      expect(request.uri, Uri.file(imagePath).toString());
      expect(request.startPosition, const Duration(milliseconds: 121));
      expect(request.endPosition, const Duration(milliseconds: 300000));
      expect(request.sourceId, 'local');
      expect(find.byKey(const ValueKey('mini-player')), findsOneWidget);
    },
  );

  testWidgets(
    'radio tab filters curated catalog and plays station stream URL',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async {
        await tester.runAsync(h.dispose);
      });
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.radio_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('Radio Record'), findsOneWidget);
      expect(find.text('Европа Плюс'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('radio-filter-russia')));
      await tester.pumpAndSettle();
      expect(find.text('Radio Record'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('radio-station-ru-record-main')),
      );
      await tester.pumpAndSettle();
      expect(h.engine.requests, hasLength(1));
      expect(
        h.engine.requests.single.uri,
        'https://radiorecord.hostingradio.ru/rr_main96.aacp',
      );
      expect(h.engine.requests.single.sourceId, 'radio');
      expect(h.engine.requests.single.codecLabel, 'AAC');

      await tester.tap(find.byKey(const ValueKey('radio-filter-lossless')));
      await tester.pumpAndSettle();
      expect(find.text('Radio Paradise FLAC'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('radio-station-ru-record-main')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'VPN page saves nodes in secure store, fetches subscription and picks fastest',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async {
        await tester.runAsync(h.dispose);
      });
      h.bridge.subscriptionPayload = 'trojan://pw@sub.example.org:443#SubNode';
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
      );
      await tester.pumpAndSettle();

      await tester.longPress(find.byKey(const ValueKey('vpn-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('VPN и узлы'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('vpn-subscription-url')),
        'https://vpn.example.org/sub',
      );
      await tester.enterText(
        find.byKey(const ValueKey('vpn-nodes-payload')),
        'vless://11111111-1111-1111-1111-111111111111@vpn.example.org:443#Edge',
      );
      await tester.ensureVisible(find.byKey(const ValueKey('vpn-save-nodes')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('vpn-save-nodes')));
      await tester.pumpAndSettle();
      expect(h.secrets.values['nodes'], contains('vless://'));
      expect(h.secrets.values['sub'], 'https://vpn.example.org/sub');
      expect(find.text('Test Node'), findsWidgets);

      await tester.ensureVisible(
        find.byKey(const ValueKey('vpn-refresh-nodes')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('vpn-refresh-nodes')));
      await tester.pumpAndSettle();
      expect(h.bridge.fetchSubscriptionCalls, 1);
      expect(
        h.secrets.values['nodes'],
        contains('trojan://pw@sub.example.org'),
      );
      expect(h.bridge.selectFastestCalls, 1);
      expect(find.text('Test Node'), findsWidgets);
      expect(find.text('37 мс'), findsWidgets);

      await tester.ensureVisible(find.text('Весь VPN'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Весь VPN'));
      await tester.pumpAndSettle();
      expect(h.secrets.values['mode'], 'vpnOnly');
      expect(find.text('Весь VPN'), findsOneWidget);
    },
  );

  testWidgets('diagnostics page lists and opens local crash logs', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async {
      await tester.runAsync(h.dispose);
    });
    h.bridge.logs['crash-1-flutter.log'] = 'Flutter boom stack';
    h.bridge.logs['crash-2-rust.log'] = 'Rust panic stack';
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: DiagnosticsPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('0.1.0-test'), findsOneWidget);
    expect(find.text('crash-1-flutter.log'), findsOneWidget);
    expect(find.text('crash-2-rust.log'), findsOneWidget);

    await tester.tap(find.text('crash-2-rust.log'));
    await tester.pumpAndSettle();
    expect(find.text('Rust panic stack'), findsOneWidget);
  });
}
