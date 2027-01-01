import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart' show TestWidgetsFlutterBinding;
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/radio/radio_catalog.dart';
import 'package:path/path.dart' as p;

import 'fakes.dart';

class Harness {
  Harness({
    required this.bridge,
    required this.engine,
    required this.secrets,
    required this.db,
    required this.tempDir,
    required this.radio,
    FakePlatformServices? platform,
  }) : platform = platform ?? FakePlatformServices();

  final FakeCoreBridge bridge;
  final FakeAudioEngine engine;
  final FakeVpnSecretStore secrets;
  final AppDatabase db;
  final Directory tempDir;
  final List<RadioStationEntry> radio;
  final FakePlatformServices platform;

  List<Override> overrides({DirectoryPicker? picker}) => [
    coreBridgeProvider.overrideWithValue(bridge),
    appDatabaseProvider.overrideWithValue(db),
    audioEngineProvider.overrideWithValue(engine),
    vpnSecretStoreProvider.overrideWithValue(secrets),
    crashLogDirProvider.overrideWithValue(tempDir.path),
    storageRootProvider.overrideWithValue(tempDir.path),
    secretStoreProvider.overrideWithValue(secrets.secrets),
    platformServicesProvider.overrideWithValue(platform),
    radioCatalogProvider.overrideWith((ref) async => radio),
    if (picker != null) directoryPickerProvider.overrideWithValue(picker),
  ];

  Future<void> dispose() async {
    await db.closeDatabase();
    await engine.dispose();
    await platform.dispose();
    if (_testLocalePinned) {
      TestWidgetsFlutterBinding.instance.platformDispatcher
          .clearLocalesTestValue();
      _testLocalePinned = false;
    }
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  }
}

bool _testLocalePinned = false;

Future<Harness> createHarness() async {
  // Widget tests run with an `en_US` platform locale by default. The app now ships ru/en
  // localizations, so pin the test platform to Russian to keep assertions on Russian source
  // strings deterministic; tests that exercise English switch the language setting explicitly.
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  binding.platformDispatcher.localesTestValue = const <Locale>[Locale('ru')];
  _testLocalePinned = true;
  final tempDir = Directory.systemTemp.createTempSync('omnimusic-widget-test-');
  final migrations = <String, String>{};
  for (final entity in Directory('../shared/db_migrations').listSync()) {
    if (entity is File && entity.path.endsWith('.sql')) {
      migrations[p.basename(entity.path)] = entity.readAsStringSync();
    }
  }
  final (db, _) = await AppDatabase.open(
    p.join(tempDir.path, 'omnimusic.sqlite'),
    parseMigrations(migrations),
    backupDir: p.join(tempDir.path, 'backups'),
  );
  final radioJson = File('../assets/radio_stations_fallback.json')
      .readAsStringSync();
  return Harness(
    bridge: FakeCoreBridge(),
    engine: FakeAudioEngine(),
    secrets: FakeVpnSecretStore(),
    db: db,
    tempDir: tempDir,
    radio: parseRadioCatalog(radioJson),
  );
}
