import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/artwork_palette.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../../widgets/aurora_backdrop.dart';
import '../../widgets/media_tile.dart';
import '../../widgets/omni_artwork.dart';
import '../../widgets/section_shelf.dart';
import '../dsp/dsp_controller.dart';
import '../player/player_controller.dart';
import '../playlists/smart_rules.dart';
import '../settings/sources_controller.dart';
import 'wave_controller.dart';

String _smartPlaylistSummary(
  String? raw, {
  String Function(String source)? tr,
  String Function(String template, List<Object?> args)? trArgs,
}) {
  if (!isRulesetV1Json(raw)) {
    final trimmed = raw?.trim() ?? '';
    return trimmed.isEmpty ? '{}' : trimmed;
  }
  final ruleset = SmartRuleset.tryDecodeStrict(raw);
  if (ruleset == null) {
    const message = 'Правила нового формата содержат ошибку';
    return tr == null ? message : tr(message);
  }
  return describeSmartRuleset(ruleset, tr: tr, trArgs: trArgs);
}

/// Curated one-tap «Моя волна» presets. Each preset sets mood, vocal mode and discovery
/// ratio (and a sensible history window) so the tuner is usable without fine-tuning.
class _WavePreset {
  const _WavePreset({
    required this.id,
    required this.label,
    required this.icon,
    required this.mood,
    required this.vocalMode,
    required this.discoveryRatio,
    required this.historyHours,
  });

  final String id;
  final String label;
  final IconData icon;
  final rust.WaveMood mood;
  final rust.VocalMode vocalMode;
  final double discoveryRatio;
  final int historyHours;
}

const _presets = <_WavePreset>[
  _WavePreset(
    id: 'ru',
    label: 'Русская волна',
    icon: Icons.flag_outlined,
    mood: rust.WaveMood.any,
    vocalMode: rust.VocalMode.russian,
    discoveryRatio: 0.35,
    historyHours: 72,
  ),
  _WavePreset(
    id: 'eu',
    label: 'Европейская волна',
    icon: Icons.public_rounded,
    mood: rust.WaveMood.any,
    vocalMode: rust.VocalMode.foreign,
    discoveryRatio: 0.35,
    historyHours: 72,
  ),
  _WavePreset(
    id: 'work',
    label: 'Для работы',
    icon: Icons.work_outline_rounded,
    mood: rust.WaveMood.focus,
    vocalMode: rust.VocalMode.instrumental,
    discoveryRatio: 0.25,
    historyHours: 72,
  ),
  _WavePreset(
    id: 'sport',
    label: 'Спорт',
    icon: Icons.fitness_center_rounded,
    mood: rust.WaveMood.energetic,
    vocalMode: rust.VocalMode.any,
    discoveryRatio: 0.35,
    historyHours: 72,
  ),
  _WavePreset(
    id: 'morning',
    label: 'Утро',
    icon: Icons.wb_sunny_outlined,
    mood: rust.WaveMood.invigorating,
    vocalMode: rust.VocalMode.any,
    discoveryRatio: 0.4,
    historyHours: 24,
  ),
  _WavePreset(
    id: 'evening',
    label: 'Вечер',
    icon: Icons.nightlight_outlined,
    mood: rust.WaveMood.calm,
    vocalMode: rust.VocalMode.any,
    discoveryRatio: 0.3,
    historyHours: 72,
  ),
  _WavePreset(
    id: 'sleep',
    label: 'Сон',
    icon: Icons.bedtime_outlined,
    mood: rust.WaveMood.calm,
    vocalMode: rust.VocalMode.instrumental,
    discoveryRatio: 0.15,
    historyHours: 168,
  ),
  _WavePreset(
    id: 'discovery',
    label: 'Открытия',
    icon: Icons.explore_outlined,
    mood: rust.WaveMood.any,
    vocalMode: rust.VocalMode.any,
    discoveryRatio: 0.75,
    historyHours: 168,
  ),
  _WavePreset(
    id: 'focus',
    label: 'Фокус',
    icon: Icons.center_focus_strong_rounded,
    mood: rust.WaveMood.focus,
    vocalMode: rust.VocalMode.any,
    discoveryRatio: 0.15,
    historyHours: 72,
  ),
  _WavePreset(
    id: 'comfort',
    label: 'Комфорт',
    icon: Icons.self_improvement_rounded,
    mood: rust.WaveMood.calm,
    vocalMode: rust.VocalMode.any,
    discoveryRatio: 0.1,
    historyHours: 168,
  ),
];

const _moodOptions = <(rust.WaveMood, String, IconData, Color)>[
  (rust.WaveMood.any, 'Любое', Icons.auto_awesome_rounded, Color(0xFF8B7CFF)),
  (
    rust.WaveMood.energetic,
    'Энергичное',
    Icons.bolt_rounded,
    Color(0xFFFF6B6B),
  ),
  (
    rust.WaveMood.invigorating,
    'Бодрое',
    Icons.wb_sunny_rounded,
    Color(0xFFFFB020),
  ),
  (rust.WaveMood.calm, 'Спокойное', Icons.spa_rounded, Color(0xFF2EE6C5)),
  (
    rust.WaveMood.focus,
    'Фокус',
    Icons.center_focus_strong_rounded,
    Color(0xFF4AA8FF),
  ),
];

const _vocalOptions = <(rust.VocalMode, String, IconData)>[
  (rust.VocalMode.any, 'Любой', Icons.all_inclusive_rounded),
  (rust.VocalMode.instrumental, 'Инструментал', Icons.piano_rounded),
  (rust.VocalMode.russian, 'Русский', Icons.translate_rounded),
  (rust.VocalMode.foreign, 'Зарубежный', Icons.public_rounded),
];

const _historyOptions = <(int, String)>[
  (24, '24 часа'),
  (72, '3 дня'),
  (168, 'Неделя'),
];

class WavePage extends ConsumerStatefulWidget {
  const WavePage({super.key});

  @override
  ConsumerState<WavePage> createState() => _WavePageState();
}

class _WavePageState extends ConsumerState<WavePage> {
  final _artistController = TextEditingController();
  final _excludeController = TextEditingController();
  final _banArtistController = TextEditingController();
  final _banTrackController = TextEditingController();
  final _banStorageBucket = PageStorageBucket();
  final _playlistNameController = TextEditingController();
  final _playlistRulesController = TextEditingController(text: '{"limit":20}');
  bool _smart = true;
  bool _showAllPlan = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final controller = ref.read(waveControllerProvider.notifier);
      controller.refresh();
      if (ref.read(sourcesControllerProvider).deezerLoggedIn) {
        unawaited(controller.loadFlowTuners());
      }
    });
  }

  /// Builds the Deezer Flow block: the start button plus the Flow tuner picker.
  /// Without a Deezer account only the hint is shown.
  Widget _buildFlowSection({
    required WaveState wave,
    required AppSettingsState settings,
    required SourcesState sources,
    required WaveController controller,
    required ColorScheme scheme,
  }) {
    if (!sources.deezerLoggedIn) {
      return Container(
        key: const ValueKey('wave-deezer-hint'),
        padding: const EdgeInsets.symmetric(
          horizontal: OmniSpace.md,
          vertical: OmniSpace.sm,
        ),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          children: [
            Icon(
              Icons.info_outline_rounded,
              size: 16,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: OmniSpace.sm),
            Expanded(
              child: Text(
                context.tr(
                  'Flow Deezer: войдите в Deezer в настройках источников',
                ),
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      );
    }
    final selected = settings.deezerFlowTuner.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // `wave-deezer-flow` stays as a wrapper key for older finders; the start button
        // itself is exposed as `wave-flow-start`.
        KeyedSubtree(
          key: const ValueKey('wave-deezer-flow'),
          child: FilledButton.tonalIcon(
            key: const ValueKey('wave-flow-start'),
            onPressed: wave.busy ? null : () => controller.playDeezerFlow(),
            icon: const Icon(Icons.auto_awesome_rounded, size: 18),
            label: const Text('Flow Deezer'),
          ),
        ),
        const SizedBox(height: 10),
        _FieldLabel(context.tr('Тюнер Flow')),
        if (wave.flowTunersLoading)
          const Row(
            key: ValueKey('wave-flow-tuners-loading'),
            children: [
              OmniSkeleton(width: 128, height: 32, radius: OmniRadii.pill),
              SizedBox(width: 8),
              OmniSkeleton(width: 96, height: 32, radius: OmniRadii.pill),
            ],
          )
        else ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              ChoiceChip(
                key: const ValueKey('wave-flow-tuner-default'),
                label: Text(context.tr('Обычный Flow')),
                selected: selected.isEmpty,
                onSelected: wave.busy
                    ? null
                    : (_) => controller.selectFlowTuner(''),
              ),
              for (final tuner in wave.flowTuners)
                ChoiceChip(
                  key: ValueKey('wave-flow-tuner-${tuner.id}'),
                  label: Text(tuner.title),
                  selected: selected == tuner.id,
                  onSelected: wave.busy
                      ? null
                      : (_) => controller.selectFlowTuner(tuner.id),
                ),
            ],
          ),
          if (wave.flowTunersError != null)
            Container(
              key: const ValueKey('wave-flow-tuners-error'),
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: scheme.error.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(OmniRadii.md),
                border: Border.all(color: scheme.error.withValues(alpha: 0.30)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 16,
                    color: scheme.error,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.trArgs('{0} — запустится обычный Flow.', [
                        context.tr(wave.flowTunersError!),
                      ]),
                      style: const TextStyle(fontSize: 12, height: 1.35),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('wave-flow-tuners-retry'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 30),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: wave.busy ? null : controller.loadFlowTuners,
                    child: Text(context.tr('Повторить')),
                  ),
                ],
              ),
            )
          else if (wave.flowTunersLoaded && wave.flowTuners.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                context.tr(
                  'Тюнеры Deezer не найдены — используется обычный Flow.',
                ),
                key: const ValueKey('wave-flow-tuners-empty'),
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ],
    );
  }

  @override
  void dispose() {
    _artistController.dispose();
    _excludeController.dispose();
    _banArtistController.dispose();
    _banTrackController.dispose();
    _playlistNameController.dispose();
    _playlistRulesController.dispose();
    super.dispose();
  }

  Future<void> _playTrack(rust.CanonicalTrack track) async {
    final player = ref.read(playerControllerProvider.notifier);
    try {
      await player.playItem(
        PlayerQueueItem.fromCatalogTrack(track, context: 'wave'),
      );
      final error = ref.read(playerControllerProvider).error;
      if (error != null && error.trim().isNotEmpty) {
        throw StateError(error);
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            context.trArgs('Не удалось воспроизвести: {0}', [error]),
          ),
        ),
      );
    }
  }

  void _addExcludedArtist() {
    final name = _excludeController.text.trim();
    if (name.isEmpty) return;
    ref.read(waveControllerProvider.notifier).addExcludedArtist(name);
    _excludeController.clear();
  }

  Future<void> _addBan(String type, TextEditingController controller) async {
    final key = controller.text.trim();
    if (key.isEmpty) return;
    controller.clear();
    await ref.read(waveControllerProvider.notifier).ban(type, key);
  }

  void _excludeArtistFromQueue(String artist) {
    final name = artist.trim();
    if (name.isEmpty) return;
    ref.read(waveControllerProvider.notifier).addExcludedArtist(name);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          context.trArgs('«{0}» больше не появится в волне', [name]),
        ),
      ),
    );
  }

  static String _sourceLabel(BuildContext context, rust.CanonicalTrack track) {
    for (final raw in track.sourceHints.keys) {
      final key = raw.toLowerCase();
      if (key == 'local') return context.tr('Локально');
      if (key == 'youtube' || key == 'ytm' || key.contains('youtube')) {
        return 'YouTube Music';
      }
      if (key.contains('deezer')) return 'Deezer';
      if (key.contains('itunes')) return 'iTunes';
      if (key.contains('musicbrainz')) return 'MusicBrainz';
      if (key.contains('soundcloud')) return 'SoundCloud';
    }
    if (track.localPath != null && track.localPath!.isNotEmpty) {
      return context.tr('Локально');
    }
    return context.tr('Каталог');
  }

  @override
  Widget build(BuildContext context) {
    final wave = ref.watch(waveControllerProvider);
    final sources = ref.watch(sourcesControllerProvider);
    final settings = ref.watch(appSettingsProvider);
    final controller = ref.read(waveControllerProvider.notifier);
    final player = ref.watch(playerControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    // Deezer can be restored asynchronously (stored ARL): load Flow tuners as soon as
    // the account becomes available.
    ref.listen<SourcesState>(sourcesControllerProvider, (previous, next) {
      if (next.deezerLoggedIn && previous?.deezerLoggedIn != true) {
        unawaited(controller.loadFlowTuners());
      }
    });
    final seed = ref.watch(artworkPaletteProvider) ?? OmniPalette.brandViolet;
    final plan = wave.plan;
    final canPop = Navigator.maybeOf(context)?.canPop() ?? false;

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: canPop
          ? AppBar(
              toolbarHeight: 48,
              backgroundColor: Colors.transparent,
              scrolledUnderElevation: 0,
              leading: const BackButton(),
              title: const SizedBox.shrink(),
            )
          : null,
      body: Stack(
        children: [
          const Positioned.fill(child: AuroraBackdrop()),
          ListView(
            key: const PageStorageKey('wave-scroll'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            children: [
              _HeroCard(
                seed: seed,
                busy: wave.busy,
                info: wave.info,
                planCount: plan?.tracks.length ?? 0,
                onPlay: () {
                  controller.startWave();
                },
                onGenerate: () {
                  controller.generate();
                },
              ),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: _buildFlowSection(
                  wave: wave,
                  settings: settings,
                  sources: sources,
                  controller: controller,
                  scheme: scheme,
                ),
              ),
              if (wave.error != null)
                Container(
                  key: const ValueKey('wave-error'),
                  margin: const EdgeInsets.only(top: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: Colors.redAccent.withValues(alpha: 0.32),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        size: 18,
                        color: Colors.redAccent,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          context.tr(wave.error!),
                          style: const TextStyle(fontSize: 12.5, height: 1.35),
                        ),
                      ),
                    ],
                  ),
                ),
              if (plan != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _QueueCard(
                    plan: plan,
                    busy: wave.busy,
                    showAll: _showAllPlan,
                    currentTrackId: player.current?.id,
                    onPlayTrack: _playTrack,
                    onExcludeArtist: _excludeArtistFromQueue,
                    onAutomix: controller.harmonicAutomix,
                    onToggleAll: () =>
                        setState(() => _showAllPlan = !_showAllPlan),
                  ),
                )
              else if (wave.busy)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _SectionCard(
                    title: context.tr('Собираем волну…'),
                    subtitle: context.tr(
                      'Подбираем треки под настроение и историю',
                    ),
                    child: Column(
                      children: [
                        for (var i = 0; i < 3; i++)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Row(
                              children: [
                                const OmniSkeleton(
                                  width: 56,
                                  height: 56,
                                  radius: OmniRadii.lg,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: const [
                                      OmniSkeleton(height: 13),
                                      SizedBox(height: 8),
                                      FractionallySizedBox(
                                        widthFactor: 0.55,
                                        child: OmniSkeleton(height: 10),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                )
              else if (!wave.loading && wave.candidates.isEmpty && plan == null)
                Container(
                  key: const ValueKey('wave-empty-library'),
                  margin: const EdgeInsets.only(top: 12),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.library_music_rounded,
                            size: 20,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              context.tr('Медиатека пока пуста'),
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        context.tr(
                          'В медиатеке пока нет треков — волна соберёт подборку из каталога Deezer/iTunes/YouTube. Добавьте свою музыку кнопкой сканирования в Медиатеке.',
                        ),
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12.5,
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 32),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () =>
                              ref.read(tabIndexProvider.notifier).select(2),
                          icon: const Icon(Icons.folder_open_rounded, size: 18),
                          label: Text(context.tr('Открыть Медиатеку')),
                        ),
                      ),
                    ],
                  ),
                )
              else if (!wave.loading && plan == null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _WaveReadyCard(count: wave.candidates.length),
                ),
              const SizedBox(height: 12),
              _TuningCard(
                wave: wave,
                excludeController: _excludeController,
                onConfig: controller.updateConfig,
                onAddExcluded: _addExcludedArtist,
                onRemoveExcluded: controller.removeExcludedArtist,
                onPreset: (preset) {
                  controller.updateConfig(
                    _copyConfig(
                      wave.config,
                      mood: preset.mood,
                      vocalMode: preset.vocalMode,
                      discoveryRatio: preset.discoveryRatio,
                      historyWindowHours: preset.historyHours,
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
              const _HowItWorksCard(),
              const SizedBox(height: 2),
              const _PlaybackOptionsCard(),
              const SizedBox(height: 4),
              _AdvancedTile(
                title: context.tr('Запрещённые исполнители и треки'),
                subtitle: context.tr(
                  'Глобальный запрет: скрывает исполнителя или трек из волны и подборок',
                ),
                child: PageStorage(
                  bucket: _banStorageBucket,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('wave-ban-artist-field'),
                              controller: _banArtistController,
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: context.tr('Исполнитель'),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonal(
                            key: const ValueKey('wave-ban-artist-add'),
                            onPressed: () =>
                                _addBan('artist', _banArtistController),
                            child: Text(context.tr('Запретить')),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('wave-ban-track-field'),
                              controller: _banTrackController,
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: context.tr('Трек (название или ID)'),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonal(
                            key: const ValueKey('wave-ban-track-add'),
                            onPressed: () =>
                                _addBan('track', _banTrackController),
                            child: Text(context.tr('Запретить')),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      if (wave.banEntries.isEmpty)
                        Text(
                          context.tr('Запретов пока нет.'),
                          style: const TextStyle(fontSize: 12.5, height: 1.35),
                        )
                      else
                        for (var i = 0; i < wave.banEntries.length; i++)
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  wave.banEntries[i].summary,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13),
                                ),
                              ),
                              IconButton(
                                key: ValueKey('wave-ban-remove-$i'),
                                visualDensity: VisualDensity.compact,
                                tooltip: context.tr('Снять запрет'),
                                onPressed: () => controller.removeBan(
                                  wave.banEntries[i].type,
                                  wave.banEntries[i].key,
                                ),
                                icon: const Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                ),
                              ),
                            ],
                          ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 4),
              _AdvancedTile(
                title: context.tr('Итоги прослушиваний'),
                subtitle: context.tr(
                  'Wrapped: часы, топ-исполнители, альбомы и треки',
                ),
                child: _WrappedSection(
                  wave: wave,
                  onCompute: (days) {
                    controller.computeWrapped(days: days);
                  },
                ),
              ),
              _AdvancedTile(
                title: context.tr('Вкусовой профиль и запреты'),
                subtitle: context.tr('Веса вкуса и скрытые исполнители'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (wave.weights.isEmpty)
                      Text(
                        context.tr(
                          'Пока нет данных: прослушайте треки, и вкусы появятся автоматически.',
                        ),
                        style: const TextStyle(fontSize: 12.5, height: 1.35),
                      )
                    else
                      for (final entry in _topWeights(wave.weights))
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                entry.key,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                            Text(
                              entry.value.toStringAsFixed(2),
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: context.tr('Меньше похожего'),
                              onPressed: () {
                                controller.adjustWeight(entry.key, -0.2);
                              },
                              icon: const Icon(
                                Icons.remove_circle_outline,
                                size: 18,
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: context.tr('Больше похожего'),
                              onPressed: () {
                                controller.adjustWeight(entry.key, 0.2);
                              },
                              icon: const Icon(
                                Icons.add_circle_outline,
                                size: 18,
                              ),
                            ),
                          ],
                        ),
                    const SizedBox(height: 8),
                    Builder(
                      builder: (context) {
                        final firstArtist =
                            plan != null &&
                                plan.tracks.isNotEmpty &&
                                plan.tracks.first.artists.isNotEmpty
                            ? plan.tracks.first.artists.first
                            : null;
                        return TextButton.icon(
                          key: const ValueKey('wave-ban-current-artist'),
                          onPressed: firstArtist == null
                              ? null
                              : () {
                                  controller.ban(
                                    'artist',
                                    firstArtist,
                                    reason: 'скрыто из волны',
                                  );
                                },
                          icon: const Icon(Icons.block_rounded, size: 18),
                          label: Text(
                            firstArtist == null
                                ? context.tr('Скрыть исполнителя из плана')
                                : context.trArgs('Скрыть «{0}» из волны', [
                                    firstArtist,
                                  ]),
                          ),
                        );
                      },
                    ),
                    if (wave.bans.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _FieldLabel(context.tr('Запрещённые')),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final composite in wave.bans)
                            InputChip(
                              label: Text(
                                composite,
                                style: const TextStyle(fontSize: 11),
                              ),
                              onDeleted: () {
                                controller.unban(composite);
                              },
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              _AdvancedTile(
                title: context.tr('Радар релизов'),
                subtitle: context.tr(
                  'Новые альбомы и синглы любимых исполнителей',
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('wave-artist-field'),
                            controller: _artistController,
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: context.tr('Исполнитель'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                          key: const ValueKey('wave-artist-add'),
                          onPressed: () async {
                            await controller.trackArtist(
                              _artistController.text,
                            );
                            _artistController.clear();
                          },
                          child: Text(context.tr('Добавить')),
                        ),
                      ],
                    ),
                    if (wave.trackedArtists.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final artist in wave.trackedArtists)
                            Chip(
                              label: Text(
                                artist,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      key: const ValueKey('wave-check-releases'),
                      onPressed: wave.busy
                          ? null
                          : () {
                              controller.checkReleases();
                            },
                      icon: const Icon(Icons.radar_rounded, size: 18),
                      label: Text(context.tr('Проверить новые релизы')),
                    ),
                    if (wave.radar.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      for (final release in wave.radar.take(12))
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.album_rounded, size: 20),
                          title: Text(
                            '${release['title']}',
                            style: const TextStyle(fontSize: 13),
                          ),
                          subtitle: Text(
                            [
                              '${release['artist_key']}',
                              if (release['release_date'] != null)
                                '${release['release_date']}',
                            ].join(' · '),
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              _AdvancedTile(
                title: context.tr('Плейлисты и умные подборки'),
                subtitle: context.tr(
                  'Сохранённые плейлисты и правила Smart Playlist',
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const ValueKey('wave-playlist-name'),
                      controller: _playlistNameController,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: context.tr('Название плейлиста'),
                      ),
                    ),
                    SwitchListTile(
                      key: const ValueKey('wave-playlist-smart'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.tr('Умный плейлист')),
                      value: _smart,
                      onChanged: (value) => setState(() => _smart = value),
                    ),
                    if (_smart)
                      TextField(
                        key: const ValueKey('wave-playlist-rules'),
                        controller: _playlistRulesController,
                        maxLines: 2,
                        decoration: InputDecoration(
                          isDense: true,
                          labelText: context.tr('Правила (JSON)'),
                          helperText: context.tr(
                            'Необязательно: artist, only_lossless, min_bpm, max_bpm, '
                            'limit или новый формат (schema_version: 1)',
                          ),
                          helperMaxLines: 2,
                        ),
                      ),
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      key: const ValueKey('wave-playlist-create'),
                      onPressed: () async {
                        final name = _playlistNameController.text.trim();
                        if (name.isEmpty) return;
                        await controller.createPlaylist(
                          name,
                          '',
                          isSmart: _smart,
                          rulesJson: _smart
                              ? _playlistRulesController.text.trim()
                              : null,
                        );
                        _playlistNameController.clear();
                      },
                      icon: const Icon(Icons.playlist_add_rounded),
                      label: Text(context.tr('Создать плейлист')),
                    ),
                    for (final playlist in wave.playlists) ...[
                      const Divider(height: 20),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  playlist.name,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (playlist.isSmart)
                                  Text(
                                    _smartPlaylistSummary(
                                      playlist.smartRulesJson,
                                      tr: context.tr,
                                      trArgs: context.trArgs,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (playlist.isSmart)
                            TextButton(
                              key: ValueKey('wave-smart-run-${playlist.id}'),
                              onPressed: () {
                                controller.runSmartPlaylist(playlist);
                              },
                              child: Text(context.tr('Подобрать')),
                            ),
                          IconButton(
                            key: ValueKey(
                              'wave-playlist-delete-${playlist.id}',
                            ),
                            tooltip: context.tr('Удалить плейлист'),
                            onPressed: () {
                              controller.deletePlaylist(playlist.id);
                            },
                            icon: const Icon(Icons.delete_outline_rounded),
                          ),
                        ],
                      ),
                      if (wave.smartResults[playlist.id] != null) ...[
                        Text(
                          context.trArgs('Найдено: {0}', [
                            wave.smartResults[playlist.id]!.length,
                          ]),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.secondary,
                          ),
                        ),
                        for (final track
                            in wave.smartResults[playlist.id]!.take(10))
                          MediaTile(
                            key: ValueKey('wave-smart-track-${track.id}'),
                            coverUrl: track.coverUrl,
                            title: track.title,
                            subtitle: track.artists.join(', '),
                            onTap: () {
                              controller.playTracks([
                                track,
                              ], context: 'smart_playlist');
                            },
                          ),
                        if (wave.smartResults[playlist.id]!.isNotEmpty)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(
                              onPressed: () {
                                controller.playTracks(
                                  wave.smartResults[playlist.id]!,
                                  context: 'smart_playlist',
                                );
                              },
                              child: Text(context.tr('Слушать все')),
                            ),
                          ),
                      ],
                    ],
                  ],
                ),
              ),
              _AdvancedTile(
                title: context.tr('Анализ BPM и тональности'),
                subtitle: context.tr(
                  'Для гармонических подборок и умных плейлистов',
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr(
                        'Определяет темп, тональность и энергию локальных треков. '
                        'WAV обрабатывается встроенным анализатором, FLAC/MP3/Opus — через ffmpeg.',
                      ),
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      key: const ValueKey('wave-analyze'),
                      onPressed: wave.busy
                          ? null
                          : () {
                              controller.analyzeLocalTracks();
                            },
                      icon: const Icon(Icons.analytics_rounded, size: 18),
                      label: Text(context.tr('Проанализировать треки')),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static rust.WaveConfig _copyConfig(
    rust.WaveConfig c, {
    rust.WaveMood? mood,
    double? discoveryRatio,
    rust.VocalMode? vocalMode,
    List<String>? excludeArtists,
    int? historyWindowHours,
  }) {
    return rust.WaveConfig(
      mood: mood ?? c.mood,
      discoveryRatio: discoveryRatio ?? c.discoveryRatio,
      vocalMode: vocalMode ?? c.vocalMode,
      excludeArtists: excludeArtists ?? c.excludeArtists,
      historyWindowHours: historyWindowHours ?? c.historyWindowHours,
    );
  }

  static List<MapEntry<String, double>> _topWeights(
    Map<String, double> weights,
  ) {
    final list = weights.entries.toList()
      ..sort((a, b) => b.value.abs().compareTo(a.value.abs()));
    return list.take(8).toList();
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.seed,
    required this.busy,
    required this.info,
    required this.planCount,
    required this.onPlay,
    required this.onGenerate,
  });

  final Color seed;
  final bool busy;
  final String? info;
  final int planCount;
  final VoidCallback onPlay;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final gradient = OmniPalette.heroGradient(seed);
    return Container(
      key: const ValueKey('wave-hero'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: gradient,
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        boxShadow: OmniShadows.floating(seed, dark: isDark),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -40,
            top: -50,
            child: IgnorePointer(
              child: Container(
                width: 170,
                height: 170,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: OmniPalette.shift(seed, 140).withValues(alpha: 0.30),
                ),
              ),
            ),
          ),
          Positioned(
            right: 10,
            top: 22,
            bottom: 62,
            width: 150,
            child: IgnorePointer(
              child: Align(
                alignment: Alignment.centerRight,
                child: _WaveBars(
                  color: Colors.white.withValues(alpha: 0.80),
                  active: busy,
                  height: 68,
                  width: 150,
                  bars: 17,
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(alpha: 0.18),
                      ),
                      child: const Icon(
                        Icons.waves_rounded,
                        size: 22,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        context.tr('Моя волна'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 25,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                          height: 1.15,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _HeroBadge(
                      label: context.trArgs('{0} треков', [planCount]),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 430),
                  child: Text(
                    context.tr(
                      'Поток из вашей медиатеки и каталога — настроение, новизна и история под вас',
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.84),
                      fontSize: 12.5,
                      height: 1.35,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('wave-play'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: const Color(0xFF14141F),
                        disabledBackgroundColor: Colors.white.withValues(
                          alpha: 0.72,
                        ),
                        disabledForegroundColor: const Color(0xFF14141F),
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                      ),
                      onPressed: busy ? null : onPlay,
                      icon: busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Color(0xFF14141F),
                              ),
                            )
                          : const Icon(Icons.play_arrow_rounded, size: 22),
                      label: Text(
                        busy
                            ? context.tr('Собираем волну…')
                            : context.tr('Слушать волну'),
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('wave-generate'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        disabledForegroundColor: Colors.white.withValues(
                          alpha: 0.5,
                        ),
                        backgroundColor: Colors.white.withValues(alpha: 0.12),
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.36),
                        ),
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                      ),
                      onPressed: busy ? null : onGenerate,
                      icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                      label: Text(context.tr('Обновить')),
                    ),
                  ],
                ),
                if (info != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      context.tr(info!),
                      key: const ValueKey('wave-info'),
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: Colors.white.withValues(alpha: 0.80),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroBadge extends StatelessWidget {
  const _HeroBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.20),
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );
  }
}

class _WaveReadyCard extends StatelessWidget {
  const _WaveReadyCard({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Row(
        children: [
          Icon(Icons.auto_awesome_rounded, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              context.trArgs(
                'В медиатеке {0} треков — нажмите «Слушать волну», чтобы собрать подборку.',
                [count],
              ),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _QueueCard extends StatelessWidget {
  const _QueueCard({
    required this.plan,
    required this.busy,
    required this.showAll,
    required this.currentTrackId,
    required this.onPlayTrack,
    required this.onExcludeArtist,
    required this.onAutomix,
    required this.onToggleAll,
  });

  final rust.WavePlan plan;
  final bool busy;
  final bool showAll;
  final String? currentTrackId;
  final Future<void> Function(rust.CanonicalTrack track) onPlayTrack;
  final void Function(String artist) onExcludeArtist;
  final Future<void> Function() onAutomix;
  final VoidCallback onToggleAll;

  @override
  Widget build(BuildContext context) {
    final tracks = plan.tracks;
    final visible = showAll ? tracks : tracks.take(4).toList();
    return _SectionCard(
      title: context.tr('Очередь волны'),
      subtitle: tracks.isEmpty
          ? context.tr('План пока пуст')
          : context.trArgs('{0} треков готовы к воспроизведению', [
              tracks.length,
            ]),
      trailing: IconButton(
        key: const ValueKey('wave-automix'),
        tooltip: context.tr('Гармонический автомикс'),
        onPressed: tracks.isEmpty || busy ? null : onAutomix,
        icon: const Icon(Icons.shuffle_rounded),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (busy)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: const LinearProgressIndicator(minHeight: 2),
              ),
            ),
          if (tracks.isEmpty)
            Text(
              context.tr(
                'В плане пока нет треков. Попробуйте сгенерировать волну ещё раз.',
              ),
              style: const TextStyle(fontSize: 12.5),
            )
          else
            for (final track in visible)
              _WaveTrackRow(
                key: ValueKey('wave-track-${track.id}'),
                track: track,
                sourceLabel: _WavePageState._sourceLabel(context, track),
                playing: currentTrackId == track.id,
                onTap: () => onPlayTrack(track),
                onExclude: track.artists.isEmpty
                    ? null
                    : () => onExcludeArtist(track.artists.first),
              ),
          if (tracks.length > 4)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('wave-show-all'),
                onPressed: onToggleAll,
                icon: Icon(
                  showAll
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                ),
                label: Text(
                  showAll
                      ? context.tr('Свернуть')
                      : context.trArgs('Показать все {0}', [tracks.length]),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _WaveTrackRow extends StatelessWidget {
  const _WaveTrackRow({
    super.key,
    required this.track,
    required this.sourceLabel,
    required this.playing,
    required this.onTap,
    required this.onExclude,
  });

  final rust.CanonicalTrack track;
  final String sourceLabel;
  final bool playing;
  final VoidCallback onTap;
  final VoidCallback? onExclude;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final artists = track.artists.isEmpty
        ? context.tr('Неизвестный исполнитель')
        : track.artists.join(', ');
    final durationMs = track.durationMs.toInt();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Row(
              children: [
                OmniArtwork(
                  url: track.coverUrl,
                  size: 56,
                  radius: 16,
                  fallbackLabel: track.title,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                          color: playing ? scheme.primary : scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$artists · $sourceLabel',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (track.isExplicit) ...[
                        const SizedBox(height: 3),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.onSurface.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            'Explicit',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (durationMs > 0)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Text(
                      formatDuration(Duration(milliseconds: durationMs)),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                IconButton(
                  key: ValueKey('wave-exclude-${track.id}'),
                  tooltip: context.tr('Исключить артиста'),
                  visualDensity: VisualDensity.compact,
                  onPressed: onExclude,
                  icon: const Icon(Icons.person_off_rounded, size: 18),
                ),
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.primary.withValues(alpha: 0.18),
                  ),
                  child: Icon(
                    playing
                        ? Icons.graphic_eq_rounded
                        : Icons.play_arrow_rounded,
                    size: 20,
                    color: scheme.primary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Expandable Russian explanation of the current «Моя волна» pipeline. The text is
/// generated from the live config, taste weights, bans and playback settings so the
/// summary always matches what the user actually hears.
class _HowItWorksCard extends ConsumerWidget {
  const _HowItWorksCard();

  static String _moodLabel(rust.WaveMood mood) {
    for (final option in _moodOptions) {
      if (option.$1 == mood) return option.$2;
    }
    return 'Любое';
  }

  static String _vocalLabel(rust.VocalMode mode) {
    for (final option in _vocalOptions) {
      if (option.$1 == mode) return option.$2;
    }
    return 'Любой';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final wave = ref.watch(waveControllerProvider);
    final settings = ref.watch(appSettingsProvider);
    final sources = ref.watch(sourcesControllerProvider);
    final config = wave.config;
    final mood = context.tr(_moodLabel(config.mood));
    final vocal = context.tr(_vocalLabel(config.vocalMode));
    final percent = (config.discoveryRatio * 100).round();
    final familiarPercent = (100 - percent).clamp(0, 100);
    final excluded = config.excludeArtists.length;
    final bans = wave.banEntries.length;
    final weights = wave.weights.length;
    final historyHours = config.historyWindowHours;
    final planCount = wave.plan?.tracks.length ?? 0;
    final summary = context.trArgs(
      'Текущие настройки: настроение — {0}, вокал и язык — {1}, '
      'открытия — {2}%, окно истории — {3} ч, '
      'исключено исполнителей — {4}, запретов — {5}, '
      'вкусовых весов — {6}, в плане — {7} треков, '
      'инкогнито — {8}, Smart Autoplay — {9}, '
      'Flow Deezer — {10}.',
      [
        mood,
        vocal,
        percent,
        historyHours,
        excluded,
        bans,
        weights,
        planCount,
        context.tr(settings.incognito ? 'вкл' : 'выкл'),
        context.tr(settings.smartAutoplay ? 'вкл' : 'выкл'),
        context.tr(sources.deezerLoggedIn ? 'доступен' : 'недоступен'),
      ],
    );
    final paragraphs = <(IconData, String, String)>[
      (
        Icons.psychology_alt_rounded,
        context.tr('Вкусы и история'),
        context.trArgs(
          'Вкусовой профиль (сейчас {0} весов) обновляется по прослушиваниям: '
          'любимые исполнители и жанры поднимаются выше, недавние повторы '
          'понижаются. При подборе учитывается история за последние {1} ч.',
          [weights, historyHours],
        ),
      ),
      (
        Icons.tune_rounded,
        context.tr('Настроение, вокал и исключения'),
        context.trArgs(
          'Выбраны настроение «{0}» и вокал «{1}». Исключённые исполнители '
          '({2}) и запреты ({3}) не попадают в план ни при локальном '
          'подборе, ни при расширении из каталога.',
          [mood, vocal, excluded, bans],
        ),
      ),
      (
        Icons.explore_rounded,
        context.tr('Новизна и каталог'),
        context.trArgs(
          'Доля открытий — {0}%: примерно {1}% плана добирается из '
          'онлайн-каталога (Deezer, iTunes, YouTube Music), а остальные '
          '{2}% — знакомые треки из медиатеки и вкусового профиля.',
          [percent, percent, familiarPercent],
        ),
      ),
      (
        Icons.block_rounded,
        context.tr('Запреты и дизлайки'),
        context.tr(
          'Дизлайки, запрещённые исполнители и треки фильтруются при каждой '
          'сборке волны и в умных подборках; снять запрет можно ниже в разделе '
          '«Запрещённые исполнители и треки».',
        ),
      ),
      (
        Icons.auto_awesome_rounded,
        context.tr('Автопродолжение и интеграции'),
        context.trArgs('Smart Autoplay {0}. Инкогнито {1}. Flow Deezer {2}.', [
          context.tr(
            settings.smartAutoplay
                ? 'включён — волна продолжит закончившуюся очередь'
                : 'выключен — очередь остановится на последнем треке',
          ),
          context.tr(
            settings.incognito
                ? 'включён — история, вкусы и скробблинг не записываются'
                : 'выключен — прослушивания учитываются во вкусах',
          ),
          context.tr(
            sources.deezerLoggedIn
                ? 'подключён — кнопка Flow Deezer запускает персональный поток Deezer'
                : 'недоступен — войдите в Deezer в настройках источников',
          ),
        ]),
      ),
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        key: const ValueKey('wave-how-it-works'),
        color: scheme.surfaceContainerLow.withValues(alpha: 0.90),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.xl),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.07)
                : scheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: const PageStorageKey<String>('wave-how-it-works'),
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          iconColor: scheme.primary,
          collapsedIconColor: scheme.onSurfaceVariant,
          title: Text(
            context.tr('Как работает «Моя волна»'),
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          subtitle: Text(
            context.tr('Пайплайн подбора, текущие параметры и интеграции'),
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(OmniRadii.md),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.20),
                      ),
                    ),
                    child: Text(
                      summary,
                      key: const ValueKey('wave-current-settings'),
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  for (final paragraph in paragraphs)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(paragraph.$1, size: 18, color: scheme.primary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  paragraph.$2,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  paragraph.$3,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    height: 1.35,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlaybackOptionsCard extends ConsumerWidget {
  const _PlaybackOptionsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final settings = ref.watch(appSettingsProvider);
    final settingsController = ref.read(appSettingsProvider.notifier);
    final dsp = ref.watch(dspControllerProvider);
    final dspController = ref.read(dspControllerProvider.notifier);
    final config = dsp.config;
    final crossfadeSeconds = config.crossfadeMs.clamp(0, 12000) / 1000.0;
    final crossfadeLabel = config.crossfadeMs <= 0
        ? context.tr('Выкл (gapless)')
        : context.trArgs('{0} с', [crossfadeSeconds.toStringAsFixed(1)]);
    final microFadeMs = config.microFadeMs <= 0
        ? 0
        : config.microFadeMs.clamp(5, 30);
    return _SectionCard(
      title: context.tr('Воспроизведение'),
      subtitle: context.tr('Плавные переходы, Smart Autoplay и инкогнито'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _FieldLabel(context.trArgs('Crossfade: {0}', [crossfadeLabel])),
          Slider(
            key: const ValueKey('crossfade-slider'),
            min: 0,
            max: 12,
            divisions: 24,
            label: crossfadeLabel,
            value: crossfadeSeconds.clamp(0.0, 12.0),
            onChanged: (value) {
              final ms = (value * 1000).round().clamp(0, 12000);
              dspController.update(config.copyDsp(crossfadeMs: ms));
            },
            onChangeEnd: (_) => unawaited(dspController.apply()),
          ),
          Text(
            context.tr(
              '0–12 с: плавное затухание текущего трека перед переключением и '
              'плавное появление следующего. 0 — gapless.',
            ),
            style: TextStyle(
              fontSize: 11.5,
              height: 1.3,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          _FieldLabel(context.trArgs('Микро-фейд: {0} мс', [microFadeMs])),
          Slider(
            key: const ValueKey('microfade-slider'),
            min: 5,
            max: 30,
            divisions: 25,
            label: context.trArgs('{0} мс', [microFadeMs]),
            value: microFadeMs.clamp(5, 30).toDouble(),
            onChanged: (value) {
              dspController.update(
                config.copyDsp(microFadeMs: value.round().clamp(5, 30)),
              );
            },
            onChangeEnd: (_) => unawaited(dspController.apply()),
          ),
          const SizedBox(height: 4),
          SwitchListTile(
            key: const ValueKey('incognito-toggle'),
            contentPadding: EdgeInsets.zero,
            title: Text(context.tr('Режим инкогнито')),
            subtitle: Text(
              context.tr(
                'Не записывать историю прослушиваний, вкусы и скробблинг.',
              ),
            ),
            value: settings.incognito,
            onChanged: (value) {
              unawaited(settingsController.setIncognito(value));
            },
          ),
          SwitchListTile(
            key: const ValueKey('autoplay-toggle'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Smart Autoplay'),
            subtitle: Text(
              context.tr(
                'Продолжать волну, когда обычная очередь закончилась.',
              ),
            ),
            value: settings.smartAutoplay,
            onChanged: (value) {
              unawaited(settingsController.setSmartAutoplay(value));
            },
          ),
        ],
      ),
    );
  }
}

class _TuningCard extends StatelessWidget {
  const _TuningCard({
    required this.wave,
    required this.excludeController,
    required this.onConfig,
    required this.onAddExcluded,
    required this.onRemoveExcluded,
    required this.onPreset,
  });

  final WaveState wave;
  final TextEditingController excludeController;
  final void Function(rust.WaveConfig config) onConfig;
  final VoidCallback onAddExcluded;
  final void Function(String artist) onRemoveExcluded;
  final void Function(_WavePreset preset) onPreset;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final config = wave.config;
    final percent = (config.discoveryRatio * 100).round();
    final excluded = config.excludeArtists;
    final historyValues = _historyOptions.map((option) => option.$1).toSet();

    return _SectionCard(
      title: context.tr('Настройка волны'),
      subtitle: context.tr('Настроение, вокал, новизна и окно истории'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _FieldLabel(context.tr('Настроение')),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final option in _moodOptions)
                _MoodCard(
                  key: ValueKey('wave-mood-${option.$1.name}'),
                  label: context.tr(option.$2),
                  icon: option.$3,
                  accent: option.$4,
                  selected: config.mood == option.$1,
                  onTap: () => onConfig(
                    _WavePageState._copyConfig(config, mood: option.$1),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          _FieldLabel(context.tr('Вокал и язык')),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final option in _vocalOptions)
                _ChoicePill(
                  key: ValueKey('wave-vocal-${option.$1.name}'),
                  label: context.tr(option.$2),
                  icon: option.$3,
                  selected: config.vocalMode == option.$1,
                  onTap: () => onConfig(
                    _WavePageState._copyConfig(config, vocalMode: option.$1),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _FieldLabel(context.tr('Насколько новое для вас')),
                    Text(
                      context.tr('Проверенное'),
                      style: const TextStyle(fontSize: 11),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '$percent%',
                    key: const ValueKey('wave-discovery-value'),
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.8,
                      height: 1.0,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    context.tr('Открытия'),
                    style: const TextStyle(fontSize: 11),
                  ),
                ],
              ),
            ],
          ),
          Slider(
            key: const ValueKey('wave-discovery-slider'),
            min: 0,
            max: 0.8,
            divisions: 16,
            label: '$percent%',
            value: config.discoveryRatio.clamp(0, 0.8),
            onChanged: (value) {
              onConfig(
                _WavePageState._copyConfig(config, discoveryRatio: value),
              );
            },
          ),
          const SizedBox(height: 4),
          _FieldLabel(context.tr('Окно истории')),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final option in _historyOptions)
                _ChoicePill(
                  key: ValueKey('wave-history-${option.$1}'),
                  label: context.tr(option.$2),
                  icon: Icons.schedule_rounded,
                  selected: config.historyWindowHours == option.$1,
                  onTap: () => onConfig(
                    _WavePageState._copyConfig(
                      config,
                      historyWindowHours: option.$1,
                    ),
                  ),
                ),
              if (!historyValues.contains(config.historyWindowHours))
                _ChoicePill(
                  key: ValueKey('wave-history-${config.historyWindowHours}'),
                  label: context.trArgs('{0} ч', [config.historyWindowHours]),
                  icon: Icons.schedule_rounded,
                  selected: true,
                  onTap: () {},
                ),
            ],
          ),
          const SizedBox(height: 14),
          _FieldLabel(context.tr('Исключённые исполнители')),
          if (excluded.isEmpty)
            Text(
              context.tr(
                'Все исполнители допущены — добавьте тех, кого не хотите слышать в волне.',
              ),
              style: TextStyle(
                fontSize: 12,
                height: 1.35,
                color: scheme.onSurfaceVariant,
              ),
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final artist in excluded)
                  InputChip(
                    key: ValueKey('wave-exclude-chip-$artist'),
                    label: Text(artist, style: const TextStyle(fontSize: 12)),
                    deleteIcon: const Icon(Icons.close_rounded, size: 16),
                    onDeleted: () => onRemoveExcluded(artist),
                  ),
              ],
            ),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            key: const ValueKey('wave-exclude-add'),
            onPressed: () async {
              final dialogController = TextEditingController(
                text: excludeController.text,
              );
              final name = await showDialog<String>(
                context: context,
                builder: (dialogContext) => AlertDialog(
                  title: Text(dialogContext.tr('Исключить исполнителя')),
                  content: TextField(
                    key: const ValueKey('wave-exclude-field'),
                    controller: dialogController,
                    autofocus: true,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (value) =>
                        Navigator.of(dialogContext).pop(value),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: dialogContext.tr('Имя исполнителя'),
                      prefixIcon: const Icon(
                        Icons.person_off_rounded,
                        size: 18,
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      child: Text(dialogContext.tr('Отмена')),
                    ),
                    FilledButton(
                      onPressed: () =>
                          Navigator.of(dialogContext)
                              .pop(dialogController.text),
                      child: Text(dialogContext.tr('Исключить')),
                    ),
                  ],
                ),
              );
              dialogController.dispose();
              if (name == null || name.trim().isEmpty) return;
              excludeController.text = name;
              onAddExcluded();
            },
            icon: const Icon(Icons.block_rounded, size: 18),
            label: Text(context.tr('Добавить исполнителя')),
          ),
          const SizedBox(height: 16),
          _FieldLabel(context.tr('Быстрые пресеты')),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final preset in _presets)
                _ChoicePill(
                  key: ValueKey('wave-preset-${preset.id}'),
                  label: context.tr(preset.label),
                  icon: preset.icon,
                  selected:
                      config.mood == preset.mood &&
                      config.vocalMode == preset.vocalMode &&
                      (config.discoveryRatio - preset.discoveryRatio).abs() <
                          0.001,
                  onTap: () => onPreset(preset),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MoodCard extends StatelessWidget {
  const _MoodCard({
    super.key,
    required this.label,
    required this.icon,
    required this.accent,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color accent;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 132,
      height: 88,
      child: Material(
        color: selected
            ? Color.alphaBlend(
                accent.withValues(alpha: 0.24),
                scheme.surfaceContainerHigh,
              )
            : scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: selected
                ? accent.withValues(alpha: 0.90)
                : scheme.outlineVariant.withValues(alpha: 0.55),
            width: selected ? 1.6 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [accent, OmniPalette.shift(accent, 38)],
                    ),
                    boxShadow: selected
                        ? [
                            BoxShadow(
                              color: accent.withValues(alpha: 0.55),
                              blurRadius: 14,
                              spreadRadius: -4,
                            ),
                          ]
                        : null,
                  ),
                  child: Icon(icon, size: 18, color: Colors.white),
                ),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.1,
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChoicePill extends StatelessWidget {
  const _ChoicePill({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = scheme.primary;
    return Material(
      color: selected
          ? accent.withValues(alpha: 0.22)
          : scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        side: BorderSide(
          color: selected
              ? accent.withValues(alpha: 0.86)
              : scheme.outlineVariant.withValues(alpha: 0.55),
          width: selected ? 1.4 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected ? accent : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: selected ? accent : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Animated hero waveform. A single [AnimationController] drives the entrance growth and
/// loops only while [active] (generation in progress); idle surfaces rest on a static
/// waveform so tests, battery and reduced-motion users stay quiet.
class _WaveBars extends StatefulWidget {
  const _WaveBars({
    required this.color,
    required this.active,
    this.height = 56,
    this.width,
    this.bars = 18,
  });

  final Color color;
  final bool active;
  final double height;
  final double? width;
  final int bars;

  @override
  State<_WaveBars> createState() => _WaveBarsState();
}

class _WaveBarsState extends State<_WaveBars>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduce != _reduceMotion) {
      _reduceMotion = reduce;
      _applyMotion();
    }
  }

  @override
  void didUpdateWidget(covariant _WaveBars oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _applyMotion();
  }

  void _applyMotion() {
    if (_reduceMotion) {
      _controller.stop();
      _controller.value = 1;
      return;
    }
    if (widget.active) {
      if (!_controller.isAnimating) _controller.repeat();
    } else if (_controller.isAnimating) {
      _controller.stop();
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      width: widget.width,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) => CustomPaint(
          painter: _WaveBarsPainter(
            progress: _controller.value,
            color: widget.color,
            bars: widget.bars,
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _WaveBarsPainter extends CustomPainter {
  const _WaveBarsPainter({
    required this.progress,
    required this.color,
    required this.bars,
  });

  final double progress;
  final Color color;
  final int bars;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0 || bars <= 0) return;
    final gap = size.width * 0.02 / bars;
    final barWidth = (size.width - gap * (bars - 1)) / bars;
    final radius = Radius.circular(barWidth / 2);
    final grow = Curves.easeOutCubic.transform(progress.clamp(0.0, 1.0));
    final phase = progress * math.pi * 4;
    final paint = Paint()..style = PaintingStyle.fill;
    for (var i = 0; i < bars; i++) {
      final xNorm = bars == 1 ? 0.5 : i / (bars - 1);
      final wave = math.sin(phase + i * 0.9) * 0.5 + 0.5;
      final envelope = math.sin(xNorm * math.pi);
      final factor = (0.28 + 0.72 * wave) * (0.45 + 0.55 * envelope);
      final height = (size.height * factor * (0.35 + 0.65 * grow)).clamp(
        barWidth,
        size.height,
      );
      final left = i * (barWidth + gap);
      final top = (size.height - height) / 2;
      paint.color = color.withValues(
        alpha: (color.a * (0.35 + 0.65 * factor)).clamp(0.0, 1.0),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left, top, barWidth, height),
          radius,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WaveBarsPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.bars != bars;
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    this.subtitle,
    this.trailing,
    required this.child,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: scheme.surfaceContainerLow.withValues(alpha: 0.94),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.xxl),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.07)
                : scheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 17.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  ?trailing,
                ],
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle!,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class _AdvancedTile extends StatelessWidget {
  const _AdvancedTile({
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: scheme.surfaceContainerLow.withValues(alpha: 0.90),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.xl),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.07)
                : scheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: PageStorageKey<String>('wave-adv-$title'),
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          iconColor: scheme.primary,
          collapsedIconColor: scheme.onSurfaceVariant,
          title: Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          subtitle: Text(
            subtitle,
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [child],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WrappedSection extends StatelessWidget {
  const _WrappedSection({required this.wave, required this.onCompute});

  final WaveState wave;
  final void Function(int days) onCompute;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final scheme = Theme.of(context).colorScheme;
    final wrapped = wave.wrapped;
    final periods = const [
      (7, '7 дней'),
      (30, '30 дней'),
      (365, '365 дней'),
      (0, 'Всё время'),
    ];
    final periodChips = Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final period in periods)
          ChoiceChip(
            key: ValueKey('wave-wrapped-period-${period.$1}'),
            label: Text(context.tr(period.$2)),
            selected: wave.wrappedDays == period.$1,
            onSelected: (_) => onCompute(period.$1),
          ),
      ],
    );
    if (wrapped == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          periodChips,
          const SizedBox(height: 10),
          Text(
            context.tr('Статистика ещё не рассчитана.'),
            style: const TextStyle(fontSize: 12.5),
          ),
          const SizedBox(height: 8),
          FilledButton.tonal(
            key: const ValueKey('wave-wrapped'),
            onPressed: () => onCompute(30),
            child: Text(context.tr('Показать за 30 дней')),
          ),
        ],
      );
    }
    final hours = wrapped.totalMs ~/ BigInt.from(3600000);
    final maxHour = wrapped.hourlyHeatmap.fold<int>(
      0,
      (max, value) => value > max ? value : max,
    );
    final maxDay = wrapped.dailyCounts.fold<int>(
      0,
      (max, value) => value > max ? value : max,
    );
    final heatmap = wrapped.hourlyHeatmap;
    final daily = wrapped.dailyCounts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        periodChips,
        const SizedBox(height: 10),
        Text(
          context.trArgs('Прослушиваний: {0} · часов: {1}', [
            wrapped.playCount,
            hours,
          ]),
          style: const TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 8),
        _FieldLabel(context.tr('Часовая активность (UTC)')),
        Wrap(
          spacing: 3,
          runSpacing: 3,
          children: [
            for (var h = 0; h < heatmap.length && h < 24; h++)
              Tooltip(
                message: '$h:00 — ${heatmap[h]}',
                child: Container(
                  width: 16,
                  height: 8 + (maxHour > 0 ? 24 * (heatmap[h] / maxHour) : 0),
                  decoration: BoxDecoration(
                    color: heatmap[h] == 0
                        ? scheme.onSurface.withValues(alpha: 0.08)
                        : primary.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
          ],
        ),
        if (daily.isNotEmpty) ...[
          const SizedBox(height: 10),
          _FieldLabel(context.tr('Активность по дням')),
          Wrap(
            spacing: 2,
            runSpacing: 2,
            children: [
              for (var d = 0; d < daily.length; d++)
                Tooltip(
                  message: context.trArgs('День {0}: {1}', [d + 1, daily[d]]),
                  child: Container(
                    width: 6,
                    height: 4 + (maxDay > 0 ? 22 * (daily[d] / maxDay) : 0),
                    decoration: BoxDecoration(
                      color: daily[d] == 0
                          ? scheme.onSurface.withValues(alpha: 0.08)
                          : primary.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
            ],
          ),
        ],
        if (wrapped.topArtists.isNotEmpty) ...[
          const SizedBox(height: 10),
          _FieldLabel(context.tr('Топ-исполнители')),
          for (final item in wrapped.topArtists.take(5))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  Text(
                    '${item.playCount}',
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
        ],
        if (wrapped.topAlbums.isNotEmpty) ...[
          const SizedBox(height: 8),
          _FieldLabel(context.tr('Топ-альбомы')),
          for (final item in wrapped.topAlbums.take(5))
            Text(
              '${item.label} — ${item.playCount}',
              style: const TextStyle(fontSize: 12.5),
            ),
        ],
        if (wrapped.topTracks.isNotEmpty) ...[
          const SizedBox(height: 8),
          _FieldLabel(context.tr('Топ-треки')),
          for (final item in wrapped.topTracks.take(5))
            Text(
              '${item.label} — ${item.playCount}',
              style: const TextStyle(fontSize: 12.5),
            ),
        ],
      ],
    );
  }
}
