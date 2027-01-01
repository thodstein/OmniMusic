import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/platform_services.dart';
import '../../core/providers.dart';
import '../../core/secret_store.dart';
import '../../src/rust/api.dart' as rust;
import '../downloads/downloads_controller.dart';
import '../player/player_controller.dart';
import '../vpn/vpn_controller.dart';
import 'mic_recognize_controller.dart';
import 'radio_catalog.dart';
import 'radio_playlist_import.dart';

class RadioToolsState {
  const RadioToolsState({
    this.results = const [],
    this.saved = const [],
    this.favorites = const {},
    this.history = const [],
    this.selected,
    this.icy,
    this.recording,
    this.alarms = const [],
    this.nowPlaying = const [],
    this.lastRecognized,
    this.busy = false,
    this.error,
    this.info,
  });

  final List<rust.RadioStation> results;
  final List<rust.RadioStation> saved;
  final Set<String> favorites;
  final List<DbRadioHistoryEntry> history;
  final rust.RadioStation? selected;
  final rust.IcyMetadataEvent? icy;
  final rust.RadioRecordingStatus? recording;
  final List<DbAlarm> alarms;
  final List<DbNowPlaying> nowPlaying;
  final Map<String, dynamic>? lastRecognized;
  final bool busy;
  final String? error;
  final String? info;

  RadioToolsState copyWith({
    List<rust.RadioStation>? results,
    List<rust.RadioStation>? saved,
    Set<String>? favorites,
    List<DbRadioHistoryEntry>? history,
    rust.RadioStation? selected,
    rust.IcyMetadataEvent? icy,
    rust.RadioRecordingStatus? recording,
    List<DbAlarm>? alarms,
    List<DbNowPlaying>? nowPlaying,
    Map<String, dynamic>? lastRecognized,
    bool clearRecognized = false,
    bool? busy,
    String? error,
    String? info,
  }) => RadioToolsState(
    results: results ?? this.results,
    saved: saved ?? this.saved,
    favorites: favorites ?? this.favorites,
    history: history ?? this.history,
    selected: selected ?? this.selected,
    icy: icy ?? this.icy,
    recording: recording ?? this.recording,
    alarms: alarms ?? this.alarms,
    nowPlaying: nowPlaying ?? this.nowPlaying,
    lastRecognized: clearRecognized
        ? null
        : (lastRecognized ?? this.lastRecognized),
    busy: busy ?? this.busy,
    error: error,
    info: info ?? this.info,
  );
}

class RadioToolsController extends Notifier<RadioToolsState> {
  late CoreBridge _bridge;
  late PlatformServices _platform;
  Timer? _alarmTimer;
  Timer? _alarmFadeTimer;
  double _alarmFadeTarget = 1.0;

  @override
  RadioToolsState build() {
    _bridge = ref.watch(coreBridgeProvider);
    _platform = ref.watch(platformServicesProvider);
    ref.onDispose(() {
      _alarmTimer?.cancel();
      _alarmFadeTimer?.cancel();
      _alarmFadeTimer = null;
    });
    return const RadioToolsState();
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
      final db = ref.read(appDatabaseProvider);
      final saved = await db.savedRadioStations();
      final favorites = (await db.favoriteRadioIds()).toSet();
      final history = await db.radioHistoryEntries(limit: 50);
      final nowPlaying = await db.nowPlayingEntries(limit: 100);
      state = state.copyWith(
        saved: saved,
        favorites: favorites,
        history: history,
        nowPlaying: nowPlaying,
      );
      await refreshAlarms();
    } catch (error) {
      state = state.copyWith(error: 'Радио: $error');
    }
  }

  Future<void> search({
    required String query,
    String? tag,
    String? country,
    int limit = 40,
  }) async {
    state = state.copyWith(busy: true, info: null);
    final (mode, proxyPort) = _route();
    try {
      final results = await _bridge.radioSearch(
        query: query.trim(),
        tag: tag?.trim().isEmpty == true ? null : tag?.trim(),
        country: country?.trim().isEmpty == true ? null : country?.trim(),
        limit: limit,
        mode: mode,
        socksPort: proxyPort,
      );
      state = state.copyWith(results: results, busy: false);
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Radio Browser: $error');
    }
  }

  Future<void> resolvePlaylist(String url) async {
    state = state.copyWith(busy: true, info: null);
    final (mode, proxyPort) = _route();
    try {
      final resolved = await _bridge.radioResolvePlaylist(
        url: url.trim(),
        regionRoute: rust.RegionRoute.proxyEu,
        mode: mode,
        socksPort: proxyPort,
      );
      state = state.copyWith(busy: false, info: 'Поток: $resolved');
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Плейлист: $error');
    }
  }

  Future<rust.RadioStation?> addCustom({
    required String name,
    required String streamUrl,
    String countryCode = 'XX',
    String tags = '',
    String codec = 'MP3',
    int bitrateKbps = 128,
    bool play = true,
  }) async {
    final cleanUrl = streamUrl.trim();
    final cleanName = name.trim();
    if (cleanName.isEmpty || cleanUrl.isEmpty) return null;
    final station = rust.RadioStation(
      id: 'custom-${cleanName.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-')}',
      name: cleanName,
      streamUrl: cleanUrl,
      countryCode: countryCode.trim().isEmpty ? 'XX' : countryCode.trim(),
      tags: tags
          .split(',')
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toList(),
      codec: codec.trim().isEmpty ? 'MP3' : codec.trim(),
      bitrateKbps: bitrateKbps,
      regionRoute: cleanUrl.endsWith('.ru')
          ? rust.RegionRoute.directRf
          : rust.RegionRoute.proxyEu,
      isCustom: true,
    );
    try {
      await ref.read(appDatabaseProvider).upsertRadioStation(station);
      await refresh();
      if (play) _play(station);
      state = state.copyWith(
        selected: station,
        info: 'Станция сохранена: ${station.name}',
      );
      return station;
    } catch (error) {
      state = state.copyWith(error: 'Станция: $error');
      return null;
    }
  }

  Future<void> saveStation(rust.RadioStation station) async {
    try {
      await ref.read(appDatabaseProvider).upsertRadioStation(station);
      await refresh();
      state = state.copyWith(
        info: 'Добавлено в избранное радио: ${station.name}',
      );
    } catch (error) {
      state = state.copyWith(error: 'Сохранение станции: $error');
    }
  }

  Future<void> toggleFavorite(String stationId) async {
    try {
      await ref.read(appDatabaseProvider).toggleRadioFavorite(stationId);
      await refresh();
    } catch (error) {
      state = state.copyWith(error: 'Избранное радио: $error');
    }
  }

  Future<void> deleteCustom(String stationId) async {
    try {
      await ref.read(appDatabaseProvider).deleteCustomRadio(stationId);
      await refresh();
    } catch (error) {
      state = state.copyWith(error: 'Удаление станции: $error');
    }
  }

  static String _customImportId(String name, String url) {
    final slug = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9а-яё]+', caseSensitive: false), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final base = slug.isEmpty ? 'station' : slug;
    var hash = 0x811c9dc5;
    for (final unit in url.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return 'custom-$base-${hash.toRadixString(16).padLeft(8, '0')}';
  }

  /// Imports parsed playlist entries as custom stations. Duplicates (by stream URL) are skipped
  /// and failed rows are counted instead of aborting the whole batch.
  Future<({int imported, int skipped, int failed})> importPlaylistStations(
    List<RadioPlaylistEntry> entries, {
    bool play = false,
  }) async {
    var imported = 0;
    var skipped = 0;
    var failed = 0;
    try {
      final db = ref.read(appDatabaseProvider);
      final saved = await db.savedRadioStations();
      final existingUrls = {for (final s in saved) s.streamUrl.trim()};
      final takenIds = {for (final s in saved) s.id};
      for (final entry in entries) {
        final url = entry.url.trim();
        if (!(url.startsWith('http://') || url.startsWith('https://'))) {
          failed++;
          continue;
        }
        if (!existingUrls.add(url)) {
          skipped++;
          continue;
        }
        final name = entry.name.trim().isEmpty ? url : entry.name.trim();
        final baseId = _customImportId(name, url);
        var id = baseId;
        var suffix = 2;
        while (takenIds.contains(id)) {
          id = '$baseId-$suffix';
          suffix++;
        }
        final station = rust.RadioStation(
          id: id,
          name: name,
          streamUrl: url,
          countryCode: 'XX',
          tags: const [],
          codec: 'MP3',
          bitrateKbps: 128,
          regionRoute: url.endsWith('.ru')
              ? rust.RegionRoute.directRf
              : rust.RegionRoute.proxyEu,
          isCustom: true,
        );
        try {
          await db.upsertRadioStation(station);
          takenIds.add(id);
          imported++;
          if (play) {
            state = state.copyWith(selected: station);
            _play(station);
          }
        } catch (error) {
          failed++;
          debugPrint(
            'OmniMusic: radio import station skipped (${error.runtimeType})',
          );
        }
      }
      await refresh();
      state = state.copyWith(
        info:
            'Импорт радио: добавлено $imported, пропущено $skipped, ошибок $failed',
        error: failed > 0 ? 'Импорт радио: не удалось добавить $failed' : null,
      );
    } catch (error) {
      state = state.copyWith(error: 'Импорт радио: $error');
    }
    return (imported: imported, skipped: skipped, failed: failed);
  }

  /// Resolves a radio history row to a saved/custom/catalog station and plays it.
  Future<bool> playHistoryEntry(DbRadioHistoryEntry entry) async {
    rust.RadioStation? station;
    for (final s in state.saved) {
      if (s.id == entry.stationId) {
        station = s;
        break;
      }
    }
    if (station == null) {
      try {
        station = await ref
            .read(appDatabaseProvider)
            .radioStationById(entry.stationId);
      } catch (error) {
        debugPrint(
          'OmniMusic: radio history lookup skipped (${error.runtimeType})',
        );
      }
    }
    if (station == null) {
      try {
        final catalog = await ref.read(radioCatalogProvider.future);
        for (final e in catalog) {
          if (e.id == entry.stationId) {
            station = rust.RadioStation(
              id: e.id,
              name: e.name,
              streamUrl: e.streamUrl,
              homepage: e.homepage,
              faviconUrl: e.faviconUrl,
              countryCode: e.countryCode,
              tags: e.tags,
              codec: e.codec,
              bitrateKbps: e.bitrateKbps,
              regionRoute: switch (e.regionRoute) {
                'DirectRF' => rust.RegionRoute.directRf,
                'ProxyEU' => rust.RegionRoute.proxyEu,
                _ => rust.RegionRoute.auto,
              },
              isCustom: false,
            );
            break;
          }
        }
      } catch (error) {
        debugPrint(
          'OmniMusic: radio catalog history fallback skipped (${error.runtimeType})',
        );
      }
    }
    if (station == null) {
      state = state.copyWith(
        error: 'Радио: станция «${entry.stationId}» не найдена',
      );
      return false;
    }
    play(station);
    state = state.copyWith(info: 'История радио: ${station.name}');
    return true;
  }

  void select(rust.RadioStation station) {
    state = state.copyWith(selected: station, info: 'Выбрана: ${station.name}');
  }

  void play(rust.RadioStation station) {
    state = state.copyWith(selected: station);
    _play(station);
  }

  void _play(rust.RadioStation station) {
    ref
        .read(playerControllerProvider.notifier)
        .playItem(
          PlayerQueueItem.fromRadio(
            id: station.id,
            name: station.name,
            streamUrl: station.streamUrl,
            countryCode: station.countryCode,
            codec: station.codec,
            bitrateKbps: station.bitrateKbps,
          ),
        );
  }

  rust.IcyMetadataEvent parseIcy(String raw, {String? stationName}) {
    final event = _bridge.radioParseIcy(raw: raw, stationName: stationName);
    state = state.copyWith(icy: event, info: 'ICY: ${event.rawTitle}');
    unawaited(_recordNowPlaying(event, stationName: stationName));
    return event;
  }

  Future<void> _recordNowPlaying(
    rust.IcyMetadataEvent event, {
    String? stationName,
  }) async {
    try {
      final db = ref.read(appDatabaseProvider);
      final title = event.parsedTrack?.trim();
      if (title == null || title.isEmpty) return;
      await db.addNowPlaying(
        title: title,
        artist: event.parsedArtist,
        source: 'icy',
        metadata: {
          'rawTitle': event.rawTitle,
          'station': stationName ?? state.selected?.name ?? '',
        },
      );
      state = state.copyWith(
        nowPlaying: await db.nowPlayingEntries(limit: 100),
      );
    } catch (error) {
      // Now-playing log is best-effort while playback continues.
      debugPrint('OmniMusic: now-playing log skipped (${error.runtimeType})');
    }
  }

  /// Saves the currently recognized ICY track into the local library via the catalog matcher.
  Future<bool> addCurrentToLibrary({rust.RadioStation? station}) async {
    final icy = state.icy;
    final title = icy?.parsedTrack?.trim();
    if (icy == null || title == null || title.isEmpty) {
      state = state.copyWith(
        error: 'Радио: нет текущего трека ICY для добавления',
      );
      return false;
    }
    state = state.copyWith(busy: true, info: null, error: null);
    try {
      final (mode, proxyPort) = _route();
      final parsed = rust.ImportParseResult(
        source: 'radio',
        playlistName: station?.name ?? state.selected?.name ?? 'Радио',
        entries: [
          rust.ImportEntry(
            artist: icy.parsedArtist?.trim() ?? '',
            title: title,
          ),
        ],
      );
      final report = await _bridge.importMatchEntries(
        parsed: parsed,
        mode: mode,
        socksPort: proxyPort,
        limit: 5,
      );
      final matched = report.items
          .where((i) => i.matched != null)
          .map((i) => i.matched!)
          .toList();
      if (matched.isEmpty) {
        state = state.copyWith(
          busy: false,
          error: 'Радио: трек «$title» не найден в каталогах',
        );
        return false;
      }
      final db = ref.read(appDatabaseProvider);
      await db.upsertTracks(matched);
      for (final track in matched) {
        if (!await db.isFavorite(track.id)) {
          await db.toggleFavorite(track.id);
        }
      }
      state = state.copyWith(
        busy: false,
        info: 'В медиатеку: ${matched.first.title}',
        error: null,
      );
      return true;
    } catch (error) {
      state = state.copyWith(busy: false, error: 'В медиатеку: $error');
      return false;
    }
  }

  /// Finds the current ICY track in catalogs and downloads it via the download manager.
  Future<bool> downloadCurrentTrack({rust.RadioStation? station}) async {
    final icy = state.icy;
    final title = icy?.parsedTrack?.trim();
    if (icy == null || title == null || title.isEmpty) {
      state = state.copyWith(
        error: 'Радио: нет текущего трека ICY для скачивания',
      );
      return false;
    }
    state = state.copyWith(busy: true, info: null, error: null);
    try {
      final (mode, proxyPort) = _route();
      final parsed = rust.ImportParseResult(
        source: 'radio',
        playlistName: station?.name ?? state.selected?.name ?? 'Радио',
        entries: [
          rust.ImportEntry(
            artist: icy.parsedArtist?.trim() ?? '',
            title: title,
          ),
        ],
      );
      final report = await _bridge.importMatchEntries(
        parsed: parsed,
        mode: mode,
        socksPort: proxyPort,
        limit: 5,
      );
      final matched = report.items
          .where((i) => i.matched != null)
          .map((i) => i.matched!)
          .toList();
      if (matched.isEmpty) {
        state = state.copyWith(
          busy: false,
          error: 'Радио: версия трека «$title» не найдена',
        );
        return false;
      }
      state = state.copyWith(busy: false);
      final outcome = await ref
          .read(downloadsControllerProvider.notifier)
          .downloadTrack(matched.first);
      if (outcome == null) {
        state = state.copyWith(
          error:
              ref.read(downloadsControllerProvider).error ??
              'Скачивание не удалось',
        );
        return false;
      }
      state = state.copyWith(
        info: 'Скачано: ${outcome.outputPath}',
        error: null,
      );
      return true;
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Скачивание: $error');
      return false;
    }
  }

  /// Looks up an already computed Chromaprint fingerprint through AcoustID, records the
  /// best match in now-playing and updates [lastRecognized]. Shared by file recognition
  /// ([recognizeRecording]) and microphone recognition ([MicRecognizeController]).
  Future<Map<String, dynamic>?> recognizeFingerprint({
    required String fingerprint,
    required int durationS,
    String? sourcePath,
  }) async {
    state = state.copyWith(
      busy: true,
      info: null,
      error: null,
      clearRecognized: true,
    );
    try {
      if (fingerprint.trim().isEmpty) {
        state = state.copyWith(
          busy: false,
          error: 'AcoustID: пустой фингерпринт',
        );
        return null;
      }
      final best = await ref
          .read(acoustidRecognizerProvider)
          .lookup(fingerprint: fingerprint, durationS: durationS);
      if (best == null) {
        state = state.copyWith(
          busy: false,
          error: 'AcoustID: совпадений не найдено',
        );
        return null;
      }
      final artists = (best['artist_text'] ?? '').toString();
      final hasPath = sourcePath != null && sourcePath.isNotEmpty;
      final db = ref.read(appDatabaseProvider);
      await db.addNowPlaying(
        title: best['title']?.toString() ?? 'Unknown',
        artist: artists,
        source: 'acoustid',
        metadata: {
          'recording_id': best['recording_id'],
          'score': best['score'],
          if (hasPath) 'path': sourcePath,
        },
      );
      state = state.copyWith(
        busy: false,
        lastRecognized: {
          ...best,
          'artist_text': artists,
          if (hasPath) 'path': sourcePath,
        },
        nowPlaying: await db.nowPlayingEntries(limit: 100),
        info: 'Распознано: ${best['title']} — $artists',
      );
      return best;
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Распознавание: $error');
      return null;
    }
  }

  /// Recognizes a recording using external `fpcalc` (Chromaprint) + AcoustID lookup.
  Future<Map<String, dynamic>?> recognizeRecording(String recordingPath) async {
    state = state.copyWith(
      busy: true,
      info: null,
      error: null,
      clearRecognized: true,
    );
    try {
      final fpRaw = await _bridge.radioFpcalcJson(path: recordingPath);
      final fp = (jsonDecode(fpRaw) as Map).cast<String, dynamic>();
      final fingerprint = (fp['fingerprint'] ?? '').toString();
      final duration = (fp['duration'] as num?)?.toInt() ?? 0;
      return await recognizeFingerprint(
        fingerprint: fingerprint,
        durationS: duration,
        sourcePath: recordingPath,
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Распознавание: $error');
      return null;
    }
  }

  String parsePlaylist(String content, {String? baseUrl}) {
    try {
      final url = _bridge.radioParsePlaylist(
        content: content,
        baseUrl: baseUrl,
      );
      state = state.copyWith(info: 'Поток из плейлиста: $url');
      return url;
    } catch (error) {
      state = state.copyWith(error: 'Разбор плейлиста: $error');
      return '';
    }
  }

  Future<void> startRecording({
    required rust.RadioStation station,
    bool splitByTrack = true,
  }) async {
    final (mode, proxyPort) = _route();
    final dir = Directory(p.join(ref.read(storageRootProvider), 'recordings'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    state = state.copyWith(busy: true, info: null);
    try {
      await _bridge.radioRecordingStart(
        config: rust.StreamRecordingConfig(
          stationId: station.id,
          outputDirectory: dir.path,
          splitByTrack: splitByTrack,
        ),
        streamUrl: station.streamUrl,
        stationName: station.name,
        regionRoute: station.regionRoute,
        mode: mode,
        socksPort: proxyPort,
        splitByTrack: splitByTrack,
      );
      final status = _bridge.radioRecordingStatus(stationId: station.id);
      state = state.copyWith(
        recording: status,
        busy: false,
        info: 'Запись эфира: ${station.name}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Запись эфира: $error');
    }
  }

  Future<void> stopRecording(String stationId) async {
    try {
      final path = _bridge.radioRecordingStop(stationId: stationId);
      final status = _bridge.radioRecordingStatus(stationId: stationId);
      final now = DateTime.now().millisecondsSinceEpoch;
      await ref
          .read(appDatabaseProvider)
          .saveRadioRecording(
            stationId: stationId,
            path: path,
            startedAtMs: now,
            endedAtMs: now,
            sizeBytes: status?.bytes.toInt() ?? 0,
          );
      state = state.copyWith(
        recording: status,
        info: 'Запись остановлена: $path',
      );
    } catch (error) {
      state = state.copyWith(error: 'Остановка записи: $error');
    }
  }

  // ---- alarms (in-app scheduler while OmniMusic is running) -------------------------------
  Future<void> refreshAlarms() async {
    final alarms = await ref.read(appDatabaseProvider).alarms();
    state = state.copyWith(alarms: alarms);
    _ensureAlarmTimer();
  }

  void _ensureAlarmTimer() {
    _alarmTimer?.cancel();
    _alarmTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      checkAlarms(DateTime.now());
    });
  }

  Future<void> saveAlarm({
    String? id,
    required String label,
    required int hour,
    required int minute,
    int daysMask = 127,
    String sourceType = 'radio',
    String? sourceRef,
    int fadeSeconds = 60,
  }) async {
    try {
      await ref
          .read(appDatabaseProvider)
          .saveAlarm(
            id: id,
            label: label.trim().isEmpty ? 'Будильник' : label.trim(),
            hour: hour,
            minute: minute,
            daysMask: daysMask,
            sourceType: sourceType,
            sourceRef: sourceRef,
            fadeSeconds: fadeSeconds,
          );
      await refreshAlarms();
      final saved = (await ref.read(appDatabaseProvider).alarms());
      final matched = saved.where(
        (a) =>
            a.label == (label.trim().isEmpty ? 'Будильник' : label.trim()) &&
            a.hour == hour &&
            a.minute == minute,
      );
      if (matched.isNotEmpty) {
        final alarm = matched.first;
        await _platform.scheduleAlarm(
          id: alarm.id,
          label: alarm.label,
          hour: alarm.hour,
          minute: alarm.minute,
          daysMask: alarm.daysMask,
          payload: alarm.sourceRef,
        );
      }
      state = state.copyWith(
        info:
            'Будильник сохранён: ${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}',
      );
    } catch (error) {
      state = state.copyWith(error: 'Будильник: $error');
    }
  }

  Future<void> deleteAlarm(String id) async {
    await cancelAlarmFade(restoreVolume: true);
    await ref.read(appDatabaseProvider).deleteAlarm(id);
    await _platform.cancelAlarm(id);
    await refreshAlarms();
  }

  /// Persists the AcoustID application key in secure storage only.
  Future<void> saveAcoustIdKey(String key) async {
    try {
      final store = ref.read(secretStoreProvider);
      if (key.trim().isEmpty) {
        await store.delete('acoustid.key');
      } else {
        await store.write('acoustid.key', key.trim());
      }
      final settings = ref.read(appSettingsProvider);
      await ref
          .read(appSettingsProvider.notifier)
          .update(settings.copyWith(acoustidKey: key.trim()));
      state = state.copyWith(
        info: 'AcoustID key сохранён в защищённом хранилище',
      );
    } catch (error) {
      state = state.copyWith(error: 'AcoustID key: $error');
    }
  }

  Future<void> checkAlarms(DateTime now) async {
    final db = ref.read(appDatabaseProvider);
    final alarms = await db.alarms();
    final today =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final dayBit = 1 << (now.weekday % 7);
    for (final alarm in alarms) {
      if (!alarm.enabled) continue;
      if (alarm.lastFiredDate == today) continue;
      if (alarm.hour != now.hour || alarm.minute != now.minute) continue;
      if (alarm.daysMask & dayBit == 0) continue;
      await _triggerAlarm(alarm);
    }
  }

  /// Fires a specific alarm (used by the Android system alarm notification deep link) even when
  /// the user taps the notification a few minutes after the scheduled time.
  Future<bool> fireAlarm({String? id}) async {
    final db = ref.read(appDatabaseProvider);
    final alarms = await db.alarms();
    DbAlarm? alarm;
    final wanted = id?.trim() ?? '';
    if (wanted.isNotEmpty) {
      for (final a in alarms) {
        if (a.id == wanted) {
          alarm = a;
          break;
        }
      }
    } else if (alarms.isNotEmpty) {
      alarm = alarms.firstWhere((a) => a.enabled, orElse: () => alarms.first);
    }
    if (alarm == null) return false;
    return _triggerAlarm(alarm);
  }

  /// Cancels an in-flight alarm fade-in ramp; optionally restores the pre-alarm volume.
  Future<void> cancelAlarmFade({bool restoreVolume = false}) async {
    final hadTimer = _alarmFadeTimer != null;
    _alarmFadeTimer?.cancel();
    _alarmFadeTimer = null;
    if (!restoreVolume || !hadTimer) return;
    await _restoreAlarmVolume(_alarmFadeTarget);
  }

  Future<void> _restoreAlarmVolume(double target) async {
    if (!ref.mounted) return;
    try {
      await ref
          .read(playerControllerProvider.notifier)
          .setVolume(target.clamp(0.0, 1.0).toDouble());
    } catch (error) {
      debugPrint(
        'OmniMusic: alarm volume restore skipped (${error.runtimeType})',
      );
    }
  }

  /// Lowers the output volume before playback starts and returns the pre-alarm target volume.
  Future<double> _beginAlarmPlayback({required int fadeSeconds}) async {
    final continuingFade = _alarmFadeTimer != null;
    final target = continuingFade
        ? _alarmFadeTarget
        : ref.read(playerControllerProvider).volume.clamp(0.0, 1.0).toDouble();
    _alarmFadeTarget = target;
    _alarmFadeTimer?.cancel();
    _alarmFadeTimer = null;
    if (fadeSeconds <= 0) return target;
    try {
      await ref.read(playerControllerProvider.notifier).setVolume(0.0);
    } catch (error) {
      debugPrint('OmniMusic: alarm fade start skipped (${error.runtimeType})');
    }
    return target;
  }

  /// Ramps the volume linearly from near-zero to [target] over [fadeSeconds] (~20 steps/sec).
  void _scheduleAlarmFadeRamp({
    required int fadeSeconds,
    required double target,
  }) {
    if (fadeSeconds <= 0) return;
    const stepsPerSecond = 20;
    const stepMs = 1000 ~/ stepsPerSecond;
    final totalSteps = (fadeSeconds * stepsPerSecond).clamp(1, 24000);
    var step = 0;
    _alarmFadeTimer = Timer.periodic(const Duration(milliseconds: stepMs), (
      timer,
    ) async {
      if (!ref.mounted) {
        timer.cancel();
        _alarmFadeTimer = null;
        return;
      }
      final stopped = ref.read(playerControllerProvider).current == null;
      if (stopped) {
        timer.cancel();
        _alarmFadeTimer = null;
        await _restoreAlarmVolume(target);
        return;
      }
      step++;
      final factor = (step / totalSteps).clamp(0.0, 1.0);
      try {
        await ref
            .read(playerControllerProvider.notifier)
            .setVolume(target * factor);
      } catch (error) {
        debugPrint('OmniMusic: alarm fade step skipped (${error.runtimeType})');
      }
      if (step >= totalSteps) {
        timer.cancel();
        if (_alarmFadeTimer == timer) _alarmFadeTimer = null;
      }
    });
  }

  Future<bool> _triggerAlarm(DbAlarm alarm) async {
    final db = ref.read(appDatabaseProvider);
    final now = DateTime.now();
    final today =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    await db.markAlarmFired(alarm.id, today);
    final player = ref.read(playerControllerProvider.notifier);
    final refValue = alarm.sourceRef?.trim() ?? '';
    Future<void> Function()? start;
    if (refValue.startsWith('http://') || refValue.startsWith('https://')) {
      start = () => player.playItem(
        PlayerQueueItem.fromRadio(
          id: 'alarm-${alarm.id}',
          name: alarm.label,
          streamUrl: refValue,
          countryCode: 'XX',
          codec: 'MP3',
          bitrateKbps: 128,
        ),
      );
    } else if (refValue.isNotEmpty) {
      final path = refValue.startsWith('file://')
          ? Uri.parse(refValue).toFilePath()
          : refValue;
      if (File(path).existsSync()) {
        start = () => player.playItem(
          PlayerQueueItem(
            id: 'alarm-${alarm.id}',
            title: alarm.label,
            artists: const ['Будильник'],
            kind: PlaybackKind.local,
            localPath: path,
            sourceBadge: 'Будильник',
          ),
        );
      } else {
        final stations = await db.savedRadioStations();
        rust.RadioStation? station;
        for (final s in stations) {
          if (s.id == refValue) {
            station = s;
            break;
          }
        }
        station ??=
            state.selected ?? (stations.isEmpty ? null : stations.first);
        if (station == null) {
          state = state.copyWith(
            error: 'Будильник: источник «$refValue» не найден',
          );
          return false;
        }
        final selected = station;
        start = () async {
          _play(selected);
        };
      }
    } else if (state.selected != null) {
      final selected = state.selected!;
      start = () async {
        _play(selected);
      };
    } else {
      final stations = await db.savedRadioStations();
      if (stations.isEmpty) {
        state = state.copyWith(
          error: 'Будильник: нет источника воспроизведения',
        );
        return false;
      }
      final selected = stations.first;
      start = () async {
        _play(selected);
      };
    }
    final target = await _beginAlarmPlayback(fadeSeconds: alarm.fadeSeconds);
    try {
      await start();
    } catch (error) {
      debugPrint('OmniMusic: alarm playback failed (${error.runtimeType})');
      await _restoreAlarmVolume(target);
      state = state.copyWith(error: 'Будильник: $error');
      return false;
    }
    _scheduleAlarmFadeRamp(fadeSeconds: alarm.fadeSeconds, target: target);
    state = state.copyWith(info: 'Будильник сработал: ${alarm.label}');
    return true;
  }
}

final radioToolsControllerProvider =
    NotifierProvider<RadioToolsController, RadioToolsState>(
      RadioToolsController.new,
    );
