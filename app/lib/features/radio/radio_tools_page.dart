import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database_repo.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../src/rust/api.dart' as rust;
import '../player/player_controller.dart';
import 'mic_recognize_card.dart';
import 'radio_catalog.dart';
import 'radio_playlist_import.dart';
import 'radio_tools_controller.dart';

const double _maxContentWidth = 1100;

enum _SavedFilter { all, favorites, history }

String _historyTimeLabel(int startedAtMs) {
  final d = DateTime.fromMillisecondsSinceEpoch(startedAtMs);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)}.${d.year} ${two(d.hour)}:${two(d.minute)}';
}

Color _stationSeed(String name) {
  const palette = [
    OmniPalette.brandViolet,
    OmniPalette.brandPink,
    OmniPalette.brandTeal,
    Color(0xFFFF9F43),
    Color(0xFF4D96FF),
  ];
  var hash = 0;
  for (final unit in name.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return palette[hash % palette.length];
}

String _monogram(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return 'FM';
  final parts = trimmed
      .split(RegExp(r'\s+'))
      .where((part) => part.isNotEmpty)
      .toList();
  if (parts.length >= 2) {
    return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
  }
  return trimmed.substring(0, math.min(2, trimmed.length)).toUpperCase();
}

InputDecoration _fieldDecoration(
  BuildContext context, {
  required String label,
  String? hint,
}) {
  final scheme = Theme.of(context).colorScheme;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final idle = OutlineInputBorder(
    borderRadius: BorderRadius.circular(OmniRadii.md),
    borderSide: BorderSide(
      color: isDark
          ? Colors.white.withValues(alpha: 0.10)
          : scheme.outlineVariant.withValues(alpha: 0.6),
    ),
  );
  return InputDecoration(
    isDense: true,
    labelText: label,
    hintText: hint,
    filled: true,
    fillColor: isDark
        ? Colors.white.withValues(alpha: 0.04)
        : scheme.surfaceContainerLow,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    border: idle,
    enabledBorder: idle,
    focusedBorder: idle.copyWith(
      borderSide: BorderSide(
        color: scheme.primary.withValues(alpha: 0.65),
        width: 1.4,
      ),
    ),
  );
}

class RadioToolsPage extends ConsumerStatefulWidget {
  const RadioToolsPage({super.key});

  @override
  ConsumerState<RadioToolsPage> createState() => _RadioToolsPageState();
}

class _RadioToolsPageState extends ConsumerState<RadioToolsPage> {
  final _query = TextEditingController();
  final _tag = TextEditingController();
  final _country = TextEditingController();
  final _customName = TextEditingController();
  final _customUrl = TextEditingController();
  final _customTags = TextEditingController();
  final _icyRaw = TextEditingController();
  final _playlistInput = TextEditingController();
  final _playlistBase = TextEditingController();
  final _alarmLabel = TextEditingController();
  final _alarmTime = TextEditingController(text: '07:30');
  final _alarmSource = TextEditingController();
  final _recordingPath = TextEditingController();
  bool _splitByTrack = true;
  bool _alarmLabelSeeded = false;
  _SavedFilter _savedFilter = _SavedFilter.all;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_alarmLabelSeeded) {
      _alarmLabelSeeded = true;
      _alarmLabel.text = context.tr('Подъём');
    }
  }

  Future<void> _openImportDialog() async {
    final entries = await showDialog<List<RadioPlaylistEntry>>(
      context: context,
      builder: (_) => const _RadioPlaylistImportDialog(),
    );
    if (entries == null || entries.isEmpty || !mounted) return;
    await ref
        .read(radioToolsControllerProvider.notifier)
        .importPlaylistStations(entries);
  }

  List<Widget> _buildSavedRows(
    RadioToolsState state,
    RadioToolsController controller,
  ) {
    final stations = _savedFilter == _SavedFilter.favorites
        ? state.saved
              .where((station) => state.favorites.contains(station.id))
              .toList()
        : state.saved;
    if (stations.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: OmniSpace.sm),
          child: Text(
            context.tr('Нет станций в этом фильтре.'),
            style: const TextStyle(fontSize: 12.5),
          ),
        ),
      ];
    }
    return [
      for (final station in stations)
        _StationRow(
          station: station,
          selected: state.selected?.id == station.id,
          favorite: state.favorites.contains(station.id),
          favoriteKey: ValueKey('radio-fav-${station.id}'),
          onTap: () => controller.select(station),
          onPlay: () => controller.play(station),
          onFavorite: () => controller.toggleFavorite(station.id),
          onDelete: station.isCustom
              ? () => controller.deleteCustom(station.id)
              : null,
        ),
    ];
  }

  List<Widget> _buildHistoryRows(
    RadioToolsState state,
    RadioToolsController controller,
    List<RadioStationEntry> catalog,
  ) {
    final history = state.history;
    if (history.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: OmniSpace.sm),
          child: Text(
            context.tr('История радио пока пуста.'),
            style: const TextStyle(fontSize: 12.5),
          ),
        ),
      ];
    }
    final savedById = {for (final s in state.saved) s.id: s.name};
    final catalogById = {for (final e in catalog) e.id: e.name};
    return [
      for (final entry in history)
        _HistoryRow(
          key: ValueKey('radio-history-${entry.id}'),
          name:
              savedById[entry.stationId] ??
              catalogById[entry.stationId] ??
              entry.stationId,
          subtitle:
              '${_historyTimeLabel(entry.startedAtMs)}'
              '${entry.recordingPath == null || entry.recordingPath!.isEmpty ? '' : ' · ${context.tr('есть запись')}'}',
          onTap: () => controller.playHistoryEntry(entry),
        ),
    ];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(radioToolsControllerProvider.notifier).refresh();
    });
  }

  @override
  void dispose() {
    for (final c in [
      _query,
      _tag,
      _country,
      _customName,
      _customUrl,
      _customTags,
      _icyRaw,
      _playlistInput,
      _playlistBase,
      _alarmLabel,
      _alarmTime,
      _alarmSource,
      _recordingPath,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(radioToolsControllerProvider);
    final controller = ref.read(radioToolsControllerProvider.notifier);
    final player = ref.watch(playerControllerProvider);
    final catalog =
        ref.watch(radioCatalogProvider).asData?.value ??
        const <RadioStationEntry>[];
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    final activeAlarms = state.alarms.where((alarm) => alarm.enabled).length;
    final sleepEndsAtMs = player.sleepEndsAtMs;
    final sleepStatus = player.hasSleepTimer
        ? context.trArgs('Активен: осталось {0}', [
            sleepEndsAtMs == null
                ? context.tr('до конца трека')
                : context.trArgs('{0} с', [
                    ((sleepEndsAtMs - DateTime.now().millisecondsSinceEpoch)
                            .clamp(0, 1 << 50)) ~/
                        1000,
                  ]),
          ])
        : context.tr('Не активен');

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.8, -1.0),
                    radius: 1.15,
                    colors: [
                      scheme.primary.withValues(alpha: isDark ? 0.15 : 0.09),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final side = math.max(
                OmniSpace.lg,
                (constraints.maxWidth - _maxContentWidth) / 2,
              );
              return SingleChildScrollView(
                key: const PageStorageKey('radio-tools-scroll'),
                padding: EdgeInsets.fromLTRB(
                  side,
                  OmniSpace.sm,
                  side,
                  OmniSpace.xxxl,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PageHero(
                      icon: Icons.radio_rounded,
                      title: context.tr('Инструменты радио'),
                      subtitle: context.tr(
                        'Каталог Radio Browser, запись эфира, будильники и история',
                      ),
                      chips: [
                        _HeroStatChip(
                          icon: Icons.bookmarks_rounded,
                          label: context.trArgs('Сохранено: {0}', [
                            state.saved.length,
                          ]),
                        ),
                        _HeroStatChip(
                          icon: Icons.alarm_rounded,
                          label: context.trArgs('Будильников: {0}', [
                            activeAlarms,
                          ]),
                        ),
                        if (state.recording?.active == true)
                          _HeroStatChip(
                            icon: Icons.fiber_manual_record_rounded,
                            label: context.tr('Идёт запись'),
                          ),
                      ],
                      trailing: IconButton.filledTonal(
                        tooltip: context.tr('Обновить сохранённые'),
                        onPressed: controller.refresh,
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.white.withValues(
                            alpha: isDark ? 0.14 : 0.42,
                          ),
                          foregroundColor: foreground,
                        ),
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    ),
                    if (state.error != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: context.tr(state.error!),
                        color: scheme.error,
                        icon: Icons.error_outline_rounded,
                      ),
                    ],
                    if (state.info != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: context.tr(state.info!),
                        color: scheme.primary,
                        icon: Icons.check_circle_outline_rounded,
                      ),
                    ],
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.travel_explore_rounded,
                      title: context.tr('Каталог Radio Browser'),
                      subtitle: context.tr(
                        'Поиск по названию/тегам/стране. Станция РФ идёт DIRECT, остальные — через VPN-прокси (если включён).',
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            key: const ValueKey('radio-browser-query'),
                            controller: _query,
                            decoration: _fieldDecoration(
                              context,
                              hint: context.tr('Название или жанр'),
                              label: context.tr('Запрос'),
                            ),
                            onSubmitted: (_) => controller.search(
                              query: _query.text,
                              tag: _tag.text,
                              country: _country.text,
                            ),
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final tagField = TextField(
                                controller: _tag,
                                decoration: _fieldDecoration(
                                  context,
                                  label: context.tr('Тег'),
                                ),
                              );
                              final countryField = TextField(
                                controller: _country,
                                decoration: _fieldDecoration(
                                  context,
                                  label: context.tr('Страна (RU)'),
                                ),
                              );
                              final searchButton = _PrimaryButton(
                                key: const ValueKey('radio-browser-search'),
                                onPressed: state.busy
                                    ? null
                                    : () => controller.search(
                                        query: _query.text,
                                        tag: _tag.text,
                                        country: _country.text,
                                      ),
                                icon: Icons.search_rounded,
                                label: context.tr('Найти'),
                              );
                              if (constraints.maxWidth < 560) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    tagField,
                                    const SizedBox(height: OmniSpace.sm),
                                    countryField,
                                    const SizedBox(height: OmniSpace.sm),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: searchButton,
                                    ),
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: tagField),
                                  const SizedBox(width: OmniSpace.sm),
                                  SizedBox(width: 132, child: countryField),
                                  const SizedBox(width: OmniSpace.sm),
                                  searchButton,
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: OmniSpace.md),
                          if (state.results.isEmpty)
                            _InsetPanel(
                              icon: Icons.radio_rounded,
                              child: Text(
                                context.tr('Введите запрос и нажмите «Найти».'),
                                style: const TextStyle(fontSize: 12),
                              ),
                            )
                          else ...[
                            _GroupLabel(
                              icon: Icons.list_rounded,
                              label: context.trArgs('Найдено станций: {0}', [
                                state.results.take(30).length,
                              ]),
                            ),
                            const SizedBox(height: OmniSpace.sm),
                            for (final station in state.results.take(30))
                              _StationRow(
                                station: station,
                                selected: state.selected?.id == station.id,
                                onTap: () => controller.select(station),
                                onPlay: () => controller.play(station),
                                onSave: () => controller.saveStation(station),
                              ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.add_circle_outline_rounded,
                      title: context.tr('Своя станция'),
                      subtitle: context.tr(
                        'Добавьте любой прямой поток (MP3/AAC/OGG/FLAC) или плейлист .pls/.m3u.',
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            key: const ValueKey('radio-custom-name'),
                            controller: _customName,
                            decoration: _fieldDecoration(
                              context,
                              label: context.tr('Название'),
                            ),
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          TextField(
                            key: const ValueKey('radio-custom-url'),
                            controller: _customUrl,
                            decoration: _fieldDecoration(
                              context,
                              label: context.tr('URL потока'),
                              hint: 'https://…',
                            ),
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          TextField(
                            controller: _customTags,
                            decoration: _fieldDecoration(
                              context,
                              label: context.tr('Теги через запятую'),
                            ),
                          ),
                          const SizedBox(height: OmniSpace.lg),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _PrimaryButton(
                                key: const ValueKey('radio-custom-add'),
                                onPressed: state.busy
                                    ? null
                                    : () => controller.addCustom(
                                        name: _customName.text,
                                        streamUrl: _customUrl.text,
                                        tags: _customTags.text,
                                      ),
                                icon: Icons.add_rounded,
                                label: context.tr('Сохранить и включить'),
                              ),
                              _GhostButton(
                                key: const ValueKey('radio-import-m3u-open'),
                                onPressed: state.busy
                                    ? null
                                    : _openImportDialog,
                                icon: Icons.playlist_add_rounded,
                                label: context.tr('Импорт M3U/PLS'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (state.saved.isNotEmpty || state.history.isNotEmpty) ...[
                      const SizedBox(height: OmniSpace.lg),
                      _GlassCard(
                        icon: Icons.bookmarks_rounded,
                        title: context.trArgs('Сохранённые станции ({0})', [
                          state.saved.length,
                        ]),
                        subtitle: context.tr(
                          'Избранное, свои потоки, история и быстрый запуск',
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              spacing: OmniSpace.sm,
                              runSpacing: OmniSpace.xs,
                              children: [
                                ChoiceChip(
                                  key: const ValueKey('radio-filter-all'),
                                  label: Text(context.tr('Все')),
                                  selected: _savedFilter == _SavedFilter.all,
                                  onSelected: (_) => setState(
                                    () => _savedFilter = _SavedFilter.all,
                                  ),
                                ),
                                ChoiceChip(
                                  key: const ValueKey('radio-filter-favorites'),
                                  label: Text(context.tr('Избранное')),
                                  selected:
                                      _savedFilter == _SavedFilter.favorites,
                                  onSelected: (_) => setState(
                                    () => _savedFilter = _SavedFilter.favorites,
                                  ),
                                ),
                                ChoiceChip(
                                  key: const ValueKey('radio-filter-history'),
                                  label: Text(context.tr('История')),
                                  selected:
                                      _savedFilter == _SavedFilter.history,
                                  onSelected: (_) => setState(
                                    () => _savedFilter = _SavedFilter.history,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: OmniSpace.sm),
                            if (_savedFilter == _SavedFilter.history)
                              ..._buildHistoryRows(state, controller, catalog)
                            else
                              ..._buildSavedRows(state, controller),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.stream_rounded,
                      title: context.tr('ICY-метаданные и разбор плейлиста'),
                      subtitle: context.tr(
                        'Разбор StreamTitle и списков воспроизведения .pls / .m3u',
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            key: const ValueKey('radio-icy-raw'),
                            controller: _icyRaw,
                            decoration: _fieldDecoration(
                              context,
                              label: context.tr('StreamTitle=... (сырой ICY)'),
                            ),
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _GhostButton(
                                key: const ValueKey('radio-icy-parse'),
                                onPressed: () => controller.parseIcy(
                                  _icyRaw.text,
                                  stationName: state.selected?.name,
                                ),
                                icon: Icons.stream_rounded,
                                label: context.tr('Разобрать ICY'),
                              ),
                            ],
                          ),
                          if (state.icy != null) ...[
                            const SizedBox(height: OmniSpace.md),
                            _InsetPanel(
                              icon: Icons.music_note_rounded,
                              child: Text(
                                context.trArgs('Исполнитель: {0} · Трек: {1}', [
                                  state.icy!.parsedArtist ?? '—',
                                  state.icy!.parsedTrack ?? state.icy!.rawTitle,
                                ]),
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                          const SizedBox(height: OmniSpace.lg),
                          Divider(
                            height: 1,
                            color: foreground.withValues(alpha: 0.08),
                          ),
                          const SizedBox(height: OmniSpace.lg),
                          TextField(
                            controller: _playlistInput,
                            maxLines: 2,
                            decoration: _fieldDecoration(
                              context,
                              label: context.tr('Содержимое .pls / .m3u'),
                            ),
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final baseField = TextField(
                                controller: _playlistBase,
                                decoration: _fieldDecoration(
                                  context,
                                  label: context.tr(
                                    'Базовый URL (для относительных)',
                                  ),
                                ),
                              );
                              final parse = _GhostButton(
                                onPressed: () => controller.parsePlaylist(
                                  _playlistInput.text,
                                  baseUrl: _playlistBase.text.trim().isEmpty
                                      ? null
                                      : _playlistBase.text.trim(),
                                ),
                                icon: Icons.playlist_play_rounded,
                                label: context.tr('Разобрать'),
                              );
                              final resolve = _GhostButton(
                                onPressed: state.busy
                                    ? null
                                    : () => controller.resolvePlaylist(
                                        _playlistBase.text.trim().isEmpty
                                            ? _playlistInput.text.trim()
                                            : _playlistBase.text.trim(),
                                      ),
                                icon: Icons.link_rounded,
                                label: 'Resolve URL',
                              );
                              if (constraints.maxWidth < 620) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    baseField,
                                    const SizedBox(height: OmniSpace.sm),
                                    Wrap(
                                      spacing: OmniSpace.sm,
                                      runSpacing: OmniSpace.sm,
                                      children: [parse, resolve],
                                    ),
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: baseField),
                                  const SizedBox(width: OmniSpace.sm),
                                  parse,
                                  const SizedBox(width: OmniSpace.sm),
                                  resolve,
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.fiber_manual_record_rounded,
                      title: context.tr('Запись эфира'),
                      subtitle: context.tr(
                        'Запись потока в папку recordings. При включённой нарезке части сохраняются по трекам ICY.',
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _InsetPanel(
                            icon: state.selected == null
                                ? Icons.info_outline_rounded
                                : Icons.radio_rounded,
                            child: Text(
                              state.selected == null
                                  ? context.tr(
                                      'Станция не выбрана — нажмите на станцию в списке или сохраните свою.',
                                    )
                                  : context.trArgs('Выбрана: {0} · {1}', [
                                      state.selected!.name,
                                      state.selected!.streamUrl,
                                    ]),
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          Material(
                            color: Colors.transparent,
                            child: SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(context.tr('Нарезать по трекам')),
                              value: _splitByTrack,
                              onChanged: (v) =>
                                  setState(() => _splitByTrack = v),
                            ),
                          ),
                          const SizedBox(height: OmniSpace.xs),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _PrimaryButton(
                                key: const ValueKey('radio-record-start'),
                                onPressed: state.busy || state.selected == null
                                    ? null
                                    : () => controller.startRecording(
                                        station: state.selected!,
                                        splitByTrack: _splitByTrack,
                                      ),
                                icon: Icons.fiber_manual_record_rounded,
                                label: context.tr('Начать запись'),
                              ),
                              _GhostButton(
                                key: const ValueKey('radio-record-stop'),
                                onPressed: state.selected == null
                                    ? null
                                    : () => controller.stopRecording(
                                        state.selected!.id,
                                      ),
                                icon: Icons.stop_rounded,
                                label: context.tr('Остановить'),
                              ),
                            ],
                          ),
                          if (state.recording != null) ...[
                            const SizedBox(height: OmniSpace.md),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  margin: const EdgeInsets.only(top: 4),
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: state.recording!.active
                                        ? scheme.error
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(width: OmniSpace.sm),
                                Expanded(
                                  child: Text(
                                    context.trArgs(
                                      'Запись: {0} · {1} · {2} байт',
                                      [
                                        context.tr(
                                          state.recording!.active
                                              ? 'идёт'
                                              : 'остановлена',
                                        ),
                                        state.recording!.path,
                                        state.recording!.bytes,
                                      ],
                                    ),
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      height: 1.35,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.graphic_eq_rounded,
                      title: context.tr('Сейчас в эфире и фингерпринтинг'),
                      subtitle: context.tr(
                        'ICY-трек можно добавить в медиатеку или скачать найденную версию. '
                        'Распознавание записи: внешний fpcalc (Chromaprint) + AcoustID API (ключ в настройках).',
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (state.icy != null)
                            _InsetPanel(
                              icon: Icons.music_note_rounded,
                              child: Text(
                                '${state.icy!.parsedArtist ?? ''} — ${state.icy!.parsedTrack ?? state.icy!.rawTitle}',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: foreground,
                                ),
                              ),
                            )
                          else
                            _InsetPanel(
                              icon: Icons.info_outline_rounded,
                              child: Text(
                                context.tr(
                                  'Нет ICY-события: разберите метаданные выше или включите станцию.',
                                ),
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _PrimaryButton(
                                key: const ValueKey('radio-add-to-library'),
                                onPressed: state.busy || state.icy == null
                                    ? null
                                    : () => controller.addCurrentToLibrary(
                                        station: state.selected,
                                      ),
                                icon: Icons.library_music_rounded,
                                label: context.tr('В медиатеку'),
                              ),
                              _GhostButton(
                                key: const ValueKey('radio-download-track'),
                                onPressed: state.busy || state.icy == null
                                    ? null
                                    : () => controller.downloadCurrentTrack(
                                        station: state.selected,
                                      ),
                                icon: Icons.download_rounded,
                                label: context.tr('Скачать версию'),
                              ),
                            ],
                          ),
                          const SizedBox(height: OmniSpace.lg),
                          Text(
                            context.tr('Распознавание записи'),
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: foreground,
                            ),
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final pathField = TextField(
                                key: const ValueKey('radio-record-path'),
                                controller: _recordingPath,
                                decoration: _fieldDecoration(
                                  context,
                                  label: context.tr(
                                    'Путь к записи эфира для распознавания',
                                  ),
                                ),
                              );
                              final recognize = _GhostButton(
                                key: const ValueKey('radio-recognize'),
                                onPressed: state.busy
                                    ? null
                                    : () => controller.recognizeRecording(
                                        _recordingPath.text.trim(),
                                      ),
                                icon: Icons.fingerprint_rounded,
                                label: context.tr('Распознать'),
                              );
                              if (constraints.maxWidth < 480) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    pathField,
                                    const SizedBox(height: OmniSpace.sm),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: recognize,
                                    ),
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: pathField),
                                  const SizedBox(width: OmniSpace.sm),
                                  recognize,
                                ],
                              );
                            },
                          ),
                          if (state.lastRecognized != null) ...[
                            const SizedBox(height: OmniSpace.md),
                            _InsetPanel(
                              icon: Icons.fingerprint_rounded,
                              child: Text(
                                '${state.lastRecognized!['title']} — ${state.lastRecognized!['artist_text']} '
                                '(score ${state.lastRecognized!['score']})',
                                key: const ValueKey('radio-recognized'),
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                          const SizedBox(height: OmniSpace.lg),
                          Divider(
                            height: 1,
                            color: foreground.withValues(alpha: 0.08),
                          ),
                          const SizedBox(height: OmniSpace.lg),
                          _GroupLabel(
                            icon: Icons.history_rounded,
                            label: context.trArgs('Что играло ({0})', [
                              state.nowPlaying.length,
                            ]),
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          if (state.nowPlaying.isEmpty)
                            Text(
                              context.tr(
                                'Пока пусто — включите станцию или разберите ICY.',
                              ),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            )
                          else
                            for (final entry in state.nowPlaying.take(8))
                              Padding(
                                padding: const EdgeInsets.only(
                                  bottom: OmniSpace.xs,
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: scheme.primary.withValues(
                                            alpha: 0.7,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: OmniSpace.sm),
                                    Expanded(
                                      child: Text(
                                        '${entry.artist == null ? '' : '${entry.artist} — '}${entry.title} '
                                        '(${entry.source})',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          height: 1.35,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    const MicRecognizeCard(),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.bedtime_rounded,
                      title: context.tr('Таймер сна'),
                      subtitle:
                          '${context.tr('Остановить воспроизведение через заданное время или после текущего трека.')} '
                          '$sleepStatus',
                      child: Wrap(
                        spacing: OmniSpace.sm,
                        runSpacing: OmniSpace.sm,
                        children: [
                          _GhostButton(
                            key: const ValueKey('radio-sleep-15'),
                            onPressed: () => ref
                                .read(playerControllerProvider.notifier)
                                .setSleepTimer(const Duration(minutes: 15)),
                            icon: Icons.bedtime_rounded,
                            label: context.trArgs('{0} мин', [15]),
                          ),
                          _GhostButton(
                            key: const ValueKey('radio-sleep-30'),
                            onPressed: () => ref
                                .read(playerControllerProvider.notifier)
                                .setSleepTimer(const Duration(minutes: 30)),
                            icon: Icons.bedtime_rounded,
                            label: context.trArgs('{0} мин', [30]),
                          ),
                          _GhostButton(
                            key: const ValueKey('radio-sleep-60'),
                            onPressed: () => ref
                                .read(playerControllerProvider.notifier)
                                .setSleepTimer(const Duration(minutes: 60)),
                            icon: Icons.bedtime_rounded,
                            label: context.trArgs('{0} мин', [60]),
                          ),
                          _GhostButton(
                            key: const ValueKey('radio-sleep-track'),
                            onPressed: () => ref
                                .read(playerControllerProvider.notifier)
                                .setSleepTimer(
                                  const Duration(hours: 1),
                                  afterCurrentTrack: true,
                                ),
                            icon: Icons.music_note_rounded,
                            label: context.tr('После трека'),
                          ),
                          _GhostButton(
                            key: const ValueKey('radio-sleep-cancel'),
                            onPressed: () => ref
                                .read(playerControllerProvider.notifier)
                                .cancelSleepTimer(),
                            icon: Icons.close_rounded,
                            label: context.tr('Отменить'),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.alarm_rounded,
                      title: context.tr('Будильники'),
                      subtitle: context.tr(
                        'Системный AlarmManager/notification на Android (GMS-free) + резервная проверка в приложении каждые 20 с.',
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final labelField = TextField(
                                key: const ValueKey('radio-alarm-label'),
                                controller: _alarmLabel,
                                decoration: _fieldDecoration(
                                  context,
                                  label: context.tr('Название'),
                                ),
                              );
                              final timeField = TextField(
                                key: const ValueKey('radio-alarm-time'),
                                controller: _alarmTime,
                                decoration: _fieldDecoration(
                                  context,
                                  label: context.tr('ЧЧ:ММ'),
                                ),
                              );
                              if (constraints.maxWidth < 420) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    labelField,
                                    const SizedBox(height: OmniSpace.sm),
                                    timeField,
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: labelField),
                                  const SizedBox(width: OmniSpace.sm),
                                  SizedBox(width: 110, child: timeField),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          TextField(
                            key: const ValueKey('radio-alarm-source'),
                            controller: _alarmSource,
                            decoration: _fieldDecoration(
                              context,
                              label: context.tr(
                                'URL потока или пусто = выбранная станция',
                              ),
                            ),
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: _PrimaryButton(
                              key: const ValueKey('radio-alarm-save'),
                              onPressed: () {
                                final parts = _alarmTime.text.split(':');
                                final hour = int.tryParse(parts.first) ?? 7;
                                final minute = parts.length > 1
                                    ? int.tryParse(parts[1]) ?? 0
                                    : 0;
                                controller.saveAlarm(
                                  label: _alarmLabel.text,
                                  hour: hour,
                                  minute: minute,
                                  sourceType: 'radio',
                                  sourceRef: _alarmSource.text.trim().isEmpty
                                      ? state.selected?.streamUrl
                                      : _alarmSource.text.trim(),
                                );
                              },
                              icon: Icons.alarm_add_rounded,
                              label: context.tr('Сохранить будильник'),
                            ),
                          ),
                          if (state.alarms.isNotEmpty) ...[
                            const SizedBox(height: OmniSpace.lg),
                            for (final alarm in state.alarms)
                              _AlarmTile(
                                alarm: alarm,
                                onDelete: () =>
                                    controller.deleteAlarm(alarm.id),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _StationRow extends StatelessWidget {
  const _StationRow({
    required this.station,
    required this.selected,
    required this.onTap,
    required this.onPlay,
    this.onSave,
    this.onFavorite,
    this.favorite = false,
    this.favoriteKey,
    this.onDelete,
  });

  final rust.RadioStation station;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onPlay;
  final VoidCallback? onSave;
  final VoidCallback? onFavorite;
  final bool favorite;
  final Key? favoriteKey;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    final seed = _stationSeed(station.name);
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.sm),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(OmniSpace.sm),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: selected ? 0.08 : 0.04)
                  : scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(OmniRadii.lg),
              border: Border.all(
                color: selected
                    ? scheme.primary.withValues(alpha: 0.55)
                    : isDark
                    ? Colors.white.withValues(alpha: 0.06)
                    : Colors.black.withValues(alpha: 0.05),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(OmniRadii.md),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: OmniPalette.aurora(seed),
                    ),
                  ),
                  child: Text(
                    _monogram(station.name),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                const SizedBox(width: OmniSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        station.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: foreground,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${station.countryCode} · ${station.codec} ${station.bitrateKbps} kbps'
                        '${station.isCustom ? ' · ${context.tr('своя')}' : ''}'
                        '${station.tags.isEmpty ? '' : ' · ${station.tags.take(3).join(', ')}'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (onSave != null)
                  IconButton(
                    tooltip: context.tr('Сохранить'),
                    visualDensity: VisualDensity.compact,
                    onPressed: onSave,
                    icon: Icon(
                      Icons.bookmark_add_outlined,
                      size: 19,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                if (onFavorite != null)
                  IconButton(
                    key: favoriteKey,
                    tooltip: context.tr('Избранное'),
                    visualDensity: VisualDensity.compact,
                    onPressed: onFavorite,
                    icon: Icon(
                      favorite
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      size: 19,
                      color: favorite
                          ? const Color(0xFFFF4D8D)
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                if (onDelete != null)
                  IconButton(
                    tooltip: context.tr('Удалить'),
                    visualDensity: VisualDensity.compact,
                    onPressed: onDelete,
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 19,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                IconButton(
                  tooltip: context.tr('Слушать'),
                  visualDensity: VisualDensity.compact,
                  onPressed: onPlay,
                  style: IconButton.styleFrom(
                    foregroundColor: scheme.primary,
                    backgroundColor: scheme.primary.withValues(alpha: 0.14),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded, size: 21),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AlarmTile extends StatelessWidget {
  const _AlarmTile({required this.alarm, required this.onDelete});

  final DbAlarm alarm;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    final time =
        '${alarm.hour.toString().padLeft(2, '0')}:${alarm.minute.toString().padLeft(2, '0')}';
    return Container(
      margin: const EdgeInsets.only(bottom: OmniSpace.sm),
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.black.withValues(alpha: 0.05),
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(OmniRadii.md),
              color: scheme.primary.withValues(
                alpha: alarm.enabled ? 0.18 : 0.08,
              ),
            ),
            child: Text(
              time,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
                color: alarm.enabled ? scheme.primary : scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: OmniSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  alarm.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: foreground,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${context.tr(alarm.enabled ? 'вкл' : 'выкл')} · '
                  '${context.trArgs('дней: {0}', [alarm.daysMask])} · '
                  '${context.tr(alarm.sourceRef == null ? 'текущая станция' : 'источник задан')}'
                  '${alarm.lastFiredDate == null ? '' : ' · ${context.trArgs('последний запуск {0}', [alarm.lastFiredDate!])}'}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.3,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: context.tr('Удалить'),
            onPressed: onDelete,
            icon: Icon(
              Icons.delete_outline_rounded,
              size: 19,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _PageHero extends StatelessWidget {
  const _PageHero({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.chips = const [],
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final List<Widget> chips;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    final block = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: isDark ? 0.14 : 0.42),
              ),
              child: Icon(icon, size: 20, color: foreground),
            ),
            const SizedBox(width: OmniSpace.md),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                  height: 1.15,
                  color: foreground,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: OmniSpace.xs),
        Text(
          subtitle,
          style: TextStyle(
            fontSize: 13,
            color: foreground.withValues(alpha: 0.78),
          ),
        ),
        if (chips.isNotEmpty) ...[
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.xs,
            runSpacing: OmniSpace.xs,
            children: chips,
          ),
        ],
      ],
    );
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
              isDark ? 0.42 : 0.28,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              const Color(0xFF1D2B4D),
              isDark ? 0.50 : 0.18,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.secondary,
              isDark ? 0.30 : 0.20,
            )!,
          ],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -22,
            top: -34,
            child: IgnorePointer(
              child: Container(
                width: 140,
                height: 140,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
              ),
            ),
          ),
          Positioned(
            right: 18,
            bottom: -12,
            child: IgnorePointer(
              child: Icon(
                icon,
                size: 104,
                color: Colors.white.withValues(alpha: 0.09),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(OmniSpace.xl),
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (trailing == null) return block;
                if (constraints.maxWidth < 520) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      block,
                      const SizedBox(height: OmniSpace.md),
                      trailing!,
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: block),
                    const SizedBox(width: OmniSpace.lg),
                    trailing!,
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroStatChip extends StatelessWidget {
  const _HeroStatChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: isDark ? 0.10 : 0.42),
        borderRadius: OmniRadii.pillAll,
        border: Border.all(color: foreground.withValues(alpha: 0.14)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: foreground.withValues(alpha: 0.85)),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              height: 1.2,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

class _GlassCard extends StatelessWidget {
  const _GlassCard({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.child,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.all(OmniSpace.lg),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.06)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(OmniRadii.md),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      scheme.primary.withValues(alpha: 0.26),
                      scheme.primary.withValues(alpha: 0.08),
                    ],
                  ),
                ),
                child: Icon(icon, size: 19, color: scheme.primary),
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                        color: foreground,
                      ),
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

class _InsetPanel extends StatelessWidget {
  const _InsetPanel({required this.icon, required this.child});

  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.md),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.black.withValues(alpha: 0.05),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: scheme.primary),
          const SizedBox(width: OmniSpace.sm),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _GroupLabel extends StatelessWidget {
  const _GroupLabel({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 14, color: scheme.onSurfaceVariant),
        const SizedBox(width: OmniSpace.xs),
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.3,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final radius = OmniRadii.pillAll;
    return Opacity(
      opacity: enabled ? 1 : 0.42,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.primary,
              Color.lerp(scheme.primary, scheme.secondary, 0.75)!,
            ],
          ),
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.30),
                    blurRadius: 18,
                    spreadRadius: -4,
                    offset: const Offset(0, 8),
                  ),
                ]
              : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: radius,
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18, color: scheme.onPrimary),
                    const SizedBox(width: OmniSpace.sm),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      color: scheme.onPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GhostButton extends StatelessWidget {
  const _GhostButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: foreground,
        disabledForegroundColor: foreground.withValues(alpha: 0.38),
        backgroundColor: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.7),
        side: BorderSide(color: foreground.withValues(alpha: 0.16)),
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        minimumSize: const Size(0, 44),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18),
            const SizedBox(width: OmniSpace.sm),
          ],
          Text(label),
        ],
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
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    super.key,
    required this.name,
    required this.subtitle,
    required this.onTap,
  });

  final String name;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.xs),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: OmniSpace.sm,
              vertical: OmniSpace.xs,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.history_rounded,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: OmniSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.play_arrow_rounded, size: 20, color: scheme.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RadioPlaylistImportDialog extends StatefulWidget {
  const _RadioPlaylistImportDialog();

  @override
  State<_RadioPlaylistImportDialog> createState() =>
      _RadioPlaylistImportDialogState();
}

class _RadioPlaylistImportDialogState
    extends State<_RadioPlaylistImportDialog> {
  final _text = TextEditingController();
  RadioPlaylistParseResult _parsed = const RadioPlaylistParseResult(
    entries: [],
    rejected: 0,
  );
  String? _error;

  @override
  void initState() {
    super.initState();
    _text.addListener(_reparse);
  }

  @override
  void dispose() {
    _text.removeListener(_reparse);
    _text.dispose();
    super.dispose();
  }

  void _reparse() {
    setState(() {
      _parsed = parseRadioPlaylistText(_text.text);
    });
  }

  Future<void> _pickFile() async {
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: context.tr('Выберите плейлист M3U/PLS'),
        type: FileType.custom,
        allowedExtensions: const ['m3u', 'm3u8', 'pls'],
      );
      if (picked == null) return;
      final raw = await picked.readAsBytes();
      final text = utf8.decode(raw, allowMalformed: true);
      if (!mounted) return;
      _text.text = text;
      _reparse();
    } catch (error) {
      if (!mounted) return;
      setState(
        () =>
            _error = context.trArgs('Не удалось прочитать файл: {0}', [error]),
      );
    }
  }

  String _previewText(BuildContext context) {
    final parts = [
      context.trArgs('Станций: {0}', [_parsed.entries.length]),
      context.trArgs('отклонено строк: {0}', [_parsed.rejected]),
      if (_parsed.playlistName != null)
        context.trArgs('плейлист: {0}', [_parsed.playlistName]),
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      key: const ValueKey('radio-import-m3u-dialog'),
      title: Text(context.tr('Импорт M3U/PLS')),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                context.tr(
                  'Вставьте текст плейлиста или выберите файл .m3u/.m3u8/.pls. '
                  'Импортируются только http/https потоки, дубликаты пропускаются.',
                ),
                style: const TextStyle(fontSize: 12.5, height: 1.35),
              ),
              const SizedBox(height: OmniSpace.sm),
              TextField(
                key: const ValueKey('radio-import-m3u-text'),
                controller: _text,
                minLines: 5,
                maxLines: 8,
                decoration: _fieldDecoration(
                  context,
                  label: 'M3U / PLS',
                  hint: '#EXTM3U\n#EXTINF:-1,Station\nhttps://…',
                ),
              ),
              const SizedBox(height: OmniSpace.sm),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _GhostButton(
                    key: const ValueKey('radio-import-m3u-pick'),
                    onPressed: _pickFile,
                    icon: Icons.folder_open_rounded,
                    label: context.tr('Выбрать файл'),
                  ),
                  const SizedBox(width: OmniSpace.sm),
                  Expanded(
                    child: Text(
                      _previewText(context),
                      key: const ValueKey('radio-import-m3u-preview'),
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: OmniSpace.sm),
                Text(
                  _error!,
                  style: TextStyle(fontSize: 12, color: scheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('radio-import-m3u-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('Отмена')),
        ),
        FilledButton(
          key: const ValueKey('radio-import-m3u-confirm'),
          onPressed: _parsed.entries.isEmpty
              ? null
              : () => Navigator.of(context).pop(_parsed.entries),
          child: Text(context.tr('Импортировать')),
        ),
      ],
    );
  }
}
