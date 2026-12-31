import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';

extension DspConfigCopy on rust.DspConfig {
  rust.DspConfig copyDsp({
    bool? replayGainEnabled,
    double? targetLufs,
    double? preampDb,
    List<double>? eqBandsDb,
    String? autoEqModel,
    bool clearAutoEqModel = false,
    List<rust.AutoEqBand>? autoEqBands,
    bool? drcEnabled,
    double? drcThresholdDb,
    double? drcRatio,
    bool? skipSilenceEnabled,
    double? silenceThresholdDb,
    bool? vocalRemoverEnabled,
    bool? monoDownmix,
    double? balance,
    int? microFadeMs,
    int? crossfadeMs,
    bool? gapless,
    double? speed,
    double? pitchSemitones,
    rust.TimeRange? abLoop,
    bool clearAbLoop = false,
    String? outputDeviceId,
    bool clearOutputDevice = false,
    bool? bitPerfect,
    bool? usbDacDirect,
    double? spatialWidth,
    bool clearSpatialWidth = false,
    double? reverbMix,
    bool clearReverbMix = false,
  }) {
    return rust.DspConfig(
      replayGainEnabled: replayGainEnabled ?? this.replayGainEnabled,
      targetLufs: targetLufs ?? this.targetLufs,
      preampDb: preampDb ?? this.preampDb,
      eqBandsDb: eqBandsDb == null
          ? this.eqBandsDb
          : Float32List.fromList(eqBandsDb),
      autoEqModel: clearAutoEqModel ? null : (autoEqModel ?? this.autoEqModel),
      autoEqBands: autoEqBands ?? this.autoEqBands,
      drcEnabled: drcEnabled ?? this.drcEnabled,
      drcThresholdDb: drcThresholdDb ?? this.drcThresholdDb,
      drcRatio: drcRatio ?? this.drcRatio,
      skipSilenceEnabled: skipSilenceEnabled ?? this.skipSilenceEnabled,
      silenceThresholdDb: silenceThresholdDb ?? this.silenceThresholdDb,
      vocalRemoverEnabled: vocalRemoverEnabled ?? this.vocalRemoverEnabled,
      monoDownmix: monoDownmix ?? this.monoDownmix,
      balance: balance ?? this.balance,
      microFadeMs: microFadeMs ?? this.microFadeMs,
      crossfadeMs: crossfadeMs ?? this.crossfadeMs,
      gapless: gapless ?? this.gapless,
      speed: speed ?? this.speed,
      pitchSemitones: pitchSemitones ?? this.pitchSemitones,
      abLoop: clearAbLoop ? null : (abLoop ?? this.abLoop),
      outputDeviceId: clearOutputDevice
          ? null
          : (outputDeviceId ?? this.outputDeviceId),
      bitPerfect: bitPerfect ?? this.bitPerfect,
      usbDacDirect: usbDacDirect ?? this.usbDacDirect,
      spatialWidth: clearSpatialWidth
          ? null
          : (spatialWidth ?? this.spatialWidth),
      reverbMix: clearReverbMix ? null : (reverbMix ?? this.reverbMix),
    );
  }
}

Map<String, dynamic> dspConfigToJson(rust.DspConfig c) => {
  'replayGainEnabled': c.replayGainEnabled,
  'targetLufs': c.targetLufs,
  'preampDb': c.preampDb,
  'eqBandsDb': c.eqBandsDb.toList(),
  'autoEqModel': c.autoEqModel,
  'autoEqBands': [
    for (final b in c.autoEqBands)
      {'freqHz': b.freqHz, 'gainDb': b.gainDb, 'q': b.q, 'kind': b.kind},
  ],
  'drcEnabled': c.drcEnabled,
  'drcThresholdDb': c.drcThresholdDb,
  'drcRatio': c.drcRatio,
  'skipSilenceEnabled': c.skipSilenceEnabled,
  'silenceThresholdDb': c.silenceThresholdDb,
  'vocalRemoverEnabled': c.vocalRemoverEnabled,
  'monoDownmix': c.monoDownmix,
  'balance': c.balance,
  'microFadeMs': c.microFadeMs,
  'crossfadeMs': c.crossfadeMs,
  'gapless': c.gapless,
  'speed': c.speed,
  'pitchSemitones': c.pitchSemitones,
  'abStartMs': c.abLoop?.startMs.toInt(),
  'abEndMs': c.abLoop?.endMs.toInt(),
  'outputDeviceId': c.outputDeviceId,
  'bitPerfect': c.bitPerfect,
  'usbDacDirect': c.usbDacDirect,
  'spatialWidth': c.spatialWidth,
  'reverbMix': c.reverbMix,
};

rust.DspConfig dspConfigFromJson(
  Map<String, dynamic> json,
  rust.DspConfig fallback,
) {
  double d(String k, double def) => (json[k] as num?)?.toDouble() ?? def;
  bool b(String k, bool def) => json[k] as bool? ?? def;
  int i(String k, int def) => (json[k] as num?)?.toInt() ?? def;
  final eq = (json['eqBandsDb'] as List?)
      ?.cast<num>()
      .map((e) => e.toDouble())
      .toList();
  final bands = <rust.AutoEqBand>[];
  for (final raw in (json['autoEqBands'] as List?) ?? const []) {
    final m = raw as Map<String, dynamic>;
    bands.add(
      rust.AutoEqBand(
        freqHz: (m['freqHz'] as num).toDouble(),
        gainDb: (m['gainDb'] as num).toDouble(),
        q: (m['q'] as num).toDouble(),
        kind: (m['kind'] as String?) ?? 'PK',
      ),
    );
  }
  final abStart = (json['abStartMs'] as num?)?.toInt();
  final abEnd = (json['abEndMs'] as num?)?.toInt();
  return fallback.copyDsp(
    replayGainEnabled: b('replayGainEnabled', fallback.replayGainEnabled),
    targetLufs: d('targetLufs', fallback.targetLufs),
    preampDb: d('preampDb', fallback.preampDb),
    eqBandsDb: eq ?? fallback.eqBandsDb.toList(),
    autoEqModel: json['autoEqModel'] as String?,
    clearAutoEqModel: json['autoEqModel'] == null,
    autoEqBands: bands,
    drcEnabled: b('drcEnabled', fallback.drcEnabled),
    drcThresholdDb: d('drcThresholdDb', fallback.drcThresholdDb),
    drcRatio: d('drcRatio', fallback.drcRatio),
    skipSilenceEnabled: b('skipSilenceEnabled', fallback.skipSilenceEnabled),
    silenceThresholdDb: d('silenceThresholdDb', fallback.silenceThresholdDb),
    vocalRemoverEnabled: b('vocalRemoverEnabled', fallback.vocalRemoverEnabled),
    monoDownmix: b('monoDownmix', fallback.monoDownmix),
    balance: d('balance', fallback.balance),
    microFadeMs: i('microFadeMs', fallback.microFadeMs),
    crossfadeMs: i('crossfadeMs', fallback.crossfadeMs),
    gapless: b('gapless', fallback.gapless),
    speed: d('speed', fallback.speed),
    pitchSemitones: d('pitchSemitones', fallback.pitchSemitones),
    abLoop: abStart != null && abEnd != null
        ? rust.TimeRange(
            startMs: BigInt.from(abStart),
            endMs: BigInt.from(abEnd),
          )
        : null,
    clearAbLoop: abStart == null || abEnd == null,
    outputDeviceId: json['outputDeviceId'] as String?,
    clearOutputDevice: json['outputDeviceId'] == null,
    bitPerfect: b('bitPerfect', fallback.bitPerfect),
    usbDacDirect: b('usbDacDirect', fallback.usbDacDirect),
    spatialWidth: (json['spatialWidth'] as num?)?.toDouble(),
    clearSpatialWidth: json['spatialWidth'] == null,
    reverbMix: (json['reverbMix'] as num?)?.toDouble(),
    clearReverbMix: json['reverbMix'] == null,
  );
}

class DspPreset {
  const DspPreset(this.id, this.label, this.bands);
  final String id;
  final String label;
  final List<double> bands;
}

const dspPresets = <DspPreset>[
  DspPreset('flat', 'Flat', [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
  DspPreset('bass', 'Bass Boost', [7, 6, 4, 2, 0, 0, 0, 0, 1, 2]),
  DspPreset('vocal', 'Vocal', [-2, -1, 0, 2, 4, 4, 3, 2, 1, 0]),
  DspPreset('rock', 'Rock', [4, 3, 1, -1, -2, 1, 3, 4, 4, 3]),
  DspPreset('electronic', 'Electronic', [5, 4, 2, 0, -1, 1, 2, 3, 4, 4]),
];

class DspState {
  const DspState({
    required this.config,
    required this.filter,
    required this.properties,
    this.autoEqResults = const [],
    this.autoEqModelName,
    this.loading = false,
    this.applied = false,
    this.error,
    this.info,
  });

  final rust.DspConfig config;
  final String filter;
  final List<String> properties;
  final List<rust.AutoEqModel> autoEqResults;
  final String? autoEqModelName;
  final bool loading;
  final bool applied;
  final String? error;
  final String? info;

  DspState copyWith({
    rust.DspConfig? config,
    String? filter,
    List<String>? properties,
    List<rust.AutoEqModel>? autoEqResults,
    String? autoEqModelName,
    bool? loading,
    bool? applied,
    String? error,
    String? info,
  }) => DspState(
    config: config ?? this.config,
    filter: filter ?? this.filter,
    properties: properties ?? this.properties,
    autoEqResults: autoEqResults ?? this.autoEqResults,
    autoEqModelName: autoEqModelName ?? this.autoEqModelName,
    loading: loading ?? this.loading,
    applied: applied ?? this.applied,
    error: error,
    info: info ?? this.info,
  );
}

class DspController extends Notifier<DspState> {
  late CoreBridge _bridge;

  @override
  DspState build() {
    _bridge = ref.watch(coreBridgeProvider);
    final config = _bridge.dspDefaultConfig();
    return DspState(
      config: config,
      filter: _bridge.dspBuildFilter(config: config),
      properties: _bridge.dspBuildProperties(config: config),
    );
  }

  Future<void> load({bool applyToEngine = false}) async {
    try {
      final db = ref.read(appDatabaseProvider);
      final raw = await db.getSetting('dsp.config');
      if (raw == null) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final config = dspConfigFromJson(decoded, state.config);
      _setConfig(config, applied: true);
      if (applyToEngine) {
        await ref
            .read(audioEngineProvider)
            .applyDsp(
              config: state.config,
              filter: state.filter,
              properties: state.properties,
            );
      }
    } catch (error) {
      state = state.copyWith(error: 'Не удалось загрузить DSP: $error');
    }
  }

  void update(rust.DspConfig config) => _setConfig(config, applied: false);

  void applyPreset(List<double> bands) {
    _setConfig(state.config.copyDsp(eqBandsDb: bands), applied: false);
  }

  void _setConfig(rust.DspConfig config, {required bool applied}) {
    state = state.copyWith(
      config: config,
      filter: _bridge.dspBuildFilter(config: config),
      properties: _bridge.dspBuildProperties(config: config),
      applied: applied,
      error: null,
    );
  }

  Future<void> apply() async {
    final config = state.config;
    final filter = _bridge.dspBuildFilter(config: config);
    final properties = _bridge.dspBuildProperties(config: config);
    try {
      await ref
          .read(audioEngineProvider)
          .applyDsp(config: config, filter: filter, properties: properties);
      final db = ref.read(appDatabaseProvider);
      await db.setSetting('dsp.config', jsonEncode(dspConfigToJson(config)));
      await db.saveDspProfile(
        DbDspProfile(
          deviceId: config.outputDeviceId ?? 'default',
          presetId: null,
          autoEqModel: config.autoEqModel,
          replayGainTargetLufs: config.targetLufs,
          drcEnabled: config.drcEnabled,
          crossfadeMs: config.crossfadeMs,
          bitPerfect: config.bitPerfect,
        ),
      );
      state = state.copyWith(
        filter: filter,
        properties: properties,
        applied: true,
        error: null,
      );
    } catch (error) {
      state = state.copyWith(error: 'Ошибка применения DSP: $error');
    }
  }

  List<rust.AutoEqModel> searchAutoEq(String query, {int limit = 30}) {
    final results = _bridge.autoeqSearch(query: query, limit: limit);
    state = state.copyWith(autoEqResults: results, error: null);
    return results;
  }

  Future<void> selectAutoEq(rust.AutoEqModel model) async {
    state = state.copyWith(loading: true, error: null);
    final db = ref.read(appDatabaseProvider);
    try {
      rust.AutoEqProfile profile;
      try {
        final (mode, proxyPort) = _route();
        profile = await _bridge.autoeqFetchProfile(
          modelId: model.modelId,
          mode: mode,
          socksPort: proxyPort,
        );
        await db.saveAutoEqCache(
          modelId: model.modelId,
          name: model.name,
          source: model.source,
          bandsJson: jsonEncode({
            'preampDb': profile.preampDb,
            'raw': profile.raw,
            'bands': [
              for (final b in profile.bands)
                {
                  'freqHz': b.freqHz,
                  'gainDb': b.gainDb,
                  'q': b.q,
                  'kind': b.kind,
                },
            ],
          }),
        );
      } catch (networkError) {
        final cached = await db.autoEqCache(model.modelId);
        if (cached == null) rethrow;
        final decoded = jsonDecode(cached) as Map<String, dynamic>;
        final bands = <rust.AutoEqBand>[
          for (final raw in (decoded['bands'] as List? ?? const []))
            rust.AutoEqBand(
              freqHz: ((raw as Map)['freqHz'] as num).toDouble(),
              gainDb: (raw['gainDb'] as num).toDouble(),
              q: (raw['q'] as num).toDouble(),
              kind: raw['kind'] as String,
            ),
        ];
        profile = rust.AutoEqProfile(
          modelId: model.modelId,
          preampDb: (decoded['preampDb'] as num?)?.toDouble() ?? 0,
          bands: bands,
          raw: decoded['raw'] as String? ?? '',
        );
        state = state.copyWith(
          autoEqModelName: '${model.name} (кэш)',
          info: 'AutoEQ из кэша (сеть: $networkError)',
        );
      }
      final config = state.config.copyDsp(
        autoEqModel: model.modelId,
        autoEqBands: profile.bands,
        preampDb: profile.preampDb,
      );
      _setConfig(config, applied: false);
      state = state.copyWith(
        loading: false,
        autoEqModelName: state.autoEqModelName?.endsWith('(кэш)') == true
            ? state.autoEqModelName
            : model.name,
        autoEqResults: const [],
      );
      await apply();
    } catch (error) {
      state = state.copyWith(
        loading: false,
        error: 'AutoEQ ${model.name}: $error',
      );
    }
  }

  /// Persists the current 10-band EQ curve as a named preset in `eq_presets`.
  Future<void> saveCurrentPreset(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    try {
      await ref
          .read(appDatabaseProvider)
          .saveEqPreset(
            name: trimmed,
            bandsJson: jsonEncode(state.config.eqBandsDb.toList()),
            outputDeviceId: state.config.outputDeviceId,
          );
      state = state.copyWith(info: 'Пресет сохранён: $trimmed');
    } catch (error) {
      state = state.copyWith(error: 'Сохранение пресета: $error');
    }
  }

  void clearAutoEq() {
    _setConfig(
      state.config.copyDsp(clearAutoEqModel: true, autoEqBands: const []),
      applied: false,
    );
    state = state.copyWith(autoEqModelName: null);
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    return (
      proxyPort == null ? rust.VpnMode.directOnly : rust.VpnMode.auto,
      proxyPort,
    );
  }
}

final dspControllerProvider = NotifierProvider<DspController, DspState>(
  DspController.new,
);
