import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/player/lyrics_panel.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/radio/radio_catalog.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;

import 'support/fakes.dart';
import 'support/harness.dart';

rust.TimeRange _range(int startMs, int endMs) =>
    rust.TimeRange(startMs: BigInt.from(startMs), endMs: BigInt.from(endMs));

List<rust.LyricsLine> _lines(List<(int, String)> entries) => [
  for (final entry in entries)
    rust.LyricsLine(timestampMs: BigInt.from(entry.$1), text: entry.$2),
];

rust.LyricsBundle _syncedBundle(List<(int, String)> entries) =>
    rust.LyricsBundle(
      lyrics: rust.LyricsPayload(
        provider: 'lrclib',
        plain: entries.map((entry) => entry.$2).join('\n'),
        synced: _lines(entries),
        language: 'ru',
      ),
      attempts: const ['lrclib'],
    );

rust.CanonicalTrack _catalogTrack({
  String id = 'yt-auto-1',
  String title = 'Intro Song',
  int durationMs = 240000,
}) => rust.CanonicalTrack(
  id: id,
  title: title,
  artists: const ['Test Artist'],
  album: 'Test Album',
  durationMs: BigInt.from(durationMs),
  isExplicit: false,
  hasCleanVersion: false,
  cacheStatus: rust.CacheStatus.metadata,
  addedAtMs: 1700000000000,
  sourceHints: const {'youtube': 'abc12345678'},
);

rust.AudioStreamResult _streamResult({
  required List<rust.TimeRange> skipRanges,
}) => rust.AudioStreamResult(
  urlOrPath: 'https://rr1---sn-test.googlevideo.com/videoplayback?expire=2000000000&itag=251',
  codec: rust.AudioCodec.opus,
  container: 'webm',
  bitrateKbps: 160,
  sampleRateHz: 48000,
  sourceId: 'youtube',
  isLossless: false,
  sponsorblockSkipRanges: skipRanges,
  headers: const {'User-Agent': 'OmniMusic/test'},
);

List<Override> _overrides(Harness h, FakeCoreBridge bridge) => [
  coreBridgeProvider.overrideWithValue(bridge),
  appDatabaseProvider.overrideWithValue(h.db),
  audioEngineProvider.overrideWithValue(h.engine),
  vpnSecretStoreProvider.overrideWithValue(h.secrets),
  secretStoreProvider.overrideWithValue(h.secrets.secrets),
  crashLogDirProvider.overrideWithValue(h.tempDir.path),
  storageRootProvider.overrideWithValue(h.tempDir.path),
  platformServicesProvider.overrideWithValue(h.platform),
  radioCatalogProvider.overrideWith((ref) async => h.radio),
];

Future<ProviderContainer> _pumpPanel(
  WidgetTester tester,
  Harness h,
  FakeCoreBridge bridge,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: _overrides(h, bridge),
      child: MaterialApp(
        // The test engine has no SkSL ink splash shader; disabling splashes keeps taps
        // deterministic without changing the widgets under test.
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const Scaffold(
          body: SingleChildScrollView(child: PlayerLyricsPanel()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(
    tester.element(find.byType(PlayerLyricsPanel)),
  );
}

Future<void> _settleAsync(WidgetTester tester, [int ms = 20]) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
  await tester.pumpAndSettle();
}

Future<void> _emitPosition(
  WidgetTester tester,
  FakeAudioEngine engine,
  Duration position,
) async {
  engine.emit(engine.snapshot.copyWith(position: position));
  await tester.pump();
  await tester.pump();
}

Text _lineText(WidgetTester tester, int index) =>
    tester.widget<Text>(find.byKey(ValueKey('player-lyrics-text-$index')));

bool _isHighlighted(WidgetTester tester, int index) =>
    _lineText(tester, index).textSpan != null;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('computeLyricsAutoOffsetMs', () {
    test('returns zero without skip ranges or for unsynced lyrics', () {
      final lines = _lines([(0, 'Первый'), (60000, 'Второй')]);
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 240000,
          skipRanges: const [],
          lines: lines,
          synced: true,
          firstLineMs: 0,
          lastLineMs: 60000,
        ),
        0,
      );
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 240000,
          skipRanges: [_range(0, 20000)],
          lines: lines,
          synced: false,
          firstLineMs: 0,
          lastLineMs: 60000,
        ),
        0,
      );
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 240000,
          skipRanges: [_range(0, 20000)],
          lines: null,
          synced: false,
          firstLineMs: null,
          lastLineMs: null,
        ),
        0,
      );
    });

    test('shifts by the intro when the first line starts inside the intro', () {
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 240000,
          skipRanges: [_range(0, 20000), _range(60000, 70000)],
          lines: _lines([(0, 'Первый'), (60000, 'Второй')]),
          synced: true,
          firstLineMs: 0,
          lastLineMs: 60000,
        ),
        20000,
      );
      // First line 1 s before the intro end still counts as inside the intro.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 240000,
          skipRanges: [_range(0, 20000)],
          lines: _lines([(18500, 'Первый')]),
          synced: true,
          firstLineMs: 18500,
          lastLineMs: 18500,
        ),
        20000,
      );
      // Leading blank lines are skipped like Muzify's `first(where: !isEmpty)`.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 240000,
          skipRanges: [_range(0, 20000)],
          lines: _lines([(0, ''), (15000, 'Первый'), (60000, 'Второй')]),
          synced: true,
          firstLineMs: null,
          lastLineMs: null,
        ),
        20000,
      );
    });

    test('uses the duration rule when the first line is after the intro', () {
      // Skipped intro 20 s + outro 10 s; shortened playback 260 s matches lyrics span.
      const skip = [0, 20000, 270000, 280000];
      final ranges = [_range(skip[0], skip[1]), _range(skip[2], skip[3])];
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 290000,
          skipRanges: ranges,
          lines: _lines([(20000, 'Первый'), (280000, 'Последний')]),
          synced: true,
          firstLineMs: 20000,
          lastLineMs: 280000,
        ),
        20000,
      );
      // Just inside the 4 s tolerance.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 293999,
          skipRanges: ranges,
          lines: _lines([(20000, 'Первый'), (280000, 'Последний')]),
          synced: true,
          firstLineMs: 20000,
          lastLineMs: 280000,
        ),
        20000,
      );
      // Exactly at the tolerance boundary does not match.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 294000,
          skipRanges: ranges,
          lines: _lines([(20000, 'Первый'), (280000, 'Последний')]),
          synced: true,
          firstLineMs: 20000,
          lastLineMs: 280000,
        ),
        0,
      );
      // Clearly longer video with a mismatch does not shift the lyrics.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 330000,
          skipRanges: ranges,
          lines: _lines([(20000, 'Первый'), (280000, 'Последний')]),
          synced: true,
          firstLineMs: 20000,
          lastLineMs: 280000,
        ),
        0,
      );
      // Missing line bounds never trigger the duration rule.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 290000,
          skipRanges: ranges,
          lines: const [],
          synced: true,
          firstLineMs: null,
          lastLineMs: null,
        ),
        0,
      );
    });

    test('ignores zero, negative and non-intro leading ranges', () {
      final lines = _lines([(0, 'Первый'), (60000, 'Второй')]);
      // Zero-length range is not an intro.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 240000,
          skipRanges: [_range(0, 0)],
          lines: lines,
          synced: true,
          firstLineMs: 0,
          lastLineMs: 60000,
        ),
        0,
      );
      // A range starting at exactly 1 s is not treated as the intro.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 240000,
          skipRanges: [_range(1000, 20000)],
          lines: lines,
          synced: true,
          firstLineMs: 0,
          lastLineMs: 60000,
        ),
        0,
      );
      // Negative/empty ranges contribute nothing and never become the intro.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 240000,
          skipRanges: [_range(-5000, -100)],
          lines: lines,
          synced: true,
          firstLineMs: 0,
          lastLineMs: 60000,
        ),
        0,
      );
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 240000,
          skipRanges: [_range(5000, 1000)],
          lines: lines,
          synced: true,
          firstLineMs: 0,
          lastLineMs: 60000,
        ),
        0,
      );
      // A valid range with a slightly negative start still behaves as the intro.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 240000,
          skipRanges: [_range(-2000, 15000)],
          lines: lines,
          synced: true,
          firstLineMs: 0,
          lastLineMs: 60000,
        ),
        15000,
      );
      // An over-long intro is clamped to the played track duration.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 5000,
          skipRanges: [_range(0, 20000)],
          lines: lines,
          synced: true,
          firstLineMs: 0,
          lastLineMs: 60000,
        ),
        5000,
      );
      // Non-positive track duration keeps the first-line rule but disables duration matching.
      expect(
        computeLyricsAutoOffsetMs(
          trackDurationMs: 0,
          skipRanges: [_range(0, 20000), _range(60000, 70000)],
          lines: _lines([(20000, 'Первый'), (60000, 'Второй')]),
          synced: true,
          firstLineMs: 20000,
          lastLineMs: 60000,
        ),
        0,
      );
    });
  });

  group('Auto lyrics offset setting', () {
    test('defaults to true and round-trips through JSON', () {
      const defaults = AppSettingsState();
      expect(defaults.autoLyricsOffset, isTrue);
      expect(AppSettingsState.fromJson(const {}).autoLyricsOffset, isTrue);
      expect(
        AppSettingsState.fromJson(const {'autoLyricsOffset': false})
            .autoLyricsOffset,
        isFalse,
      );
      final disabled = defaults.copyWith(autoLyricsOffset: false);
      expect(disabled.autoLyricsOffset, isFalse);
      expect(disabled.lyricsOffsetMs, defaults.lyricsOffsetMs);
      expect(disabled.toJson()['autoLyricsOffset'], isFalse);
      final restored = AppSettingsState.fromJson(disabled.toJson());
      expect(restored.autoLyricsOffset, isFalse);
      expect(
        const AppSettingsState()
            .copyWith(autoLyricsOffset: true)
            .autoLyricsOffset,
        isTrue,
      );
    });

    test('controller persists the toggle', () async {
      final h = await createHarness();
      final bridge = FakeCoreBridge();
      final container = ProviderContainer(overrides: _overrides(h, bridge));
      addTearDown(() async {
        container.dispose();
        await h.dispose();
      });
      expect(container.read(appSettingsProvider).autoLyricsOffset, isTrue);
      await container
          .read(appSettingsProvider.notifier)
          .setAutoLyricsOffset(false);
      expect(container.read(appSettingsProvider).autoLyricsOffset, isFalse);
      final raw = await h.db.getSetting(AppSettingsController.settingsKey);
      expect(raw, contains('"autoLyricsOffset":false'));

      final restored = ProviderContainer(overrides: _overrides(h, bridge));
      addTearDown(restored.dispose);
      await restored.read(appSettingsProvider.notifier).load();
      expect(restored.read(appSettingsProvider).autoLyricsOffset, isFalse);
      expect(restored.read(appSettingsProvider).lyricsOffsetMs, 0);
    });
  });

  group('Lyrics panel auto offset', () {
    testWidgets(
      'highlights and seeks with the effective offset and shows the auto badge',
      (tester) async {
        final h = (await tester.runAsync(createHarness))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        final bridge = FakeCoreBridge()
          ..lyricsBundle = _syncedBundle([
            (0, 'Первый куплет'),
            (3000, 'Второй куплет'),
          ])
          ..streamResult = _streamResult(skipRanges: [_range(0, 20000)]);
        final container = await _pumpPanel(tester, h, bridge);
        await tester.runAsync(() async {
          final player = container.read(playerControllerProvider.notifier);
          await player.playItem(
            PlayerQueueItem.fromCatalogTrack(_catalogTrack()),
          );
          await player.toggleLyrics();
        });
        await _settleAsync(tester);

        final state = container.read(playerControllerProvider);
        expect(state.skipRanges, hasLength(1));
        expect(state.skipRanges.single.startMs.toInt(), 0);
        expect(state.skipRanges.single.endMs.toInt(), 20000);
        expect(state.audio.duration.inMilliseconds, 240000);
        expect(find.text('Первый куплет'), findsOneWidget);
        expect(find.text('Второй куплет'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('player-lyrics-auto-offset')),
          findsOneWidget,
        );
        expect(find.text('Авто +20.0 с (интро)'), findsOneWidget);

        // Inside the skipped intro (position < auto offset) no line is highlighted.
        await _emitPosition(
          tester,
          h.engine,
          const Duration(milliseconds: 5000),
        );
        expect(_isHighlighted(tester, 0), isFalse);
        expect(_isHighlighted(tester, 1), isFalse);

        // After the intro skip (effective time 0.5 s) the first line is highlighted.
        await _emitPosition(
          tester,
          h.engine,
          const Duration(milliseconds: 20500),
        );
        expect(_isHighlighted(tester, 0), isTrue);
        expect(_isHighlighted(tester, 1), isFalse);
        final karaoke = _lineText(tester, 0).textSpan! as TextSpan;
        expect(
          karaoke.children!.cast<TextSpan>().map((span) => span.text).join(),
          'Первый куплет',
        );

        // At 23.4 s with only the auto offset (effective 3.4 s) the second line is active.
        await _emitPosition(
          tester,
          h.engine,
          const Duration(milliseconds: 23400),
        );
        expect(_isHighlighted(tester, 0), isFalse);
        expect(_isHighlighted(tester, 1), isTrue);

        // The manual offset is added on top of the auto offset: effective 2.9 s -> line 0.
        await tester.tap(
          find.byKey(const ValueKey('player-lyrics-offset-plus')),
        );
        await _settleAsync(tester);
        expect(container.read(appSettingsProvider).lyricsOffsetMs, 500);
        expect(find.text('+0.5 с'), findsOneWidget);
        expect(find.text('Авто +20.0 с (интро)'), findsOneWidget);
        expect(_isHighlighted(tester, 0), isTrue);
        expect(_isHighlighted(tester, 1), isFalse);

        // Tapping a line seeks to line timestamp + manual offset + auto offset.
        await tester.tap(find.text('Второй куплет'));
        await tester.pump();
        await tester.pump();
        expect(h.engine.requests, isNotEmpty);
        expect(h.engine.snapshot.position, const Duration(milliseconds: 23500));
      },
    );

    testWidgets(
      'disabling the setting drops the shift and recovers when re-enabled',
      (tester) async {
        final h = (await tester.runAsync(createHarness))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        final bridge = FakeCoreBridge()
          ..lyricsBundle = _syncedBundle([
            (0, 'Первый куплет'),
            (3000, 'Второй куплет'),
          ])
          ..streamResult = _streamResult(skipRanges: [_range(0, 20000)]);
        final container = await _pumpPanel(tester, h, bridge);
        await tester.runAsync(() async {
          final player = container.read(playerControllerProvider.notifier);
          await player.playItem(
            PlayerQueueItem.fromCatalogTrack(_catalogTrack()),
          );
          await player.toggleLyrics();
        });
        await _settleAsync(tester);
        expect(
          find.byKey(const ValueKey('player-lyrics-auto-offset')),
          findsOneWidget,
        );

        await tester.runAsync(
          () => container
              .read(appSettingsProvider.notifier)
              .setAutoLyricsOffset(false),
        );
        await _settleAsync(tester);
        expect(
          find.byKey(const ValueKey('player-lyrics-auto-offset')),
          findsNothing,
        );

        // Without the auto offset the position maps directly: 23.4 s -> line 1.
        await _emitPosition(
          tester,
          h.engine,
          const Duration(milliseconds: 23400),
        );
        expect(_isHighlighted(tester, 0), isFalse);
        expect(_isHighlighted(tester, 1), isTrue);

        // Tap-to-seek uses the plain timestamp when the auto offset is disabled.
        await tester.tap(find.text('Второй куплет'));
        await tester.pump();
        await tester.pump();
        expect(h.engine.snapshot.position, const Duration(milliseconds: 3000));

        await tester.runAsync(
          () => container
              .read(appSettingsProvider.notifier)
              .setAutoLyricsOffset(true),
        );
        await _settleAsync(tester);
        expect(find.text('Авто +20.0 с (интро)'), findsOneWidget);
        // Re-enabled at 20.5 s (effective 0.5 s): the first line is active again.
        await _emitPosition(
          tester,
          h.engine,
          const Duration(milliseconds: 20500),
        );
        expect(_isHighlighted(tester, 0), isTrue);
        expect(_isHighlighted(tester, 1), isFalse);
      },
    );

    testWidgets('auto offset is recomputed when the track changes', (
      tester,
    ) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      final bridge = FakeCoreBridge()
        ..lyricsBundle = _syncedBundle([
          (0, 'Первый куплет'),
          (3000, 'Второй куплет'),
        ])
        ..streamResult = _streamResult(skipRanges: [_range(0, 20000)]);
      final container = await _pumpPanel(tester, h, bridge);
      await tester.runAsync(() async {
        final player = container.read(playerControllerProvider.notifier);
        await player.playItem(
          PlayerQueueItem.fromCatalogTrack(_catalogTrack()),
        );
        await player.toggleLyrics();
      });
      await _settleAsync(tester);
      expect(find.text('Авто +20.0 с (интро)'), findsOneWidget);

      // The next track resolves without SponsorBlock ranges: the shift must be dropped.
      bridge.streamResult = _streamResult(skipRanges: const []);
      await tester.runAsync(() async {
        final player = container.read(playerControllerProvider.notifier);
        await player.playItem(
          PlayerQueueItem.fromCatalogTrack(_catalogTrack(id: 'yt-auto-2')),
        );
        await player.fetchLyrics();
      });
      await _settleAsync(tester);
      final state = container.read(playerControllerProvider);
      expect(state.skipRanges, isEmpty);
      expect(state.richLyrics, isNotNull);
      expect(
        find.byKey(const ValueKey('player-lyrics-auto-offset')),
        findsNothing,
      );
      await _emitPosition(tester, h.engine, const Duration(milliseconds: 3400));
      expect(_isHighlighted(tester, 0), isFalse);
      expect(_isHighlighted(tester, 1), isTrue);
    });
  });
}
