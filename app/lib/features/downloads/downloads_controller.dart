import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';

class DownloadsState {
  const DownloadsState({
    this.items = const [],
    this.storage,
    this.pruned = const [],
    this.compressedPath,
    this.audit,
    this.waveform,
    this.ringtoneBytes,
    this.busy = false,
    this.error,
    this.info,
  });

  final List<DbDownload> items;
  final rust.StorageReport? storage;
  final List<String> pruned;
  final String? compressedPath;
  final rust.LibraryAuditReport? audit;
  final Float32List? waveform;
  final BigInt? ringtoneBytes;
  final bool busy;
  final String? error;
  final String? info;

  DownloadsState copyWith({
    List<DbDownload>? items,
    rust.StorageReport? storage,
    List<String>? pruned,
    String? compressedPath,
    rust.LibraryAuditReport? audit,
    Float32List? waveform,
    BigInt? ringtoneBytes,
    bool? busy,
    String? error,
    String? info,
  }) => DownloadsState(
    items: items ?? this.items,
    storage: storage ?? this.storage,
    pruned: pruned ?? this.pruned,
    compressedPath: compressedPath ?? this.compressedPath,
    audit: audit ?? this.audit,
    waveform: waveform ?? this.waveform,
    ringtoneBytes: ringtoneBytes ?? this.ringtoneBytes,
    busy: busy ?? this.busy,
    error: error,
    info: info ?? this.info,
  );
}

class DownloadsController extends Notifier<DownloadsState> {
  late CoreBridge _bridge;

  @override
  DownloadsState build() {
    _bridge = ref.watch(coreBridgeProvider);
    return const DownloadsState();
  }

  String get _root => ref.read(storageRootProvider);

  String _downloadDir() {
    final dir = Directory('$_root${Platform.pathSeparator}downloads');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir.path;
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    return (
      proxyPort == null ? rust.VpnMode.directOnly : rust.VpnMode.auto,
      proxyPort,
    );
  }

  Future<void> refresh() async {
    try {
      final items = await ref.read(appDatabaseProvider).downloads();
      state = state.copyWith(items: items);
    } catch (error) {
      state = state.copyWith(error: 'Загрузки: $error');
    }
  }

  Future<rust.DownloadOutcome?> downloadTrack(
    rust.CanonicalTrack track, {
    String format = 'auto',
    String quality = 'lossless',
  }) async {
    final db = ref.read(appDatabaseProvider);
    final id = await db.insertDownload(
      trackId: track.id,
      title: track.title,
      artists: track.artists,
      sourceId: track.sourceHints.isEmpty ? null : track.sourceHints.keys.first,
      quality: quality,
      format: format,
    );
    await refresh();
    state = state.copyWith(busy: true, info: null);
    final (mode, proxyPort) = _route();
    try {
      final outcome = await _bridge.downloadTrack(
        request: rust.DownloadRequest(
          track: track,
          outputDirectory: _downloadDir(),
          format: format,
          embedCover: true,
          saveLrc: true,
          index: 0,
        ),
        mode: mode,
        socksPort: proxyPort,
      );
      await db.updateDownload(
        id,
        status: 'done',
        progressBytes: outcome.bytes.toInt(),
        totalBytes: outcome.bytes.toInt(),
        outputPath: outcome.outputPath,
      );
      await refresh();
      state = state.copyWith(
        busy: false,
        info: 'Скачано: ${outcome.outputPath} (${outcome.sourceId})',
      );
      return outcome;
    } catch (error) {
      await db.updateDownload(id, status: 'failed', error: '$error');
      await refresh();
      state = state.copyWith(busy: false, error: 'Загрузка: $error');
      return null;
    }
  }

  Future<void> removeDownload(String id) async {
    try {
      await ref.read(appDatabaseProvider).deleteDownload(id);
      await refresh();
    } catch (error) {
      state = state.copyWith(error: 'Удаление: $error');
    }
  }

  Future<void> scanStorage({int quotaMb = 4096}) async {
    state = state.copyWith(busy: true, info: null);
    try {
      final report = _bridge.storageScan(
        root: _root,
        quotaBytes: BigInt.from(quotaMb) * BigInt.from(1024 * 1024),
      );
      state = state.copyWith(storage: report, busy: false);
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Хранилище: $error');
    }
  }

  Future<void> pruneLru({int quotaMb = 4096}) async {
    state = state.copyWith(busy: true, info: null);
    try {
      final removed = _bridge.storagePruneLru(
        root: _root,
        quotaBytes: BigInt.from(quotaMb) * BigInt.from(1024 * 1024),
      );
      state = state.copyWith(
        pruned: removed,
        busy: false,
        info: removed.isEmpty
            ? 'Квота не превышена — удалять нечего'
            : 'Удалено файлов: ${removed.length}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'LRU-очистка: $error');
    }
  }

  Future<void> compressFlac(String sourcePath, String outputDir) async {
    state = state.copyWith(busy: true, info: null);
    try {
      final out = _bridge.storageCompressFlac(
        sourcePath: sourcePath.trim(),
        outputDir: outputDir.trim(),
      );
      state = state.copyWith(
        compressedPath: out,
        busy: false,
        info: 'FLAC → Opus: $out',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'FLAC→Opus: $error');
    }
  }

  Future<void> auditLibrary() async {
    state = state.copyWith(busy: true, info: null);
    try {
      final db = ref.read(appDatabaseProvider);
      final tracks = await db.recentTracks(limit: 100000);
      final report = _bridge.libraryAudit(tracks: tracks);
      state = state.copyWith(audit: report, busy: false);
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Аудит: $error');
    }
  }

  Future<void> ringtoneWaveform(String path, {int points = 256}) async {
    try {
      final waveform = _bridge.ringtoneWaveform(
        path: path.trim(),
        points: points,
      );
      state = state.copyWith(waveform: waveform, info: null);
    } catch (error) {
      state = state.copyWith(error: 'Waveform: $error');
    }
  }

  Future<void> ringtoneCut({
    required String sourcePath,
    required String outputPath,
    required int startMs,
    required int endMs,
    required int fadeInMs,
    required int fadeOutMs,
  }) async {
    try {
      final bytes = _bridge.ringtoneCutWav(
        sourcePath: sourcePath.trim(),
        outputPath: outputPath.trim(),
        startMs: BigInt.from(startMs),
        endMs: BigInt.from(endMs),
        fadeInMs: BigInt.from(fadeInMs),
        fadeOutMs: BigInt.from(fadeOutMs),
      );
      state = state.copyWith(
        ringtoneBytes: bytes,
        info: 'Рингтон сохранён: $outputPath ($bytes байт)',
      );
    } catch (error) {
      state = state.copyWith(error: 'Рингтон: $error');
    }
  }
}

final downloadsControllerProvider =
    NotifierProvider<DownloadsController, DownloadsState>(
      DownloadsController.new,
    );

String formatBytes(BigInt bytes) {
  final value = bytes.toDouble();
  const units = ['Б', 'КиБ', 'МиБ', 'ГиБ'];
  var index = 0;
  var current = value;
  while (current >= 1024 && index < units.length - 1) {
    current /= 1024;
    index++;
  }
  return '${current.toStringAsFixed(index == 0 ? 0 : 1)} ${units[index]}';
}
