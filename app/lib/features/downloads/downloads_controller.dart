import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';

const Object _unsetQueueError = Object();

const String _downloadsPausedKey = 'downloads.paused';
const String _downloadsConcurrencyKey = 'downloads.concurrency';

/// Exact error message the Rust downloader returns when its cancel flag was observed mid-copy.
const String downloadCancelledError = 'download cancelled';

class DownloadsState {
  const DownloadsState({
    this.items = const [],
    this.queue = const [],
    this.activeIds = const {},
    this.paused = false,
    this.concurrency = 2,
    this.queueBusy = false,
    this.lastQueueError,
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
  final List<DbDownload> queue;
  final Set<String> activeIds;
  final bool paused;
  final int concurrency;
  final bool queueBusy;
  final String? lastQueueError;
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
    List<DbDownload>? queue,
    Set<String>? activeIds,
    bool? paused,
    int? concurrency,
    bool? queueBusy,
    Object? lastQueueError = _unsetQueueError,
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
    queue: queue ?? this.queue,
    activeIds: activeIds ?? this.activeIds,
    paused: paused ?? this.paused,
    concurrency: concurrency ?? this.concurrency,
    queueBusy: queueBusy ?? this.queueBusy,
    lastQueueError: identical(lastQueueError, _unsetQueueError)
        ? this.lastQueueError
        : lastQueueError as String?,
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

  /// Auto-resumes persisted `pending` rows after the controller initialises unless the queue was
  /// left paused (`downloads.paused`).
  bool autoResume = true;

  Future<void>? _initFuture;
  bool _pumping = false;
  final Set<String> _running = {};
  final Set<String> _claimed = {};
  final Set<String> _cancelledIds = {};
  final Set<String> _pauseRequested = {};

  /// Active cancellation key per download row (or legacy single-download id). Keys are explicit
  /// and unique per attempt: the core registry is keyed by them, never by track id, so a queue
  /// download and a Smart Pre-cache download of the same track cannot cancel each other.
  final Map<String, String> _cancelKeys = {};
  static int _cancelKeySequence = 0;

  @override
  DownloadsState build() {
    _bridge = ref.watch(coreBridgeProvider);
    _initFuture = null;
    _pumping = false;
    _running.clear();
    _claimed.clear();
    _cancelledIds.clear();
    _pauseRequested.clear();
    _cancelKeys.clear();
    unawaited(_ensureInitialized());
    return const DownloadsState();
  }

  /// True only for the exact cancellation error produced by the Rust downloader. Unrelated
  /// errors that merely mention "cancel" (for example a peer aborting a request) are not
  /// cancellations; those rely on the controller's own [_cancelledIds]/[_pauseRequested] flags.
  bool _isCancelledError(Object error) {
    return error.toString().toLowerCase().contains(downloadCancelledError);
  }

  /// Fresh cancellation key for one download attempt of [rowId] (re-queueing after pause/resume
  /// or retry always produces a new key).
  String _nextCancelKey(String scope, String rowId) =>
      '$scope:$rowId:${_cancelKeySequence++}';

  /// Signals the Rust core to abort the in-flight download registered under [rowId]'s active
  /// cancellation key so the streaming copy loop stops between chunks and removes its partial
  /// `.part` file.
  void _requestDownloadCancel(String rowId) {
    final key = _cancelKeys[rowId];
    if (key == null) return;
    try {
      _bridge.downloadCancel(cancelKey: key);
    } catch (error) {
      debugPrint('OmniMusic: download cancel request failed: $error');
    }
  }

  String get _root => ref.read(storageRootProvider);

  String _downloadDir() {
    final dir = Directory('$_root${Platform.pathSeparator}downloads');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir.path;
  }

  /// Folder where queued and single-track downloads are stored.
  String get downloadDirectory => _downloadDir();

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    final mode = proxyPort == null ? rust.VpnMode.directOnly : vpn.mode;
    return (mode, proxyPort);
  }

  Future<void> _ensureInitialized() => _initFuture ??= _initialize();

  Future<void> _initialize() async {
    try {
      final db = ref.read(appDatabaseProvider);
      final pausedRaw = await db.getSetting(_downloadsPausedKey);
      final concurrencyRaw = await db.getSetting(_downloadsConcurrencyKey);
      final paused = _decodeStoredBool(pausedRaw) ?? false;
      final concurrency = (_decodeStoredInt(concurrencyRaw) ?? 2).clamp(1, 3);
      await db.resetInterruptedDownloads();
      if (!ref.mounted) return;
      state = state.copyWith(paused: paused, concurrency: concurrency);
      await _reloadQueue();
      if (!ref.mounted) return;
      if (!state.paused && autoResume) unawaited(_pump());
    } catch (error) {
      debugPrint('OmniMusic: download queue init failed: $error');
      if (ref.mounted) {
        state = state.copyWith(lastQueueError: 'Очередь загрузок: $error');
      }
    }
  }

  Future<void> _reloadQueue() async {
    final rows = await ref.read(appDatabaseProvider).listDownloadRows();
    if (!ref.mounted) return;
    state = state.copyWith(
      items: rows,
      queue: rows,
      activeIds: Set<String>.unmodifiable(_running),
    );
  }

  Future<void> refresh() async {
    await _ensureInitialized();
    if (!ref.mounted) return;
    try {
      await _reloadQueue();
      if (!state.paused && autoResume) unawaited(_pump());
    } catch (error) {
      if (ref.mounted) state = state.copyWith(error: 'Загрузки: $error');
    }
  }

  // ---- Queue persistence settings ---------------------------------------------------------

  bool? _decodeStoredBool(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is bool ? decoded : null;
    } catch (error) {
      debugPrint(
        'OmniMusic: download queue boolean setting parse failed: $error',
      );
      return null;
    }
  }

  int? _decodeStoredInt(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is num ? decoded.toInt() : null;
    } catch (error) {
      debugPrint(
        'OmniMusic: download queue integer setting parse failed: $error',
      );
      return null;
    }
  }

  Future<void> _persistSetting(String key, Object value) async {
    try {
      await ref.read(appDatabaseProvider).setSetting(key, jsonEncode(value));
    } catch (error) {
      debugPrint('OmniMusic: download queue setting save failed: $error');
      if (ref.mounted) {
        state = state.copyWith(lastQueueError: 'Настройки очереди: $error');
      }
    }
  }

  /// Stops launching new queued downloads; running ones finish normally.
  Future<void> pauseQueue() async {
    await _ensureInitialized();
    if (!ref.mounted) return;
    state = state.copyWith(paused: true);
    await _persistSetting(_downloadsPausedKey, true);
  }

  /// Resumes launching queued `pending` downloads.
  Future<void> resumeQueue() async {
    await _ensureInitialized();
    if (!ref.mounted) return;
    state = state.copyWith(paused: false);
    await _persistSetting(_downloadsPausedKey, false);
    if (ref.mounted) unawaited(_pump());
  }

  /// Configures the parallelism limit (clamped to 1..3); persisted in `downloads.concurrency`.
  Future<void> setConcurrency(int value) async {
    await _ensureInitialized();
    if (!ref.mounted) return;
    final next = value.clamp(1, 3);
    state = state.copyWith(concurrency: next);
    await _persistSetting(_downloadsConcurrencyKey, next);
    if (ref.mounted && !state.paused) unawaited(_pump());
  }

  int _effectiveConcurrency() {
    var limit = state.concurrency.clamp(1, 3);
    try {
      if (ref.read(appSettingsProvider).lowPower) limit = 1;
    } catch (error) {
      debugPrint('OmniMusic: download queue settings read failed: $error');
    }
    return limit;
  }

  // ---- Single-track download (legacy direct path) ------------------------------------------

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
      status: 'downloading',
    );
    await refresh();
    state = state.copyWith(busy: true, info: null);
    if (_cancelledIds.remove(id)) {
      await db.updateDownload(id, status: 'cancelled', error: null);
      await refresh();
      state = state.copyWith(busy: false, info: 'Загрузка отменена');
      return null;
    }
    final (mode, proxyPort) = _route();
    final cancelKey = _nextCancelKey('single', id);
    _cancelKeys[id] = cancelKey;
    try {
      final outcome = await _bridge.downloadTrackCancellable(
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
        cancelKey: cancelKey,
      );
      // The core only returns success after atomically committing the output file, so a late
      // cancel that raced with completion must not hide the finished download.
      _cancelledIds.remove(id);
      _pauseRequested.remove(id);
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
      final flagCancelled = _cancelledIds.remove(id);
      final flagPaused = _pauseRequested.remove(id);
      final cancelled = flagCancelled || flagPaused || _isCancelledError(error);
      if (cancelled) {
        await db.updateDownload(id, status: 'cancelled', error: null);
        await refresh();
        state = state.copyWith(busy: false, info: 'Загрузка отменена');
        return null;
      }
      await db.updateDownload(id, status: 'failed', error: '$error');
      await refresh();
      state = state.copyWith(busy: false, error: 'Загрузка: $error');
      return null;
    } finally {
      _cancelKeys.remove(id);
    }
  }

  Future<void> removeDownload(String id) async {
    try {
      if (_running.contains(id) || _cancelKeys.containsKey(id)) {
        _cancelledIds.add(id);
        _pauseRequested.remove(id);
        _requestDownloadCancel(id);
      }
      await ref.read(appDatabaseProvider).deleteDownloadRow(id);
      await _reloadQueue();
    } catch (error) {
      if (ref.mounted) state = state.copyWith(error: 'Удаление: $error');
    }
  }

  // ---- Bulk enqueue -----------------------------------------------------------------------

  Future<int> enqueueTracks(
    List<rust.CanonicalTrack> tracks, {
    String format = 'auto',
  }) async {
    await _ensureInitialized();
    return _runQueueAction(() => _enqueueTrackList(tracks, format: format));
  }

  Future<int> enqueueAlbum(String album) async {
    await _ensureInitialized();
    return _runQueueAction(() async {
      final tracks = await ref.read(appDatabaseProvider).tracksByAlbum(album);
      return _enqueueTrackList(tracks, format: 'auto');
    });
  }

  Future<int> enqueuePlaylist(String playlistId) async {
    await _ensureInitialized();
    return _runQueueAction(() async {
      final tracks = await ref
          .read(appDatabaseProvider)
          .playlistTracks(playlistId);
      return _enqueueTrackList(tracks, format: 'auto');
    });
  }

  Future<int> enqueueFavorites() async {
    await _ensureInitialized();
    return _runQueueAction(() async {
      final tracks = await ref.read(appDatabaseProvider).favoriteTracks();
      return _enqueueTrackList(tracks, format: 'auto');
    });
  }

  Future<int> _runQueueAction(Future<int> Function() action) async {
    if (!ref.mounted) return 0;
    state = state.copyWith(queueBusy: true, lastQueueError: null);
    try {
      return await action();
    } catch (error) {
      debugPrint('OmniMusic: download enqueue failed: $error');
      if (ref.mounted) {
        state = state.copyWith(lastQueueError: 'Очередь загрузок: $error');
      }
      return 0;
    } finally {
      if (ref.mounted) state = state.copyWith(queueBusy: false);
    }
  }

  Future<int> _enqueueTrackList(
    List<rust.CanonicalTrack> tracks, {
    required String format,
  }) async {
    if (tracks.isEmpty) {
      await _reloadQueue();
      return 0;
    }
    final db = ref.read(appDatabaseProvider);
    final existing = await db.listDownloadRows();
    final blocked = <String>{
      for (final row in existing)
        if (row.trackId != null &&
            const {
              'pending',
              'downloading',
              'paused',
              'done',
            }.contains(row.status))
          row.trackId!,
    };
    _downloadDir();
    var enqueued = 0;
    for (final track in tracks) {
      if (track.id.isEmpty) continue;
      if (!blocked.add(track.id)) continue;
      final id = await db.enqueueDownloadRow(
        track: track,
        quality: 'lossless',
        format: format,
      );
      if (id.isNotEmpty) enqueued++;
    }
    if (!ref.mounted) return enqueued;
    await _reloadQueue();
    if (!state.paused) unawaited(_pump());
    return enqueued;
  }

  // ---- Queue workers ----------------------------------------------------------------------

  Future<void> _pump() async {
    if (_pumping) return;
    if (!ref.mounted || state.paused) return;
    _pumping = true;
    try {
      while (ref.mounted && !state.paused) {
        final limit = _effectiveConcurrency();
        if (_running.length >= limit) break;
        final row = await _nextPendingRow();
        if (row == null) break;
        if (!ref.mounted || state.paused) break;
        _startItem(row);
      }
    } catch (error) {
      debugPrint('OmniMusic: download queue pump failed: $error');
      if (ref.mounted) {
        state = state.copyWith(lastQueueError: 'Очередь загрузок: $error');
      }
    } finally {
      _pumping = false;
    }
  }

  Future<DbDownload?> _nextPendingRow() async {
    final rows = await ref.read(appDatabaseProvider).pendingDownloadRows();
    for (final row in rows) {
      if (_running.contains(row.id)) continue;
      if (_claimed.contains(row.id)) continue;
      if (_cancelledIds.contains(row.id)) continue;
      return row;
    }
    return null;
  }

  void _startItem(DbDownload row) {
    _claimed.add(row.id);
    _running.add(row.id);
    if (ref.mounted) {
      state = state.copyWith(activeIds: Set<String>.unmodifiable(_running));
    }
    unawaited(_processItem(row));
  }

  Future<void> _processItem(DbDownload row) async {
    final id = row.id;
    try {
      if (!ref.mounted) return;
      final db = ref.read(appDatabaseProvider);
      final rows = await db.listDownloadRows();
      DbDownload? current;
      for (final candidate in rows) {
        if (candidate.id == id) {
          current = candidate;
          break;
        }
      }
      if (current == null) return;
      if (_cancelledIds.contains(id)) return;
      if (current.status != 'pending') return;
      await db.updateDownloadRow(id, status: 'downloading', error: null);
      if (!ref.mounted) return;
      await _reloadQueue();

      final trackId = current.trackId;
      if (trackId == null || trackId.trim().isEmpty) {
        await db.updateDownloadRow(
          id,
          status: 'failed',
          error: 'У трека нет идентификатора',
        );
        return;
      }
      final normalizedTrackId = trackId.trim();
      final tracks = await db.tracksByIds([normalizedTrackId]);
      if (tracks.isEmpty) {
        await db.updateDownloadRow(
          id,
          status: 'failed',
          error: 'Трек не найден в медиатеке',
        );
        return;
      }
      final track = tracks.first;
      final (mode, proxyPort) = _route();
      await _bridge.resolveTrack(
        track: track,
        mode: mode,
        socksPort: proxyPort,
        preferLossless:
            current.quality == 'lossless' || current.format == 'flac',
        allowVideoFallback: true,
      );
      if (_cancelledIds.contains(id)) return;
      if (_pauseRequested.remove(id)) {
        await db.updateDownloadRow(
          id,
          status: 'paused',
          progressBytes: 0,
          totalBytes: 0,
          error: null,
        );
        return;
      }
      if (!ref.mounted) return;
      final cancelKey = _nextCancelKey('row', id);
      _cancelKeys[id] = cancelKey;
      final outcome = await _bridge.downloadTrackCancellable(
        request: rust.DownloadRequest(
          track: track,
          outputDirectory: _downloadDir(),
          format: current.format,
          embedCover: true,
          saveLrc: true,
          index: 0,
        ),
        mode: mode,
        socksPort: proxyPort,
        cancelKey: cancelKey,
      );
      // The core only returns success after atomically renaming the complete file into place.
      // A cancel/pause request that raced with completion cannot undo the committed file, so
      // the row is always persisted as `done` and any pending cancel/pause markers are cleared.
      _cancelledIds.remove(id);
      _pauseRequested.remove(id);
      final bytes = outcome.bytes.toInt();
      await db.updateDownloadRow(
        id,
        status: 'done',
        progressBytes: bytes,
        totalBytes: bytes,
        outputPath: outcome.outputPath,
        error: null,
      );
    } catch (error) {
      // The controller's own cancel/pause flags decide the outcome regardless of the error text;
      // the message is only consulted when no flag was set for this row.
      final wasCancelled = _cancelledIds.contains(id);
      final pausedByRequest = _pauseRequested.remove(id);
      final cancelledError = _isCancelledError(error);
      if (ref.mounted) {
        final db = ref.read(appDatabaseProvider);
        try {
          if (wasCancelled) {
            // cancelItem/cancelAll already persisted the row as `cancelled`; keep it as-is.
          } else if (pausedByRequest) {
            await db.updateDownloadRow(
              id,
              status: 'paused',
              progressBytes: 0,
              totalBytes: 0,
              error: null,
            );
          } else if (cancelledError) {
            await db.updateDownloadRow(id, status: 'cancelled', error: null);
          } else {
            debugPrint('OmniMusic: download queue item failed: $error');
            await db.updateDownloadRow(id, status: 'failed', error: '$error');
          }
        } catch (dbError) {
          debugPrint('OmniMusic: download queue status save failed: $dbError');
        }
        if (!wasCancelled && !pausedByRequest && !cancelledError) {
          state = state.copyWith(
            lastQueueError: 'Загрузка «${row.title}»: $error',
          );
        }
      }
    } finally {
      _claimed.remove(id);
      _running.remove(id);
      _cancelKeys.remove(id);
      _pauseRequested.remove(id);
      _cancelledIds.remove(id);
      if (ref.mounted) {
        state = state.copyWith(activeIds: Set<String>.unmodifiable(_running));
        try {
          await _reloadQueue();
        } catch (error) {
          debugPrint('OmniMusic: download queue refresh failed: $error');
        }
        if (ref.mounted) unawaited(_pump());
      }
    }
  }

  // ---- Per-item controls ------------------------------------------------------------------

  /// Pauses a pending item immediately. An active download is aborted through the core cancel
  /// flag; the worker persists the row as `paused` once the aborted call settles, keeping it
  /// resumable via [resumeItem].
  Future<void> pauseItem(String id) async {
    try {
      await _ensureInitialized();
      final db = ref.read(appDatabaseProvider);
      final row = await _findRow(db, id);
      if (row == null) return;
      if (_running.contains(id)) {
        _pauseRequested.add(id);
        _requestDownloadCancel(id);
        return;
      }
      if (row.status == 'downloading') {
        // Stale `downloading` status without an owning worker (for example after a crash).
        await db.updateDownloadRow(
          id,
          status: 'paused',
          progressBytes: 0,
          totalBytes: 0,
          error: null,
        );
        if (!ref.mounted) return;
        await _reloadQueue();
        return;
      }
      if (row.status != 'pending') return;
      await db.updateDownloadRow(id, status: 'paused', error: null);
      if (!ref.mounted) return;
      await _reloadQueue();
    } catch (error) {
      debugPrint('OmniMusic: download pause failed: $error');
      if (ref.mounted) {
        state = state.copyWith(lastQueueError: 'Пауза загрузки: $error');
      }
    }
  }

  Future<void> resumeItem(String id) async {
    try {
      await _ensureInitialized();
      final db = ref.read(appDatabaseProvider);
      final row = await _findRow(db, id);
      if (row == null || row.status != 'paused') return;
      await db.updateDownloadRow(id, status: 'pending', error: null);
      if (!ref.mounted) return;
      await _reloadQueue();
      if (!state.paused) unawaited(_pump());
    } catch (error) {
      debugPrint('OmniMusic: download resume failed: $error');
      if (ref.mounted) {
        state = state.copyWith(lastQueueError: 'Продолжение загрузки: $error');
      }
    }
  }

  Future<void> retryItem(String id) async {
    try {
      await _ensureInitialized();
      final db = ref.read(appDatabaseProvider);
      final row = await _findRow(db, id);
      if (row == null) return;
      if (row.status != 'failed' && row.status != 'cancelled') return;
      await db.updateDownloadRow(
        id,
        status: 'pending',
        progressBytes: 0,
        totalBytes: 0,
        error: null,
      );
      if (!ref.mounted) return;
      await _reloadQueue();
      if (!state.paused) unawaited(_pump());
    } catch (error) {
      debugPrint('OmniMusic: download retry failed: $error');
      if (ref.mounted) {
        state = state.copyWith(lastQueueError: 'Повтор загрузки: $error');
      }
    }
  }

  /// Cancels a pending/paused row immediately. For an active download the core cancel flag is
  /// set (aborting the HTTP stream and cleaning partial files), the row is persisted as
  /// `cancelled` at once and the worker ignores the aborted outcome without marking it failed.
  Future<void> cancelItem(String id) async {
    try {
      await _ensureInitialized();
      final db = ref.read(appDatabaseProvider);
      final row = await _findRow(db, id);
      if (row == null) return;
      if (row.status == 'cancelled' || row.status == 'done') return;
      if (row.status == 'failed') return;
      if (row.status == 'downloading' || _running.contains(id)) {
        _cancelledIds.add(id);
        _pauseRequested.remove(id);
        _requestDownloadCancel(id);
      }
      await db.updateDownloadRow(id, status: 'cancelled', error: null);
      if (!ref.mounted) return;
      await _reloadQueue();
    } catch (error) {
      debugPrint('OmniMusic: download cancel failed: $error');
      if (ref.mounted) {
        state = state.copyWith(lastQueueError: 'Отмена загрузки: $error');
      }
    }
  }

  Future<void> cancelAll() async {
    try {
      await _ensureInitialized();
      final db = ref.read(appDatabaseProvider);
      final rows = await db.listDownloadRows();
      for (final row in rows) {
        if (row.status == 'done' ||
            row.status == 'failed' ||
            row.status == 'cancelled') {
          continue;
        }
        if (row.status == 'downloading' || _running.contains(row.id)) {
          _cancelledIds.add(row.id);
          _pauseRequested.remove(row.id);
          _requestDownloadCancel(row.id);
        }
        await db.updateDownloadRow(row.id, status: 'cancelled', error: null);
      }
      if (!ref.mounted) return;
      await _reloadQueue();
    } catch (error) {
      debugPrint('OmniMusic: download cancel-all failed: $error');
      if (ref.mounted) {
        state = state.copyWith(lastQueueError: 'Отмена очереди: $error');
      }
    }
  }

  Future<int> retryFailed() async {
    await _ensureInitialized();
    return _runQueueAction(() async {
      final db = ref.read(appDatabaseProvider);
      final rows = await db.listDownloadRows();
      var count = 0;
      for (final row in rows) {
        if (row.status != 'failed') continue;
        await db.updateDownloadRow(
          row.id,
          status: 'pending',
          progressBytes: 0,
          totalBytes: 0,
          error: null,
        );
        count++;
      }
      if (!ref.mounted) return count;
      await _reloadQueue();
      if (!state.paused) unawaited(_pump());
      return count;
    });
  }

  Future<int> clearCompleted() async {
    await _ensureInitialized();
    return _runQueueAction(() async {
      final db = ref.read(appDatabaseProvider);
      final rows = await db.listDownloadRows();
      var count = 0;
      for (final row in rows) {
        if (row.status != 'done' && row.status != 'cancelled') continue;
        await db.deleteDownloadRow(row.id);
        count++;
      }
      if (!ref.mounted) return count;
      await _reloadQueue();
      return count;
    });
  }

  Future<DbDownload?> _findRow(AppDatabase db, String id) async {
    final rows = await db.listDownloadRows();
    for (final row in rows) {
      if (row.id == id) return row;
    }
    return null;
  }

  // ---- Storage & auxiliary tools (unchanged) ----------------------------------------------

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
