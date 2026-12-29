import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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

  @override
  Widget build(BuildContext context) {
    final dsp = ref.watch(dspControllerProvider);
    final controller = ref.read(dspControllerProvider.notifier);
    final cfg = dsp.config;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('DSP и эквалайзер')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _SectionCard(
            title: 'Цепочка обработки',
            subtitle:
                'Порядок: ReplayGain/LUFS → AutoEQ → 10-полосный EQ → DRC → Vocal Remover → Skip Silence → баланс. '
                'Фильтр строится в Rust-ядре и применяется к libmpv.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  key: const ValueKey('dsp-toggle-replay-gain'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('ReplayGain / LUFS-нормализация'),
                  subtitle: Text(
                    'Цель: ${cfg.targetLufs.toStringAsFixed(1)} LUFS',
                  ),
                  value: cfg.replayGainEnabled,
                  onChanged: (v) =>
                      controller.update(cfg.copyDsp(replayGainEnabled: v)),
                ),
                Slider(
                  min: -30,
                  max: -5,
                  divisions: 50,
                  value: cfg.targetLufs.clamp(-30, -5),
                  label: '${cfg.targetLufs.toStringAsFixed(1)} LUFS',
                  onChanged: (v) =>
                      controller.update(cfg.copyDsp(targetLufs: v.toDouble())),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('10-полосный эквалайзер / пресеты'),
                  subtitle: const Text(
                    'Предустановки ниже применяются мгновенно',
                  ),
                  value: false,
                  onChanged: null,
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final preset in dspPresets)
                      ActionChip(
                        key: ValueKey('dsp-preset-${preset.id}'),
                        label: Text(preset.label),
                        onPressed: () => controller.applyPreset(preset.bands),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                for (var i = 0; i < 10; i++)
                  Row(
                    children: [
                      SizedBox(
                        width: 46,
                        child: Text(
                          _bandLabels[i],
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          key: ValueKey('dsp-eq-$i'),
                          min: -12,
                          max: 12,
                          divisions: 48,
                          value:
                              (cfg.eqBandsDb.length > i
                                      ? cfg.eqBandsDb[i]
                                      : 0.0)
                                  .clamp(-12.0, 12.0),
                          label:
                              '${(cfg.eqBandsDb.length > i ? cfg.eqBandsDb[i] : 0).toStringAsFixed(1)} dB',
                          onChanged: (v) {
                            final bands = cfg.eqBandsDb.length == 10
                                ? cfg.eqBandsDb.toList()
                                : List<double>.filled(10, 0);
                            bands[i] = v.toDouble();
                            controller.update(cfg.copyDsp(eqBandsDb: bands));
                          },
                        ),
                      ),
                      SizedBox(
                        width: 52,
                        child: Text(
                          (cfg.eqBandsDb.length > i ? cfg.eqBandsDb[i] : 0)
                              .toStringAsFixed(1),
                          textAlign: TextAlign.right,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                    ],
                  ),
                Slider(
                  min: -24,
                  max: 24,
                  divisions: 96,
                  value: cfg.preampDb.clamp(-24, 24),
                  label: 'Preamp ${cfg.preampDb.toStringAsFixed(1)} dB',
                  onChanged: (v) =>
                      controller.update(cfg.copyDsp(preampDb: v.toDouble())),
                ),
                Text(
                  'Preamp: ${cfg.preampDb.toStringAsFixed(1)} dB',
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
          _SectionCard(
            title: 'AutoEQ (офлайн-индекс 5000+ моделей)',
            subtitle: 'Профиль ParametricEQ.txt загружается из AutoEq по требованию и кэшируется в профиле устройства.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (cfg.autoEqModel != null)
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Активный профиль: ${dsp.autoEqModelName ?? cfg.autoEqModel} '
                          '(${cfg.autoEqBands.length} полос)',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                      TextButton(
                        onPressed: controller.clearAutoEq,
                        child: const Text('Сбросить'),
                      ),
                    ],
                  ),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('dsp-autoeq-search-field'),
                        controller: _autoEqController,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'Наушники: Sony WH-1000XM5, HD 650…',
                        ),
                        onSubmitted: (_) => _searchAutoEq(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      key: const ValueKey('dsp-autoeq-search-button'),
                      onPressed: _searchAutoEq,
                      icon: const Icon(Icons.search_rounded, size: 18),
                      label: const Text('Найти'),
                    ),
                  ],
                ),
                if (dsp.loading)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                for (final model in dsp.autoEqResults.take(20))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      model.name,
                      style: const TextStyle(fontSize: 13),
                    ),
                    subtitle: Text(
                      [
                        model.source,
                        model.rig,
                      ].where((e) => e.trim().isNotEmpty).join(' · '),
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    trailing: const Icon(Icons.tune_rounded, size: 18),
                    onTap: () => controller.selectAutoEq(model),
                  ),
              ],
            ),
          ),
          _SectionCard(
            title: 'Динамика, тишина и вокал',
            child: Column(
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('DRC (компрессор)'),
                  subtitle: Text(
                    'Порог ${cfg.drcThresholdDb.toStringAsFixed(0)} dB · '
                    'ratio ${cfg.drcRatio.toStringAsFixed(1)}',
                  ),
                  value: cfg.drcEnabled,
                  onChanged: (v) =>
                      controller.update(cfg.copyDsp(drcEnabled: v)),
                ),
                Slider(
                  min: -60,
                  max: 0,
                  divisions: 60,
                  value: cfg.drcThresholdDb.clamp(-60, 0),
                  label: '${cfg.drcThresholdDb.toStringAsFixed(0)} dB',
                  onChanged: (v) => controller.update(
                    cfg.copyDsp(drcThresholdDb: v.toDouble()),
                  ),
                ),
                Slider(
                  min: 1,
                  max: 20,
                  divisions: 38,
                  value: cfg.drcRatio.clamp(1, 20),
                  label: '${cfg.drcRatio.toStringAsFixed(1)}:1',
                  onChanged: (v) =>
                      controller.update(cfg.copyDsp(drcRatio: v.toDouble())),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Пропуск тишины'),
                  subtitle: Text(
                    'Порог ${cfg.silenceThresholdDb.toStringAsFixed(0)} dB',
                  ),
                  value: cfg.skipSilenceEnabled,
                  onChanged: (v) =>
                      controller.update(cfg.copyDsp(skipSilenceEnabled: v)),
                ),
                Slider(
                  min: -80,
                  max: -10,
                  divisions: 70,
                  value: cfg.silenceThresholdDb.clamp(-80, -10),
                  label: '${cfg.silenceThresholdDb.toStringAsFixed(0)} dB',
                  onChanged: (v) => controller.update(
                    cfg.copyDsp(silenceThresholdDb: v.toDouble()),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Vocal Remover (инверсия центра)'),
                  value: cfg.vocalRemoverEnabled,
                  onChanged: (v) =>
                      controller.update(cfg.copyDsp(vocalRemoverEnabled: v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Моно-даунмикс'),
                  value: cfg.monoDownmix,
                  onChanged: (v) =>
                      controller.update(cfg.copyDsp(monoDownmix: v)),
                ),
                Row(
                  children: [
                    const Text('Баланс', style: TextStyle(fontSize: 12)),
                    Expanded(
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
                    SizedBox(
                      width: 42,
                      child: Text(
                        cfg.balance.toStringAsFixed(2),
                        textAlign: TextAlign.right,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          _SectionCard(
            title: 'Темп, переходы и вывод',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const SizedBox(
                      width: 82,
                      child: Text('Скорость', style: TextStyle(fontSize: 12)),
                    ),
                    Expanded(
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
                    SizedBox(
                      width: 44,
                      child: Text(
                        '${cfg.speed.toStringAsFixed(2)}×',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    const SizedBox(
                      width: 82,
                      child: Text('Тон', style: TextStyle(fontSize: 12)),
                    ),
                    Expanded(
                      child: Slider(
                        min: -12,
                        max: 12,
                        divisions: 48,
                        value: cfg.pitchSemitones.clamp(-12, 12),
                        label: '${cfg.pitchSemitones.toStringAsFixed(1)} пт',
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(pitchSemitones: v.toDouble()),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 44,
                      child: Text(
                        cfg.pitchSemitones.toStringAsFixed(1),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _deviceController,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'ID аудиовыхода (опционально)',
                        ),
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(
                            outputDeviceId: v.trim().isEmpty ? null : v.trim(),
                            clearOutputDevice: v.trim().isEmpty,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _abStartController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'A-B начало, сек',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _abEndController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'A-B конец, сек',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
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
                                startMs: BigInt.from((start * 1000).round()),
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
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Crossfade: ${cfg.crossfadeMs} мс',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Slider(
                        min: 0,
                        max: 3000,
                        divisions: 30,
                        value: cfg.crossfadeMs.clamp(0, 3000).toDouble(),
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(crossfadeMs: v.round()),
                        ),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Micro-fade: ${cfg.microFadeMs} мс',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Slider(
                        min: 50,
                        max: 500,
                        divisions: 18,
                        value: cfg.microFadeMs.clamp(50, 500).toDouble(),
                        onChanged: (v) => controller.update(
                          cfg.copyDsp(microFadeMs: v.round()),
                        ),
                      ),
                    ),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Gapless'),
                  value: cfg.gapless,
                  onChanged: (v) => controller.update(cfg.copyDsp(gapless: v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Bit-perfect (WASAPI exclusive / AudioTrack direct)',
                  ),
                  value: cfg.bitPerfect,
                  onChanged: (v) =>
                      controller.update(cfg.copyDsp(bitPerfect: v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('USB DAC Direct (Android AAudio)'),
                  value: cfg.usbDacDirect,
                  onChanged: (v) =>
                      controller.update(cfg.copyDsp(usbDacDirect: v)),
                ),
              ],
            ),
          ),
          _SectionCard(
            title: 'Итоговый фильтр libmpv',
            child: SelectableText(
              dsp.filter.isEmpty ? '(пусто — обработка отключена)' : dsp.filter,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 11.5,
                color: scheme.secondary,
              ),
            ),
          ),
          if (dsp.error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                dsp.error!,
                style: const TextStyle(color: Colors.redAccent, fontSize: 12),
              ),
            ),
          FilledButton.icon(
            key: const ValueKey('dsp-apply'),
            onPressed: controller.apply,
            icon: Icon(
              dsp.applied ? Icons.check_circle_rounded : Icons.tune_rounded,
            ),
            label: Text(
              dsp.applied ? 'Применено к плееру' : 'Применить к плееру',
            ),
          ),
          const SizedBox(height: 12),
          _SectionCard(
            title: 'Пресеты эквалайзера',
            subtitle:
                'Сохранение текущей 10-полосной кривой в таблицу eq_presets.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('dsp-preset-name'),
                        controller: _presetNameController,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Название пресета',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      key: const ValueKey('dsp-preset-save'),
                      onPressed: () => controller.saveCurrentPreset(
                        _presetNameController.text,
                      ),
                      child: const Text('Сохранить'),
                    ),
                  ],
                ),
                if (dsp.info != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      dsp.info!,
                      key: const ValueKey('dsp-info'),
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _searchAutoEq() {
    ref
        .read(dspControllerProvider.notifier)
        .searchAutoEq(_autoEqController.text, limit: 30);
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, this.subtitle, required this.child});

  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: const Color(0xFF0B0F17),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle!,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: Colors.white.withValues(alpha: 0.55),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              child,
            ],
          ),
        ),
      ),
    );
  }
}
