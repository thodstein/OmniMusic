import 'dart:convert';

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
import 'package:omnimusic/features/player/lyrics_rich.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/radio/radio_catalog.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;

import 'support/fakes.dart';
import 'support/harness.dart';

class _LyricsBridge extends FakeCoreBridge {
  String? sidecarJson;
  int sidecarCalls = 0;
  String? lastSidecarPath;

  int romanizeCalls = 0;
  String? lastRomanizeText;

  int aiCalls = 0;
  String aiResult = '';
  Object? aiError;
  String? lastAiText;
  String? lastAiTargetLang;
  String? lastAiEndpoint;
  String? lastAiApiKey;
  String? lastAiModel;
  rust.VpnMode? lastAiMode;
  int? lastAiSocksPort;

  @override
  String? lyricsLoadSidecar({required String audioPath}) {
    sidecarCalls++;
    lastSidecarPath = audioPath;
    return sidecarJson;
  }

  @override
  String lyricsRomanize({required String text}) {
    romanizeCalls++;
    lastRomanizeText = text;
    return 'ROM:$text';
  }

  @override
  Future<String> lyricsTranslateAi({
    required String text,
    required String targetLang,
    required String endpointUrl,
    required String apiKey,
    required String model,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    aiCalls++;
    lastAiText = text;
    lastAiTargetLang = targetLang;
    lastAiEndpoint = endpointUrl;
    lastAiApiKey = apiKey;
    lastAiModel = model;
    lastAiMode = mode;
    lastAiSocksPort = socksPort;
    if (aiError != null) throw aiError!;
    return aiResult;
  }
}

rust.LyricsBundle _bundle(List<(int, String)> lines) {
  return rust.LyricsBundle(
    lyrics: rust.LyricsPayload(
      provider: 'lrclib',
      plain: lines.map((entry) => entry.$2).join('\n'),
      synced: [
        for (final entry in lines)
          rust.LyricsLine(timestampMs: BigInt.from(entry.$1), text: entry.$2),
      ],
      language: 'en',
    ),
    attempts: const ['lrclib'],
  );
}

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

ProviderContainer _controllerContainer(Harness h, FakeCoreBridge bridge) =>
    ProviderContainer(overrides: _overrides(h, bridge));

Future<ProviderContainer> _pumpPanel(
  WidgetTester tester,
  Harness h,
  _LyricsBridge bridge,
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

/// Emits an engine snapshot and pumps twice so the stream event and the provider rebuild
/// are both rendered.
Future<void> _emitPosition(
  WidgetTester tester,
  FakeAudioEngine engine,
  Duration position,
) async {
  engine.emit(engine.snapshot.copyWith(position: position));
  await tester.pump();
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RichLyrics model', () {
    test('parses tolerant rich JSON, sorts lines and normalises timings', () {
      final raw = jsonEncode({
        'format': 'TTML',
        'title': 'Song Title',
        'artist': 'Artist',
        'lines': [
          {
            'start_ms': 4000,
            'end_ms': 6000,
            'text': 'Second line',
            'words': [
              {'start_ms': 4000, 'end_ms': 5000, 'text': 'Second '},
              {'start_ms': 5000, 'end_ms': 6000, 'text': 'line'},
            ],
          },
          {'start_ms': 0, 'end_ms': 0, 'text': 'First line'},
          {'startMs': -500, 'endMs': -100, 'text': 'Negative'},
        ],
      });
      final rich = RichLyrics.tryParse(raw)!;
      expect(rich.format, 'ttml');
      expect(rich.title, 'Song Title');
      expect(rich.artist, 'Artist');
      expect(rich.isSynced, isTrue);
      expect(rich.lines.map((line) => line.text).toList(), [
        'First line',
        'Negative',
        'Second line',
      ]);
      // Missing ends fall back to the next line start or +2 s.
      expect(rich.lines[0].startMs, 0);
      expect(rich.lines[0].endMs, 2000);
      expect(rich.lines[1].startMs, 0);
      expect(rich.lines[1].endMs, 4000);
      expect(rich.lines[2].startMs, 4000);
      expect(rich.lines[2].endMs, 6000);
      expect(rich.lines[2].hasWordTimings, isTrue);
      expect(rich.lines[2].words.map((word) => word.text).toList(), [
        'Second ',
        'line',
      ]);
      expect(rich.lines[0].words, isEmpty);

      // Malformed or empty payloads are rejected instead of throwing.
      expect(RichLyrics.tryParse(null), isNull);
      expect(RichLyrics.tryParse(''), isNull);
      expect(RichLyrics.tryParse('not json'), isNull);
      expect(RichLyrics.tryParse('[]'), isNull);
      final plain = RichLyrics.tryParse(
        jsonEncode({
          'format': 'plain',
          'lines': [
            {'start_ms': 0, 'end_ms': 2000, 'text': 'Plain line'},
          ],
        }),
      )!;
      expect(plain.isSynced, isFalse);
      expect(plain.title, isNull);
    });

    test('active line and word karaoke follow exact word timings', () {
      final rich = RichLyrics.fromJson({
        'format': 'ttml',
        'lines': [
          {
            'start_ms': 1000,
            'end_ms': 3000,
            'text': 'one two three',
            'words': [
              {'start_ms': 1000, 'end_ms': 1500, 'text': 'one '},
              {'start_ms': 1500, 'end_ms': 2000, 'text': 'two '},
              {'start_ms': 2500, 'end_ms': 3000, 'text': 'three'},
            ],
          },
          {'start_ms': 3000, 'end_ms': 5000, 'text': 'next'},
        ],
      });
      expect(rich.activeLineIndex(999), -1);
      expect(rich.activeLineIndex(1000), 0);
      expect(rich.activeLineIndex(2500), 0);
      expect(rich.activeLineIndex(3000), 1);
      expect(rich.activeLineIndex(5001), -1);
      expect(rich.highlightLineIndex(0), -1);
      expect(rich.highlightLineIndex(1200), 0);
      expect(rich.highlightLineIndex(9000), 1);

      final states = rich.wordStates(0, 1750);
      expect(states.map((state) => state.text).toList(), [
        'one ',
        'two ',
        'three',
      ]);
      expect(states[0].passed, isTrue);
      expect(states[0].progress, 1.0);
      expect(states[0].active, isFalse);
      expect(states[1].active, isTrue);
      expect(states[1].progress, closeTo(0.5, 1e-9));
      expect(states[2].upcoming, isTrue);
      expect(states[2].progress, 0.0);

      // Inter-word gap: the finished word stays passed, the next one upcoming.
      final gap = rich.wordStates(0, 2250);
      expect(gap[1].passed, isTrue);
      expect(gap[2].upcoming, isTrue);

      // After the line ended every word is fully sung.
      final done = rich.wordStates(0, 5000);
      expect(done.every((state) => state.passed), isTrue);
    });

    test('synced lines fall back to proportional LRC karaoke fill', () {
      final rich = RichLyrics.fromSyncedLines([
        rust.LyricsLine(timestampMs: BigInt.zero, text: 'ab cd'),
        rust.LyricsLine(timestampMs: BigInt.from(4000), text: 'ef'),
      ])!;
      expect(rich.format, 'lrc');
      expect(rich.isSynced, isTrue);
      expect(rich.lines, hasLength(2));
      expect(rich.lines[0].startMs, 0);
      expect(rich.lines[0].endMs, 4000);
      expect(rich.lines[1].startMs, 4000);
      expect(rich.lines[1].endMs, 6000);
      expect(rich.lines[0].hasWordTimings, isFalse);

      final words = rich.lines[0].karaokeWords();
      expect(words.map((word) => word.text).toList(), ['ab ', 'cd']);
      expect(words.map((word) => word.text).join(), 'ab cd');
      expect(words[0].startMs, 0);
      expect(words[0].endMs, 2000);
      expect(words[1].startMs, 2000);
      expect(words[1].endMs, 4000);

      final states = rich.wordStates(0, 3000);
      expect(states[0].passed, isTrue);
      expect(states[1].active, isTrue);
      expect(states[1].progress, closeTo(0.5, 1e-9));

      expect(RichLyrics.fromSyncedLines(const []), isNull);
    });

    test('offset shifts line and word timestamps and clamps at zero', () {
      final base = RichLyrics.fromJson({
        'format': 'ttml',
        'lines': [
          {
            'start_ms': 1000,
            'end_ms': 3000,
            'text': 'one two',
            'words': [
              {'start_ms': 1000, 'end_ms': 2000, 'text': 'one '},
              {'start_ms': 2000, 'end_ms': 3000, 'text': 'two'},
            ],
          },
        ],
      });
      final delayed = base.applyOffset(500);
      expect(delayed.lines.single.startMs, 1500);
      expect(delayed.lines.single.endMs, 3500);
      expect(delayed.lines.single.words[0].startMs, 1500);
      expect(delayed.lines.single.words[1].endMs, 3500);
      expect(delayed.activeLineIndex(1499), -1);
      expect(delayed.activeLineIndex(1500), 0);

      final advanced = base.applyOffset(-5000);
      expect(advanced.lines.single.startMs, 0);
      expect(advanced.lines.single.endMs, 0);
      expect(
        advanced.lines.single.words.every((word) => word.startMs == 0),
        isTrue,
      );

      expect(base.applyOffset(0), same(base));
    });

    test('AI endpoint validation, response splitting and offset labels', () {
      expect(
        validateAiEndpointUrl('https://api.openai.com/v1/chat/completions'),
        isNull,
      );
      expect(
        validateAiEndpointUrl('http://127.0.0.1:11434/v1/chat/completions'),
        isNull,
      );
      expect(validateAiEndpointUrl('http://localhost:8080/v1/chat'), isNull);
      expect(validateAiEndpointUrl('http://[::1]:8080/v1/chat'), isNull);
      expect(
        validateAiEndpointUrl('http://api.openai.com/v1/chat/completions'),
        isNotNull,
      );
      expect(validateAiEndpointUrl(''), isNotNull);
      expect(validateAiEndpointUrl('not a url'), isNotNull);

      expect(splitAiTranslation('a\r\nb\n\n'), ['a', 'b']);
      expect(splitAiTranslation(' \n '), isEmpty);

      expect(formatLyricsOffset(0), '0.0 с');
      expect(formatLyricsOffset(500), '+0.5 с');
      expect(formatLyricsOffset(-1000), '-1.0 с');
    });
  });

  group('PlayerController rich lyrics, quick mute and sleep fade', () {
    test(
      'loads a word-level sidecar and prefers it over bundle lines',
      () async {
        final h = await createHarness();
        final bridge = _LyricsBridge()
          ..sidecarJson = jsonEncode({
            'format': 'ttml',
            'lines': [
              {
                'start_ms': 0,
                'end_ms': 2000,
                'text': 'Hello world',
                'words': [
                  {'start_ms': 0, 'end_ms': 1000, 'text': 'Hello '},
                  {'start_ms': 1000, 'end_ms': 2000, 'text': 'world'},
                ],
              },
            ],
          })
          ..lyricsBundle = _bundle([(0, 'Fallback line')]);
        final container = _controllerContainer(h, bridge);
        addTearDown(() async {
          container.dispose();
          await h.dispose();
        });
        final player = container.read(playerControllerProvider.notifier);
        final track = localTrack();
        await player.playItem(PlayerQueueItem.fromLocalTrack(track));
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(bridge.sidecarCalls, 1);
        expect(bridge.lastSidecarPath, track.localPath);
        final sidecar = container.read(playerControllerProvider).richLyrics;
        expect(sidecar, isNotNull);
        expect(sidecar!.lines.single.text, 'Hello world');
        expect(sidecar.lines.single.hasWordTimings, isTrue);

        await player.toggleLyrics();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final state = container.read(playerControllerProvider);
        expect(state.lyrics?.lyrics?.provider, 'lrclib');
        expect(state.richLyrics?.lines.single.text, 'Hello world');

        await player.stop();
        expect(container.read(playerControllerProvider).richLyrics, isNull);
        expect(container.read(playerControllerProvider).aiTranslation, isEmpty);
      },
    );

    test('builds line-level rich lyrics from synced bundle lines', () async {
      final h = await createHarness();
      final bridge = _LyricsBridge()
        ..lyricsBundle = _bundle([(0, 'First line'), (4000, 'Second line')]);
      final container = _controllerContainer(h, bridge);
      addTearDown(() async {
        container.dispose();
        await h.dispose();
      });
      final player = container.read(playerControllerProvider.notifier);
      await player.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(playerControllerProvider).richLyrics, isNull);

      await player.fetchLyrics();
      final rich = container.read(playerControllerProvider).richLyrics!;
      expect(rich.isSynced, isTrue);
      expect(rich.lines.map((line) => line.text).toList(), [
        'First line',
        'Second line',
      ]);
      expect(rich.lines[0].endMs, 4000);
      expect(rich.lines[1].endMs, 6000);
      expect(bridge.lyricsFetchCalls, 1);
    });

    test('quick mute silences the engine, restores volume and resets on track change', () async {
      final h = await createHarness();
      final container = _controllerContainer(h, _LyricsBridge());
      addTearDown(() async {
        container.dispose();
        await h.dispose();
      });
      final player = container.read(playerControllerProvider.notifier);
      await player.setVolume(0.7);
      await player.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(h.engine.volume, closeTo(0.7, 1e-9));

      await player.toggleQuickMute();
      expect(container.read(playerControllerProvider).quickMuted, isTrue);
      expect(h.engine.volume, 0.0);
      expect(
        container.read(playerControllerProvider).volume,
        closeTo(0.7, 1e-9),
      );

      await player.toggleQuickMute();
      expect(container.read(playerControllerProvider).quickMuted, isFalse);
      expect(h.engine.volume, closeTo(0.7, 1e-9));

      await player.toggleQuickMute();
      expect(h.engine.volume, 0.0);
      await player.playItem(
        PlayerQueueItem.fromLocalTrack(
          localTrack(
            id: 'track-2',
            title: 'Next',
            localPath: r'C:\Music\next.flac',
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(playerControllerProvider).quickMuted, isFalse);
      expect(h.engine.volume, closeTo(0.7, 1e-9));
    });

    test(
      'sleep timer fades the volume down and cancelling restores it',
      () async {
        final h = await createHarness();
        final container = _controllerContainer(h, _LyricsBridge());
        addTearDown(() async {
          container.dispose();
          await h.dispose();
        });
        await container.read(appSettingsProvider.notifier).setSleepFade(4);
        final player = container.read(playerControllerProvider.notifier);
        await player.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(h.engine.volume, closeTo(1.0, 1e-9));

        player.setSleepTimer(const Duration(seconds: 4));
        await Future<void>.delayed(const Duration(milliseconds: 700));
        expect(h.engine.volume, lessThan(0.99));
        expect(h.engine.volume, greaterThan(0.3));

        player.cancelSleepTimer();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(h.engine.volume, closeTo(1.0, 1e-9));
        expect(container.read(playerControllerProvider).hasSleepTimer, isFalse);
      },
    );
  });

  group('Lyrics panel UI', () {
    testWidgets(
      'renders karaoke highlight for the active line of synced lyrics',
      (tester) async {
        final h = (await tester.runAsync(createHarness))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        final bridge = _LyricsBridge()
          ..lyricsBundle = _bundle([
            (0, 'First line here'),
            (4000, 'Second line'),
          ]);
        final container = await _pumpPanel(tester, h, bridge);
        await tester.runAsync(() async {
          final player = container.read(playerControllerProvider.notifier);
          await player.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
          await player.toggleLyrics();
        });
        await _settleAsync(tester);

        expect(find.text('First line here'), findsOneWidget);
        expect(find.text('Second line'), findsOneWidget);
        await _emitPosition(
          tester,
          h.engine,
          const Duration(milliseconds: 2000),
        );

        // Active line renders word-level karaoke spans; the other line stays plain text.
        final active = tester.widget<Text>(
          find.byKey(const ValueKey('player-lyrics-text-0')),
        );
        expect(active.textSpan, isNotNull);
        final spans = (active.textSpan! as TextSpan).children!
            .cast<TextSpan>()
            .toList();
        expect(spans.map((span) => span.text).join(), 'First line here');
        final accent = Theme.of(tester.element(find.byType(PlayerLyricsPanel)))
            .colorScheme
            .primary;
        expect(spans[0].style?.color, accent);
        expect(spans[2].style?.color, Colors.white.withValues(alpha: 0.40));
        expect(spans[1].style?.color, isNot(accent));
        expect(
          spans[1].style?.color,
          isNot(Colors.white.withValues(alpha: 0.40)),
        );

        final inactive = tester.widget<Text>(
          find.byKey(const ValueKey('player-lyrics-text-1')),
        );
        expect(inactive.textSpan, isNull);
        expect(inactive.data, 'Second line');
      },
    );

    testWidgets('sidecar word timings drive the karaoke fill', (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      final bridge = _LyricsBridge()
        ..sidecarJson = jsonEncode({
          'format': 'ttml',
          'lines': [
            {
              'start_ms': 0,
              'end_ms': 2000,
              'text': 'Hello world',
              'words': [
                {'start_ms': 0, 'end_ms': 1000, 'text': 'Hello '},
                {'start_ms': 1000, 'end_ms': 2000, 'text': 'world'},
              ],
            },
          ],
        })
        ..lyricsBundle = _bundle([(0, 'Fallback line')]);
      final container = await _pumpPanel(tester, h, bridge);
      await tester.runAsync(() async {
        final player = container.read(playerControllerProvider.notifier);
        await player.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
        await player.toggleLyrics();
      });
      await _settleAsync(tester);

      expect(bridge.sidecarCalls, 1);
      expect(find.text('Hello world'), findsOneWidget);
      expect(find.text('Fallback line'), findsNothing);

      final accent = Theme.of(tester.element(find.byType(PlayerLyricsPanel)))
          .colorScheme
          .primary;
      final upcomingColor = Colors.white.withValues(alpha: 0.40);

      await _emitPosition(tester, h.engine, const Duration(milliseconds: 500));
      final first = tester.widget<Text>(
        find.byKey(const ValueKey('player-lyrics-text-0')),
      );
      final firstSpans = (first.textSpan! as TextSpan).children!
          .cast<TextSpan>()
          .toList();
      // 500 ms into the first word: mid-fill colour between upcoming and accent.
      expect(firstSpans[0].style?.color, isNot(accent));
      expect(firstSpans[0].style?.color, isNot(upcomingColor));
      expect(firstSpans[1].style?.color, upcomingColor);

      await _emitPosition(tester, h.engine, const Duration(milliseconds: 1500));
      final second = tester.widget<Text>(
        find.byKey(const ValueKey('player-lyrics-text-0')),
      );
      final secondSpans = (second.textSpan! as TextSpan).children!
          .cast<TextSpan>()
          .toList();
      expect(secondSpans[0].style?.color, accent);
      expect(secondSpans[1].style?.color, isNot(accent));
      expect(secondSpans[1].style?.color, isNot(upcomingColor));
    });

    testWidgets('romanization toggle romanzes lines and persists the setting', (
      tester,
    ) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      final bridge = _LyricsBridge()
        ..lyricsBundle = _bundle([(0, 'Привет мир')]);
      final container = await _pumpPanel(tester, h, bridge);
      await tester.runAsync(() async {
        final player = container.read(playerControllerProvider.notifier);
        await player.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
        await player.toggleLyrics();
      });
      await _settleAsync(tester);

      expect(find.text('ROM:Привет мир'), findsNothing);
      expect(bridge.romanizeCalls, 0);

      await tester.tap(find.byKey(const ValueKey('player-lyrics-romanize')));
      await _settleAsync(tester);
      expect(container.read(appSettingsProvider).lyricsRomanized, isTrue);
      expect(bridge.romanizeCalls, 1);
      expect(bridge.lastRomanizeText, 'Привет мир');
      expect(find.text('Привет мир'), findsOneWidget);
      expect(find.text('ROM:Привет мир'), findsOneWidget);
      final raw = await tester.runAsync(
        () => h.db.getSetting(AppSettingsController.settingsKey),
      );
      expect(raw, contains('"lyricsRomanized":true'));

      await tester.tap(find.byKey(const ValueKey('player-lyrics-romanize')));
      await _settleAsync(tester);
      expect(container.read(appSettingsProvider).lyricsRomanized, isFalse);
      expect(find.text('ROM:Привет мир'), findsNothing);
      final callsAfterDisable = bridge.romanizeCalls;
      // Rebuilding without the toggle never re-queries the bridge.
      await _emitPosition(tester, h.engine, const Duration(milliseconds: 100));
      expect(bridge.romanizeCalls, callsAfterDisable);
    });

    testWidgets('offset controls shift the active line and persist seconds', (
      tester,
    ) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      final bridge = _LyricsBridge()
        ..lyricsBundle = _bundle([
          (0, 'Первый куплет'),
          (1000, 'Второй куплет'),
        ]);
      final container = await _pumpPanel(tester, h, bridge);
      await tester.runAsync(() async {
        final player = container.read(playerControllerProvider.notifier);
        await player.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
        await player.toggleLyrics();
      });
      await _settleAsync(tester);
      await _emitPosition(tester, h.engine, const Duration(milliseconds: 1200));

      final probe = container.read(playerControllerProvider);
      expect(probe.audio.position.inMilliseconds, 1200);
      expect(probe.richLyrics, isNotNull);
      expect(probe.richLyrics!.highlightLineIndex(1200), 1);
      expect(find.text('0.0 с'), findsOneWidget);
      // No SponsorBlock ranges on a local track: the auto offset badge stays hidden and the
      // manual offset controls behave exactly as before.
      expect(
        find.byKey(const ValueKey('player-lyrics-auto-offset')),
        findsNothing,
      );
      Text textAt(int index) => tester.widget<Text>(
        find.byKey(ValueKey('player-lyrics-text-$index')),
      );
      // At 1.2 s the second line is active.
      expect(textAt(0).textSpan, isNull);
      expect(textAt(1).textSpan, isNotNull);

      await tester.tap(find.byKey(const ValueKey('player-lyrics-offset-plus')));
      await _settleAsync(tester);
      expect(container.read(appSettingsProvider).lyricsOffsetMs, 500);
      expect(find.text('+0.5 с'), findsOneWidget);
      // Shifted lookup (1200 - 500 = 700 ms) highlights the first line again.
      expect(textAt(0).textSpan, isNotNull);
      expect(textAt(1).textSpan, isNull);

      await tester.tap(find.byKey(const ValueKey('player-lyrics-offset-plus')));
      await _settleAsync(tester);
      expect(container.read(appSettingsProvider).lyricsOffsetMs, 1000);
      expect(find.text('+1.0 с'), findsOneWidget);
      final raw = await tester.runAsync(
        () => h.db.getSetting(AppSettingsController.settingsKey),
      );
      expect(raw, contains('"lyricsOffsetMs":1000'));

      await tester.tap(
        find.byKey(const ValueKey('player-lyrics-offset-minus')),
      );
      await _settleAsync(tester);
      expect(container.read(appSettingsProvider).lyricsOffsetMs, 500);
      await tester.tap(
        find.byKey(const ValueKey('player-lyrics-offset-minus')),
      );
      await _settleAsync(tester);
      expect(container.read(appSettingsProvider).lyricsOffsetMs, 0);
      expect(find.text('0.0 с'), findsOneWidget);
      expect(textAt(1).textSpan, isNotNull);
    });

    testWidgets(
      'AI translation dialog validates the endpoint and shows the translation',
      (tester) async {
        final h = (await tester.runAsync(createHarness))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        final bridge = _LyricsBridge()
          ..lyricsBundle = _bundle([(0, 'First line'), (4000, 'Second line')])
          ..aiResult = 'Первая строка\nВторая строка';
        final container = await _pumpPanel(tester, h, bridge);
        await tester.runAsync(() async {
          final player = container.read(playerControllerProvider.notifier);
          await player.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
          await player.toggleLyrics();
        });
        await _settleAsync(tester);

        await tester.tap(find.byKey(const ValueKey('player-lyrics-translate')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('player-lyrics-translate-ai')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('player-lyrics-ai-dialog')),
          findsOneWidget,
        );
        final modelField = tester.widget<TextField>(
          find.byKey(const ValueKey('player-lyrics-ai-model')),
        );
        expect(modelField.controller?.text, defaultAiModel);

        // Plain http:// to a remote host is rejected inline without calling the bridge.
        await tester.enterText(
          find.byKey(const ValueKey('player-lyrics-ai-endpoint')),
          'http://example.com/v1/chat/completions',
        );
        await tester.tap(
          find.byKey(const ValueKey('player-lyrics-ai-confirm')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('player-lyrics-ai-error')),
          findsOneWidget,
        );
        expect(bridge.aiCalls, 0);
        expect(
          find.byKey(const ValueKey('player-lyrics-ai-dialog')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey('player-lyrics-ai-endpoint')),
          'https://api.example.com/v1/chat/completions',
        );
        await tester.enterText(
          find.byKey(const ValueKey('player-lyrics-ai-key')),
          'sk-test-123',
        );
        await tester.tap(
          find.byKey(const ValueKey('player-lyrics-ai-confirm')),
        );
        await _settleAsync(tester);

        expect(
          find.byKey(const ValueKey('player-lyrics-ai-dialog')),
          findsNothing,
        );
        expect(bridge.aiCalls, 1);
        expect(bridge.lastAiText, 'First line\nSecond line');
        expect(bridge.lastAiTargetLang, 'ru');
        expect(
          bridge.lastAiEndpoint,
          'https://api.example.com/v1/chat/completions',
        );
        expect(bridge.lastAiApiKey, 'sk-test-123');
        expect(bridge.lastAiModel, defaultAiModel);
        expect(bridge.lastAiMode, rust.VpnMode.directOnly);
        expect(bridge.lastAiSocksPort, isNull);
        expect(h.secrets.secrets.values[lyricsAiApiKeySecret], 'sk-test-123');
        expect(container.read(playerControllerProvider).aiTranslation, [
          'Первая строка',
          'Вторая строка',
        ]);
        expect(find.text('Первая строка'), findsOneWidget);
        expect(find.text('Вторая строка'), findsOneWidget);
      },
    );

    testWidgets('AI translation errors are shown inline in the dialog', (
      tester,
    ) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      final bridge = _LyricsBridge()
        ..lyricsBundle = _bundle([(0, 'First line')])
        ..aiError = StateError('endpoint unreachable');
      final container = await _pumpPanel(tester, h, bridge);
      await tester.runAsync(() async {
        final player = container.read(playerControllerProvider.notifier);
        await player.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
        await player.toggleLyrics();
      });
      await _settleAsync(tester);

      await tester.tap(find.byKey(const ValueKey('player-lyrics-translate')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('player-lyrics-translate-ai')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('player-lyrics-ai-confirm')));
      await _settleAsync(tester);

      expect(
        find.byKey(const ValueKey('player-lyrics-ai-dialog')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('player-lyrics-ai-error')),
        findsOneWidget,
      );
      expect(find.textContaining('endpoint unreachable'), findsOneWidget);
      expect(container.read(playerControllerProvider).aiTranslation, isEmpty);
    });
  });
}
