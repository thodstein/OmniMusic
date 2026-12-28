import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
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
    busy: busy ?? this.busy,
    error: error,
    info: info ?? this.info,
  );
}

class RadioToolsController extends Notifier<RadioToolsState> {
  late CoreBridge _bridge;
  Timer? _alarmTimer;

  @override
  RadioToolsState build() {
    _bridge = ref.watch(coreBridgeProvider);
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
      state = state.copyWith(saved: saved, favorites: favorites);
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
    return event;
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
    await refreshAlarms();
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
      await db.markAlarmFired(alarm.id, today);
      final refValue = alarm.sourceRef;
      if (refValue != null && refValue.startsWith('http')) {
        await ref
            .read(playerControllerProvider.notifier)
            .playItem(
              PlayerQueueItem.fromRadio(
                id: 'alarm-${alarm.id}',
                name: alarm.label,
                streamUrl: refValue,
                countryCode: 'XX',
                codec: 'MP3',
                bitrateKbps: 128,
              ),
            );
      } else if (state.selected != null) {
        _play(state.selected!);
      }
      state = state.copyWith(info: 'Будильник сработал: ${alarm.label}');
    }
  }
}

final radioToolsControllerProvider =
    NotifierProvider<RadioToolsController, RadioToolsState>(
      RadioToolsController.new,
    );
