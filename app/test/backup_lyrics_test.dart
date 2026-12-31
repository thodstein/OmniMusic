import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/features/backup/backup_controller.dart';
import 'package:omnimusic/features/player/lyrics_panel.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/fakes.dart';
import 'support/harness.dart';

List<int> _sqliteHeader = [...utf8.encode('SQLite format 3'), 0];

List<int> _fakeSqlite(String tag, {int extra = 64}) {
  final seed = tag.codeUnitAt(0);
  return [
    ..._sqliteHeader,
    ...List<int>.generate(extra, (i) => (seed + i * 7) % 256),
  ];
}

String _encrypt({required String password, required String plaintext}) =>
    'ENV1:${base64Encode(utf8.encode('$password\u0000$plaintext'))}';

String _decrypt({required String password, required String envelopeJson}) {
  if (!envelopeJson.startsWith('ENV1:')) {
    throw const FormatException('bad envelope');
  }
  final decoded = utf8.decode(
    base64Decode(envelopeJson.substring('ENV1:'.length)),
  );
  final prefix = '$password\u0000';
  if (!decoded.startsWith(prefix)) {
    throw const FormatException('bad password');
  }
  return decoded.substring(prefix.length);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'exportBackupJson writes settings, db and wal without password',
    () async {
      final dir = Directory.systemTemp.createTempSync(
        'omnimusic-backup-export-',
      );
      addTearDown(() => dir.deleteSync(recursive: true));

      final dbBytes = _fakeSqlite('M');
      final walBytes = _fakeSqlite('W', extra: 32);
      File(p.join(dir.path, kBackupDbFileName)).writeAsBytesSync(dbBytes);
      File(p.join(dir.path, '$kBackupDbFileName-wal'))
          .writeAsBytesSync(walBytes);

      final controller = BackupController(
        supportDir: dir,
        appVersion: '0.5.0',
        loadSettings: () async =>
            '{"themeMode":"amoled","accentPreset":"violet"}',
      );
      final text = await controller.exportBackupJson();
      expect(backupRequiresPassword(text), isFalse);

      final json = jsonDecode(text) as Map<String, dynamic>;
      expect(json['schema'], kBackupSchemaVersion);
      expect(json['encrypted'], isNull);
      expect(json['app_version'], '0.5.0');
      expect(DateTime.tryParse(json['created_at'] as String), isNotNull);
      expect((json['settings'] as Map)['themeMode'], 'amoled');
      expect((json['settings'] as Map)['accentPreset'], 'violet');
      expect(base64Decode(json['db_sqlite_b64'] as String), dbBytes);
      expect(base64Decode(json['db_wal_b64'] as String), walBytes);
      expect(json.containsKey('db_shm_b64'), isFalse);
    },
  );

  test(
    'exportBackupJson reads app.settings from the SQLite file when available',
    () async {
      final dir = Directory.systemTemp.createTempSync(
        'omnimusic-backup-settings-',
      );
      addTearDown(() => dir.deleteSync(recursive: true));

      final dbPath = p.join(dir.path, kBackupDbFileName);
      final db = sqlite.sqlite3.open(dbPath);
      db.execute(
        'CREATE TABLE settings(key TEXT PRIMARY KEY, value_json TEXT, updated_at_ms INTEGER)',
      );
      db.execute(
        'INSERT INTO settings(key, value_json, updated_at_ms) VALUES (?, ?, ?)',
        ['app.settings', '{"compactDensity":true}', 1],
      );
      db.close();

      final controller = BackupController(supportDir: dir);
      final json = jsonDecode(
        await controller.exportBackupJson(),
      ) as Map<String, dynamic>;
      expect((json['settings'] as Map)['compactDensity'], isTrue);
    },
  );

  test(
    'exportBackupJson with password wraps plain payload in an envelope',
    () async {
      final dir = Directory.systemTemp.createTempSync('omnimusic-backup-enc-');
      addTearDown(() => dir.deleteSync(recursive: true));
      File(p.join(dir.path, kBackupDbFileName))
          .writeAsBytesSync(_fakeSqlite('E'));

      final controller = BackupController(
        supportDir: dir,
        encrypt: _encrypt,
        decrypt: _decrypt,
      );
      final text = await controller.exportBackupJson(password: 'secret');
      expect(backupRequiresPassword(text), isTrue);
      final outer = jsonDecode(text) as Map<String, dynamic>;
      expect(outer['schema'], kBackupSchemaVersion);
      expect(outer['encrypted'], isTrue);
      expect(outer['payload'], isA<String>());
      expect(outer.containsKey('db_sqlite_b64'), isFalse);

      final inner = jsonDecode(
        _decrypt(password: 'secret', envelopeJson: outer['payload'] as String),
      ) as Map<String, dynamic>;
      expect(inner['schema'], kBackupSchemaVersion);
      expect(base64Decode(inner['db_sqlite_b64'] as String), _fakeSqlite('E'));
    },
  );

  test('importBackupJson stages files and restore marker', () async {
    final source = Directory.systemTemp.createTempSync('omnimusic-backup-src-');
    final target = Directory.systemTemp.createTempSync('omnimusic-backup-dst-');
    addTearDown(() {
      source.deleteSync(recursive: true);
      target.deleteSync(recursive: true);
    });

    final dbBytes = _fakeSqlite('A');
    final walBytes = _fakeSqlite('B', extra: 24);
    File(p.join(source.path, kBackupDbFileName)).writeAsBytesSync(dbBytes);
    File(p.join(source.path, '$kBackupDbFileName-wal'))
        .writeAsBytesSync(walBytes);

    final exported = await BackupController(
      supportDir: source,
      loadSettings: () async => '{"themeMode":"dark"}',
    ).exportBackupJson();

    final controller = BackupController(supportDir: target);
    await controller.importBackupJson(exported, supportDir: target);

    final pendingDir = Directory(p.join(target.path, kPendingRestoreDirName));
    expect(pendingDir.existsSync(), isTrue);
    expect(
      File(p.join(pendingDir.path, kBackupDbFileName)).readAsBytesSync(),
      dbBytes,
    );
    expect(
      File(p.join(pendingDir.path, '$kBackupDbFileName-wal')).readAsBytesSync(),
      walBytes,
    );
    expect(
      File(p.join(pendingDir.path, '$kBackupDbFileName-shm')).existsSync(),
      isFalse,
    );
    final marker = jsonDecode(
      File(p.join(pendingDir.path, kRestoreMarkerFileName)).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(marker['created_at'], isA<String>());
    expect(marker['app_version'], kBackupAppVersion);
    expect((marker['settings'] as Map)['themeMode'], 'dark');
  });

  test(
    'importBackupJson rejects wrong schema and non-sqlite payloads',
    () async {
      final dir = Directory.systemTemp.createTempSync('omnimusic-backup-bad-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final controller = BackupController(supportDir: dir);
      final dbBytes = _fakeSqlite('S');

      await expectLater(
        controller.importBackupJson(
          jsonEncode({'schema': 2, 'db_sqlite_b64': base64Encode(dbBytes)}),
        ),
        throwsA(isA<BackupFormatException>()),
      );
      await expectLater(
        controller.importBackupJson(
          jsonEncode({'db_sqlite_b64': base64Encode(dbBytes)}),
        ),
        throwsA(isA<BackupFormatException>()),
      );
      await expectLater(
        controller.importBackupJson(jsonEncode({'schema': 1})),
        throwsA(isA<BackupFormatException>()),
      );
      await expectLater(
        controller.importBackupJson(
          jsonEncode({
            'schema': 1,
            'db_sqlite_b64': base64Encode(utf8.encode('not a sqlite file')),
          }),
        ),
        throwsA(isA<BackupFormatException>()),
      );
      await expectLater(
        controller.importBackupJson(
          jsonEncode({'schema': 1, 'db_sqlite_b64': '@@@not-base64@@@'}),
        ),
        throwsA(isA<BackupFormatException>()),
      );
      await expectLater(
        controller.importBackupJson('not json at all'),
        throwsA(isA<BackupFormatException>()),
      );
      expect(
        Directory(p.join(dir.path, kPendingRestoreDirName)).existsSync(),
        isFalse,
      );
    },
  );

  test('importBackupJson handles encrypted backups and passwords', () async {
    final source = Directory.systemTemp.createTempSync(
      'omnimusic-backup-encsrc-',
    );
    final target = Directory.systemTemp.createTempSync(
      'omnimusic-backup-enctgt-',
    );
    addTearDown(() {
      source.deleteSync(recursive: true);
      target.deleteSync(recursive: true);
    });
    final dbBytes = _fakeSqlite('Z');
    File(p.join(source.path, kBackupDbFileName)).writeAsBytesSync(dbBytes);

    final exported = await BackupController(
      supportDir: source,
      encrypt: _encrypt,
      decrypt: _decrypt,
    ).exportBackupJson(password: 'p@ss');

    final importer = BackupController(supportDir: target, decrypt: _decrypt);
    await expectLater(
      importer.importBackupJson(exported, supportDir: target),
      throwsA(isA<BackupPasswordRequiredException>()),
    );
    await expectLater(
      importer.importBackupJson(
        exported,
        password: 'wrong',
        supportDir: target,
      ),
      throwsA(isA<BackupFormatException>()),
    );
    expect(
      Directory(p.join(target.path, kPendingRestoreDirName)).existsSync(),
      isFalse,
    );

    await importer.importBackupJson(
      exported,
      password: 'p@ss',
      supportDir: target,
    );
    final staged = File(
      p.join(target.path, kPendingRestoreDirName, kBackupDbFileName),
    );
    expect(staged.existsSync(), isTrue);
    expect(staged.readAsBytesSync(), dbBytes);
  });

  test(
    'applyPendingRestore backs up existing DB and swaps pending files',
    () async {
      final source = Directory.systemTemp.createTempSync(
        'omnimusic-restore-src-',
      );
      final dir = Directory.systemTemp.createTempSync('omnimusic-restore-dst-');
      addTearDown(() {
        source.deleteSync(recursive: true);
        dir.deleteSync(recursive: true);
      });

      final oldDb = _fakeSqlite('O');
      final oldWal = _fakeSqlite('P', extra: 16);
      final newDb = _fakeSqlite('N');
      final newWal = _fakeSqlite('Q', extra: 20);

      File(p.join(dir.path, kBackupDbFileName)).writeAsBytesSync(oldDb);
      File(p.join(dir.path, '$kBackupDbFileName-wal')).writeAsBytesSync(oldWal);

      File(p.join(source.path, kBackupDbFileName)).writeAsBytesSync(newDb);
      File(p.join(source.path, '$kBackupDbFileName-wal'))
          .writeAsBytesSync(newWal);
      final exported = await BackupController(supportDir: source)
          .exportBackupJson();

      await BackupController(supportDir: dir)
          .importBackupJson(exported, supportDir: dir);

      final backupPath = await applyPendingRestore(dir);
      expect(backupPath, isNotNull);
      expect(File(backupPath!).existsSync(), isTrue);
      expect(File(backupPath).readAsBytesSync(), oldDb);
      expect(File('$backupPath-wal').readAsBytesSync(), oldWal);
      expect(
        File(p.join(dir.path, kBackupDbFileName)).readAsBytesSync(),
        newDb,
      );
      expect(
        File(p.join(dir.path, '$kBackupDbFileName-wal')).readAsBytesSync(),
        newWal,
      );
      expect(
        Directory(p.join(dir.path, kPendingRestoreDirName)).existsSync(),
        isFalse,
      );

      // No pending restore left → second call is a no-op.
      expect(await applyPendingRestore(dir), isNull);
    },
  );

  test(
    'applyPendingRestore moves pending files when no current DB exists',
    () async {
      final source = Directory.systemTemp.createTempSync(
        'omnimusic-restore2-src-',
      );
      final dir = Directory.systemTemp.createTempSync(
        'omnimusic-restore2-dst-',
      );
      addTearDown(() {
        source.deleteSync(recursive: true);
        dir.deleteSync(recursive: true);
      });
      final newDb = _fakeSqlite('R');
      File(p.join(source.path, kBackupDbFileName)).writeAsBytesSync(newDb);
      final exported = await BackupController(supportDir: source)
          .exportBackupJson();

      await BackupController(supportDir: dir)
          .importBackupJson(exported, supportDir: dir);
      final backupPath = await applyPendingRestore(dir);
      expect(backupPath, isNull);
      expect(
        File(p.join(dir.path, kBackupDbFileName)).readAsBytesSync(),
        newDb,
      );
      expect(
        Directory(p.join(dir.path, kPendingRestoreDirName)).existsSync(),
        isFalse,
      );
      expect(await applyPendingRestore(dir), isNull);
    },
  );

  test('backupRequiresPassword is tolerant of malformed input', () {
    expect(backupRequiresPassword(''), isFalse);
    expect(backupRequiresPassword('nope'), isFalse);
    expect(backupRequiresPassword(jsonEncode({'schema': 1})), isFalse);
    expect(
      backupRequiresPassword(
        jsonEncode({'schema': 1, 'encrypted': true, 'payload': 'x'}),
      ),
      isTrue,
    );
  });

  testWidgets(
    'lyrics panel shows bilingual lines, seeks on tap and opens fullscreen',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      h.bridge.lyricsBundle = rust.LyricsBundle(
        lyrics: rust.LyricsPayload(
          provider: 'lrclib',
          plain: 'First line\nSecond line',
          synced: [
            rust.LyricsLine(timestampMs: BigInt.zero, text: 'First line'),
            rust.LyricsLine(
              timestampMs: BigInt.from(1500),
              text: 'Second line',
            ),
          ],
          language: 'en',
        ),
        translation: rust.LyricsPayload(
          provider: 'translate',
          plain: 'Первая строка\nВторая строка',
          synced: [
            rust.LyricsLine(timestampMs: BigInt.zero, text: 'Первая строка'),
            rust.LyricsLine(
              timestampMs: BigInt.from(1500),
              text: 'Вторая строка',
            ),
          ],
          language: 'ru',
        ),
        attempts: const ['lrclib'],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(),
          child: const MaterialApp(home: Scaffold(body: PlayerLyricsPanel())),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlayerLyricsPanel)),
      );
      await tester.runAsync(() async {
        await container
            .read(playerControllerProvider.notifier)
            .playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
        await container.read(playerControllerProvider.notifier).fetchLyrics();
      });
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('player-lyrics-panel')), findsOneWidget);
      expect(find.text('First line'), findsOneWidget);
      expect(find.text('Первая строка'), findsOneWidget);
      expect(find.text('Second line'), findsOneWidget);
      expect(find.text('Вторая строка'), findsOneWidget);

      await tester.tap(find.text('Second line'));
      await tester.pumpAndSettle();
      expect(h.engine.snapshot.position, const Duration(milliseconds: 1500));

      await tester.tap(find.byKey(const ValueKey('player-lyrics-fullscreen')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('player-lyrics-fullscreen-dialog')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('player-lyrics-fullscreen-close')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('player-lyrics-fullscreen-dialog')),
        findsNothing,
      );
    },
  );
}
