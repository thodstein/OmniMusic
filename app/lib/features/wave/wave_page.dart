import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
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
  bool _showAllPlan = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(waveControllerProvider.notifier).refresh();
    });
  }

  @override
  void dispose() {
    _artistController.dispose();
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
        SnackBar(content: Text('Не удалось воспроизвести: $error')),
      );
    }
  }

  static String _sourceLabel(rust.CanonicalTrack track) {
    for (final raw in track.sourceHints.keys) {
      final key = raw.toLowerCase();
      if (key == 'local') return 'Локально';
      if (key == 'youtube' || key == 'ytm' || key.contains('youtube')) {
        return 'YouTube Music';
      }
      if (key.contains('deezer')) return 'Deezer';
      if (key.contains('itunes')) return 'iTunes';
      if (key.contains('musicbrainz')) return 'MusicBrainz';
      if (key.contains('soundcloud')) return 'SoundCloud';
    }
    if (track.localPath != null && track.localPath!.isNotEmpty) {
      return 'Локально';
    }
    return 'Каталог';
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
        title: const Text('Моя волна'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            onPressed: wave.loading ? null : controller.refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        key: const PageStorageKey('wave-scroll'),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          _HeroCard(
            busy: wave.busy,
            info: wave.info,
            onPlay: () {
              controller.startWave();
            },
            onGenerate: () {
              controller.generate();
            },
          ),
          if (wave.error != null)
            Container(
              key: const ValueKey('wave-error'),
              margin: const EdgeInsets.only(top: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.redAccent.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: Colors.redAccent.withValues(alpha: 0.30),
                ),
              ),
              child: Text(
                wave.error!,
                style: const TextStyle(fontSize: 12.5, height: 1.35),
              ),
            ),
          if (!wave.loading && wave.candidates.isEmpty && plan == null)
            Container(
              key: const ValueKey('wave-empty-library'),
              margin: const EdgeInsets.only(top: 12),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF0B0F17),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.library_music_rounded, size: 20),
                      SizedBox(width: 8),
                      Text(
                        'Медиатека пока пуста',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'В медиатеке пока нет треков — волна соберёт подборку из каталога Deezer/iTunes/YouTube. Добавьте свою музыку кнопкой сканирования в Медиатеке.',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.66),
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () =>
                          ref.read(tabIndexProvider.notifier).select(2),
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      label: const Text('Открыть Медиатеку'),
                    ),
                  ),
                ],
              ),
            ),
          if (plan != null) ...[
            const SizedBox(height: 12),
            _SectionCard(
              title: 'В очереди волны',
              subtitle: '${plan.tracks.length} треков готовы к воспроизведению',
              trailing: IconButton(
                key: const ValueKey('wave-automix'),
                tooltip: 'Гармонический автомикс',
                onPressed: plan.tracks.isEmpty
                    ? null
                    : () {
                        controller.harmonicAutomix();
                      },
                icon: const Icon(Icons.shuffle_rounded),
              ),
              child: plan.tracks.isEmpty
                  ? const Text(
                      'В плане пока нет треков. Попробуйте сгенерировать волну ещё раз.',
                      style: TextStyle(fontSize: 12.5),
                    )
                  : Column(
                      children: [
                        for (final track in plan.tracks.take(
                          _showAllPlan ? plan.tracks.length : 4,
                        ))
                          MediaTile(
                            key: ValueKey('wave-track-${track.id}'),
                            coverUrl: track.coverUrl,
                            title: track.title,
                            subtitle: [
                              if (track.artists.isNotEmpty)
                                track.artists.join(', ')
                              else
                                'Неизвестный исполнитель',
                              _sourceLabel(track),
                            ].join(' · '),
                            badges: [if (track.isExplicit) 'Explicit'],
                            trailingText: track.durationMs > BigInt.zero
                                ? formatDuration(
                                    Duration(
                                      milliseconds: track.durationMs.toInt(),
                                    ),
                                  )
                                : null,
                            highlighted: player.current?.id == track.id,
                            onTap: () => _playTrack(track),
                          ),
                        if (plan.tracks.length > 4)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              key: const ValueKey('wave-show-all'),
                              onPressed: () =>
                                  setState(() => _showAllPlan = !_showAllPlan),
                              icon: Icon(
                                _showAllPlan
                                    ? Icons.expand_less_rounded
                                    : Icons.expand_more_rounded,
                              ),
                              label: Text(
                                _showAllPlan
                                    ? 'Свернуть'
                                    : 'Показать все ${plan.tracks.length}',
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
          ],
          const SizedBox(height: 12),
          _SectionCard(
            title: 'Настройки волны',
            subtitle: 'Настроение, вокал, новизна и окно истории',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _FieldLabel('Настроение'),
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
                        onSelected: (_) {
                          controller.updateConfig(
                            _copyConfig(wave.config, mood: entry.$1),
                          );
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                const _FieldLabel('Вокал и язык'),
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
                        onSelected: (_) {
                          controller.updateConfig(
                            _copyConfig(wave.config, vocalMode: entry.$1),
                          );
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    const Expanded(child: Text('Доля открытий')),
                    Text(
                      '${(wave.config.discoveryRatio * 100).round()}%',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: scheme.primary,
                      ),
                    ),
                  ],
                ),
                Slider(
                  key: const ValueKey('wave-discovery-slider'),
                  min: 0,
                  max: 0.8,
                  divisions: 16,
                  label: '${(wave.config.discoveryRatio * 100).round()}%',
                  value: wave.config.discoveryRatio.clamp(0, 0.8),
                  onChanged: (value) {
                    controller.updateConfig(
                      _copyConfig(wave.config, discoveryRatio: value),
                    );
                  },
                ),
                Row(
                  children: [
                    const Expanded(child: Text('Окно истории')),
                    Text(
                      '${wave.config.historyWindowHours} ч',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: scheme.primary,
                      ),
                    ),
                  ],
                ),
                Slider(
                  key: const ValueKey('wave-history-slider'),
                  min: 12,
                  max: 168,
                  divisions: 13,
                  label: '${wave.config.historyWindowHours} ч',
                  value: wave.config.historyWindowHours
                      .clamp(12, 168)
                      .toDouble(),
                  onChanged: (value) {
                    controller.updateConfig(
                      _copyConfig(
                        wave.config,
                        historyWindowHours: value.round(),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          _AdvancedTile(
            title: 'Итоги прослушиваний',
            subtitle: 'Wrapped: часы, топ-исполнители, альбомы и треки',
            child: _WrappedSection(
              wave: wave,
              onCompute: (days) {
                controller.computeWrapped(days: days);
              },
            ),
          ),
          _AdvancedTile(
            title: 'Вкусовой профиль и запреты',
            subtitle: 'Веса вкуса и скрытые исполнители',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (wave.weights.isEmpty)
                  const Text(
                    'Пока нет данных: прослушайте треки, и вкусы появятся автоматически.',
                    style: TextStyle(fontSize: 12.5, height: 1.35),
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
                            color: Colors.white.withValues(alpha: 0.6),
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Меньше похожего',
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
                          tooltip: 'Больше похожего',
                          onPressed: () {
                            controller.adjustWeight(entry.key, 0.2);
                          },
                          icon: const Icon(Icons.add_circle_outline, size: 18),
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
                            ? 'Скрыть исполнителя из плана'
                            : 'Скрыть «$firstArtist» из волны',
                      ),
                    );
                  },
                ),
                if (wave.bans.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  const _FieldLabel('Запрещённые'),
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
            title: 'Радар релизов',
            subtitle: 'Новые альбомы и синглы любимых исполнителей',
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
                          hintText: 'Исполнитель',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      key: const ValueKey('wave-artist-add'),
                      onPressed: () async {
                        await controller.trackArtist(_artistController.text);
                        _artistController.clear();
                      },
                      child: const Text('Добавить'),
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
                  label: const Text('Проверить новые релизы'),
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
            title: 'Плейлисты и умные подборки',
            subtitle: 'Сохранённые плейлисты и правила Smart Playlist',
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
                  onChanged: (value) => setState(() => _smart = value),
                ),
                if (_smart)
                  TextField(
                    key: const ValueKey('wave-playlist-rules'),
                    controller: _playlistRulesController,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'Правила (JSON)',
                      helperText: 'Необязательно: artist, only_lossless, min_bpm, max_bpm, limit',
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
                  label: const Text('Создать плейлист'),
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
                                playlist.smartRulesJson ?? '{}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.white.withValues(alpha: 0.5),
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
                          child: const Text('Подобрать'),
                        ),
                      IconButton(
                        key: ValueKey('wave-playlist-delete-${playlist.id}'),
                        tooltip: 'Удалить плейлист',
                        onPressed: () {
                          controller.deletePlaylist(playlist.id);
                        },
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
                          child: const Text('Слушать все'),
                        ),
                      ),
                  ],
                ],
              ],
            ),
          ),
          _AdvancedTile(
            title: 'Анализ BPM и тональности',
            subtitle: 'Для гармонических подборок и умных плейлистов',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Определяет темп, тональность и энергию локальных треков. '
                  'WAV обрабатывается встроенным анализатором, FLAC/MP3/Opus — через ffmpeg.',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: Colors.white.withValues(alpha: 0.6),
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
                  label: const Text('Проанализировать треки'),
                ),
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

class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.busy,
    required this.info,
    required this.onPlay,
    required this.onGenerate,
  });

  final bool busy;
  final String? info;
  final VoidCallback onPlay;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('wave-hero'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primary.withValues(alpha: 0.78),
            const Color(0xFF1D2B4D),
            scheme.secondary.withValues(alpha: 0.45),
          ],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -18,
            bottom: -24,
            child: Icon(
              Icons.waves_rounded,
              size: 150,
              color: Colors.white.withValues(alpha: 0.10),
            ),
          ),
          Positioned(
            right: 120,
            top: -50,
            child: Container(
              width: 130,
              height: 130,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.05),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                      child: const Icon(Icons.waves_rounded, size: 21),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Моя волна',
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'Поток из вашей медиатеки и каталога — настроение, новизна и история под вас',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.82),
                    fontSize: 13.5,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('wave-play'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: const Color(0xFF14141F),
                      ),
                      onPressed: busy ? null : onPlay,
                      icon: busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.play_arrow_rounded),
                      label: Text(busy ? 'Собираем волну…' : 'Слушать волну'),
                    ),
                    TextButton.icon(
                      key: const ValueKey('wave-generate'),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                      ),
                      onPressed: busy ? null : onGenerate,
                      icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                      label: const Text('Сгенерировать'),
                    ),
                  ],
                ),
                if (busy)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: const LinearProgressIndicator(minHeight: 2),
                    ),
                  ),
                if (info != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      info!,
                      key: const ValueKey('wave-info'),
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.white.withValues(alpha: 0.78),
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
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Material(
        color: scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: scheme.outlineVariant),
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
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: const Color(0xFF0B0F17),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: PageStorageKey<String>('wave-adv-$title'),
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          iconColor: scheme.primary,
          collapsedIconColor: Colors.white54,
          title: Text(
            title,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          subtitle: Text(
            subtitle,
            style: TextStyle(
              fontSize: 11.5,
              color: Colors.white.withValues(alpha: 0.55),
            ),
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
            label: Text(period.$2),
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
          const Text(
            'Статистика ещё не рассчитана.',
            style: TextStyle(fontSize: 12.5),
          ),
          const SizedBox(height: 8),
          FilledButton.tonal(
            key: const ValueKey('wave-wrapped'),
            onPressed: () => onCompute(30),
            child: const Text('Показать за 30 дней'),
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
          'Прослушиваний: ${wrapped.playCount} · часов: $hours',
          style: const TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 8),
        const _FieldLabel('Часовая активность (UTC)'),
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
                        ? Colors.white.withValues(alpha: 0.08)
                        : primary.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
          ],
        ),
        if (daily.isNotEmpty) ...[
          const SizedBox(height: 10),
          const _FieldLabel('Активность по дням'),
          Wrap(
            spacing: 2,
            runSpacing: 2,
            children: [
              for (var d = 0; d < daily.length; d++)
                Tooltip(
                  message: 'День ${d + 1}: ${daily[d]}',
                  child: Container(
                    width: 6,
                    height: 4 + (maxDay > 0 ? 22 * (daily[d] / maxDay) : 0),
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
        if (wrapped.topArtists.isNotEmpty) ...[
          const SizedBox(height: 10),
          const _FieldLabel('Топ-исполнители'),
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
                      color: Colors.white.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
            ),
        ],
        if (wrapped.topAlbums.isNotEmpty) ...[
          const SizedBox(height: 8),
          const _FieldLabel('Топ-альбомы'),
          for (final item in wrapped.topAlbums.take(5))
            Text(
              '${item.label} — ${item.playCount}',
              style: const TextStyle(fontSize: 12.5),
            ),
        ],
        if (wrapped.topTracks.isNotEmpty) ...[
          const SizedBox(height: 8),
          const _FieldLabel('Топ-треки'),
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
