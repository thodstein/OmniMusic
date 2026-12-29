import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../src/rust/api.dart' as rust;
import '../../widgets/media_tile.dart';
import '../player/player_controller.dart';
import 'wave_controller.dart';

class WavePage extends ConsumerStatefulWidget {
  const WavePage({super.key});

  @override
  ConsumerState<WavePage> createState() => _WavePageState();
}

class _WavePageState extends ConsumerState<WavePage> {
  final _artistController = TextEditingController();
  final _playlistNameController = TextEditingController();
  final _playlistRulesController = TextEditingController(text: '{"limit":20}');
  bool _smart = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(waveControllerProvider.notifier).refresh();
      ref.read(waveControllerProvider.notifier).computeWrapped();
    });
  }

  @override
  void dispose() {
    _artistController.dispose();
    _playlistNameController.dispose();
    _playlistRulesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final wave = ref.watch(waveControllerProvider);
    final controller = ref.read(waveControllerProvider.notifier);
    final player = ref.watch(playerControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    final plan = wave.plan;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Моя волна и вкусы'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            onPressed: wave.loading ? null : controller.refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (wave.error != null)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.redAccent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(wave.error!, style: const TextStyle(fontSize: 12)),
            ),
          _WaveCard(
            title: 'Параметры волны',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Настроение', style: TextStyle(fontSize: 12)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final entry in const [
                      (rust.WaveMood.any, 'Любое'),
                      (rust.WaveMood.energetic, 'Энергичное'),
                      (rust.WaveMood.invigorating, 'Бодрое'),
                      (rust.WaveMood.calm, 'Спокойное'),
                      (rust.WaveMood.focus, 'Фокус'),
                    ])
                      ChoiceChip(
                        key: ValueKey('wave-mood-${entry.$1.name}'),
                        label: Text(entry.$2),
                        selected: wave.config.mood == entry.$1,
                        onSelected: (_) => controller.updateConfig(
                          _copyConfig(wave.config, mood: entry.$1),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                const Text('Вокал / язык', style: TextStyle(fontSize: 12)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final entry in const [
                      (rust.VocalMode.any, 'Любой'),
                      (rust.VocalMode.instrumental, 'Инструментал'),
                      (rust.VocalMode.russian, 'Русский'),
                      (rust.VocalMode.foreign, 'Зарубежный'),
                    ])
                      ChoiceChip(
                        key: ValueKey('wave-vocal-${entry.$1.name}'),
                        label: Text(entry.$2),
                        selected: wave.config.vocalMode == entry.$1,
                        onSelected: (_) => controller.updateConfig(
                          _copyConfig(wave.config, vocalMode: entry.$1),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Доля открытий: ${(wave.config.discoveryRatio * 100).round()}%',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Slider(
                        key: const ValueKey('wave-discovery-slider'),
                        min: 0,
                        max: 0.8,
                        divisions: 16,
                        value: wave.config.discoveryRatio.clamp(0, 0.8),
                        onChanged: (v) => controller.updateConfig(
                          _copyConfig(wave.config, discoveryRatio: v),
                        ),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Окно истории: ${wave.config.historyWindowHours} ч',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Slider(
                        min: 12,
                        max: 168,
                        divisions: 13,
                        value: wave.config.historyWindowHours
                            .clamp(12, 168)
                            .toDouble(),
                        onChanged: (v) => controller.updateConfig(
                          _copyConfig(
                            wave.config,
                            historyWindowHours: v.round(),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('wave-generate'),
                      onPressed: wave.busy ? null : controller.generate,
                      icon: wave.busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.auto_awesome_rounded),
                      label: const Text('Сгенерировать волну'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('wave-play'),
                      onPressed: plan == null || plan.tracks.isEmpty
                          ? null
                          : controller.playWave,
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('Слушать'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('wave-automix'),
                      onPressed: plan == null || plan.tracks.isEmpty
                          ? null
                          : controller.harmonicAutomix,
                      icon: const Icon(Icons.shuffle_rounded),
                      label: const Text('Harmonic automix'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('wave-analyze'),
                      onPressed: wave.busy
                          ? null
                          : controller.analyzeLocalTracks,
                      icon: const Icon(Icons.analytics_rounded),
                      label: const Text('Анализ BPM/тональности'),
                    ),
                  ],
                ),
                if (wave.info != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      wave.info!,
                      key: const ValueKey('wave-info'),
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
              ],
            ),
          ),
          if (plan != null)
            _WaveCard(
              title: 'План волны',
              subtitle:
                  '${plan.reason} · ${plan.tracks.length} трек(ов) · найдено в базе: ${wave.candidates.length}',
              child: Column(
                children: [
                  for (var i = 0; i < plan.tracks.length; i++)
                    MediaTile(
                      key: ValueKey('wave-track-${plan.tracks[i].id}'),
                      title: plan.tracks[i].title,
                      subtitle: [
                        if (plan.tracks[i].artists.isNotEmpty)
                          plan.tracks[i].artists.join(', '),
                        if (i < plan.scores.length)
                          'score ${plan.scores[i].toStringAsFixed(2)}',
                      ].join(' · '),
                      badges: [
                        for (final s in plan.tracks[i].sourceHints.keys.take(2))
                          s,
                      ],
                      highlighted: player.current?.id == plan.tracks[i].id,
                      onTap: () => ref
                          .read(playerControllerProvider.notifier)
                          .playItem(
                            PlayerQueueItem.fromCatalogTrack(
                              plan.tracks[i],
                              context: 'wave',
                            ),
                          ),
                    ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const ValueKey('wave-ban-current-artist'),
                      onPressed: plan.tracks.isEmpty
                          ? null
                          : () async {
                              final first = plan.tracks.first;
                              if (first.artists.isNotEmpty) {
                                await controller.ban(
                                  'artist',
                                  first.artists.first,
                                  reason: 'скрыто из волны',
                                );
                              }
                            },
                      icon: const Icon(Icons.block_rounded, size: 18),
                      label: const Text('Забанить первого исполнителя'),
                    ),
                  ),
                ],
              ),
            ),
          _WaveCard(
            title: 'Итоги (Wrapped)',
            child: Builder(
              builder: (context) {
                final wrapped = wave.wrapped;
                final primary = Theme.of(context).colorScheme.primary;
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
                        label: Text(period.$2),
                        selected: wave.wrappedDays == period.$1,
                        onSelected: (_) =>
                            controller.computeWrapped(days: period.$1),
                      ),
                  ],
                );
                if (wrapped == null) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      periodChips,
                      const SizedBox(height: 8),
                      const Text(
                        'Статистика ещё не рассчитана.',
                        style: TextStyle(fontSize: 12),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton(
                        key: const ValueKey('wave-wrapped'),
                        onPressed: () => controller.computeWrapped(days: 30),
                        child: const Text('Рассчитать за 30 дней'),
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
                    const SizedBox(height: 8),
                    Text(
                      'Прослушиваний: ${wrapped.playCount} · часов: $hours',
                      style: const TextStyle(fontSize: 13),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Часовая активность (UTC)',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 3,
                      runSpacing: 3,
                      children: [
                        for (var h = 0; h < heatmap.length && h < 24; h++)
                          Tooltip(
                            message: '$h:00 — ${heatmap[h]}',
                            child: Container(
                              width: 16,
                              height:
                                  8 +
                                  (maxHour > 0
                                      ? 24 * (heatmap[h] / maxHour)
                                      : 0),
                              decoration: BoxDecoration(
                                color: heatmap[h] == 0
                                    ? Colors.white.withValues(alpha: 0.08)
                                    : primary.withValues(alpha: 0.75),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (daily.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      const Text(
                        'Активность по дням',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 2,
                        runSpacing: 2,
                        children: [
                          for (var d = 0; d < daily.length; d++)
                            Tooltip(
                              message: 'День ${d + 1}: ${daily[d]}',
                              child: Container(
                                width: 6,
                                height:
                                    4 +
                                    (maxDay > 0 ? 22 * (daily[d] / maxDay) : 0),
                                decoration: BoxDecoration(
                                  color: daily[d] == 0
                                      ? Colors.white.withValues(alpha: 0.08)
                                      : primary.withValues(alpha: 0.6),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 8),
                    for (final item in wrapped.topArtists.take(5))
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          item.label,
                          style: const TextStyle(fontSize: 13),
                        ),
                        subtitle: Text(
                          '${item.playCount} прослушиваний',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                    if (wrapped.topAlbums.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      const Text(
                        'Топ-альбомы',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      for (final item in wrapped.topAlbums.take(5))
                        Text(
                          '${item.label} — ${item.playCount}',
                          style: const TextStyle(fontSize: 12),
                        ),
                    ],
                    if (wrapped.topTracks.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      const Text(
                        'Топ-треки',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      for (final item in wrapped.topTracks.take(5))
                        Text(
                          '${item.label} — ${item.playCount}',
                          style: const TextStyle(fontSize: 12),
                        ),
                    ],
                  ],
                );
              },
            ),
          ),
          _WaveCard(
            title: 'Вкусовой профиль',
            subtitle: wave.weights.isEmpty
                ? 'Пока нет данных: прослушайте треки, и веса появятся автоматически.'
                : 'Весов: ${wave.weights.length} (утро/день/вечер/ночь)',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final entry in _topWeights(wave.weights))
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${entry.key}  ${entry.value.toStringAsFixed(2)}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () =>
                            controller.adjustWeight(entry.key, -0.2),
                        icon: const Icon(Icons.remove_circle_outline, size: 18),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () =>
                            controller.adjustWeight(entry.key, 0.2),
                        icon: const Icon(Icons.add_circle_outline, size: 18),
                      ),
                    ],
                  ),
                if (wave.bans.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'Запрещённые',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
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
                          onDeleted: () => controller.unban(composite),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          _WaveCard(
            title: 'Радар релизов',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('wave-artist-field'),
                        controller: _artistController,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'Отслеживать исполнителя',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('wave-artist-add'),
                      onPressed: () async {
                        await controller.trackArtist(_artistController.text);
                        _artistController.clear();
                      },
                      child: const Text('Добавить'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final artist in wave.trackedArtists)
                      Chip(
                        label: Text(
                          artist,
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  key: const ValueKey('wave-check-releases'),
                  onPressed: wave.busy ? null : controller.checkReleases,
                  icon: const Icon(Icons.radar_rounded, size: 18),
                  label: const Text('Проверить новые релизы'),
                ),
                for (final release in wave.radar.take(12))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${release['title']}',
                      style: const TextStyle(fontSize: 13),
                    ),
                    subtitle: Text(
                      '${release['artist_key']} · ${release['release_date'] ?? '—'} · ${release['source_id']}',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
              ],
            ),
          ),
          _WaveCard(
            title: 'Плейлисты и Smart Playlist',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('wave-playlist-name'),
                  controller: _playlistNameController,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'Название плейлиста',
                  ),
                ),
                SwitchListTile(
                  key: const ValueKey('wave-playlist-smart'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Умный плейлист'),
                  value: _smart,
                  onChanged: (v) => setState(() => _smart = v),
                ),
                if (_smart)
                  TextField(
                    key: const ValueKey('wave-playlist-rules'),
                    controller: _playlistRulesController,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'Правила JSON',
                      hintText:
                          '{"artist":"...","only_lossless":true,"limit":20}',
                    ),
                  ),
                const SizedBox(height: 8),
                FilledButton.icon(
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
                  label: const Text('Создать плейлист'),
                ),
                for (final playlist in wave.playlists) ...[
                  const Divider(height: 18),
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
                                playlist.smartRulesJson ?? '{}',
                                style: const TextStyle(fontSize: 11),
                              ),
                          ],
                        ),
                      ),
                      if (playlist.isSmart)
                        TextButton(
                          key: ValueKey('wave-smart-run-${playlist.id}'),
                          onPressed: () =>
                              controller.runSmartPlaylist(playlist),
                          child: const Text('Запустить'),
                        ),
                      IconButton(
                        key: ValueKey('wave-playlist-delete-${playlist.id}'),
                        onPressed: () => controller.deletePlaylist(playlist.id),
                        icon: const Icon(Icons.delete_outline_rounded),
                      ),
                    ],
                  ),
                  if (wave.smartResults[playlist.id] != null) ...[
                    Text(
                      'Найдено: ${wave.smartResults[playlist.id]!.length}',
                      style: TextStyle(fontSize: 11.5, color: scheme.secondary),
                    ),
                    for (final track in wave.smartResults[playlist.id]!.take(
                      10,
                    ))
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          track.title,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                        subtitle: Text(
                          track.artists.join(', '),
                          style: const TextStyle(fontSize: 11),
                        ),
                        trailing: const Icon(
                          Icons.play_arrow_rounded,
                          size: 18,
                        ),
                        onTap: () => controller.playTracks([
                          track,
                        ], context: 'smart_playlist'),
                      ),
                    if (wave.smartResults[playlist.id]!.isNotEmpty)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: () => controller.playTracks(
                            wave.smartResults[playlist.id]!,
                            context: 'smart_playlist',
                          ),
                          child: const Text('Слушать все'),
                        ),
                      ),
                  ],
                ],
              ],
            ),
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
    int? historyWindowHours,
  }) {
    return rust.WaveConfig(
      mood: mood ?? c.mood,
      discoveryRatio: discoveryRatio ?? c.discoveryRatio,
      vocalMode: vocalMode ?? c.vocalMode,
      excludeArtists: c.excludeArtists,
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

class _WaveCard extends StatelessWidget {
  const _WaveCard({required this.title, this.subtitle, required this.child});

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
