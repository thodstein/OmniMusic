// Full app backup and restore for OmniMusic.
//
// The backup file is a JSON envelope that carries the SQLite database (main file plus WAL/SHM
// sidecars when present) encoded as base64, the `app.settings` value and metadata. When a password
// is supplied, the inner JSON is encrypted by the Rust `backupEncrypt` envelope (Argon2id +
// AES-GCM). Secrets stored in flutter_secure_storage are never included.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// Backup envelope schema version.
const int kBackupSchemaVersion = 1;

/// Default app version written into the backup metadata.
const String kBackupAppVersion = '0.8.0';

/// Database file name inside the application support directory.
const String kBackupDbFileName = 'omnimusic.sqlite';

/// Staging directory created by [BackupController.importBackupJson] and consumed at startup.
const String kPendingRestoreDirName = 'pending-restore';

/// Marker file with backup metadata inside the pending-restore directory.
const String kRestoreMarkerFileName = 'restore.json';

const List<int> _sqliteMagic = [
  83,
  81,
  76,
  105,
  116,
  101,
  32,
  102,
  111,
  114,
  109,
  97,
  116,
  32,
  51,
  0,
];

typedef BackupEncrypt = String Function({
  required String password,
  required String plaintext,
});
typedef BackupDecrypt = String Function({
  required String password,
  required String envelopeJson,
});

/// Raised when a backup file cannot be parsed, validated or decrypted.
class BackupFormatException implements Exception {
  const BackupFormatException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Raised when the backup file is encrypted but no password was supplied.
class BackupPasswordRequiredException extends BackupFormatException {
  const BackupPasswordRequiredException()
    : super('Резервная копия зашифрована — введите пароль');
}

/// Reads, validates and stages OmniMusic backup files.
class BackupController {
  BackupController({
    required this.supportDir,
    this.appVersion = kBackupAppVersion,
    this.encrypt,
    this.decrypt,
    this.loadSettings,
    this.checkpointWal,
  });

  /// Directory that contains `omnimusic.sqlite` (the app support directory).
  final Directory supportDir;

  /// App version recorded in the backup metadata.
  final String appVersion;

  /// Optional AES-GCM envelope encryptor (Rust `backupEncrypt`).
  final BackupEncrypt? encrypt;

  /// Optional AES-GCM envelope decryptor (Rust `backupDecrypt`).
  final BackupDecrypt? decrypt;

  /// Optional loader for the `app.settings` value. When omitted, the DB file is queried directly.
  final Future<String?> Function()? loadSettings;

  /// Optional best-effort WAL checkpoint (`PRAGMA wal_checkpoint(TRUNCATE)`) before reading files.
  final Future<void> Function()? checkpointWal;

  /// Exports the database and settings as a JSON string.
  ///
  /// With a non-empty [password] the result is `{schema, encrypted: true, payload}` where payload
  /// is the encrypted envelope of the inner JSON document.
  Future<String> exportBackupJson({String? password}) async {
    final dbFile = File(p.join(supportDir.path, kBackupDbFileName));
    if (!await dbFile.exists()) {
      throw const BackupFormatException('База данных OmniMusic ещё не создана');
    }
    if (checkpointWal != null) {
      try {
        await checkpointWal!();
      } catch (_) {
        // A failed checkpoint is non-fatal: the WAL sidecar is exported alongside the main file.
      }
    }
    final mainBytes = await dbFile.readAsBytes();
    _validateSqliteHeader(mainBytes);

    final settingsRaw = await _readSettings(dbFile);
    final plain = <String, Object?>{
      'schema': kBackupSchemaVersion,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'app_version': appVersion,
      if (settingsRaw != null) 'settings': _decodeSettings(settingsRaw),
      'db_sqlite_b64': base64Encode(mainBytes),
    };

    final walFile = File('${dbFile.path}-wal');
    if (await walFile.exists()) {
      plain['db_wal_b64'] = base64Encode(await walFile.readAsBytes());
    }
    final shmFile = File('${dbFile.path}-shm');
    if (await shmFile.exists()) {
      plain['db_shm_b64'] = base64Encode(await shmFile.readAsBytes());
    }

    final plainJson = jsonEncode(plain);
    if (password == null || password.isEmpty) return plainJson;
    final encryptFn = encrypt;
    if (encryptFn == null) {
      throw const BackupFormatException(
        'Шифрование резервной копии недоступно',
      );
    }
    final payload = encryptFn(password: password, plaintext: plainJson);
    return jsonEncode(<String, Object?>{
      'schema': kBackupSchemaVersion,
      'encrypted': true,
      'payload': payload,
    });
  }

  /// Validates [text] and writes the database files and metadata into a pending-restore staging
  /// directory. The restore is applied on the next app start by [applyPendingRestore].
  Future<void> importBackupJson(
    String text, {
    String? password,
    Directory? supportDir,
  }) async {
    final targetDir = supportDir ?? this.supportDir;
    final root = _parseObject(text, 'резервная копия');
    _validateSchema(root, 'резервная копия');

    var payloadMap = root;
    if (root['encrypted'] == true) {
      if (password == null || password.isEmpty) {
        throw const BackupPasswordRequiredException();
      }
      final payload = root['payload'];
      if (payload is! String || payload.isEmpty) {
        throw const BackupFormatException(
          'Повреждён зашифрованный файл резервной копии',
        );
      }
      final decryptFn = decrypt;
      if (decryptFn == null) {
        throw const BackupFormatException(
          'Расшифровка резервной копии недоступна',
        );
      }
      final String plainJson;
      try {
        plainJson = decryptFn(password: password, envelopeJson: payload);
      } catch (_) {
        throw const BackupFormatException(
          'Не удалось расшифровать резервную копию: неверный пароль или повреждённый файл',
        );
      }
      payloadMap = _parseObject(plainJson, 'зашифрованная резервная копия');
      _validateSchema(payloadMap, 'зашифрованная резервная копия');
    }

    final mainB64 = payloadMap['db_sqlite_b64'];
    if (mainB64 is! String || mainB64.isEmpty) {
      throw const BackupFormatException('В резервной копии нет базы данных');
    }
    final mainBytes = _decodeSidecar(mainB64, 'база данных');
    _validateSqliteHeader(mainBytes);

    final walRaw = payloadMap['db_wal_b64'];
    final walBytes = walRaw is String && walRaw.isNotEmpty
        ? _decodeSidecar(walRaw, 'WAL-журнал')
        : null;
    final shmRaw = payloadMap['db_shm_b64'];
    final shmBytes = shmRaw is String && shmRaw.isNotEmpty
        ? _decodeSidecar(shmRaw, 'SHM-файл')
        : null;

    final createdAt = payloadMap['created_at'];
    final restoreJson = jsonEncode(<String, Object?>{
      'created_at': createdAt is String
          ? createdAt
          : DateTime.now().toUtc().toIso8601String(),
      'app_version': payloadMap['app_version'],
      if (payloadMap.containsKey('settings'))
        'settings': payloadMap['settings'],
    });

    await targetDir.create(recursive: true);
    final pendingDir = Directory(
      p.join(targetDir.path, kPendingRestoreDirName),
    );
    final stamp = DateTime.now()
        .toUtc()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    final stagingDir = Directory(
      p.join(targetDir.path, '.pending-restore-$stamp'),
    );
    if (await stagingDir.exists()) {
      await stagingDir.delete(recursive: true);
    }
    await stagingDir.create(recursive: true);
    try {
      await File(p.join(stagingDir.path, kBackupDbFileName))
          .writeAsBytes(mainBytes, flush: true);
      if (walBytes != null) {
        await File(p.join(stagingDir.path, '$kBackupDbFileName-wal'))
            .writeAsBytes(walBytes, flush: true);
      }
      if (shmBytes != null) {
        await File(p.join(stagingDir.path, '$kBackupDbFileName-shm'))
            .writeAsBytes(shmBytes, flush: true);
      }
      await File(p.join(stagingDir.path, kRestoreMarkerFileName))
          .writeAsString(restoreJson, flush: true);

      if (await pendingDir.exists()) {
        await pendingDir.delete(recursive: true);
      }
      await stagingDir.rename(pendingDir.path);
    } catch (_) {
      if (await stagingDir.exists()) {
        try {
          await stagingDir.delete(recursive: true);
        } catch (_) {
          // Staging cleanup is best effort.
        }
      }
      rethrow;
    }
  }

  Future<String?> _readSettings(File dbFile) async {
    final loader = loadSettings;
    if (loader != null) {
      try {
        return await loader();
      } catch (_) {
        return null;
      }
    }
    sqlite.Database? db;
    try {
      db = sqlite.sqlite3.open(dbFile.path, mode: sqlite.OpenMode.readOnly);
      final rows = db.select(
        "SELECT value_json FROM settings WHERE key = 'app.settings' LIMIT 1",
      );
      if (rows.isEmpty) return null;
      final value = rows.first['value_json'];
      return value is String ? value : null;
    } catch (_) {
      // Settings extraction is best effort; the DB itself is still a valid backup.
      return null;
    } finally {
      db?.close();
    }
  }
}

/// Returns true when [text] is a JSON backup envelope that requires a password.
bool backupRequiresPassword(String text) {
  try {
    final decoded = jsonDecode(text.trim());
    return decoded is Map && decoded['encrypted'] == true;
  } catch (_) {
    return false;
  }
}

/// Applies a staged restore (from [BackupController.importBackupJson]) next to [supportDir].
///
/// The current database (and WAL/SHM sidecars) are moved to
/// `backups/pre-restore-<timestamp>.sqlite*`, then the pending files take their place. Returns the
/// path of the saved pre-restore backup, or null when there is nothing pending.
Future<String?> applyPendingRestore(Directory supportDir) async {
  final pendingDir = Directory(p.join(supportDir.path, kPendingRestoreDirName));
  if (!await pendingDir.exists()) return null;
  final pendingDb = File(p.join(pendingDir.path, kBackupDbFileName));
  if (!await pendingDb.exists()) {
    await pendingDir.delete(recursive: true);
    return null;
  }

  await supportDir.create(recursive: true);
  final dbPath = p.join(supportDir.path, kBackupDbFileName);
  final dbFile = File(dbPath);

  String? backupPath;
  if (await dbFile.exists()) {
    final backupDir = Directory(p.join(supportDir.path, 'backups'));
    await backupDir.create(recursive: true);
    final stamp = DateTime.now()
        .toUtc()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    var candidate = File(p.join(backupDir.path, 'pre-restore-$stamp.sqlite'));
    var suffix = 1;
    while (await candidate.exists()) {
      candidate = File(
        p.join(backupDir.path, 'pre-restore-$stamp-${suffix++}.sqlite'),
      );
    }
    await dbFile.rename(candidate.path);
    backupPath = candidate.path;
    for (final sideSuffix in const ['-wal', '-shm']) {
      final side = File('$dbPath$sideSuffix');
      if (await side.exists()) {
        await side.rename('${candidate.path}$sideSuffix');
      }
    }
  } else {
    for (final sideSuffix in const ['-wal', '-shm']) {
      final side = File('$dbPath$sideSuffix');
      if (await side.exists()) await side.delete();
    }
  }

  await pendingDb.rename(dbPath);
  for (final sideSuffix in const ['-wal', '-shm']) {
    final pendingSide = File(
      p.join(pendingDir.path, '$kBackupDbFileName$sideSuffix'),
    );
    final target = File('$dbPath$sideSuffix');
    if (await pendingSide.exists()) {
      if (await target.exists()) await target.delete();
      await pendingSide.rename(target.path);
    } else if (await target.exists()) {
      await target.delete();
    }
  }
  try {
    await pendingDir.delete(recursive: true);
  } catch (_) {
    // Staged files are already moved; a lingering marker directory is harmless.
  }
  return backupPath;
}

Map<String, dynamic> _parseObject(String text, String label) {
  dynamic decoded;
  try {
    decoded = jsonDecode(text.trim());
  } catch (_) {
    throw BackupFormatException('Файл ($label) не является корректным JSON');
  }
  if (decoded is! Map) {
    throw BackupFormatException('Файл ($label) имеет неверный формат');
  }
  return Map<String, dynamic>.from(decoded);
}

void _validateSchema(Map<String, dynamic> map, String label) {
  final schema = map['schema'];
  if (schema is! int || schema != kBackupSchemaVersion) {
    throw BackupFormatException(
      'Неподдерживаемая версия резервной копии ($label)',
    );
  }
}

List<int> _decodeSidecar(String value, String label) {
  try {
    return base64Decode(value);
  } catch (_) {
    throw BackupFormatException('Повреждённые данные: $label');
  }
}

void _validateSqliteHeader(List<int> bytes) {
  if (bytes.length < _sqliteMagic.length) {
    throw const BackupFormatException(
      'Файл базы данных в резервной копии повреждён',
    );
  }
  for (var i = 0; i < _sqliteMagic.length; i++) {
    if (bytes[i] != _sqliteMagic[i]) {
      throw const BackupFormatException(
        'Файл базы данных в резервной копии повреждён',
      );
    }
  }
}

Object? _decodeSettings(String raw) {
  try {
    return jsonDecode(raw);
  } catch (_) {
    return raw;
  }
}
