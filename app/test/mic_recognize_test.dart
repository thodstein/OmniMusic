import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/public_keys.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/radio/mic_recognize_card.dart';
import 'package:omnimusic/features/radio/mic_recognize_controller.dart';
import 'package:omnimusic/features/radio/mic_recognize_recorder.dart';
import 'package:omnimusic/features/radio/radio_tools_controller.dart';
import 'package:omnimusic/features/radio/radio_tools_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;

import 'support/fakes.dart';
import 'support/harness.dart';

const Map<String, dynamic> _matchFixture = {
  'recording_id': 'rec-mic-1',
  'title': 'Around The World',
  'artists': ['Daft Punk'],
  'artist_text': 'Daft Punk',
  'release': 'Homework',
  'score': 0.92,
};

/// Generates mono 16-bit little-endian PCM for a 440 Hz sine wave.
Uint8List _pcmSine({int seconds = 3, int sampleRate = 44100, double hz = 440}) {
  final samples = seconds * sampleRate;
  final data = ByteData(samples * 2);
  for (var i = 0; i < samples; i++) {
    final value = (math.sin(2 * math.pi * hz * i / sampleRate) * 12000)
        .round()
        .clamp(-32768, 32767)
        .toInt();
    data.setInt16(i * 2, value, Endian.little);
  }
  return data.buffer.asUint8List();
}

class FakeMicRecorder implements MicRecorder {
  bool permissionGranted = true;
  Object? permissionError;
  Object? startError;
  Object? stopError;
  Uint8List pcm = Uint8List(0);
  double? amplitudeValue = -18.0;
  int permissionCalls = 0;
  int startCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;
  int disposeCalls = 0;
  int amplitudeCalls = 0;

  @override
  Future<bool> hasPermission() async {
    permissionCalls++;
    if (permissionError != null) throw permissionError!;
    return permissionGranted;
  }

  @override
  Future<void> start() async {
    startCalls++;
    if (startError != null) throw startError!;
  }

  @override
  Future<Uint8List> stop() async {
    stopCalls++;
    if (stopError != null) throw stopError!;
    return pcm;
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
  }

  @override
  Future<double?> amplitude() async {
    amplitudeCalls++;
    return amplitudeValue;
  }
}

class FakeAcoustIdRecognizer implements AcoustIdRecognizer {
  FakeAcoustIdRecognizer({this.result});

  Map<String, dynamic>? result;
  Object? error;
  final List<String> fingerprints = [];
  final List<int> durations = [];

  @override
  Future<Map<String, dynamic>?> lookup({
    required String fingerprint,
    required int durationS,
  }) async {
    fingerprints.add(fingerprint);
    durations.add(durationS);
    if (error != null) throw error!;
    return result;
  }
}

class _MicTestBridge extends FakeCoreBridge {
  String micFingerprintResult = '{"fingerprint":"AQADmic123","duration_s":3}';
  Object? micFingerprintError;
  int micFingerprintCalls = 0;
  Uint8List? lastPcm;
  int? lastSampleRate;
  String? lastAcoustidFingerprint;
  int? lastAcoustidDuration;
  String? lastAcoustidClientKey;
  String? lastAcoustidUserKey;

  @override
  Future<String> micFingerprintPcmJson({
    required Uint8List pcmLeBytes,
    required int sampleRate,
  }) async {
    micFingerprintCalls++;
    lastPcm = pcmLeBytes;
    lastSampleRate = sampleRate;
    if (micFingerprintError != null) throw micFingerprintError!;
    return micFingerprintResult;
  }

  @override
  Future<String> acoustidLookupJsonWithUserKey({
    required String fingerprint,
    required int durationS,
    required String clientKey,
    required String userKey,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    acoustidCalls++;
    lastAcoustidFingerprint = fingerprint;
    lastAcoustidDuration = durationS;
    lastAcoustidClientKey = clientKey;
    lastAcoustidUserKey = userKey;
    return acoustidResult;
  }
}

({ProviderContainer container, FakeMicRecorder recorder, _MicTestBridge bridge})
_create({
  FakeMicRecorder? recorder,
  _MicTestBridge? bridge,
  FakeAcoustIdRecognizer? recognizer,
  int maxSeconds = 10,
}) {
  final rec = recorder ?? FakeMicRecorder();
  final b = bridge ?? _MicTestBridge();
  final r = recognizer ?? FakeAcoustIdRecognizer(result: _matchFixture);
  final container = ProviderContainer(
    overrides: [
      coreBridgeProvider.overrideWithValue(b),
      micRecorderProvider.overrideWithValue(rec),
      acoustidRecognizerProvider.overrideWithValue(r),
      micRecognizeMaxSecondsProvider.overrideWithValue(maxSeconds),
      secretStoreProvider.overrideWithValue(FakeSecretStore()),
    ],
  );
  return (container: container, recorder: rec, bridge: b);
}

Future<Harness> _createMicHarness(_MicTestBridge bridge) async {
  final base = await createHarness();
  return Harness(
    bridge: bridge,
    engine: base.engine,
    secrets: base.secrets,
    db: base.db,
    tempDir: base.tempDir,
    radio: base.radio,
    platform: base.platform,
  );
}

Future<ProviderContainer> _pumpCard(
  WidgetTester tester, {
  required List<Override> overrides,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.all(16),
            child: MicRecognizeCard(),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return ProviderScope.containerOf(
    tester.element(find.byType(MicRecognizeCard)),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MicRecognizeController', () {
    test(
      'permission denied sets Russian error and never starts recorder',
      () async {
        final recorder = FakeMicRecorder()..permissionGranted = false;
        final ctx = _create(recorder: recorder);
        addTearDown(ctx.container.dispose);
        final controller = ctx.container.read(
          micRecognizeControllerProvider.notifier,
        );

        await controller.start();

        final state = ctx.container.read(micRecognizeControllerProvider);
        expect(state.phase, MicRecognizePhase.error);
        expect(state.error, contains('Нет доступа к микрофону'));
        expect(recorder.startCalls, 0);
        expect(ctx.bridge.micFingerprintCalls, 0);
      },
    );

    test(
      'records, fingerprints PCM via bridge and sets matched result',
      () async {
        final recorder = FakeMicRecorder()..pcm = _pcmSine(seconds: 3);
        final ctx = _create(recorder: recorder);
        addTearDown(ctx.container.dispose);
        final controller = ctx.container.read(
          micRecognizeControllerProvider.notifier,
        );

        await controller.start();
        expect(
          ctx.container.read(micRecognizeControllerProvider).phase,
          MicRecognizePhase.recording,
        );
        expect(recorder.startCalls, 1);

        await controller.stopAndRecognize();

        final state = ctx.container.read(micRecognizeControllerProvider);
        expect(state.phase, MicRecognizePhase.matched);
        expect(state.error, isNull);
        expect(state.resultTitle, 'Around The World');
        expect(state.resultArtists, 'Daft Punk');
        expect(state.resultAlbum, 'Homework');
        expect(state.resultScoreText, '0.92');
        expect(recorder.stopCalls, 1);
        expect(ctx.bridge.micFingerprintCalls, 1);
        expect(ctx.bridge.lastSampleRate, 44100);
        expect(ctx.bridge.lastPcm, isNotNull);
        expect(ctx.bridge.lastPcm!.length, recorder.pcm.length);
      },
    );

    test('empty or too short PCM fails without calling the bridge', () async {
      final recorder = FakeMicRecorder()..pcm = Uint8List(200);
      final ctx = _create(recorder: recorder);
      addTearDown(ctx.container.dispose);
      final controller = ctx.container.read(
        micRecognizeControllerProvider.notifier,
      );

      await controller.start();
      await controller.stopAndRecognize();
      var state = ctx.container.read(micRecognizeControllerProvider);
      expect(state.phase, MicRecognizePhase.error);
      expect(state.error, contains('слишком короткая'));
      expect(ctx.bridge.micFingerprintCalls, 0);

      recorder.pcm = Uint8List(0);
      await controller.start();
      await controller.stopAndRecognize();
      state = ctx.container.read(micRecognizeControllerProvider);
      expect(state.phase, MicRecognizePhase.error);
      expect(state.error, contains('слишком короткая'));
      expect(ctx.bridge.micFingerprintCalls, 0);
    });

    test('bridge failure surfaces as Chromaprint error', () async {
      final recorder = FakeMicRecorder()..pcm = _pcmSine();
      final bridge = _MicTestBridge()
        ..micFingerprintError = Exception('ffi failed');
      final ctx = _create(recorder: recorder, bridge: bridge);
      addTearDown(ctx.container.dispose);
      final controller = ctx.container.read(
        micRecognizeControllerProvider.notifier,
      );

      await controller.start();
      await controller.stopAndRecognize();

      final state = ctx.container.read(micRecognizeControllerProvider);
      expect(state.phase, MicRecognizePhase.error);
      expect(state.error, contains('Chromaprint'));
      expect(state.error, contains('ffi failed'));
    });

    test('empty fingerprint from bridge yields error', () async {
      final recorder = FakeMicRecorder()..pcm = _pcmSine();
      final bridge = _MicTestBridge()
        ..micFingerprintResult = '{"fingerprint":"","duration_s":0}';
      final ctx = _create(recorder: recorder, bridge: bridge);
      addTearDown(ctx.container.dispose);
      final controller = ctx.container.read(
        micRecognizeControllerProvider.notifier,
      );

      await controller.start();
      await controller.stopAndRecognize();

      final state = ctx.container.read(micRecognizeControllerProvider);
      expect(state.phase, MicRecognizePhase.error);
      expect(state.error, contains('фингерпринт'));
    });

    test('no AcoustID match yields friendly error', () async {
      final recorder = FakeMicRecorder()..pcm = _pcmSine();
      final recognizer = FakeAcoustIdRecognizer(result: null);
      final ctx = _create(recorder: recorder, recognizer: recognizer);
      addTearDown(ctx.container.dispose);
      final controller = ctx.container.read(
        micRecognizeControllerProvider.notifier,
      );

      await controller.start();
      await controller.stopAndRecognize();

      final state = ctx.container.read(micRecognizeControllerProvider);
      expect(state.phase, MicRecognizePhase.error);
      expect(state.error, contains('совпадений не найдено'));
      expect(recognizer.fingerprints, ['AQADmic123']);
      expect(recognizer.durations, [3]);
    });

    test('recorder stop error surfaces as friendly message', () async {
      final recorder = FakeMicRecorder()
        ..pcm = _pcmSine()
        ..stopError = const MicRecorderException(
          'Не удалось остановить запись с микрофона: нет устройства',
        );
      final ctx = _create(recorder: recorder);
      addTearDown(ctx.container.dispose);
      final controller = ctx.container.read(
        micRecognizeControllerProvider.notifier,
      );

      await controller.start();
      await controller.stopAndRecognize();

      final state = ctx.container.read(micRecognizeControllerProvider);
      expect(state.phase, MicRecognizePhase.error);
      expect(state.error, contains('Не удалось остановить запись'));
      expect(ctx.bridge.micFingerprintCalls, 0);
    });

    test('shares AcoustID lookup with stored client and user keys', () async {
      final recorder = FakeMicRecorder()..pcm = _pcmSine(seconds: 3);
      final bridge = _MicTestBridge();
      final secrets = FakeSecretStore()
        ..values['acoustid.key'] = 'stored-client-key'
        ..values['acoustid.user_key'] = 'stored-user-key';
      final container = ProviderContainer(
        overrides: [
          coreBridgeProvider.overrideWithValue(bridge),
          micRecorderProvider.overrideWithValue(recorder),
          secretStoreProvider.overrideWithValue(secrets),
          vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(
        micRecognizeControllerProvider.notifier,
      );

      await controller.start();
      await controller.stopAndRecognize();

      final state = container.read(micRecognizeControllerProvider);
      expect(state.phase, MicRecognizePhase.matched);
      expect(state.resultTitle, 'Around The World');
      expect(bridge.micFingerprintCalls, 1);
      expect(bridge.acoustidCalls, 1);
      expect(bridge.lastAcoustidFingerprint, 'AQADmic123');
      expect(bridge.lastAcoustidDuration, 3);
      expect(bridge.lastAcoustidClientKey, 'stored-client-key');
      expect(bridge.lastAcoustidUserKey, 'stored-user-key');
    });

    test('falls back to the bundled AcoustID application key', () async {
      final recorder = FakeMicRecorder()..pcm = _pcmSine(seconds: 3);
      final bridge = _MicTestBridge();
      final container = ProviderContainer(
        overrides: [
          coreBridgeProvider.overrideWithValue(bridge),
          micRecorderProvider.overrideWithValue(recorder),
          secretStoreProvider.overrideWithValue(FakeSecretStore()),
          vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(
        micRecognizeControllerProvider.notifier,
      );

      await controller.start();
      await controller.stopAndRecognize();

      expect(
        container.read(micRecognizeControllerProvider).phase,
        MicRecognizePhase.matched,
      );
      expect(bridge.lastAcoustidClientKey, PublicKeys.acoustidApplicationKey);
      expect(bridge.lastAcoustidUserKey, '');
    });

    test('cancel resets state and stops the recorder', () async {
      final recorder = FakeMicRecorder()..pcm = _pcmSine();
      final ctx = _create(recorder: recorder);
      addTearDown(ctx.container.dispose);
      final controller = ctx.container.read(
        micRecognizeControllerProvider.notifier,
      );

      await controller.start();
      expect(
        ctx.container.read(micRecognizeControllerProvider).phase,
        MicRecognizePhase.recording,
      );
      await controller.cancel();

      final state = ctx.container.read(micRecognizeControllerProvider);
      expect(state.phase, MicRecognizePhase.idle);
      expect(state.elapsedMs, 0);
      expect(state.result, isNull);
      expect(state.error, isNull);
      expect(recorder.cancelCalls, 1);
      expect(ctx.bridge.micFingerprintCalls, 0);
    });

    test('provider disposal disposes the recorder', () async {
      final recorder = FakeMicRecorder()..pcm = _pcmSine();
      final ctx = _create(recorder: recorder);
      final controller = ctx.container.read(
        micRecognizeControllerProvider.notifier,
      );
      await controller.start();
      expect(
        ctx.container.read(micRecognizeControllerProvider).phase,
        MicRecognizePhase.recording,
      );

      ctx.container.dispose();

      expect(recorder.disposeCalls, 1);
    });

    test('playMatched searches the catalog and starts playback', () async {
      final bridge = _MicTestBridge();
      final harness = await _createMicHarness(bridge);
      addTearDown(harness.dispose);
      final recorder = FakeMicRecorder()..pcm = _pcmSine();
      final recognizer = FakeAcoustIdRecognizer(result: _matchFixture);
      final container = ProviderContainer(
        overrides: [
          ...harness.overrides(),
          micRecorderProvider.overrideWithValue(recorder),
          acoustidRecognizerProvider.overrideWithValue(recognizer),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(
        micRecognizeControllerProvider.notifier,
      );

      await controller.start();
      await controller.stopAndRecognize();
      expect(
        container.read(micRecognizeControllerProvider).phase,
        MicRecognizePhase.matched,
      );

      bridge.searchResults = [localTrack()];
      await controller.playMatched();

      expect(bridge.lastCatalogQuery, contains('Around The World'));
      expect(harness.engine.requests, isNotEmpty);
      expect(container.read(micRecognizeControllerProvider).playBusy, isFalse);
      expect(container.read(micRecognizeControllerProvider).error, isNull);
    });
  });

  group('RadioToolsController shared fingerprint lookup', () {
    test('recognizeRecording reuses AcoustID recognizer', () async {
      final bridge = _MicTestBridge()
        ..fpcalcResult = '{"fingerprint":"AQADfile","duration":215}';
      final harness = await _createMicHarness(bridge);
      addTearDown(harness.dispose);
      harness.secrets.secrets.values['acoustid.key'] = 'file-client-key';
      harness.secrets.secrets.values['acoustid.user_key'] = 'file-user-key';
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);
      final controller = container.read(radioToolsControllerProvider.notifier);
      await controller.refresh();

      final best = await controller.recognizeRecording(
        r'C:\recordings\radio.ts',
      );

      expect(best, isNotNull);
      expect(best?['title'], 'Around The World');
      final state = container.read(radioToolsControllerProvider);
      expect(state.error, isNull);
      expect(state.lastRecognized?['title'], 'Around The World');
      expect(state.lastRecognized?['artist_text'], 'Daft Punk');
      expect(state.lastRecognized?['path'], r'C:\recordings\radio.ts');
      expect(state.nowPlaying, isNotEmpty);
      expect(state.nowPlaying.first.source, 'acoustid');
      expect(bridge.lastAcoustidFingerprint, 'AQADfile');
      expect(bridge.lastAcoustidDuration, 215);
      expect(bridge.lastAcoustidClientKey, 'file-client-key');
      expect(bridge.lastAcoustidUserKey, 'file-user-key');
    });

    test('recognizeFingerprint reports empty AcoustID result', () async {
      final bridge = _MicTestBridge()..acoustidResult = '[]';
      final harness = await _createMicHarness(bridge);
      addTearDown(harness.dispose);
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);
      final controller = container.read(radioToolsControllerProvider.notifier);

      final best = await controller.recognizeFingerprint(
        fingerprint: 'AQAD',
        durationS: 10,
      );

      expect(best, isNull);
      final state = container.read(radioToolsControllerProvider);
      expect(state.error, contains('совпадений не найдено'));
      expect(state.busy, isFalse);
    });
  });

  group('MicRecognizeCard widget', () {
    testWidgets('renders controls and disables stop/cancel when idle', (
      tester,
    ) async {
      final recorder = FakeMicRecorder();
      final container = await _pumpCard(
        tester,
        overrides: [
          micRecorderProvider.overrideWithValue(recorder),
          coreBridgeProvider.overrideWithValue(_MicTestBridge()),
          acoustidRecognizerProvider.overrideWithValue(
            FakeAcoustIdRecognizer(),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(find.byKey(const ValueKey('mic-recognize-card')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('mic-recognize-status')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('mic-recognize-level')), findsOneWidget);
      expect(find.text('Записать 10 с'), findsOneWidget);
      final start = tester.widget<FilledButton>(
        find.byKey(const ValueKey('mic-recognize-start')),
      );
      expect(start.onPressed, isNotNull);
      final stop = tester.widget<FilledButton>(
        find.byKey(const ValueKey('mic-recognize-stop')),
      );
      expect(stop.onPressed, isNull);
      final cancel = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('mic-recognize-cancel')),
      );
      expect(cancel.onPressed, isNull);
      expect(find.byKey(const ValueKey('mic-recognize-result')), findsNothing);
      expect(find.byKey(const ValueKey('mic-recognize-error')), findsNothing);
    });

    testWidgets('shows permission error after start', (tester) async {
      final recorder = FakeMicRecorder()..permissionGranted = false;
      final container = await _pumpCard(
        tester,
        overrides: [
          micRecorderProvider.overrideWithValue(recorder),
          coreBridgeProvider.overrideWithValue(_MicTestBridge()),
          acoustidRecognizerProvider.overrideWithValue(
            FakeAcoustIdRecognizer(),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.tap(find.byKey(const ValueKey('mic-recognize-start')));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const ValueKey('mic-recognize-error')), findsOneWidget);
      final errorText = tester
          .widget<Text>(find.byKey(const ValueKey('mic-recognize-error')))
          .data;
      expect(errorText, contains('Нет доступа к микрофону'));
      expect(find.text('Ошибка распознавания'), findsOneWidget);
    });

    testWidgets('records, auto-stops at limit, shows result and plays match', (
      tester,
    ) async {
      final bridge = _MicTestBridge();
      final harness = (await tester.runAsync(() => _createMicHarness(bridge)))!;
      addTearDown(() async => tester.runAsync(harness.dispose));
      final recorder = FakeMicRecorder()..pcm = _pcmSine(seconds: 3);
      final recognizer = FakeAcoustIdRecognizer(result: _matchFixture);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...harness.overrides(),
            micRecorderProvider.overrideWithValue(recorder),
            acoustidRecognizerProvider.overrideWithValue(recognizer),
            micRecognizeMaxSecondsProvider.overrideWithValue(1),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(child: MicRecognizeCard()),
            ),
          ),
        ),
      );
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MicRecognizeCard)),
      );
      expect(find.text('Записать 1 с'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('mic-recognize-start')));
      await tester.pump();
      await tester.pump();
      expect(
        container.read(micRecognizeControllerProvider).phase,
        MicRecognizePhase.recording,
      );
      final stop = tester.widget<FilledButton>(
        find.byKey(const ValueKey('mic-recognize-stop')),
      );
      expect(stop.onPressed, isNotNull);

      await tester.pump(const Duration(milliseconds: 300));
      expect(container.read(micRecognizeControllerProvider).elapsedMs, 300);
      final status = tester
          .widget<Text>(find.byKey(const ValueKey('mic-recognize-status')))
          .data;
      expect(status, contains('0.3'));

      // Cross the 1 s limit to trigger automatic stop and recognition.
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      await tester.pump();

      expect(
        container.read(micRecognizeControllerProvider).phase,
        MicRecognizePhase.matched,
      );
      expect(recorder.stopCalls, 1);
      expect(bridge.micFingerprintCalls, 1);
      expect(recognizer.fingerprints, ['AQADmic123']);
      expect(
        find.byKey(const ValueKey('mic-recognize-result')),
        findsOneWidget,
      );
      final resultText = tester
          .widget<Text>(find.byKey(const ValueKey('mic-recognize-result')))
          .data!;
      expect(resultText, contains('Around The World'));
      expect(resultText, contains('Daft Punk'));
      expect(resultText, contains('Homework'));
      expect(resultText, contains('0.92'));

      bridge.searchResults = [localTrack()];
      await tester.ensureVisible(
        find.byKey(const ValueKey('mic-recognize-play')),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.byKey(const ValueKey('mic-recognize-play')));
      await tester.pump();
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump();

      expect(bridge.lastCatalogQuery, contains('Around The World'));
      expect(harness.engine.requests, isNotEmpty);
      expect(container.read(micRecognizeControllerProvider).playBusy, isFalse);
    });

    testWidgets(
      'leaving the screen during recording stops capture and skips AcoustID',
      (tester) async {
        final bridge = _MicTestBridge();
        final recorder = FakeMicRecorder()..pcm = _pcmSine(seconds: 3);
        final recognizer = FakeAcoustIdRecognizer(result: _matchFixture);
        final overrides = <Override>[
          micRecorderProvider.overrideWithValue(recorder),
          coreBridgeProvider.overrideWithValue(bridge),
          acoustidRecognizerProvider.overrideWithValue(recognizer),
          micRecognizeMaxSecondsProvider.overrideWithValue(1),
        ];
        final container = await _pumpCard(tester, overrides: overrides);
        addTearDown(container.dispose);
        expect(find.text('Записать 1 с'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('mic-recognize-start')));
        await tester.pump();
        await tester.pump();
        expect(
          container.read(micRecognizeControllerProvider).phase,
          MicRecognizePhase.recording,
        );
        expect(recorder.startCalls, 1);
        expect(recorder.cancelCalls, 0);

        // Leave the «Инструменты радио» screen: the card leaves the tree while the
        // app-scoped controller provider (not auto-disposed) stays alive.
        await tester.pumpWidget(
          ProviderScope(
            overrides: overrides,
            child: const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
          ),
        );
        await tester.pump();

        expect(find.byType(MicRecognizeCard), findsNothing);
        expect(recorder.cancelCalls, 1);
        expect(recorder.disposeCalls, 0);
        final stopped = container.read(micRecognizeControllerProvider);
        expect(stopped.phase, MicRecognizePhase.idle);
        expect(stopped.elapsedMs, 0);

        // Past the former 1 s auto-stop limit nothing keeps recording or recognizes.
        final amplitudeCalls = recorder.amplitudeCalls;
        await tester.pump(const Duration(milliseconds: 1500));
        await tester.pump();
        await tester.pump();

        expect(recorder.amplitudeCalls, amplitudeCalls);
        expect(recorder.stopCalls, 0);
        expect(recorder.cancelCalls, 1);
        expect(bridge.micFingerprintCalls, 0);
        expect(recognizer.fingerprints, isEmpty);
        expect(container.read(micRecognizeControllerProvider).elapsedMs, 0);

        // Returning to the screen reuses the same container and shows an idle card.
        final reentered = await _pumpCard(tester, overrides: overrides);
        expect(identical(reentered, container), isTrue);
        final status = tester
            .widget<Text>(find.byKey(const ValueKey('mic-recognize-status')))
            .data;
        expect(status, contains('Готово к записи'));
        final cancel = tester.widget<OutlinedButton>(
          find.byKey(const ValueKey('mic-recognize-cancel')),
        );
        expect(cancel.onPressed, isNull);
      },
    );

    testWidgets('radio tools page includes the microphone recognition card', (
      tester,
    ) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...h.overrides(),
            micRecorderProvider.overrideWithValue(FakeMicRecorder()),
          ],
          child: const MaterialApp(home: RadioToolsPage()),
        ),
      );
      await tester.pumpAndSettle();
      final scrollable = find
          .descendant(
            of: find.byKey(const PageStorageKey<String>('radio-tools-scroll')),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('mic-recognize-card')),
        300,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('mic-recognize-card')), findsOneWidget);
      expect(find.byKey(const ValueKey('mic-recognize-start')), findsOneWidget);
    });
  });
}
