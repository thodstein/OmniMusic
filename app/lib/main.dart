import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'audio/audio_engine.dart';
import 'core/app_intents.dart';
import 'core/core_bridge.dart';
import 'core/crash_guard.dart';
import 'core/database/app_database.dart';
import 'core/providers.dart';
import 'core/theme.dart';
import 'features/backup/backup_controller.dart';
import 'src/rust/frb_generated.dart';

Future<void> main(List<String> args) async {
  await runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      await _bootstrap(args);
    } catch (error, stack) {
      CrashGuard.recordZoneError(error, stack);
      runApp(StartupErrorApp(error: error.toString()));
    }
  }, CrashGuard.recordZoneError);
}

Future<void> _bootstrap(List<String> args) async {
  final supportDir = await getApplicationSupportDirectory();
  final crashDir = Directory(p.join(supportDir.path, 'crashes'));
  await CrashGuard.install(crashDir.path);
  debugPrint('OmniMusic: support dir ${supportDir.path}');

  await RustLib.init();
  final bridge = NativeCoreBridge();
  try {
    await bridge.initCrashGuard(crashDir.path);
  } catch (error) {
    debugPrint('OmniMusic: Rust crash guard init failed: $error');
  }

  try {
    final restoredBackup = await applyPendingRestore(supportDir);
    if (restoredBackup != null) {
      debugPrint(
        'OmniMusic: pending backup applied, previous DB moved to $restoredBackup',
      );
    }
  } catch (error) {
    debugPrint('OmniMusic: pending backup restore failed: $error');
  }

  final migrations = await loadBundledMigrations();
  debugPrint('OmniMusic: migrations loaded (${migrations.length})');
  final (database, report) = await AppDatabase.open(
    p.join(supportDir.path, 'omnimusic.sqlite'),
    migrations,
    backupDir: p.join(supportDir.path, 'backups'),
  );
  debugPrint(
    'OmniMusic: DB schema v${report.fromVersion} -> v${report.toVersion}'
    '${report.applied.isEmpty ? '' : ' (${report.applied.join(', ')})'}',
  );

  MediaKit.ensureInitialized();
  final engine = MediaKitAudioEngine();
  await engine.initialize();
  debugPrint('OmniMusic: audio engine initialized');

  runApp(
    ProviderScope(
      overrides: [
        coreBridgeProvider.overrideWithValue(bridge),
        appDatabaseProvider.overrideWithValue(database),
        audioEngineProvider.overrideWithValue(engine),
        crashLogDirProvider.overrideWithValue(crashDir.path),
        storageRootProvider.overrideWithValue(supportDir.path),
        startupArgsProvider.overrideWithValue(args),
      ],
      child: const OmniMusicApp(),
    ),
  );
}

class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({super.key, required this.error});

  final String error;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: OmniTheme.dark(),
      home: Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    color: Colors.redAccent,
                    size: 48,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'OmniMusic не смог запуститься',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(error, textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  Text(
                    'Отчёт об ошибке сохранён в локальном краш-логе (папка поддержки приложения / crashes).',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.6),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
