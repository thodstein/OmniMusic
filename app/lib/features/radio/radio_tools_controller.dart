import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/platform_services.dart';
import '../../core/providers.dart';
import '../../core/public_keys.dart';
import '../../core/secret_store.dart';
import '../../src/rust/api.dart' as rust;
import '../downloads/downloads_controller.dart';
import '../player/player_controller.dart';
import '../vpn/vpn_controller.dart';

class RadioToolsState {
  const RadioToolsState({
    this.results = const [],
    this.saved = const [],
    this.favorites = const {},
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

  @override
  RadioToolsState build() {
    _bridge = ref.watch(coreBridgeProvider);
    _platform = ref.watch(platformServicesProvider);
    ref.onDispose(() => _alarmTimer?.cancel());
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
      final nowPlaying = await db.nowPlayingEntries(limit: 100);
      state = state.copyWith(
        saved: saved,
        favorites: favorites,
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
    } catch (_) {
      // Now-playing log is best-effort while playback continues.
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
      final fingerprint = fp['fingerprint'] as String;
      final duration = (fp['duration'] as num).toInt();
      // Precedence: key saved in secure storage > settings value > public app default.
      var key =
          (await ref.read(secretStoreProvider).read('acoustid.key'))?.trim() ??
          '';
      if (key.isEmpty) {
        key = ref.read(appSettingsProvider).acoustidKey.trim();
      }
      if (key.isEmpty) {
        key = PublicKeys.acoustidApplicationKey;
      }
      final (mode, proxyPort) = _route();
      final userKey =
          (await ref.read(secretStoreProvider).read('acoustid.user_key'))
              ?.trim() ??
          '';
      final raw = await _bridge.acoustidLookupJsonWithUserKey(
        fingerprint: fingerprint,
        durationS: duration,
        clientKey: key,
        userKey: userKey,
        mode: mode,
        socksPort: proxyPort,
      );
      final matches = (jsonDecode(raw) as List)
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      if (matches.isEmpty) {
        state = state.copyWith(
          busy: false,
          error: 'AcoustID: совпадений не найдено',
        );
        return null;
      }
      final best = matches.first;
      final artists = (best['artists'] as List? ?? const [])
          .map((a) => a.toString())
          .join(', ');
      final db = ref.read(appDatabaseProvider);
      await db.addNowPlaying(
        title: best['title']?.toString() ?? 'Unknown',
        artist: artists,
        source: 'acoustid',
        metadata: {
          'recording_id': best['recording_id'],
          'score': best['score'],
          'path': recordingPath,
        },
      );
      state = state.copyWith(
        busy: false,
        lastRecognized: {
          ...best,
          'artist_text': artists,
          'path': recordingPath,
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
    int fadeSeconds = 30,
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

  Future<bool> _triggerAlarm(DbAlarm alarm) async {
    final db = ref.read(appDatabaseProvider);
    final now = DateTime.now();
    final today =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    await db.markAlarmFired(alarm.id, today);
    final player = ref.read(playerControllerProvider.notifier);
    final refValue = alarm.sourceRef?.trim() ?? '';
    if (refValue.startsWith('http://') || refValue.startsWith('https://')) {
      await player.playItem(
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
        await player.playItem(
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
        if (station != null) {
          _play(station);
        } else {
          state = state.copyWith(
            error: 'Будильник: источник «$refValue» не найден',
          );
          return false;
        }
      }
    } else if (state.selected != null) {
      _play(state.selected!);
    } else {
      final stations = await db.savedRadioStations();
      if (stations.isNotEmpty) {
        _play(stations.first);
      } else {
        state = state.copyWith(
          error: 'Будильник: нет источника воспроизведения',
        );
        return false;
      }
    }
    state = state.copyWith(info: 'Будильник сработал: ${alarm.label}');
    return true;
  }
}

final radioToolsControllerProvider =
    NotifierProvider<RadioToolsController, RadioToolsState>(
      RadioToolsController.new,
    );
