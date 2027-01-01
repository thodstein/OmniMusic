import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/artwork_palette.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../src/rust/api.dart' as rust;
import '../../widgets/media_tile.dart' show formatDuration;
import '../../widgets/omni_artwork.dart';
import '../player/player_controller.dart';
import 'playlists_controller.dart';
import 'smart_rules.dart';

String _pluralPlaylists(BuildContext context, int count) {
  final mod10 = count % 10;
  final mod100 = count % 100;
  if (mod10 == 1 && mod100 != 11) {
    return context.trArgs('{0} плейлист', [count]);
  }
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
    return context.trArgs('{0} плейлиста', [count]);
  }
  return context.trArgs('{0} плейлистов', [count]);
}

String _pluralTracks(BuildContext context, int count) {
  final mod10 = count % 10;
  final mod100 = count % 100;
  if (mod10 == 1 && mod100 != 11) {
    return context.trArgs('{0} трек', [count]);
  }
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
    return context.trArgs('{0} трека', [count]);
  }
  return context.trArgs('{0} треков', [count]);
}

String _formatTotal(int totalSeconds) {
  if (totalSeconds <= 0) return '';
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

class PlaylistsPage extends ConsumerStatefulWidget {
  const PlaylistsPage({super.key});

  @override
  ConsumerState<PlaylistsPage> createState() => _PlaylistsPageState();
}

class _PlaylistsPageState extends ConsumerState<PlaylistsPage> {
  final _name = TextEditingController();
  bool _smart = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(
      () => ref.read(playlistsControllerProvider.notifier).load(),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _createPlaylist() async {
    final id = await ref
        .read(playlistsControllerProvider.notifier)
        .createPlaylist(_name.text, isSmart: _smart);
    if (id != null) {
      _name.clear();
      if (_smart) setState(() => _smart = false);
    }
  }

  Future<void> _shuffleSelected() async {
    final tracks = List<rust.CanonicalTrack>.of(
      ref.read(playlistsControllerProvider).tracks,
    );
    if (tracks.isEmpty) return;
    tracks.shuffle(math.Random());
    await ref.read(playerControllerProvider.notifier).playQueue([
      for (final track in tracks)
        PlayerQueueItem.fromCatalogTrack(track, context: 'playlist'),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(playlistsControllerProvider);
    final controller = ref.read(playlistsControllerProvider.notifier);
    final paletteSeed =
        ref.watch(artworkPaletteProvider) ?? OmniPalette.brandViolet;
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final selected = state.selected;
    final tracks = state.tracks;
    final selectedToken = selected == null
        ? 0
        : Object.hashAll(tracks.map((track) => track.id));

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
                (constraints.maxWidth - 1200) / 2,
              );
              final contentWidth = math.max(
                0.0,
                constraints.maxWidth - side * 2,
              );
              final columns = contentWidth >= 960
                  ? 4
                  : contentWidth >= 640
                  ? 3
                  : 2;
              const spacing = OmniSpace.md;
              final tileWidth =
                  (contentWidth - spacing * (columns - 1)) / columns;
              final horizontalCards = contentWidth >= 600;
              final cardExtent = horizontalCards ? 118.0 : tileWidth + 104;

              return CustomScrollView(
                key: const PageStorageKey('playlists-scroll'),
                scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      side,
                      OmniSpace.sm,
                      side,
                      OmniSpace.sm,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _PlaylistsHero(
                            seed: paletteSeed,
                            playlistCount: state.playlists.length,
                          ),
                          if (state.error != null)
                            Padding(
                              padding: const EdgeInsets.only(top: OmniSpace.sm),
                              child: _Banner(
                                text: context.tr(state.error!),
                                color: scheme.error,
                                icon: Icons.error_outline_rounded,
                              ),
                            ),
                          if (state.info != null)
                            Padding(
                              padding: const EdgeInsets.only(top: OmniSpace.sm),
                              child: _Banner(
                                text: context.tr(state.info!),
                                color: scheme.primary,
                                icon: Icons.check_circle_outline_rounded,
                              ),
                            ),
                          const SizedBox(height: OmniSpace.md),
                          _CreatePlaylistCard(
                            nameController: _name,
                            busy: state.busy,
                            exportedPath: state.exportedPath,
                            smart: _smart,
                            onSmartChanged: (value) =>
                                setState(() => _smart = value),
                            onCreate: _createPlaylist,
                            onSaveQueue: () =>
                                controller.saveQueueAsPlaylist(_name.text),
                            onExportFavorites: controller.exportFavorites,
                            onExportRadio: controller.exportRadioStations,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (state.playlists.isEmpty)
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        side,
                        OmniSpace.lg,
                        side,
                        OmniSpace.xxl,
                      ),
                      sliver: const SliverToBoxAdapter(
                        child: _EmptyPlaylistsState(),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        side,
                        OmniSpace.xs,
                        side,
                        OmniSpace.sm,
                      ),
                      sliver: SliverGrid(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          mainAxisExtent: cardExtent,
                          crossAxisSpacing: spacing,
                          mainAxisSpacing: spacing,
                        ),
                        delegate: SliverChildBuilderDelegate((context, index) {
                          final playlist = state.playlists[index];
                          final isSelected = selected?.id == playlist.id;
                          return _PlaylistCard(
                            key: ValueKey('playlists-item-${playlist.id}'),
                            playlist: playlist,
                            selected: isSelected,
                            refreshToken: isSelected ? selectedToken : 0,
                            smartTracks: playlist.isSmart
                                ? state.smartPreviews[playlist.id]
                                : null,
                            tileWidth: tileWidth,
                            horizontal: horizontalCards,
                            onOpen: () => controller.openPlaylist(playlist),
                            onDelete: () =>
                                controller.deletePlaylist(playlist.id),
                          );
                        }, childCount: state.playlists.length),
                      ),
                    ),
                  if (selected != null) ...[
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        side,
                        OmniSpace.xxl,
                        side,
                        OmniSpace.md,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: _PlaylistDetailHero(
                          playlist: selected,
                          seed: paletteSeed,
                          trackCount: tracks.length,
                          totalDurationSeconds: tracks.fold<int>(
                            0,
                            (acc, track) =>
                                acc +
                                (track.durationMs ~/ BigInt.from(1000)).toInt(),
                          ),
                          covers: [
                            for (final track in tracks)
                              if ((track.coverUrl?.trim() ?? '').isNotEmpty)
                                track.coverUrl!.trim(),
                          ].take(4).toList(),
                          busy: state.busy,
                          onPlay: controller.playSelected,
                          onShuffle: _shuffleSelected,
                          onExport: controller.exportSelected,
                        ),
                      ),
                    ),
                    if (selected.isSmart && state.smartLegacy)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          side,
                          OmniSpace.md,
                          side,
                          0,
                        ),
                        sliver: SliverToBoxAdapter(
                          child: _Banner(
                            key: const ValueKey('smart-legacy-banner'),
                            text: context.tr(
                              'Правила старого формата (Wave) — при сохранении будут '
                              'преобразованы в новый формат',
                            ),
                            color: scheme.primary,
                            icon: Icons.info_outline_rounded,
                          ),
                        ),
                      ),
                    if (selected.isSmart)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          side,
                          OmniSpace.md,
                          side,
                          OmniSpace.sm,
                        ),
                        sliver: SliverToBoxAdapter(
                          child: _SmartRulesEditor(
                            key: const ValueKey('playlist-smart-editor'),
                            playlist: selected,
                            ruleset: state.smartRuleset ?? const SmartRuleset(),
                            errors: state.smartRuleErrors,
                            legacy: state.smartLegacy,
                            legacyNotes: state.smartLegacyNotes,
                          ),
                        ),
                      ),
                    if (tracks.isEmpty)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          side,
                          OmniSpace.xs,
                          side,
                          OmniSpace.xxl,
                        ),
                        sliver: SliverToBoxAdapter(
                          child: selected.isSmart
                              ? state.smartRuleErrors.isNotEmpty
                                    ? _RulesErrorState(
                                        errors: state.smartRuleErrors,
                                      )
                                    : _EmptyTracksState(
                                        title: state.smartLegacy
                                            ? 'Нет подходящих треков'
                                            : (state
                                                      .smartRuleset
                                                      ?.rules
                                                      .isEmpty ??
                                                  true)
                                            ? 'Правила не заданы'
                                            : 'Нет подходящих треков',
                                        hint: state.smartLegacy
                                            ? 'Измените правила старого формата в редакторе выше.'
                                            : (state
                                                      .smartRuleset
                                                      ?.rules
                                                      .isEmpty ??
                                                  true)
                                            ? 'Добавьте правила выше — треки появятся автоматически.'
                                            : 'Измените правила или добавьте треки в медиатеку.',
                                      )
                              : const _EmptyTracksState(),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          side,
                          OmniSpace.xs,
                          side,
                          OmniSpace.xxxl,
                        ),
                        sliver: SliverList.builder(
                          itemCount: tracks.length,
                          itemBuilder: (context, i) {
                            final track = tracks[i];
                            return _TrackTile(
                              key: ValueKey('playlist-track-${track.id}'),
                              track: track,
                              index: i,
                              smart: selected.isSmart,
                              onUp: selected.isSmart || i == 0
                                  ? null
                                  : () => controller.moveTrack(i, -1),
                              onDown: selected.isSmart || i == tracks.length - 1
                                  ? null
                                  : () => controller.moveTrack(i, 1),
                              onRemove: selected.isSmart
                                  ? null
                                  : () => controller.removeTrack(track.id),
                            );
                          },
                        ),
                      ),
                  ] else
                    const SliverToBoxAdapter(child: SizedBox(height: 32)),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _PlaylistsHero extends StatelessWidget {
  const _PlaylistsHero({required this.seed, required this.playlistCount});

  final Color seed;
  final int playlistCount;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    final base = scheme.surfaceContainerHigh;
    final vivid = OmniPalette.vivid(seed);
    final accent = OmniPalette.shift(seed, 42);
    final deep = OmniPalette.shift(seed, -52, lightness: 0.28);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(base, vivid, isDark ? 0.42 : 0.26)!,
            Color.lerp(base, deep, isDark ? 0.52 : 0.28)!,
            Color.lerp(base, accent, isDark ? 0.28 : 0.16)!,
          ],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.14)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -26,
            top: -44,
            child: IgnorePointer(
              child: Container(
                width: 160,
                height: 160,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      accent.withValues(alpha: isDark ? 0.32 : 0.20),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: 14,
            bottom: -14,
            child: IgnorePointer(
              child: Icon(
                Icons.queue_music_rounded,
                size: 112,
                color: Colors.white.withValues(alpha: isDark ? 0.10 : 0.16),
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
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: OmniPalette.heroGradient(seed),
                        boxShadow: [
                          BoxShadow(
                            color: vivid.withValues(alpha: 0.38),
                            blurRadius: 16,
                            spreadRadius: -4,
                            offset: const Offset(0, 5),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.queue_music_rounded,
                        size: 21,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    Text(
                      context.tr('Плейлисты'),
                      style: TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.8,
                        height: 1.1,
                        color: foreground,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.xs),
                Text(
                  context.tr(
                    'Собирайте подборки, сохраняйте очередь и экспортируйте треки',
                  ),
                  style: TextStyle(
                    fontSize: 13,
                    color: foreground.withValues(alpha: 0.78),
                  ),
                ),
                const SizedBox(height: OmniSpace.sm),
                Wrap(
                  spacing: OmniSpace.xs,
                  runSpacing: OmniSpace.xs,
                  children: [
                    _HeroChip(
                      icon: Icons.library_music_rounded,
                      label: _pluralPlaylists(context, playlistCount),
                    ),
                    const _HeroChip(
                      icon: Icons.file_download_outlined,
                      label: 'M3U · JSON · CSV',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroChip extends StatelessWidget {
  const _HeroChip({required this.icon, required this.label});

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

class _CreatePlaylistCard extends StatelessWidget {
  const _CreatePlaylistCard({
    required this.nameController,
    required this.busy,
    required this.exportedPath,
    required this.smart,
    required this.onSmartChanged,
    required this.onCreate,
    required this.onSaveQueue,
    required this.onExportFavorites,
    required this.onExportRadio,
  });

  final TextEditingController nameController;
  final bool busy;
  final String? exportedPath;
  final bool smart;
  final ValueChanged<bool> onSmartChanged;
  final Future<void> Function() onCreate;
  final VoidCallback onSaveQueue;
  final VoidCallback onExportFavorites;
  final VoidCallback onExportRadio;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final idleBorder = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : scheme.outlineVariant.withValues(alpha: 0.35);
    return Container(
      padding: const EdgeInsets.all(OmniSpace.lg),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0C111C) : scheme.surfaceContainerLow,
        borderRadius: OmniRadii.cardLarge,
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: scheme.primary.withValues(alpha: 0.16),
                ),
                child: Icon(Icons.add_rounded, size: 19, color: scheme.primary),
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('Новый плейлист'),
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      context.tr(
                        'Создайте подборку или сохраните текущую очередь',
                      ),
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
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          TextField(
            key: const ValueKey('playlists-name'),
            controller: nameController,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) {
              if (!busy) onCreate();
            },
            decoration: InputDecoration(
              isDense: true,
              hintText: context.tr('Название нового плейлиста'),
              prefixIcon: const Icon(Icons.edit_rounded, size: 18),
              filled: true,
              fillColor: isDark
                  ? const Color(0xFF0D121C)
                  : scheme.surfaceContainerLowest,
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(OmniRadii.md),
                borderSide: BorderSide(color: idleBorder),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(OmniRadii.md),
                borderSide: BorderSide(color: idleBorder),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(OmniRadii.md),
                borderSide: BorderSide(
                  color: scheme.primary.withValues(alpha: 0.55),
                  width: 1.4,
                ),
              ),
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: FilterChip(
              key: const ValueKey('playlists-smart-toggle'),
              selected: smart,
              onSelected: busy ? null : onSmartChanged,
              avatar: const Icon(Icons.auto_awesome_rounded, size: 16),
              label: Text(context.tr('Smart-плейлист (по правилам)')),
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            children: [
              FilledButton.icon(
                key: const ValueKey('playlists-create'),
                style: FilledButton.styleFrom(shape: const StadiumBorder()),
                onPressed: busy ? null : onCreate,
                icon: const Icon(Icons.playlist_add_rounded, size: 18),
                label: Text(context.tr('Создать плейлист')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('playlists-save-queue'),
                style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
                onPressed: busy ? null : onSaveQueue,
                icon: const Icon(Icons.save_alt_rounded, size: 18),
                label: Text(context.tr('Сохранить очередь как плейлист')),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          Divider(
            height: 1,
            color: isDark
                ? Colors.white.withValues(alpha: 0.06)
                : scheme.outlineVariant.withValues(alpha: 0.35),
          ),
          const SizedBox(height: OmniSpace.md),
          Text(
            context.tr('Экспорт M3U'),
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: OmniSpace.xs),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('playlists-export-favorites'),
                style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
                onPressed: busy ? null : onExportFavorites,
                icon: const Icon(Icons.favorite_border_rounded, size: 18),
                label: Text(context.tr('Экспорт избранного (M3U)')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('playlists-export-radio'),
                style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
                onPressed: busy ? null : onExportRadio,
                icon: const Icon(Icons.radio_rounded, size: 18),
                label: Text(context.tr('Экспорт радиостанций (M3U)')),
              ),
            ],
          ),
          if (exportedPath != null)
            Padding(
              padding: const EdgeInsets.only(top: OmniSpace.md),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(OmniSpace.md),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.08),
                  borderRadius: OmniRadii.card,
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.25),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.check_circle_outline_rounded,
                      size: 16,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: OmniSpace.sm),
                    Expanded(
                      child: SelectableText(
                        exportedPath!,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PlaylistPreview {
  const _PlaylistPreview({required this.trackCount, required this.covers});

  final int trackCount;
  final List<String> covers;
}

class _PlaylistCard extends ConsumerStatefulWidget {
  const _PlaylistCard({
    super.key,
    required this.playlist,
    required this.selected,
    required this.refreshToken,
    required this.smartTracks,
    required this.tileWidth,
    required this.horizontal,
    required this.onOpen,
    required this.onDelete,
  });

  final DbPlaylist playlist;
  final bool selected;
  final int refreshToken;

  /// Pre-evaluated smart playlist tracks from the controller cache (`null` for regular playlists
  /// and while the smart preview is not available yet).
  final List<rust.CanonicalTrack>? smartTracks;
  final double tileWidth;
  final bool horizontal;
  final VoidCallback onOpen;
  final VoidCallback onDelete;

  @override
  ConsumerState<_PlaylistCard> createState() => _PlaylistCardState();
}

class _PlaylistCardState extends ConsumerState<_PlaylistCard> {
  Future<_PlaylistPreview>? _preview;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    if (!widget.playlist.isSmart) _preview = _loadPreview();
  }

  @override
  void didUpdateWidget(covariant _PlaylistCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playlist.isSmart) {
      _preview = null;
      return;
    }
    if (oldWidget.refreshToken != widget.refreshToken ||
        oldWidget.playlist.id != widget.playlist.id) {
      _preview = _loadPreview();
    }
  }

  Future<_PlaylistPreview> _loadPreview() async {
    final tracks = await ref
        .read(playlistsControllerProvider.notifier)
        .computeSmartTracks(widget.playlist);
    return _previewFromTracks(tracks);
  }

  _PlaylistPreview? _previewFromSmart() {
    final tracks = widget.smartTracks;
    if (tracks == null) return null;
    return _previewFromTracks(tracks);
  }

  _PlaylistPreview _previewFromTracks(List<rust.CanonicalTrack> tracks) {
    final covers = <String>[];
    for (final track in tracks) {
      final url = track.coverUrl?.trim() ?? '';
      if (url.isNotEmpty) covers.add(url);
      if (covers.length >= 4) break;
    }
    return _PlaylistPreview(trackCount: tracks.length, covers: covers);
  }

  Widget _mosaicStack(BuildContext context, double size, List<String> covers) {
    final scheme = Theme.of(context).colorScheme;
    final playlist = widget.playlist;
    final radius = widget.horizontal ? OmniRadii.lg : 0.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        _PlaylistMosaic(
          name: playlist.name,
          covers: covers,
          size: size,
          radius: radius,
        ),
        if (widget.selected)
          Positioned(
            left: OmniSpace.xs,
            top: OmniSpace.xs,
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.62),
                shape: BoxShape.circle,
                border: Border.all(
                  color: scheme.primary.withValues(alpha: 0.6),
                ),
              ),
              child: Icon(
                playlist.isSmart
                    ? Icons.auto_awesome_rounded
                    : Icons.graphic_eq_rounded,
                size: 12,
                color: scheme.primary,
              ),
            ),
          ),
        if (playlist.isSmart)
          Positioned(
            right: OmniSpace.xs,
            top: OmniSpace.xs,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.62),
                borderRadius: OmniRadii.pillAll,
              ),
              child: const Text(
                'SMART',
                style: TextStyle(
                  fontSize: 8.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.4,
                  color: Colors.white,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _infoBlock(BuildContext context, String countLabel) {
    final scheme = Theme.of(context).colorScheme;
    final playlist = widget.playlist;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          playlist.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 14.5,
            height: 1.22,
            letterSpacing: -0.1,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          [
            playlist.isSmart ? 'Smart Playlist' : context.tr('Плейлист'),
            countLabel,
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: scheme.onSurfaceVariant,
            fontSize: 11.5,
            height: 1.3,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          children: [
            Expanded(
              child: Text(
                playlist.description == null || playlist.description!.isEmpty
                    ? context.tr('Открыть подборку')
                    : playlist.description!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                ),
              ),
            ),
            IconButton(
              key: ValueKey('playlists-open-${playlist.id}'),
              tooltip: context.tr('Открыть'),
              onPressed: widget.onOpen,
              icon: const Icon(Icons.open_in_new_rounded, size: 17),
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
            ),
            IconButton(
              key: ValueKey('playlists-delete-${playlist.id}'),
              tooltip: context.tr('Удалить плейлист'),
              onPressed: widget.onDelete,
              icon: const Icon(Icons.delete_outline_rounded, size: 18),
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ],
    );
  }

  String _countLabel(
    BuildContext context,
    _PlaylistPreview? preview,
    bool hasError,
  ) {
    if (preview != null) return _pluralTracks(context, preview.trackCount);
    if (hasError) return context.tr('Нет данных о треках');
    return context.tr('Загрузка…');
  }

  @override
  Widget build(BuildContext context) {
    if (widget.playlist.isSmart) {
      final preview = _previewFromSmart();
      return _buildCard(context, preview, false);
    }
    return FutureBuilder<_PlaylistPreview>(
      future: _preview,
      builder: (context, snapshot) =>
          _buildCard(context, snapshot.data, snapshot.hasError),
    );
  }

  Widget _buildCard(
    BuildContext context,
    _PlaylistPreview? preview,
    bool hasError,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final baseColor = isDark
        ? const Color(0xFF0C111C)
        : scheme.surfaceContainerLow;
    final idleBorder = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : scheme.outlineVariant.withValues(alpha: 0.35);
    final borderColor = widget.selected
        ? scheme.primary.withValues(alpha: 0.55)
        : _hovered
        ? scheme.primary.withValues(alpha: 0.28)
        : idleBorder;
    final cardColor = widget.selected
        ? Color.lerp(baseColor, scheme.primary, 0.12)!
        : baseColor;
    final mosaicSize = widget.horizontal ? 98.0 : widget.tileWidth;
    final covers = preview?.covers ?? const <String>[];
    final countLabel = _countLabel(context, preview, hasError);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedScale(
        scale: _hovered ? 1.02 : 1.0,
        duration: OmniMotion.fast,
        curve: OmniMotion.emphasized,
        child: AnimatedContainer(
          duration: OmniMotion.normal,
          curve: OmniMotion.standard,
          decoration: BoxDecoration(
            color: cardColor,
            borderRadius: OmniRadii.cardLarge,
            border: Border.all(color: borderColor),
            boxShadow: [
              if (widget.selected)
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.20),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                )
              else if (_hovered)
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.12),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: widget.onOpen,
              child: widget.horizontal
                  ? Padding(
                      padding: const EdgeInsets.all(OmniSpace.sm),
                      child: Row(
                        children: [
                          SizedBox(
                            width: mosaicSize,
                            height: mosaicSize,
                            child: _mosaicStack(context, mosaicSize, covers),
                          ),
                          const SizedBox(width: OmniSpace.md),
                          Expanded(child: _infoBlock(context, countLabel)),
                        ],
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: mosaicSize,
                          height: mosaicSize,
                          child: _mosaicStack(context, mosaicSize, covers),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            OmniSpace.md,
                            OmniSpace.sm,
                            OmniSpace.xs,
                            OmniSpace.xs,
                          ),
                          child: _infoBlock(context, countLabel),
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

class _PlaylistMosaic extends StatelessWidget {
  const _PlaylistMosaic({
    required this.name,
    required this.covers,
    required this.size,
    this.radius = 0,
  });

  final String name;
  final List<String> covers;
  final double size;
  final double radius;

  static const _mosaicSeeds = <Color>[
    OmniPalette.brandViolet,
    OmniPalette.brandPink,
    OmniPalette.brandTeal,
    Color(0xFFFF8A3D),
    Color(0xFF3D8BFF),
  ];

  LinearGradient _gradient({int offset = 0}) {
    final clean = name.trim();
    final hash = clean.isEmpty
        ? 0
        : clean.codeUnits.fold<int>(
                0,
                (acc, code) => (acc * 31 + code) & 0x7fffffff,
              ) %
              _mosaicSeeds.length;
    final seed = _mosaicSeeds[(hash + offset) % _mosaicSeeds.length];
    final colors = OmniPalette.aurora(seed);
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        colors.first.withValues(alpha: 0.95),
        colors[1].withValues(alpha: 0.86),
        colors.last.withValues(alpha: 0.94),
      ],
    );
  }

  Widget _fallbackTile(double tileSize, int index) {
    return SizedBox(
      width: tileSize,
      height: tileSize,
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: _gradient(offset: index * 2)),
        child: Center(
          child: Icon(
            Icons.queue_music_rounded,
            size: (tileSize * 0.34).clamp(14.0, 44.0),
            color: Colors.white.withValues(alpha: 0.78),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (covers.isEmpty) {
      final letter = name.trim().isEmpty
          ? '?'
          : String.fromCharCode(name.trim().runes.first).toUpperCase();
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          gradient: _gradient(),
        ),
        alignment: Alignment.center,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned(
              right: size * 0.12,
              bottom: size * 0.10,
              child: Icon(
                Icons.queue_music_rounded,
                size: (size * 0.28).clamp(16.0, 60.0),
                color: Colors.white.withValues(alpha: 0.25),
              ),
            ),
            Text(
              letter,
              style: TextStyle(
                fontSize: (size * 0.40).clamp(16.0, 110.0),
                fontWeight: FontWeight.w800,
                height: 1,
                color: Colors.white,
              ),
            ),
          ],
        ),
      );
    }
    if (covers.length == 1) {
      return OmniArtwork(
        url: covers.first,
        size: size,
        radius: radius,
        fallbackIcon: Icons.queue_music_rounded,
      );
    }
    final cell = size / 2;
    Widget cellAt(int index) {
      if (index < covers.length) {
        return ClipRect(
          child: OmniArtwork(
            url: covers[index],
            size: cell,
            radius: 0,
            fallbackIcon: Icons.music_note_rounded,
          ),
        );
      }
      return _fallbackTile(cell, index);
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: ColoredBox(
          color: scheme.surfaceContainerHigh,
          child: Column(
            children: [
              Row(children: [cellAt(0), cellAt(1)]),
              Row(children: [cellAt(2), cellAt(3)]),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlaylistDetailHero extends StatelessWidget {
  const _PlaylistDetailHero({
    required this.playlist,
    required this.seed,
    required this.trackCount,
    required this.totalDurationSeconds,
    required this.covers,
    required this.busy,
    required this.onPlay,
    required this.onShuffle,
    required this.onExport,
  });

  final DbPlaylist playlist;
  final Color seed;
  final int trackCount;
  final int totalDurationSeconds;
  final List<String> covers;
  final bool busy;
  final VoidCallback onPlay;
  final Future<void> Function() onShuffle;
  final void Function(String format) onExport;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final empty = trackCount == 0;
    final durationLabel = _formatTotal(totalDurationSeconds);
    final base = scheme.surfaceContainerHigh;
    final vivid = OmniPalette.vivid(seed);
    final accent = OmniPalette.shift(seed, 42);
    final deep = OmniPalette.shift(seed, -52, lightness: 0.28);
    final foreground = isDark ? Colors.white : scheme.onSurface;
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: isDark ? 0.16 : 0.5),
            borderRadius: OmniRadii.pillAll,
            border: Border.all(
              color: Colors.white.withValues(alpha: isDark ? 0.2 : 0.45),
            ),
          ),
          child: Text(
            playlist.isSmart
                ? context.tr('SMART-ПЛЕЙЛИСТ')
                : context.tr('ПЛЕЙЛИСТ'),
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.7,
              color: foreground,
            ),
          ),
        ),
        const SizedBox(height: OmniSpace.sm),
        Text(
          playlist.name,
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w800,
            height: 1.12,
            letterSpacing: -0.5,
            color: foreground,
          ),
        ),
        if (playlist.description != null &&
            playlist.description!.trim().isNotEmpty) ...[
          const SizedBox(height: OmniSpace.xs),
          Text(
            playlist.description!.trim(),
            style: TextStyle(
              fontSize: 13,
              height: 1.35,
              color: foreground.withValues(alpha: 0.78),
            ),
          ),
        ],
        const SizedBox(height: OmniSpace.md),
        Wrap(
          spacing: OmniSpace.xs,
          runSpacing: OmniSpace.xs,
          children: [
            _DetailChip(
              icon: Icons.music_note_rounded,
              label: _pluralTracks(context, trackCount),
              emphasized: true,
            ),
            if (durationLabel.isNotEmpty)
              _DetailChip(icon: Icons.schedule_rounded, label: durationLabel),
          ],
        ),
      ],
    );

    final outline = isDark
        ? Colors.white.withValues(alpha: 0.22)
        : scheme.outlineVariant.withValues(alpha: 0.7);

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(base, vivid, isDark ? 0.40 : 0.24)!,
            Color.lerp(base, deep, isDark ? 0.50 : 0.26)!,
            Color.lerp(base, accent, isDark ? 0.26 : 0.14)!,
          ],
          stops: const [0.0, 0.6, 1.0],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.14)),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -60,
            top: -80,
            child: IgnorePointer(
              child: Container(
                width: 220,
                height: 220,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      accent.withValues(alpha: isDark ? 0.30 : 0.18),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(OmniSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    if (constraints.maxWidth < 520) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _PlaylistMosaic(
                            name: playlist.name,
                            covers: covers,
                            size: 136,
                            radius: OmniRadii.xl,
                          ),
                          const SizedBox(height: OmniSpace.md),
                          info,
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: OmniRadii.cardLarge,
                            boxShadow: [
                              BoxShadow(
                                color: vivid.withValues(
                                  alpha: isDark ? 0.36 : 0.22,
                                ),
                                blurRadius: 26,
                                spreadRadius: -6,
                                offset: const Offset(0, 12),
                              ),
                            ],
                          ),
                          child: _PlaylistMosaic(
                            name: playlist.name,
                            covers: covers,
                            size: 164,
                            radius: OmniRadii.xl,
                          ),
                        ),
                        const SizedBox(width: OmniSpace.lg),
                        Expanded(child: info),
                      ],
                    );
                  },
                ),
                const SizedBox(height: OmniSpace.lg),
                Wrap(
                  spacing: OmniSpace.sm,
                  runSpacing: OmniSpace.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('playlist-play'),
                      style: FilledButton.styleFrom(
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 22,
                          vertical: 15,
                        ),
                      ),
                      onPressed: empty ? null : onPlay,
                      icon: const Icon(Icons.play_arrow_rounded, size: 22),
                      label: Text(context.tr('Играть')),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('playlist-shuffle'),
                      style: OutlinedButton.styleFrom(
                        shape: const StadiumBorder(),
                        foregroundColor: foreground,
                        side: BorderSide(color: outline),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 15,
                        ),
                      ),
                      onPressed: busy || empty ? null : onShuffle,
                      icon: const Icon(Icons.shuffle_rounded, size: 18),
                      label: Text(context.tr('Перемешать')),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.md),
                Wrap(
                  spacing: OmniSpace.sm,
                  runSpacing: OmniSpace.xs,
                  children: [
                    for (final fmt in const ['m3u8', 'json', 'csv'])
                      OutlinedButton.icon(
                        key: ValueKey('playlist-export-$fmt'),
                        style: OutlinedButton.styleFrom(
                          shape: const StadiumBorder(),
                          foregroundColor: foreground,
                          backgroundColor: isDark
                              ? Colors.white.withValues(alpha: 0.06)
                              : Colors.white.withValues(alpha: 0.42),
                          side: BorderSide(color: outline),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          minimumSize: const Size(0, 36),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: busy || empty ? null : () => onExport(fmt),
                        icon: const Icon(
                          Icons.file_download_outlined,
                          size: 16,
                        ),
                        label: Text(
                          context.trArgs('Экспорт {0}', [fmt.toUpperCase()]),
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailChip extends StatelessWidget {
  const _DetailChip({
    required this.icon,
    required this.label,
    this.emphasized = false,
  });

  final IconData icon;
  final String label;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = emphasized
        ? (isDark ? Colors.white : scheme.primary)
        : (isDark
              ? Colors.white.withValues(alpha: 0.78)
              : scheme.onSurfaceVariant);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: emphasized
            ? Colors.white.withValues(alpha: isDark ? 0.18 : 0.55)
            : (isDark
                  ? Colors.black.withValues(alpha: 0.22)
                  : Colors.white.withValues(alpha: 0.36)),
        borderRadius: OmniRadii.pillAll,
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.18)
              : scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: foreground),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              height: 1.2,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyPlaylistsState extends StatelessWidget {
  const _EmptyPlaylistsState();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: OmniSpace.xl,
        vertical: OmniSpace.xxl,
      ),
      decoration: BoxDecoration(
        borderRadius: OmniRadii.cardLarge,
        color: scheme.surfaceContainerLow.withValues(alpha: 0.55),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        children: [
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  scheme.primary.withValues(alpha: 0.32),
                  scheme.secondary.withValues(alpha: 0.20),
                ],
              ),
            ),
            child: Icon(
              Icons.queue_music_rounded,
              size: 30,
              color: scheme.primary,
            ),
          ),
          const SizedBox(height: OmniSpace.md),
          Text(
            context.tr('Плейлистов пока нет'),
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: OmniSpace.xxs),
          Text(
            context.tr(
              'Создайте первый плейлист выше или сохраните текущую очередь.',
            ),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _EmptyTracksState extends StatelessWidget {
  const _EmptyTracksState({
    this.title = 'В плейлисте нет сохранённых треков',
    this.hint = 'Добавьте треки из поиска или сохраните очередь как плейлист.',
  });

  final String title;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.xl),
      decoration: BoxDecoration(
        borderRadius: OmniRadii.cardLarge,
        color: scheme.surfaceContainerLow.withValues(alpha: 0.55),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        children: [
          Icon(
            Icons.music_off_rounded,
            size: 28,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(height: OmniSpace.sm),
          Text(
            context.tr(title),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: OmniSpace.xxs),
          Text(
            context.tr(hint),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _RulesErrorState extends StatelessWidget {
  const _RulesErrorState({required this.errors});

  final List<String> errors;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('smart-rules-error'),
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.xl),
      decoration: BoxDecoration(
        borderRadius: OmniRadii.cardLarge,
        color: scheme.error.withValues(alpha: 0.08),
        border: Border.all(color: scheme.error.withValues(alpha: 0.28)),
      ),
      child: Column(
        children: [
          Icon(Icons.error_outline_rounded, size: 28, color: scheme.error),
          const SizedBox(height: OmniSpace.sm),
          Text(
            context.tr('Правила плейлиста содержат ошибки'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: OmniSpace.xxs),
          for (final error in errors)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(
                context.tr(error),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
            ),
          const SizedBox(height: OmniSpace.xxs),
          Text(
            context.tr('Исправьте правила в редакторе выше.'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _TrackTile extends StatelessWidget {
  const _TrackTile({
    super.key,
    required this.track,
    required this.index,
    required this.onUp,
    required this.onDown,
    required this.onRemove,
    this.smart = false,
  });

  final rust.CanonicalTrack track;
  final int index;
  final bool smart;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  final VoidCallback? onRemove;

  String _artists(BuildContext context) {
    if (track.artists.isEmpty) return context.tr('Неизвестный исполнитель');
    return track.artists.join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final duration = track.durationMs > BigInt.zero
        ? formatDuration(Duration(milliseconds: track.durationMs.toInt()))
        : '';
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.sm),
      child: Material(
        color: isDark
            ? const Color(0xFF0C111C)
            : scheme.surfaceContainerLow.withValues(alpha: 0.75),
        shape: RoundedRectangleBorder(
          borderRadius: OmniRadii.card,
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.05)
                : scheme.outlineVariant.withValues(alpha: 0.30),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: OmniSpace.sm,
            vertical: OmniSpace.xs,
          ),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: Text(
                  '${index + 1}',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: OmniSpace.xs),
              OmniArtwork(
                url: track.coverUrl,
                size: 42,
                radius: OmniRadii.md,
                fallbackIcon: Icons.music_note_rounded,
              ),
              const SizedBox(width: OmniSpace.md),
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
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _artists(context),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (duration.isNotEmpty) ...[
                const SizedBox(width: OmniSpace.sm),
                Text(
                  duration,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                  ),
                ),
              ],
              const SizedBox(width: OmniSpace.xxs),
              if (!smart) ...[
                IconButton(
                  key: ValueKey('playlist-track-${track.id}-up'),
                  tooltip: context.tr('Выше'),
                  onPressed: onUp,
                  icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                  constraints: const BoxConstraints.tightFor(
                    width: 34,
                    height: 34,
                  ),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  key: ValueKey('playlist-track-${track.id}-down'),
                  tooltip: context.tr('Ниже'),
                  onPressed: onDown,
                  icon: const Icon(Icons.arrow_downward_rounded, size: 18),
                  constraints: const BoxConstraints.tightFor(
                    width: 34,
                    height: 34,
                  ),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  key: ValueKey('playlist-track-${track.id}-remove'),
                  tooltip: context.tr('Удалить из плейлиста'),
                  onPressed: onRemove,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  constraints: const BoxConstraints.tightFor(
                    width: 34,
                    height: 34,
                  ),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    super.key,
    required this.text,
    required this.color,
    required this.icon,
  });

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
        borderRadius: OmniRadii.card,
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 12, color: color)),
          ),
        ],
      ),
    );
  }
}

class _RuleDraft {
  _RuleDraft({
    required this.field,
    required this.operator,
    String value = '',
    String value2 = '',
  }) : value = TextEditingController(text: value),
       value2 = TextEditingController(text: value2);

  SmartRuleField field;
  SmartOperator operator;
  final TextEditingController value;
  final TextEditingController value2;

  SmartRule toRule() => SmartRule(
    field: field,
    operator: operator,
    value: value.text.trim(),
    value2: value2.text.trim(),
  );

  void dispose() {
    value.dispose();
    value2.dispose();
  }
}

/// Visual editor for smart playlist rules with live preview and validation.
class _SmartRulesEditor extends ConsumerStatefulWidget {
  const _SmartRulesEditor({
    super.key,
    required this.playlist,
    required this.ruleset,
    required this.errors,
    required this.legacy,
    required this.legacyNotes,
  });

  final DbPlaylist playlist;

  /// Ruleset decoded (or converted from legacy JSON) by the controller.
  final SmartRuleset ruleset;

  /// Rules errors of the selected playlist (malformed JSON, invalid rules, failed save).
  final List<String> errors;

  /// Whether the stored payload still uses the legacy Wave format.
  final bool legacy;

  /// Legacy-only fields that will be dropped by saving as v1.
  final List<String> legacyNotes;

  @override
  ConsumerState<_SmartRulesEditor> createState() => _SmartRulesEditorState();
}

class _SmartRulesEditorState extends ConsumerState<_SmartRulesEditor> {
  final List<_RuleDraft> _drafts = [];
  SmartMatch _match = SmartMatch.all;
  SmartEvaluationContext? _context;
  String? _decodeError;
  List<String> _extraErrors = const [];
  List<String> _errors = const [];
  List<rust.CanonicalTrack> _preview = const [];
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadFromState();
    final cached = ref
        .read(playlistsControllerProvider.notifier)
        .cachedSmartContext;
    if (cached != null) {
      _context = cached;
      _loading = false;
      _refreshPreviewFields();
    } else {
      unawaited(_loadContext());
    }
  }

  @override
  void didUpdateWidget(covariant _SmartRulesEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final savedJson = widget.playlist.smartRulesJson ?? '';
    if (oldWidget.playlist.id != widget.playlist.id) {
      _loadFromState();
      unawaited(_loadContext());
      _recompute();
      return;
    }
    final jsonChanged = savedJson != (oldWidget.playlist.smartRulesJson ?? '');
    final rulesetChanged = !identical(oldWidget.ruleset, widget.ruleset);
    if (jsonChanged || rulesetChanged) {
      // Our own save already matches the local drafts; skip resetting the editor.
      if (savedJson != _currentRuleset().encode()) {
        _loadFromState();
        _recompute();
      }
      unawaited(_loadContext());
    }
  }

  @override
  void dispose() {
    for (final draft in _drafts) {
      draft.dispose();
    }
    _drafts.clear();
    super.dispose();
  }

  void _retire(List<_RuleDraft> drafts) {
    if (drafts.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final draft in drafts) {
        draft.dispose();
      }
    });
  }

  void _loadFromState() {
    final old = List<_RuleDraft>.of(_drafts);
    _drafts.clear();
    _retire(old);
    final ruleset = widget.ruleset;
    _match = ruleset.match;
    _decodeError = null;
    _extraErrors = const [];
    if (widget.errors.isNotEmpty) {
      if (ruleset.rules.isEmpty) {
        _decodeError = widget.errors.first;
        _errors = List<String>.of(widget.errors);
      } else {
        _extraErrors = List<String>.of(widget.errors);
        _errors = List<String>.of(widget.errors);
      }
    } else {
      _errors = ruleset.validate();
    }
    for (final rule in ruleset.rules) {
      _drafts.add(
        _RuleDraft(
          field: rule.field,
          operator: rule.operator,
          value: rule.value,
          value2: rule.value2,
        ),
      );
    }
  }

  Future<void> _loadContext() async {
    try {
      final context = await ref
          .read(playlistsControllerProvider.notifier)
          .loadSmartContext();
      if (!mounted) return;
      setState(() {
        _context = context;
        _loading = false;
      });
      _recompute();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errors = [
          context.trArgs('Не удалось загрузить библиотеку: {0}', [error]),
        ];
      });
    }
  }

  SmartRuleset _currentRuleset() => SmartRuleset(
    match: _match,
    rules: [for (final draft in _drafts) draft.toRule()],
  );

  void _refreshPreviewFields() {
    final ruleset = _currentRuleset();
    final valid = SmartRuleset(match: ruleset.match, rules: ruleset.validRules);
    final context = _context;
    _preview = context == null || valid.rules.isEmpty
        ? const <rust.CanonicalTrack>[]
        : context.evaluate(valid);
    _errors = <String>[?_decodeError, ..._extraErrors, ...ruleset.validate()];
  }

  void _recompute() {
    if (!mounted) return;
    setState(_refreshPreviewFields);
  }

  void _clearDecodeErrors() {
    _decodeError = null;
    _extraErrors = const [];
  }

  void _addRule() {
    if (_drafts.length >= SmartRuleset.maxRules) {
      setState(
        () => _errors = [
          context.trArgs('Достигнут лимит правил: {0}', [
            SmartRuleset.maxRules,
          ]),
        ],
      );
      return;
    }
    _clearDecodeErrors();
    _drafts.add(
      _RuleDraft(field: SmartRuleField.title, operator: SmartOperator.contains),
    );
    _recompute();
  }

  void _removeRule(int index) {
    if (index < 0 || index >= _drafts.length) return;
    final removed = _drafts.removeAt(index);
    _retire([removed]);
    _clearDecodeErrors();
    _recompute();
  }

  void _setMatch(SmartMatch match) {
    _match = match;
    _clearDecodeErrors();
    _recompute();
  }

  void _setField(int index, SmartRuleField field) {
    if (index < 0 || index >= _drafts.length) return;
    final draft = _drafts[index];
    final kindChanged = draft.field.kind != field.kind;
    draft.field = field;
    if (!field.operators.contains(draft.operator)) {
      draft.operator = field.operators.first;
    }
    if (kindChanged) {
      draft.value.text = field.kind == SmartFieldKind.boolean ? 'true' : '';
      draft.value2.text = '';
    } else if (field.kind == SmartFieldKind.boolean &&
        draft.value.text != 'true' &&
        draft.value.text != 'false') {
      draft.value.text = 'true';
    }
    if (draft.operator != SmartOperator.between) {
      draft.value2.text = '';
    }
    _clearDecodeErrors();
    _recompute();
  }

  void _setOperator(int index, SmartOperator operator) {
    if (index < 0 || index >= _drafts.length) return;
    final draft = _drafts[index];
    if (!draft.field.operators.contains(operator)) return;
    draft.operator = operator;
    if (operator != SmartOperator.between) draft.value2.text = '';
    _clearDecodeErrors();
    _recompute();
  }

  Future<void> _save() async {
    final ruleset = _currentRuleset();
    final errors = <String>[
      ?_decodeError,
      ..._extraErrors,
      ...ruleset.validate(),
    ];
    if (errors.isNotEmpty) {
      setState(() => _errors = errors);
      return;
    }
    setState(() {
      _saving = true;
      _errors = const [];
    });
    final serverErrors = await ref
        .read(playlistsControllerProvider.notifier)
        .saveSmartRules(ruleset);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _errors = serverErrors;
      _extraErrors = serverErrors;
      if (serverErrors.isEmpty) _decodeError = null;
    });
  }

  Widget _dropdown<T>({
    required Key key,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: OmniSpace.sm),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.md),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.10)
              : scheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: DropdownButton<T>(
        key: key,
        isExpanded: true,
        isDense: true,
        underline: const SizedBox.shrink(),
        dropdownColor: isDark
            ? const Color(0xFF121826)
            : scheme.surfaceContainerHigh,
        value: value,
        items: items,
        onChanged: onChanged,
      ),
    );
  }

  Widget _buildRuleRow(BuildContext context, int index) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final draft = _drafts[index];
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : scheme.outlineVariant.withValues(alpha: 0.5);
    final fieldDropdown = _dropdown<SmartRuleField>(
      key: ValueKey('smart-rule-$index-field'),
      value: draft.field,
      items: [
        for (final field in SmartRuleField.values)
          DropdownMenuItem(
            value: field,
            child: Text(
              context.tr(field.label),
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (value) {
        if (value != null) _setField(index, value);
      },
    );
    final operatorDropdown = _dropdown<SmartOperator>(
      key: ValueKey('smart-rule-$index-operator'),
      value: draft.operator,
      items: [
        for (final operator in draft.field.operators)
          DropdownMenuItem(
            value: operator,
            child: Text(
              context.tr(operator.label),
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (value) {
        if (value != null) _setOperator(index, value);
      },
    );
    final Widget valueField = draft.field.kind == SmartFieldKind.boolean
        ? _dropdown<String>(
            key: ValueKey('smart-rule-$index-value'),
            value: draft.value.text == 'false' ? 'false' : 'true',
            items: [
              DropdownMenuItem(value: 'true', child: Text(context.tr('Да'))),
              DropdownMenuItem(value: 'false', child: Text(context.tr('Нет'))),
            ],
            onChanged: (value) {
              if (value == null) return;
              draft.value.text = value;
              _clearDecodeErrors();
              _recompute();
            },
          )
        : TextField(
            key: ValueKey('smart-rule-$index-value'),
            controller: draft.value,
            keyboardType: draft.field.kind == SmartFieldKind.number
                ? const TextInputType.numberWithOptions(decimal: true)
                : TextInputType.text,
            onChanged: (_) {
              _clearDecodeErrors();
              _recompute();
            },
            decoration: InputDecoration(
              isDense: true,
              hintText: draft.operator == SmartOperator.between
                  ? context.tr('От')
                  : context.tr('Значение'),
            ),
          );
    final Widget secondField = draft.operator == SmartOperator.between
        ? TextField(
            key: ValueKey('smart-rule-$index-value2'),
            controller: draft.value2,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) {
              _clearDecodeErrors();
              _recompute();
            },
            decoration: InputDecoration(
              isDense: true,
              hintText: context.tr('До'),
            ),
          )
        : const SizedBox.shrink();
    final removeButton = IconButton(
      key: ValueKey('smart-rule-$index-remove'),
      tooltip: context.tr('Удалить правило'),
      onPressed: () => _removeRule(index),
      icon: const Icon(Icons.close_rounded, size: 18),
      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.sm),
      child: Container(
        key: ValueKey('smart-rule-$index'),
        padding: const EdgeInsets.all(OmniSpace.sm),
        decoration: BoxDecoration(
          borderRadius: OmniRadii.card,
          border: Border.all(color: borderColor),
          color: isDark
              ? Colors.white.withValues(alpha: 0.03)
              : scheme.surfaceContainerLowest,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth < 560) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: fieldDropdown),
                      const SizedBox(width: OmniSpace.xs),
                      removeButton,
                    ],
                  ),
                  const SizedBox(height: OmniSpace.xs),
                  operatorDropdown,
                  const SizedBox(height: OmniSpace.xs),
                  if (draft.operator == SmartOperator.between)
                    Row(
                      children: [
                        Expanded(child: valueField),
                        const SizedBox(width: OmniSpace.xs),
                        Expanded(child: secondField),
                      ],
                    )
                  else
                    valueField,
                ],
              );
            }
            return Row(
              children: [
                Expanded(flex: 3, child: fieldDropdown),
                const SizedBox(width: OmniSpace.xs),
                Expanded(flex: 2, child: operatorDropdown),
                const SizedBox(width: OmniSpace.xs),
                if (draft.operator == SmartOperator.between) ...[
                  Expanded(flex: 2, child: valueField),
                  const SizedBox(width: OmniSpace.xs),
                  Expanded(flex: 2, child: secondField),
                ] else
                  Expanded(flex: 3, child: valueField),
                const SizedBox(width: OmniSpace.xs),
                removeButton,
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(OmniSpace.lg),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0C111C) : scheme.surfaceContainerLow,
        borderRadius: OmniRadii.cardLarge,
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: scheme.primary.withValues(alpha: 0.16),
                ),
                child: Icon(
                  Icons.auto_awesome_rounded,
                  size: 19,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('Правила'),
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      context.tr('Треки подбираются автоматически по условиям'),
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
            ],
          ),
          if (widget.legacy && widget.legacyNotes.isNotEmpty) ...[
            const SizedBox(height: OmniSpace.sm),
            Container(
              key: const ValueKey('smart-legacy-notes'),
              width: double.infinity,
              padding: const EdgeInsets.all(OmniSpace.md),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.08),
                borderRadius: OmniRadii.card,
                border: Border.all(
                  color: scheme.primary.withValues(alpha: 0.24),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr(
                      'Старый формат (Wave): эти условия не переносятся в новый формат '
                      'и будут потеряны при сохранении:',
                    ),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 4),
                  for (final note in widget.legacyNotes)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        '• ${context.tr(note)}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: OmniSpace.md),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                context.tr('Совпадение'),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              ChoiceChip(
                key: const ValueKey('smart-match-all'),
                selected: _match == SmartMatch.all,
                label: Text(context.tr(SmartMatch.all.label)),
                onSelected: (selected) {
                  if (selected) _setMatch(SmartMatch.all);
                },
              ),
              ChoiceChip(
                key: const ValueKey('smart-match-any'),
                selected: _match == SmartMatch.any,
                label: Text(context.tr(SmartMatch.any.label)),
                onSelected: (selected) {
                  if (selected) _setMatch(SmartMatch.any);
                },
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.sm),
          if (_drafts.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: OmniSpace.xs),
              child: Text(
                context.tr(
                  'Правил пока нет — добавьте условие, и плейлист наполнится автоматически.',
                ),
                key: const ValueKey('smart-empty-hint'),
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
          for (var i = 0; i < _drafts.length; i++) _buildRuleRow(context, i),
          const SizedBox(height: OmniSpace.xs),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('playlist-smart-add-rule'),
                style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
                onPressed: _saving ? null : _addRule,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(context.tr('Добавить правило')),
              ),
              FilledButton.icon(
                key: const ValueKey('playlist-smart-save'),
                style: FilledButton.styleFrom(shape: const StadiumBorder()),
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.save_rounded, size: 18),
                label: Text(context.tr('Сохранить правила')),
              ),
            ],
          ),
          if (_errors.isNotEmpty) ...[
            const SizedBox(height: OmniSpace.sm),
            Container(
              key: const ValueKey('smart-errors'),
              width: double.infinity,
              padding: const EdgeInsets.all(OmniSpace.md),
              decoration: BoxDecoration(
                color: scheme.error.withValues(alpha: 0.12),
                borderRadius: OmniRadii.card,
                border: Border.all(color: scheme.error.withValues(alpha: 0.25)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final error in _errors)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        '• ${context.tr(error)}',
                        style: TextStyle(fontSize: 11.5, color: scheme.error),
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: OmniSpace.md),
          Row(
            children: [
              Icon(
                Icons.filter_alt_rounded,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: OmniSpace.xs),
              Expanded(
                child: Text(
                  _loading
                      ? context.tr('Подбор треков…')
                      : context.trArgs('Подходит треков: {0}', [
                          _preview.length,
                        ]),
                  key: const ValueKey('smart-preview-count'),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
          if (!_loading && _preview.isNotEmpty) ...[
            const SizedBox(height: OmniSpace.xs),
            Column(
              key: const ValueKey('smart-preview-list'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final track in _preview.take(6))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      '${track.title}${track.artists.isEmpty ? '' : ' — ${track.artists.join(', ')}'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (_preview.length > 6)
                  Text(
                    context.trArgs('… и ещё {0}', [_preview.length - 6]),
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
