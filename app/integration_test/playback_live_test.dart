// Real end-to-end playback / wave probe on a desktop/Android device.
//
// Run from app/: `flutter test integration_test/playback_live_test.dart -d windows`
// Uses the REAL Rust core (unified catalog search + cascade resolve + preview fallback), the
// REAL media_kit/mpv engine and a temporary SQLite database. Requires working network access
// from this machine; YouTube itself may be blocked (RF) — the preview fallback must still play.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:omnimusic/audio/audio_engine.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/radio/radio_catalog.dart';
import 'package:omnimusic/features/wave/wave_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:omnimusic/src/rust/frb_generated.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../test/support/fakes.dart';

class _NoopPlatform extends PlatformServices {}

Future<String> _waitForPlaying(
  AudioEngine engine, {
  Duration timeout = const Duration(seconds: 45),
}) async {
  final deadline = DateTime.now().add(timeout);
  var last = engine.snapshot;
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 250));
    last = engine.snapshot;
    if (last.error != null && last.error!.trim().isNotEmpty) {
      throw StateError('engine error: ${last.error}');
    }
    if (last.playing && last.position > const Duration(seconds: 2)) {
      return 'playing position=${last.position.inMilliseconds}ms '
          'duration=${last.duration.inMilliseconds}ms '
          'format=${last.detectedFormat} rate=${last.detectedSampleRateHz}';
    }
  }
  throw StateError(
    'timeout waiting for playback: playing=${last.playing} '
    'position=${last.position.inMilliseconds}ms error=${last.error} '
    'buffering=${last.buffering}',
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('real catalog / wave / radio / YTM playback advances audio', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await RustLib.init();
      MediaKit.ensureInitialized();
      final bridge = NativeCoreBridge();
      final support = await getApplicationSupportDirectory();
      final tempDir = Directory(
        p.join(support.path, 'e2e-${DateTime.now().millisecondsSinceEpoch}'),
      );
      tempDir.createSync(recursive: true);
      final (db, _) = await AppDatabase.open(
        p.join(tempDir.path, 'omnimusic.sqlite'),
        await loadBundledMigrations(),
        backupDir: p.join(tempDir.path, 'backups'),
      );
      final engine = MediaKitAudioEngine();
      await engine.initialize();
      final radioJson = File('assets/radio_stations_fallback.json')
          .readAsStringSync();
      final radio = parseRadioCatalog(radioJson);
      final container = ProviderContainer(
        overrides: [
          coreBridgeProvider.overrideWithValue(bridge),
          appDatabaseProvider.overrideWithValue(db),
          audioEngineProvider.overrideWithValue(engine),
          vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
          crashLogDirProvider.overrideWithValue(tempDir.path),
          storageRootProvider.overrideWithValue(tempDir.path),
          secretStoreProvider.overrideWithValue(FakeSecretStore()),
          platformServicesProvider.overrideWithValue(_NoopPlatform()),
          radioCatalogProvider.overrideWith((ref) async => radio),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await engine.dispose();
        await db.closeDatabase();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      // 1. Unified search -> cascade resolve -> real mpv playback. Must work even when
      // YouTube is blocked: full track via YTM when reachable, preview otherwise.
      final catalog = await bridge.catalogSearch(
        query: 'Daft Punk Instant Crush',
        limit: 10,
        mode: rust.VpnMode.directOnly,
        socksPort: null,
        includeYtm: true,
      );
      expect(
        catalog.tracks,
        isNotEmpty,
        reason: 'unified catalog search must return tracks',
      );
      final track = catalog.tracks.firstWhere(
        (t) =>
            t.sourceHints.containsKey('deezer') ||
            t.sourceHints.containsKey('itunes'),
        orElse: () => catalog.tracks.first,
      );
      final player = container.read(playerControllerProvider.notifier);
      await player.playItem(
        PlayerQueueItem.fromCatalogTrack(track, context: 'search'),
      );
      final catalogStatus = await _waitForPlaying(engine);
      final resolvedSource = container
          .read(playerControllerProvider)
          .resolvedSourceId;
      expect(resolvedSource, isNotNull);
      // ignore: avoid_print
      print(
        'E2E CATALOG PLAYBACK OK: source=$resolvedSource '
        'track="${track.title}" $catalogStatus',
      );

      // 2. Radio: first curated station stream must play directly.
      final station = radio.first;
      await player.playItem(
        PlayerQueueItem.fromRadio(
          id: station.id,
          name: station.name,
          streamUrl: station.streamUrl,
          countryCode: station.countryCode,
          codec: station.codec,
          bitrateKbps: station.bitrateKbps,
        ),
      );
      final radioStatus = await _waitForPlaying(engine);
      // ignore: avoid_print
      print('E2E RADIO PLAYBACK OK: ${station.name} $radioStatus');

      // 3. My Wave: seed real catalog tracks, persist config, generate and play the wave.
      final wave = container.read(waveControllerProvider.notifier);
      await wave.refresh();
      wave.updateConfig(
        const rust.WaveConfig(
          mood: rust.WaveMood.energetic,
          discoveryRatio: 0.5,
          vocalMode: rust.VocalMode.any,
          excludeArtists: [],
          historyWindowHours: 24,
        ),
      );
      // Config must be persisted in the settings table.
      String? stored;
      for (var i = 0; i < 15; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        stored = await db.getSetting(AppSettingsController.settingsKey);
        if (stored != null && stored.contains('"waveMood":"energetic"')) break;
      }
      expect(
        stored,
        contains('"waveMood":"energetic"'),
        reason: 'wave config must be persisted in app settings',
      );
      expect(stored, contains('"waveDiscoveryRatio":0.5'));
      await wave.generate();
      final waveState = container.read(waveControllerProvider);
      expect(
        waveState.error,
        isNull,
        reason: 'wave must not error: ${waveState.error}',
      );
      expect(waveState.plan, isNotNull, reason: 'wave must produce a plan');
      expect(
        waveState.plan!.tracks,
        isNotEmpty,
        reason: 'wave plan must not be empty (local+online expansion)',
      );
      // ignore: avoid_print
      print(
        'E2E WAVE PLAN OK: tracks=${waveState.plan!.tracks.length} '
        'candidates=${waveState.candidates.length} reason=${waveState.plan!.reason}',
      );
      await wave.startWave();
      final waveStatus = await _waitForPlaying(engine);
      // ignore: avoid_print
      print('E2E WAVE PLAYBACK OK: $waveStatus');

      // 4. Direct YTM (only works when the network/region allows YouTube or a VPN is on).
      try {
        final tracks = await bridge.ytmSearch(
          query: 'Daft Punk Around The World',
          limit: 5,
          mode: rust.VpnMode.directOnly,
          socksPort: null,
        );
        expect(tracks, isNotEmpty);
        await player.playItem(PlayerQueueItem.fromYoutubeTrack(tracks.first));
        final ytmStatus = await _waitForPlaying(
          engine,
          timeout: const Duration(seconds: 30),
        );
        // ignore: avoid_print
        print('E2E YTM DIRECT PLAYBACK OK: $ytmStatus');
      } catch (error) {
        // Expected in RF networks without a VPN node; the catalog preview path above is the
        // offline fallback and has already been verified.
        // ignore: avoid_print
        print('E2E YTM DIRECT BLOCKED (expected without VPN): $error');
      }
    });
  }, timeout: const Timeout(Duration(minutes: 5)));
}
