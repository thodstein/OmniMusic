import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../src/rust/api.dart' as rust;
import 'dsp_controller.dart';

const _bandLabels = [
  '31',
  '62',
  '125',
  '250',
  '500',
  '1k',
  '2k',
  '4k',
  '8k',
  '16k',
];

class DspPage extends ConsumerStatefulWidget {
  const DspPage({super.key});

  @override
  ConsumerState<DspPage> createState() => _DspPageState();
}

class _DspPageState extends ConsumerState<DspPage> {
  final _autoEqController = TextEditingController();
  final _deviceController = TextEditingController();
  final _abStartController = TextEditingController();
  final _abEndController = TextEditingController();
  final _presetNameController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await ref.read(dspControllerProvider.notifier).load();
      final cfg = ref.read(dspControllerProvider).config;
      if (!mounted) return;
      _deviceController.text = cfg.outputDeviceId ?? '';
      _abStartController.text = ((cfg.abLoop?.startMs.toInt() ?? 0) / 1000)
          .toStringAsFixed(0);
      _abEndController.text = ((cfg.abLoop?.endMs.toInt() ?? 0) / 1000)
          .toStringAsFixed(0);
    });
  }

  @override
  void dispose() {
    _autoEqController.dispose();
    _deviceController.dispose();
    _abStartController.dispose();
    _abEndController.dispose();
    _presetNameController.dispose();
    super.dispose();
  }

  String _presetName(List<double> bands) {
    for (final preset in dspPresets) {
      if (preset.bands.length != bands.length) continue;
      var matches = true;
      for (var i = 0; i < preset.bands.length; i++) {
        if ((preset.bands[i] - bands[i]).abs() > 0.05) {
          matches = false;
          break;
        }
      }
      if (matches) return preset.label;
    }
    return context.tr('Пользовательский');
  }

  String _signed(double value, {String unit = ''}) {
    final sign = value > 0 ? '+' : '';
    return '$sign${value.toStringAsFixed(1)}$unit';
  }

  @override
  Widget build(BuildContext context) {
    final dsp = ref.watch(dspControllerProvider);
    final controller = ref.read(dspControllerProvider.notifier);
    final cfg = dsp.config;
    final scheme = Theme.of(context).colorScheme;
    final bands = cfg.eqBandsDb.length == 10
        ? cfg.eqBandsDb
        : List<double>.filled(10, 0);
    final presetName = _presetName(bands);

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final side = math.max(OmniSpace.lg, (constraints.maxWidth - 840) / 2);
          return ListView(
            key: const PageStorageKey('dsp-scroll'),
            scrollCacheExtent: const ScrollCacheExtent.pixels(900),
            padding: EdgeInsets.fromLTRB(
              side,
              OmniSpace.sm,
              side,
              OmniSpace.huge,
            ),
            children: [
              _DspHero(
                presetName: presetName,
                applied: dsp.applied,
                onApply: controller.apply,
              ),
              if (dsp.error != null) ...[
                const SizedBox(height: OmniSpace.md),
                _Banner(
                  text: context.tr(dsp.error!),
                  color: scheme.error,
                  icon: Icons.error_outline_rounded,
                ),
              ],
              _SectionLabel(context.tr('Цепочка обработки')),
              _GlassCard(
                title: context.tr('Цепочка обработки'),
                subtitle: context.tr(
                  'Порядок: ReplayGain/LUFS → AutoEQ → 10-полосный EQ → DRC → Vocal Remover → Skip Silence → баланс. '
                  'Фильтр строится в Rust-ядре и применяется к libmpv.',
                ),
                icon: Icons.graphic_eq_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SwitchListTile(
                      key: const ValueKey('dsp-toggle-replay-gain'),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(OmniRadii.lg),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: OmniSpace.xxs,
                      ),
                      minTileHeight: 64,
                      secondary: const _IconBadge(
                        icon: Icons.multitrack_audio_rounded,
                        size: 42,
                      ),
                      title: Text(
                        context.tr('ReplayGain / LUFS-нормализация'),
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: Text(
                        context.trArgs('Цель: {0} LUFS', [
                          cfg.targetLufs.toStringAsFixed(1),
                        ]),
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      value: cfg.replayGainEnabled,
                      onChanged: (v) =>
                          controller.update(cfg.copyDsp(replayGainEnabled: v)),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    _SliderRow(
                      label: context.tr('Цель LUFS'),
                      valueLabel: '${cfg.targetLufs.toStringAsFixed(1)} LUFS',
                      child: Slider(
                        min: -30,
                        max: -5,
                        divisions: 50,
                        value: cfg.targetLufs.clamp(-30, -5),
                        label: '${cfg.targetLufs.toStringAsFixed(1)} LUFS',
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(targetLufs: v.toDouble()),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _SectionLabel(context.tr('Эквалайзер')),
              _GlassCard(
                title: context.tr('10-полосный эквалайзер / пресеты'),
                subtitle: context.tr('Предустановки применяются мгновенно'),
                icon: Icons.tune_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _PresetHeader(
                      presetName: presetName,
                      subtitle: context.tr('10 полос · 31 Гц — 16 кГц'),
                    ),
                    const SizedBox(height: OmniSpace.md),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      children: [
                        for (final preset in dspPresets)
                          ChoiceChip(
                            key: ValueKey('dsp-preset-${preset.id}'),
                            showCheckmark: false,
                            label: Text(preset.label),
                            selected: presetName == preset.label,
                            onSelected: (_) =>
                                controller.applyPreset(preset.bands),
                          ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    for (var i = 0; i < 10; i++)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 42,
                              child: Text(
                                _bandLabels[i],
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Slider(
                                key: ValueKey('dsp-eq-$i'),
                                min: -12,
                                max: 12,
                                divisions: 48,
                                value: bands[i].clamp(-12.0, 12.0),
                                label: '${bands[i].toStringAsFixed(1)} dB',
                                onChanged: (v) {
                                  final updated = bands.toList();
                                  updated[i] = v.toDouble();
                                  controller.update(
                                    cfg.copyDsp(eqBandsDb: updated),
                                  );
                                },
                              ),
                            ),
                            SizedBox(
                              width: 74,
                              child: Container(
                                alignment: Alignment.centerRight,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: OmniSpace.xs,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: _fieldFill(context),
                                  borderRadius: BorderRadius.circular(
                                    OmniRadii.sm,
                                  ),
                                  border: Border.all(
                                    color: _cardBorder(context),
                                  ),
                                ),
                                child: Text(
                                  _signed(bands[i], unit: ' dB'),
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: OmniSpace.md),
                    _SliderRow(
                      label: 'Preamp: ${cfg.preampDb.toStringAsFixed(1)} dB',
                      valueLabel: _signed(cfg.preampDb, unit: ' dB'),
                      child: Slider(
                        min: -24,
                        max: 24,
                        divisions: 96,
                        value: cfg.preampDb.clamp(-24, 24),
                        label: 'Preamp ${cfg.preampDb.toStringAsFixed(1)} dB',
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(preampDb: v.toDouble()),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const _SectionLabel('AutoEQ'),
              _GlassCard(
                title: context.tr('AutoEQ (офлайн-индекс 5000+ моделей)'),
                subtitle: context.tr(
                  'Профиль ParametricEQ.txt загружается из AutoEq по требованию и кэшируется в профиле устройства.',
                ),
                icon: Icons.headphones_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (cfg.autoEqModel != null) ...[
                      _InfoBox(
                        icon: Icons.headphones_battery_rounded,
                        color: scheme.secondary,
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                context.trArgs(
                                  'Активный профиль: {0} ({1} полос)',
                                  [
                                    dsp.autoEqModelName ?? cfg.autoEqModel,
                                    cfg.autoEqBands.length,
                                  ],
                                ),
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: controller.clearAutoEq,
                              child: Text(context.tr('Сбросить')),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: OmniSpace.md),
                    ],
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('dsp-autoeq-search-field'),
                            controller: _autoEqController,
                            decoration: InputDecoration(
                              isDense: true,
                              prefixIcon: const Icon(
                                Icons.search_rounded,
                                size: 18,
                              ),
                              hintText: context.tr(
                                'Наушники: Sony WH-1000XM5, HD 650…',
                              ),
                            ),
                            onSubmitted: (_) => _searchAutoEq(),
                          ),
                        ),
                        const SizedBox(width: OmniSpace.sm),
                        FilledButton.icon(
                          key: const ValueKey('dsp-autoeq-search-button'),
                          onPressed: _searchAutoEq,
                          icon: const Icon(Icons.search_rounded, size: 18),
                          label: Text(context.tr('Найти')),
                        ),
                      ],
                    ),
                    if (dsp.loading)
                      const Padding(
                        padding: EdgeInsets.all(OmniSpace.md),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    if (dsp.autoEqResults.isNotEmpty) ...[
                      const SizedBox(height: OmniSpace.sm),
                      for (final model in dsp.autoEqResults.take(20))
                        _AutoEqResultRow(
                          title: model.name,
                          subtitle: [
                            model.source,
                            model.rig,
                          ].where((e) => e.trim().isNotEmpty).join(' · '),
                          onTap: () => controller.selectAutoEq(model),
                        ),
                    ],
                  ],
                ),
              ),
              _SectionLabel(context.tr('Динамика и тишина')),
              _GlassCard(
                title: context.tr('Динамика, тишина и вокал'),
                icon: Icons.dynamic_feed_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _ToggleTile(
                      icon: Icons.compress_rounded,
                      title: context.tr('DRC (компрессор)'),
                      subtitle: context.trArgs('Порог {0} dB · ratio {1}', [
                        cfg.drcThresholdDb.toStringAsFixed(0),
                        cfg.drcRatio.toStringAsFixed(1),
                      ]),
                      value: cfg.drcEnabled,
                      onChanged: (v) =>
                          controller.update(cfg.copyDsp(drcEnabled: v)),
                    ),
                    _SliderRow(
                      label: context.tr('Порог компрессора'),
                      valueLabel: '${cfg.drcThresholdDb.toStringAsFixed(0)} dB',
                      child: Slider(
                        min: -60,
                        max: 0,
                        divisions: 60,
                        value: cfg.drcThresholdDb.clamp(-60, 0),
                        label: '${cfg.drcThresholdDb.toStringAsFixed(0)} dB',
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(drcThresholdDb: v.toDouble()),
                        ),
                      ),
                    ),
                    _SliderRow(
                      label: context.tr('Степень сжатия'),
                      valueLabel: '${cfg.drcRatio.toStringAsFixed(1)}:1',
                      child: Slider(
                        min: 1,
                        max: 20,
                        divisions: 38,
                        value: cfg.drcRatio.clamp(1, 20),
                        label: '${cfg.drcRatio.toStringAsFixed(1)}:1',
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(drcRatio: v.toDouble()),
                        ),
                      ),
                    ),
                    const _CardDivider(),
                    _ToggleTile(
                      icon: Icons.fast_forward_rounded,
                      title: context.tr('Пропуск тишины'),
                      subtitle: context.trArgs('Порог {0} dB', [
                        cfg.silenceThresholdDb.toStringAsFixed(0),
                      ]),
                      value: cfg.skipSilenceEnabled,
                      onChanged: (v) =>
                          controller.update(cfg.copyDsp(skipSilenceEnabled: v)),
                    ),
                    _SliderRow(
                      label: context.tr('Порог тишины'),
                      valueLabel:
                          '${cfg.silenceThresholdDb.toStringAsFixed(0)} dB',
                      child: Slider(
                        min: -80,
                        max: -10,
                        divisions: 70,
                        value: cfg.silenceThresholdDb.clamp(-80, -10),
                        label:
                            '${cfg.silenceThresholdDb.toStringAsFixed(0)} dB',
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(silenceThresholdDb: v.toDouble()),
                        ),
                      ),
                    ),
                    const _CardDivider(),
                    _ToggleTile(
                      icon: Icons.record_voice_over_rounded,
                      title: context.tr('Vocal Remover (инверсия центра)'),
                      value: cfg.vocalRemoverEnabled,
                      onChanged: (v) => controller.update(
                        cfg.copyDsp(vocalRemoverEnabled: v),
                      ),
                    ),
                    _ToggleTile(
                      icon: Icons.speaker_rounded,
                      title: context.tr('Моно-даунмикс'),
                      value: cfg.monoDownmix,
                      onChanged: (v) =>
                          controller.update(cfg.copyDsp(monoDownmix: v)),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    _SliderRow(
                      label: context.tr('Баланс'),
                      valueLabel: cfg.balance.toStringAsFixed(2),
                      child: Slider(
                        min: -1,
                        max: 1,
                        value: cfg.balance.clamp(-1, 1),
                        label: cfg.balance.toStringAsFixed(2),
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(balance: v.toDouble()),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _SectionLabel(context.tr('Темп и вывод')),
              _GlassCard(
                title: context.tr('Темп, переходы и вывод'),
                icon: Icons.speed_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _SliderRow(
                      label: context.tr('Скорость'),
                      valueLabel: '${cfg.speed.toStringAsFixed(2)}×',
                      child: Slider(
                        min: 0.5,
                        max: 2.0,
                        divisions: 30,
                        value: cfg.speed.clamp(0.5, 2.0),
                        label: '${cfg.speed.toStringAsFixed(2)}×',
                        onChanged: (v) =>
                            controller.update(cfg.copyDsp(speed: v.toDouble())),
                      ),
                    ),
                    _SliderRow(
                      label: context.tr('Тон'),
                      valueLabel: context.trArgs('{0} пт', [
                        cfg.pitchSemitones.toStringAsFixed(1),
                      ]),
                      child: Slider(
                        min: -12,
                        max: 12,
                        divisions: 48,
                        value: cfg.pitchSemitones.clamp(-12, 12),
                        label: context.trArgs('{0} пт', [
                          cfg.pitchSemitones.toStringAsFixed(1),
                        ]),
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(pitchSemitones: v.toDouble()),
                        ),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    TextField(
                      controller: _deviceController,
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(
                          Icons.speaker_group_rounded,
                          size: 18,
                        ),
                        labelText: context.tr('ID аудиовыхода (опционально)'),
                      ),
                      onChanged: (v) => controller.update(
                        cfg.copyDsp(
                          outputDeviceId: v.trim().isEmpty ? null : v.trim(),
                          clearOutputDevice: v.trim().isEmpty,
                        ),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.md),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _abStartController,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr('A-B начало, сек'),
                            ),
                          ),
                        ),
                        const SizedBox(width: OmniSpace.sm),
                        Expanded(
                          child: TextField(
                            controller: _abEndController,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: context.tr('A-B конец, сек'),
                            ),
                          ),
                        ),
                        const SizedBox(width: OmniSpace.sm),
                        OutlinedButton(
                          onPressed: () {
                            final start = double.tryParse(
                              _abStartController.text.trim(),
                            );
                            final end = double.tryParse(
                              _abEndController.text.trim(),
                            );
                            if (start == null || end == null || end <= start) {
                              controller.update(cfg.copyDsp(clearAbLoop: true));
                            } else {
                              controller.update(
                                cfg.copyDsp(
                                  abLoop: rust.TimeRange(
                                    startMs: BigInt.from(
                                      (start * 1000).round(),
                                    ),
                                    endMs: BigInt.from((end * 1000).round()),
                                  ),
                                ),
                              );
                            }
                          },
                          child: const Text('A-B'),
                        ),
                      ],
                    ),
                    const _CardDivider(),
                    _SliderRow(
                      label: context.trArgs('Crossfade: {0} мс', [
                        cfg.crossfadeMs,
                      ]),
                      valueLabel: context.trArgs('{0} мс', [cfg.crossfadeMs]),
                      child: Slider(
                        min: 0,
                        max: 12000,
                        divisions: 24,
                        value: cfg.crossfadeMs.clamp(0, 12000).toDouble(),
                        label: context.trArgs('{0} мс', [cfg.crossfadeMs]),
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(crossfadeMs: v.round()),
                        ),
                      ),
                    ),
                    _SliderRow(
                      label: context.trArgs('Micro-fade: {0} мс', [
                        cfg.microFadeMs,
                      ]),
                      valueLabel: context.trArgs('{0} мс', [cfg.microFadeMs]),
                      child: Slider(
                        min: 5,
                        max: 30,
                        divisions: 25,
                        value: cfg.microFadeMs.clamp(5, 30).toDouble(),
                        label: context.trArgs('{0} мс', [cfg.microFadeMs]),
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(microFadeMs: v.round()),
                        ),
                      ),
                    ),
                    _SliderRow(
                      label: context.trArgs(
                        'Пространственный звук (ширина): {0}%',
                        [((cfg.spatialWidth ?? 0) * 100).round()],
                      ),
                      valueLabel: '${((cfg.spatialWidth ?? 0) * 100).round()}%',
                      child: Slider(
                        key: const ValueKey('dsp-spatial-width'),
                        min: 0,
                        max: 1,
                        divisions: 20,
                        value: (cfg.spatialWidth ?? 0).clamp(0, 1).toDouble(),
                        label: '${((cfg.spatialWidth ?? 0) * 100).round()}%',
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(
                            spatialWidth: v <= 0.001 ? null : v,
                            clearSpatialWidth: v <= 0.001,
                          ),
                        ),
                      ),
                    ),
                    _SliderRow(
                      label: context.trArgs('Реверберация: {0}%', [
                        ((cfg.reverbMix ?? 0) * 100).round(),
                      ]),
                      valueLabel: '${((cfg.reverbMix ?? 0) * 100).round()}%',
                      child: Slider(
                        key: const ValueKey('dsp-reverb-mix'),
                        min: 0,
                        max: 1,
                        divisions: 20,
                        value: (cfg.reverbMix ?? 0).clamp(0, 1).toDouble(),
                        label: '${((cfg.reverbMix ?? 0) * 100).round()}%',
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(
                            reverbMix: v <= 0.001 ? null : v,
                            clearReverbMix: v <= 0.001,
                          ),
                        ),
                      ),
                    ),
                    const _CardDivider(),
                    _ToggleTile(
                      icon: Icons.all_inclusive_rounded,
                      title: 'Gapless',
                      value: cfg.gapless,
                      onChanged: (v) =>
                          controller.update(cfg.copyDsp(gapless: v)),
                    ),
                    _ToggleTile(
                      icon: Icons.high_quality_rounded,
                      title:
                          'Bit-perfect (WASAPI exclusive / AudioTrack direct)',
                      value: cfg.bitPerfect,
                      onChanged: (v) =>
                          controller.update(cfg.copyDsp(bitPerfect: v)),
                    ),
                    _ToggleTile(
                      icon: Icons.usb_rounded,
                      title: 'USB DAC Direct (Android AAudio)',
                      value: cfg.usbDacDirect,
                      onChanged: (v) =>
                          controller.update(cfg.copyDsp(usbDacDirect: v)),
                    ),
                  ],
                ),
              ),
              _SectionLabel(context.tr('Итоговый фильтр')),
              _GlassCard(
                title: context.tr('Итоговый фильтр libmpv'),
                icon: Icons.terminal_rounded,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(OmniSpace.md),
                  decoration: BoxDecoration(
                    color: _isDark(context)
                        ? Colors.black.withValues(alpha: 0.35)
                        : scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(OmniRadii.lg),
                    border: Border.all(color: _cardBorder(context)),
                  ),
                  child: SelectableText(
                    dsp.filter.isEmpty
                        ? context.tr('(пусто — обработка отключена)')
                        : dsp.filter,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      height: 1.4,
                      color: scheme.secondary,
                    ),
                  ),
                ),
              ),
              _SectionLabel(context.tr('Пресеты')),
              _GlassCard(
                title: context.tr('Пресеты эквалайзера'),
                subtitle: context.tr(
                  'Сохранение текущей 10-полосной кривой в таблицу eq_presets.',
                ),
                icon: Icons.bookmark_add_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('dsp-preset-name'),
                            controller: _presetNameController,
                            decoration: InputDecoration(
                              isDense: true,
                              prefixIcon: const Icon(
                                Icons.edit_rounded,
                                size: 18,
                              ),
                              labelText: context.tr('Название пресета'),
                            ),
                          ),
                        ),
                        const SizedBox(width: OmniSpace.sm),
                        OutlinedButton(
                          key: const ValueKey('dsp-preset-save'),
                          onPressed: () => controller.saveCurrentPreset(
                            _presetNameController.text,
                          ),
                          child: Text(context.tr('Сохранить')),
                        ),
                      ],
                    ),
                    if (dsp.info != null)
                      Padding(
                        padding: const EdgeInsets.only(top: OmniSpace.sm),
                        child: Text(
                          context.tr(dsp.info!),
                          key: const ValueKey('dsp-info'),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.secondary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _searchAutoEq() {
    ref
        .read(dspControllerProvider.notifier)
        .searchAutoEq(_autoEqController.text, limit: 30);
  }
}

bool _isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

Color _cardFill(BuildContext context) {
  final dark = _isDark(context);
  return dark
      ? Colors.white.withValues(alpha: 0.06)
      : Colors.white.withValues(alpha: 0.76);
}

Color _cardBorder(BuildContext context) {
  final dark = _isDark(context);
  return dark
      ? Colors.white.withValues(alpha: 0.08)
      : Colors.black.withValues(alpha: 0.08);
}

Color _fieldFill(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return _isDark(context)
      ? Colors.white.withValues(alpha: 0.05)
      : scheme.surfaceContainerLow;
}

class _DspHero extends StatelessWidget {
  const _DspHero({
    required this.presetName,
    required this.applied,
    required this.onApply,
  });

  final String presetName;
  final bool applied;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.primary,
              isDark ? 0.42 : 0.26,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              const Color(0xFF1D2B4D),
              isDark ? 0.50 : 0.16,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.secondary,
              isDark ? 0.30 : 0.18,
            )!,
          ],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -28,
            top: -40,
            child: IgnorePointer(
              child: Container(
                width: 150,
                height: 150,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
              ),
            ),
          ),
          Positioned(
            right: 14,
            bottom: -16,
            child: IgnorePointer(
              child: Icon(
                Icons.graphic_eq_rounded,
                size: 110,
                color: Colors.white.withValues(alpha: 0.08),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(OmniSpace.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                      child: const Icon(
                        Icons.graphic_eq_rounded,
                        size: 22,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    Expanded(
                      child: Text(
                        context.tr('DSP и эквалайзер'),
                        style: TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.6,
                          height: 1.1,
                          color: foreground,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.sm),
                Text(
                  context.tr(
                    'Цепочка обработки · 10 полос · AutoEQ · DRC · Crossfade',
                  ),
                  style: TextStyle(
                    fontSize: 13,
                    color: foreground.withValues(alpha: 0.78),
                  ),
                ),
                const SizedBox(height: OmniSpace.md),
                Wrap(
                  spacing: OmniSpace.sm,
                  runSpacing: OmniSpace.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _HeroPill(icon: Icons.tune_rounded, label: presetName),
                    _HeroPill(
                      icon: applied
                          ? Icons.check_circle_rounded
                          : Icons.pending_outlined,
                      label: applied
                          ? context.tr('Применено')
                          : context.tr('Не применено'),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.lg),
                _GradientButton(
                  key: const ValueKey('dsp-apply'),
                  onPressed: onApply,
                  icon: applied
                      ? Icons.check_circle_rounded
                      : Icons.tune_rounded,
                  label: applied
                      ? context.tr('Применено к плееру')
                      : context.tr('Применить к плееру'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroPill extends StatelessWidget {
  const _HeroPill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: OmniSpace.md,
        vertical: OmniSpace.xs,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        color: foreground.withValues(alpha: 0.14),
        border: Border.all(color: foreground.withValues(alpha: 0.10)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: foreground),
          const SizedBox(width: OmniSpace.xs),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        OmniSpace.xs,
        OmniSpace.xxl,
        OmniSpace.xs,
        OmniSpace.sm,
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 12,
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: OmniSpace.sm),
          Text(
            text.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _GlassCard extends StatelessWidget {
  const _GlassCard({
    required this.title,
    this.subtitle,
    this.icon,
    required this.child,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.xl),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: isDark ? 0.075 : 0.82),
            Colors.white.withValues(alpha: isDark ? 0.045 : 0.66),
          ],
        ),
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        border: Border.all(color: _cardBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (icon != null) ...[
                _IconBadge(icon: icon!),
                const SizedBox(width: OmniSpace.md),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        height: 1.25,
                        color: scheme.onSurface,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: OmniSpace.xs),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.4,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.lg),
          child,
        ],
      ),
    );
  }
}

class _PresetHeader extends StatelessWidget {
  const _PresetHeader({required this.presetName, required this.subtitle});

  final String presetName;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                presetName,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                  height: 1.15,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _IconBadge extends StatelessWidget {
  const _IconBadge({required this.icon, this.size = 44});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.md + 2),
        color: scheme.primary.withValues(alpha: 0.16),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.18)),
      ),
      child: Icon(icon, size: size * 0.48, color: scheme.primary),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueLabel,
    required this.child,
  });

  final String label;
  final String valueLabel;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              valueLabel,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: scheme.secondary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        child,
      ],
    );
  }
}

class _ToggleTile extends StatelessWidget {
  const _ToggleTile({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SwitchListTile(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(OmniRadii.lg),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: OmniSpace.xxs),
      minTileHeight: 60,
      secondary: _IconBadge(icon: icon, size: 42),
      title: Text(
        title,
        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
      value: value,
      onChanged: onChanged,
    );
  }
}

class _AutoEqResultRow extends StatelessWidget {
  const _AutoEqResultRow({
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: OmniSpace.xs),
      child: Material(
        color: _cardFill(context),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: OmniSpace.md,
              vertical: OmniSpace.sm,
            ),
            child: Row(
              children: [
                _IconBadge(icon: Icons.headphones_rounded, size: 36),
                const SizedBox(width: OmniSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                Icon(
                  Icons.tune_rounded,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoBox extends StatelessWidget {
  const _InfoBox({
    required this.icon,
    required this.color,
    required this.child,
  });

  final IconData icon;
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _CardDivider extends StatelessWidget {
  const _CardDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1,
      margin: const EdgeInsets.symmetric(vertical: OmniSpace.md),
      color: _cardBorder(context),
    );
  }
}

class _GradientButton extends StatelessWidget {
  const _GradientButton({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.label,
  });

  final VoidCallback? onPressed;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final ink = enabled
        ? scheme.onPrimary
        : scheme.onSurface.withValues(alpha: 0.38);
    final gradient = enabled
        ? LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [scheme.primary, scheme.secondary],
          )
        : LinearGradient(
            colors: [
              scheme.onSurface.withValues(alpha: 0.12),
              scheme.onSurface.withValues(alpha: 0.12),
            ],
          );
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        child: Container(
          constraints: const BoxConstraints(minHeight: 46),
          padding: const EdgeInsets.symmetric(horizontal: OmniSpace.xl),
          decoration: BoxDecoration(
            gradient: gradient,
            borderRadius: BorderRadius.circular(OmniRadii.pill),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: ink),
              const SizedBox(width: OmniSpace.sm),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.color, required this.icon});

  final String text;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12.2))),
        ],
      ),
    );
  }
}
