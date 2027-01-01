import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/artwork_palette.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../../widgets/media_tile.dart';
import '../../widgets/omni_artwork.dart';
import '../../widgets/section_shelf.dart';
import '../player/player_controller.dart';
import '../playlists/playlists_controller.dart';
import 'local_library_controller.dart';

enum _LibraryTab { tracks, favorites, albums, artists, playlists }

class _Collection {
  const _Collection({
    required this.title,
    required this.subtitle,
    required this.tracks,
    required this.coverUrl,
  });

  final String title;
  final String subtitle;
  final List<rust.CanonicalTrack> tracks;
  final String? coverUrl;
}

String? _trackCoverOrNull(rust.CanonicalTrack track) {
  final local = track.localCoverPath;
  if (local != null && local.isNotEmpty) {
    return Uri.file(local).toString();
  }
  final remote = track.coverUrl;
  if (remote != null && remote.isNotEmpty) return remote;
  return null;
}

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  final TextEditingController _search = TextEditingController();
  String _query = '';
  _LibraryTab _tab = _LibraryTab.tracks;
  Set<String> _favoriteIds = <String>{};
  List<rust.CanonicalTrack> _favoriteTracks = const [];
  bool _favoritesLoading = true;

  @override
  void initState() {
    super.initState();
    Future.microtask(
      () => ref.read(playlistsControllerProvider.notifier).load(),
    );
    Future.microtask(_loadFavorites);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadFavorites() async {
    try {
      final db = ref.read(appDatabaseProvider);
      final ids = await db.favoriteTrackIds();
      final tracks = ids.isEmpty
          ? const <rust.CanonicalTrack>[]
          : await db.tracksByIds(ids);
      if (!mounted) return;
      setState(() {
        _favoriteIds = ids.toSet();
        _favoriteTracks = tracks;
        _favoritesLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _favoritesLoading = false);
    }
  }

  Future<void> _toggleFavorite(rust.CanonicalTrack track) async {
    try {
      final db = ref.read(appDatabaseProvider);
      final next = await db.toggleFavorite(track.id);
      if (!mounted) return;
      setState(() {
        final ids = {..._favoriteIds};
        if (next) {
          ids.add(track.id);
        } else {
          ids.remove(track.id);
        }
        _favoriteIds = ids;
      });
      await _loadFavorites();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(context.tr('Не удалось обновить избранное'))),
      );
    }
  }

  static bool _matchesQuery(rust.CanonicalTrack track, String needle) {
    if (needle.isEmpty) return true;
    final hay = '${track.title} ${track.artists.join(' ')} ${track.album ?? ''}'
        .toLowerCase();
    return hay.contains(needle);
  }

  Future<void> _pickFolder() async {
    final picker = ref.read(directoryPickerProvider);
    final path = await picker();
    if (path == null || path.isEmpty) return;
    await ref.read(localLibraryProvider.notifier).scanFolder(path);
  }

  List<PlayerQueueItem> _items(List<rust.CanonicalTrack> tracks) {
    return [for (final track in tracks) PlayerQueueItem.fromLocalTrack(track)];
  }

  Future<void> _playAll(
    List<PlayerQueueItem> items, {
    bool shuffle = false,
  }) async {
    if (items.isEmpty) return;
    final list = [...items];
    if (shuffle) list.shuffle(math.Random());
    await ref.read(playerControllerProvider.notifier).playQueue(list);
  }

  Future<void> _playTrackFrom(
    List<rust.CanonicalTrack> tracks,
    int index,
  ) async {
    if (index < 0 || index >= tracks.length) return;
    await ref
        .read(playerControllerProvider.notifier)
        .playQueue(_items(tracks), startIndex: index);
  }

  String _primaryArtist(rust.CanonicalTrack track) {
    if (track.artists.isEmpty) return context.tr('Неизвестный исполнитель');
    return track.artists.first.trim().isEmpty
        ? context.tr('Неизвестный исполнитель')
        : track.artists.first;
  }

  List<_Collection> _albums(List<rust.CanonicalTrack> tracks) {
    final groups = <String, List<rust.CanonicalTrack>>{};
    final order = <String>[];
    for (final track in tracks) {
      final album = (track.album ?? '').trim();
      if (album.isEmpty) continue;
      final key = '$album|${_primaryArtist(track)}';
      final list = groups.putIfAbsent(key, () {
        order.add(key);
        return <rust.CanonicalTrack>[];
      });
      list.add(track);
    }
    return [
      for (final key in order)
        _Collection(
          title: key.substring(0, key.lastIndexOf('|')),
          subtitle:
              '${_primaryArtist(groups[key]!.first)} · '
              '${_tracksLabel(groups[key]!.length)}',
          tracks: groups[key]!,
          coverUrl: groups[key]!
              .map(_trackCoverOrNull)
              .firstWhere((value) => value != null, orElse: () => null),
        ),
    ];
  }

  List<_Collection> _artists(List<rust.CanonicalTrack> tracks) {
    final groups = <String, List<rust.CanonicalTrack>>{};
    final order = <String>[];
    for (final track in tracks) {
      final artist = _primaryArtist(track);
      final list = groups.putIfAbsent(artist, () {
        order.add(artist);
        return <rust.CanonicalTrack>[];
      });
      list.add(track);
    }
    return [
      for (final artist in order)
        _Collection(
          title: artist,
          subtitle: _tracksLabel(groups[artist]!.length),
          tracks: groups[artist]!,
          coverUrl: groups[artist]!
              .map(_trackCoverOrNull)
              .firstWhere((value) => value != null, orElse: () => null),
        ),
    ];
  }

  String _tracksLabel(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    final template = mod10 == 1 && mod100 != 11
        ? '{0} трек'
        : mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)
        ? '{0} трека'
        : '{0} треков';
    return context.trArgs(template, [count]);
  }

  Future<void> _openCollection(_Collection collection) {
    final scheme = Theme.of(context).colorScheme;
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _CollectionSheet(
        collection: collection,
        scheme: scheme,
        onPlay: (tracks, {shuffle = false}) async {
          Navigator.of(sheetContext).pop();
          await _playAll(_items(tracks), shuffle: shuffle);
        },
        onPlayTrack: (index) {
          Navigator.of(sheetContext).pop();
          _playTrackFrom(collection.tracks, index);
        },
      ),
    );
  }

  Future<void> _openPlaylist(DbPlaylist playlist) async {
    final controller = ref.read(playlistsControllerProvider.notifier);
    await controller.load();
    await controller.openPlaylist(playlist);
    if (!mounted) return;
    await context.push('/playlists');
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(localLibraryProvider);
    final player = ref.watch(playerControllerProvider);
    final playlistsState = ref.watch(playlistsControllerProvider);
    final paletteSeed = ref.watch(artworkPaletteProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final hPad = math.max(
      OmniSpace.xl,
      (screenWidth - 1200) / 2 + OmniSpace.xl,
    );
    final contentWidth = math.max(0.0, screenWidth - hPad * 2);
    final allTracks = library.tracks;
    final needle = _query.trim().toLowerCase();
    final tracks = allTracks.where((t) => _matchesQuery(t, needle)).toList();
    final favoriteTracks = _favoriteTracks
        .where((t) => _matchesQuery(t, needle))
        .toList();
    final allAlbums = _albums(allTracks);
    final allArtists = _artists(allTracks);
    final albums = needle.isEmpty
        ? allAlbums
        : allAlbums
              .where(
                (a) =>
                    a.title.toLowerCase().contains(needle) ||
                    a.subtitle.toLowerCase().contains(needle),
              )
              .toList();
    final artists = needle.isEmpty
        ? allArtists
        : allArtists
              .where((a) => a.title.toLowerCase().contains(needle))
              .toList();
    final playlists = needle.isEmpty
        ? playlistsState.playlists
        : playlistsState.playlists
              .where(
                (p) =>
                    p.name.toLowerCase().contains(needle) ||
                    (p.description ?? '').toLowerCase().contains(needle),
              )
              .toList();
    final totalMs = allTracks.fold<int>(
      0,
      (sum, t) => sum + t.durationMs.toInt(),
    );
    final hours = totalMs / 3600000;

    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.7, -1.2),
                  radius: 1.1,
                  colors: [
                    scheme.primary.withValues(alpha: 0.13),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),
        CustomScrollView(
          key: const PageStorageKey('library-scroll'),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                hPad,
                OmniSpace.xl,
                hPad,
                OmniSpace.md,
              ),
              sliver: SliverToBoxAdapter(
                child: _LibraryHero(
                  seed: paletteSeed ?? OmniPalette.brandViolet,
                  tracksCount: allTracks.length,
                  albumsCount: allAlbums.length,
                  artistsCount: allArtists.length,
                  favoritesCount: _favoriteTracks.length,
                  hours: hours,
                  scanning: library.scanning,
                  canPlay: allTracks.isNotEmpty,
                  onPickFolder: _pickFolder,
                  onPlayAll: () => _playAll(_items(allTracks)),
                  onShuffle: () => _playAll(_items(allTracks), shuffle: true),
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                hPad,
                OmniSpace.xs,
                hPad,
                OmniSpace.sm,
              ),
              sliver: SliverToBoxAdapter(
                child: _LibrarySearchField(
                  controller: _search,
                  query: _query,
                  onChanged: (value) => setState(() => _query = value),
                  onClear: () {
                    _search.clear();
                    setState(() => _query = '');
                  },
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                hPad,
                OmniSpace.xs,
                hPad,
                OmniSpace.md,
              ),
              sliver: SliverToBoxAdapter(
                child: _LibraryTabBar(
                  current: _tab,
                  counts: {
                    _LibraryTab.tracks: allTracks.length,
                    _LibraryTab.favorites: _favoriteTracks.length,
                    _LibraryTab.albums: allAlbums.length,
                    _LibraryTab.artists: allArtists.length,
                    _LibraryTab.playlists: playlistsState.playlists.length,
                  },
                  onSelect: (tab) {
                    setState(() => _tab = tab);
                    if (tab == _LibraryTab.favorites) _loadFavorites();
                  },
                ),
              ),
            ),
            if (library.error != null)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  hPad,
                  OmniSpace.xs,
                  hPad,
                  OmniSpace.sm,
                ),
                sliver: SliverToBoxAdapter(
                  child: _LibraryBanner(
                    text: context.tr(library.error!),
                    background: scheme.errorContainer.withValues(alpha: 0.5),
                    foreground: scheme.onErrorContainer,
                    icon: Icons.error_outline_rounded,
                  ),
                ),
              ),
            if (library.issues.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  hPad,
                  OmniSpace.xs,
                  hPad,
                  OmniSpace.sm,
                ),
                sliver: SliverToBoxAdapter(
                  child: _ScanIssuesTile(issues: library.issues),
                ),
              ),
            ..._buildBody(
              context,
              hPad: hPad,
              contentWidth: contentWidth,
              library: library,
              player: player,
              tracks: tracks,
              favoriteTracks: favoriteTracks,
              albums: albums,
              artists: artists,
              playlists: playlists,
              playlistsError: playlistsState.error,
              needle: needle,
            ),
            const SliverToBoxAdapter(child: SizedBox(height: OmniSpace.xxxl)),
          ],
        ),
      ],
    );
  }

  List<Widget> _buildBody(
    BuildContext context, {
    required double hPad,
    required double contentWidth,
    required LocalLibraryState library,
    required PlayerState player,
    required List<rust.CanonicalTrack> tracks,
    required List<rust.CanonicalTrack> favoriteTracks,
    required List<_Collection> albums,
    required List<_Collection> artists,
    required List<DbPlaylist> playlists,
    required String? playlistsError,
    required String needle,
  }) {
    final scheme = Theme.of(context).colorScheme;
    if (library.tracks.isEmpty && !library.scanning) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(hPad, OmniSpace.md, hPad, OmniSpace.xl),
          sliver: SliverToBoxAdapter(
            child: _EmptyLibraryCard(onPickFolder: _pickFolder),
          ),
        ),
      ];
    }
    if (library.scanning && library.tracks.isEmpty) {
      return const [SliverToBoxAdapter(child: OmniSkeletonList(itemCount: 6))];
    }
    switch (_tab) {
      case _LibraryTab.tracks:
        if (tracks.isEmpty) {
          return [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, OmniSpace.lg, hPad, 0),
              sliver: SliverToBoxAdapter(child: _NoResults(query: _query)),
            ),
          ];
        }
        return [
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            sliver: SliverList.builder(
              itemCount: tracks.length,
              itemBuilder: (context, index) {
                final track = tracks[index];
                return _TrackRow(
                  key: ValueKey('library-track-${track.id}'),
                  index: index,
                  track: track,
                  coverUrl: _trackCoverOrNull(track),
                  favorite: _favoriteIds.contains(track.id),
                  highlighted: player.current?.id == track.id,
                  onTap: () => _playTrackFrom(tracks, index),
                  onToggleFavorite: () => _toggleFavorite(track),
                );
              },
            ),
          ),
        ];
      case _LibraryTab.favorites:
        if (_favoritesLoading && _favoriteTracks.isEmpty) {
          return [
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: hPad),
              sliver: const SliverToBoxAdapter(
                child: OmniSkeletonList(itemCount: 4, padding: EdgeInsets.zero),
              ),
            ),
          ];
        }
        if (favoriteTracks.isEmpty) {
          return [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, OmniSpace.lg, hPad, 0),
              sliver: SliverToBoxAdapter(
                child: _EmptyFavoritesCard(
                  filtered: needle.isNotEmpty,
                  query: _query,
                ),
              ),
            ),
          ];
        }
        return [
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            sliver: SliverList.builder(
              itemCount: favoriteTracks.length,
              itemBuilder: (context, index) {
                final track = favoriteTracks[index];
                return _TrackRow(
                  key: ValueKey('library-favorite-track-${track.id}'),
                  index: index,
                  track: track,
                  coverUrl: _trackCoverOrNull(track),
                  favorite: _favoriteIds.contains(track.id),
                  highlighted: player.current?.id == track.id,
                  onTap: () => _playTrackFrom(favoriteTracks, index),
                  onToggleFavorite: () => _toggleFavorite(track),
                );
              },
            ),
          ),
        ];
      case _LibraryTab.albums:
        if (albums.isEmpty) {
          return [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, OmniSpace.lg, hPad, 0),
              sliver: SliverToBoxAdapter(
                child: _NoResults(
                  query: _query,
                  emptyText: context.tr(
                    'Альбомы появятся, когда у треков будут теги альбома',
                  ),
                ),
              ),
            ),
          ];
        }
        return [
          _collectionGrid(
            context,
            hPad: hPad,
            contentWidth: contentWidth,
            collections: albums,
            circular: false,
            icon: Icons.album_rounded,
            keyPrefix: 'library-album',
          ),
        ];
      case _LibraryTab.artists:
        if (artists.isEmpty) {
          return [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, OmniSpace.lg, hPad, 0),
              sliver: SliverToBoxAdapter(
                child: _NoResults(
                  query: _query,
                  emptyText: context.tr('Исполнители не найдены'),
                ),
              ),
            ),
          ];
        }
        return [
          _collectionGrid(
            context,
            hPad: hPad,
            contentWidth: contentWidth,
            collections: artists,
            circular: true,
            icon: Icons.person_rounded,
            keyPrefix: 'library-artist',
          ),
        ];
      case _LibraryTab.playlists:
        if (playlistsError != null) {
          return [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, OmniSpace.md, hPad, 0),
              sliver: SliverToBoxAdapter(
                child: _LibraryBanner(
                  text: context.tr(playlistsError),
                  background: scheme.errorContainer.withValues(alpha: 0.45),
                  foreground: scheme.onErrorContainer,
                  icon: Icons.error_outline_rounded,
                ),
              ),
            ),
          ];
        }
        if (playlists.isEmpty) {
          return [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, OmniSpace.lg, hPad, 0),
              sliver: SliverToBoxAdapter(
                child: _EmptyPlaylistsCard(
                  filtered: needle.isNotEmpty,
                  query: _query,
                  onOpen: () => context.push('/playlists'),
                ),
              ),
            ),
          ];
        }
        return [
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            sliver: SliverList.builder(
              itemCount: playlists.length,
              itemBuilder: (context, index) {
                final playlist = playlists[index];
                return _PlaylistRow(
                  key: ValueKey('library-playlist-${playlist.id}'),
                  playlist: playlist,
                  onTap: () => _openPlaylist(playlist),
                );
              },
            ),
          ),
        ];
    }
  }

  Widget _collectionGrid(
    BuildContext context, {
    required double hPad,
    required double contentWidth,
    required List<_Collection> collections,
    required bool circular,
    required IconData icon,
    required String keyPrefix,
  }) {
    final columns = contentWidth >= 920
        ? 5
        : contentWidth >= 680
        ? 4
        : contentWidth >= 440
        ? 3
        : 2;
    const spacing = OmniSpace.md;
    final tileWidth = math.max(
      80.0,
      (contentWidth - spacing * (columns - 1)) / columns,
    );
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: hPad),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisExtent: tileWidth + 54,
          crossAxisSpacing: spacing,
          mainAxisSpacing: spacing,
        ),
        delegate: SliverChildBuilderDelegate((context, index) {
          final collection = collections[index];
          return _CollectionCard(
            key: ValueKey('$keyPrefix-$index-${collection.title}'),
            collection: collection,
            icon: icon,
            circular: circular,
            onTap: () => _openCollection(collection),
            onPlay: () => _playAll(_items(collection.tracks)),
          );
        }, childCount: collections.length),
      ),
    );
  }
}

class _LibraryHero extends StatelessWidget {
  const _LibraryHero({
    required this.seed,
    required this.tracksCount,
    required this.albumsCount,
    required this.artistsCount,
    required this.favoritesCount,
    required this.hours,
    required this.scanning,
    required this.canPlay,
    required this.onPickFolder,
    required this.onPlayAll,
    required this.onShuffle,
  });

  final Color seed;
  final int tracksCount;
  final int albumsCount;
  final int artistsCount;
  final int favoritesCount;
  final double hours;
  final bool scanning;
  final bool canPlay;
  final VoidCallback onPickFolder;
  final VoidCallback onPlayAll;
  final VoidCallback onShuffle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final heroFill = isDark
        ? const Color(0xFF0C101B)
        : scheme.surfaceContainerLow;
    final vivid = OmniPalette.vivid(seed);
    final secondary = OmniPalette.shift(seed, 42);
    final border = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : scheme.outlineVariant.withValues(alpha: 0.35);
    final hoursLabel = hours >= 10
        ? hours.toStringAsFixed(0)
        : hours.toStringAsFixed(1);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(heroFill, vivid, isDark ? 0.40 : 0.22)!,
            heroFill,
            Color.lerp(heroFill, secondary, isDark ? 0.22 : 0.10)!,
          ],
          stops: const [0.0, 0.55, 1.0],
        ),
        border: Border.all(color: border),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -34,
            top: -54,
            child: IgnorePointer(
              child: Container(
                width: 168,
                height: 168,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      vivid.withValues(alpha: isDark ? 0.30 : 0.18),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: -20,
            bottom: -46,
            child: IgnorePointer(
              child: Container(
                width: 140,
                height: 140,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: secondary.withValues(alpha: isDark ? 0.10 : 0.06),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(OmniSpace.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.tr('Медиатека'),
                            style: TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.8,
                              height: 1.1,
                              color: scheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: OmniSpace.xs),
                          Row(
                            children: [
                              Icon(
                                Icons.library_music_rounded,
                                size: 14,
                                color: scheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: OmniSpace.xs),
                              Text(
                                context.tr('Локальная медиатека'),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    FilledButton.tonalIcon(
                      key: const ValueKey('library-pick-folder'),
                      style: FilledButton.styleFrom(
                        shape: const StadiumBorder(),
                        backgroundColor: isDark
                            ? Colors.white.withValues(alpha: 0.10)
                            : scheme.surfaceContainerHighest.withValues(
                                alpha: 0.85,
                              ),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      onPressed: scanning ? null : onPickFolder,
                      icon: scanning
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.folder_open_rounded, size: 18),
                      label: Text(
                        scanning
                            ? context.tr('Сканирование…')
                            : context.tr('Добавить папку'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.lg),
                Wrap(
                  spacing: OmniSpace.sm,
                  runSpacing: OmniSpace.sm,
                  children: [
                    _StatPill(
                      label: context.tr('Треков'),
                      value: '$tracksCount',
                    ),
                    _StatPill(
                      label: context.tr('Альбомов'),
                      value: '$albumsCount',
                    ),
                    _StatPill(
                      label: context.tr('Исполнителей'),
                      value: '$artistsCount',
                    ),
                    if (favoritesCount > 0)
                      _StatPill(
                        label: context.tr('В избранном'),
                        value: '$favoritesCount',
                      ),
                    _StatPill(label: context.tr('Часов'), value: hoursLabel),
                  ],
                ),
                const SizedBox(height: OmniSpace.lg),
                Wrap(
                  spacing: OmniSpace.sm,
                  runSpacing: OmniSpace.sm,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('library-play-all'),
                      style: FilledButton.styleFrom(
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                      ),
                      onPressed: canPlay ? onPlayAll : null,
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(context.tr('Слушать все')),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('library-shuffle'),
                      style: OutlinedButton.styleFrom(
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        side: BorderSide(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.16)
                              : scheme.outlineVariant.withValues(alpha: 0.7),
                        ),
                      ),
                      onPressed: canPlay ? onShuffle : null,
                      icon: const Icon(Icons.shuffle_rounded),
                      label: Text(context.tr('Перемешать')),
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

class _StatPill extends StatelessWidget {
  const _StatPill({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: OmniSpace.md,
        vertical: OmniSpace.xs,
      ),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.06)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.85),
        borderRadius: OmniRadii.pillAll,
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : scheme.outlineVariant.withValues(alpha: 0.28),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: scheme.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: OmniSpace.xs),
          Text(
            label.toLowerCase(),
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _LibrarySearchField extends StatelessWidget {
  const _LibrarySearchField({
    required this.controller,
    required this.query,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final String query;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final fill = isDark ? const Color(0xFF0D121C) : scheme.surfaceContainerLow;
    final border = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : scheme.outlineVariant.withValues(alpha: 0.35);
    return Container(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: border),
      ),
      child: TextField(
        key: const ValueKey('library-search-field'),
        controller: controller,
        onChanged: onChanged,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          isDense: true,
          hintText: context.tr('Найти в медиатеке: трек, альбом, исполнитель'),
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: query.isEmpty
              ? null
              : IconButton(
                  key: const ValueKey('library-search-clear'),
                  tooltip: context.tr('Очистить'),
                  icon: const Icon(Icons.close_rounded),
                  onPressed: onClear,
                ),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 14),
        ),
      ),
    );
  }
}

class _LibraryTabBar extends StatelessWidget {
  const _LibraryTabBar({
    required this.current,
    required this.counts,
    required this.onSelect,
  });

  final _LibraryTab current;
  final Map<_LibraryTab, int> counts;
  final ValueChanged<_LibraryTab> onSelect;

  static const _labels = {
    _LibraryTab.tracks: 'Треки',
    _LibraryTab.favorites: 'Избранное',
    _LibraryTab.albums: 'Альбомы',
    _LibraryTab.artists: 'Исполнители',
    _LibraryTab.playlists: 'Плейлисты',
  };

  static const _keys = {
    _LibraryTab.tracks: 'library-tab-tracks',
    _LibraryTab.favorites: 'library-tab-favorites',
    _LibraryTab.albums: 'library-tab-albums',
    _LibraryTab.artists: 'library-tab-artists',
    _LibraryTab.playlists: 'library-tab-playlists',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(
        children: [
          for (final tab in _LibraryTab.values)
            Padding(
              padding: const EdgeInsets.only(right: OmniSpace.sm),
              child: _TabChip(
                key: ValueKey(_keys[tab]),
                label: '${context.tr(_labels[tab]!)} ${counts[tab] ?? 0}',
                icon: tab == _LibraryTab.favorites
                    ? Icons.favorite_rounded
                    : null,
                selected: tab == current,
                onTap: () => onSelect(tab),
                scheme: scheme,
              ),
            ),
        ],
      ),
    );
  }
}

class _TabChip extends StatelessWidget {
  const _TabChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.scheme,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final ColorScheme scheme;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = selected ? scheme.onPrimary : scheme.onSurfaceVariant;
    final radius = OmniRadii.pillAll;
    return AnimatedContainer(
      duration: OmniMotion.normal,
      curve: OmniMotion.emphasized,
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: selected
            ? OmniGradients.accent(scheme.primary, scheme.secondary)
            : null,
        color: selected
            ? null
            : (isDark
                  ? Colors.white.withValues(alpha: 0.05)
                  : scheme.surfaceContainerLow.withValues(alpha: 0.85)),
        border: Border.all(
          color: selected
              ? Colors.transparent
              : (isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : scheme.outlineVariant.withValues(alpha: 0.35)),
        ),
        boxShadow: selected
            ? [
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.28),
                  blurRadius: 16,
                  spreadRadius: -4,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: OmniSpace.md,
              vertical: 7,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 14, color: foreground),
                  const SizedBox(width: 5),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: foreground,
                    fontFeatures: const [FontFeature.tabularFigures()],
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

class _CollectionCard extends StatefulWidget {
  const _CollectionCard({
    super.key,
    required this.collection,
    required this.icon,
    required this.onTap,
    required this.onPlay,
    this.circular = false,
  });

  final _Collection collection;
  final IconData icon;
  final VoidCallback onTap;
  final VoidCallback onPlay;
  final bool circular;

  @override
  State<_CollectionCard> createState() => _CollectionCardState();
}

class _CollectionCardState extends State<_CollectionCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final collection = widget.collection;
    final radius = widget.circular
        ? BorderRadius.circular(OmniRadii.pill)
        : BorderRadius.circular(OmniRadii.xl);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final side = constraints.maxWidth;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    Material(
                      color: Colors.transparent,
                      child: InkWell(onTap: widget.onTap, borderRadius: radius),
                    ),
                    AnimatedScale(
                      scale: _hovered ? 1.035 : 1.0,
                      duration: OmniMotion.fast,
                      curve: OmniMotion.emphasized,
                      child: AnimatedContainer(
                        duration: OmniMotion.normal,
                        decoration: BoxDecoration(
                          borderRadius: radius,
                          boxShadow: _hovered
                              ? OmniShadows.artworkGlow(
                                  scheme.primary,
                                  dark: isDark,
                                )
                              : null,
                        ),
                        child: ClipRRect(
                          borderRadius: radius,
                          child: OmniArtwork(
                            url: collection.coverUrl,
                            size: side,
                            radius: widget.circular
                                ? OmniRadii.pill
                                : OmniRadii.xl,
                            fallbackIcon: widget.icon,
                            fallbackLabel: collection.title,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: OmniSpace.sm,
                      bottom: OmniSpace.sm,
                      child: IgnorePointer(
                        ignoring: !_hovered,
                        child: AnimatedOpacity(
                          duration: OmniMotion.fast,
                          opacity: _hovered ? 1.0 : 0.0,
                          child: AnimatedScale(
                            duration: OmniMotion.fast,
                            curve: OmniMotion.emphasized,
                            scale: _hovered ? 1.0 : 0.8,
                            child: Material(
                              color: scheme.primary,
                              shape: const CircleBorder(),
                              elevation: 4,
                              child: IconButton(
                                tooltip: context.tr('Слушать'),
                                onPressed: widget.onPlay,
                                icon: Icon(
                                  Icons.play_arrow_rounded,
                                  color: scheme.onPrimary,
                                ),
                                constraints: const BoxConstraints.tightFor(
                                  width: 40,
                                  height: 40,
                                ),
                                padding: EdgeInsets.zero,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Text(
            collection.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              height: 1.2,
              letterSpacing: -0.1,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            collection.subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              height: 1.25,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _TrackRow extends StatefulWidget {
  const _TrackRow({
    super.key,
    required this.index,
    required this.track,
    required this.coverUrl,
    required this.favorite,
    required this.highlighted,
    required this.onTap,
    required this.onToggleFavorite,
  });

  final int index;
  final rust.CanonicalTrack track;
  final String? coverUrl;
  final bool favorite;
  final bool highlighted;
  final VoidCallback onTap;
  final VoidCallback onToggleFavorite;

  @override
  State<_TrackRow> createState() => _TrackRowState();
}

class _TrackRowState extends State<_TrackRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final track = widget.track;
    final highlighted = widget.highlighted;
    final active = highlighted || _hovered;
    final radius = BorderRadius.circular(OmniRadii.lg);
    final background = highlighted
        ? scheme.primary.withValues(alpha: 0.14)
        : _hovered
        ? (isDark
              ? Colors.white.withValues(alpha: 0.055)
              : scheme.surfaceContainerHigh)
        : Colors.transparent;
    final subtitle = [
      if (track.artists.isNotEmpty)
        track.artists.join(', ')
      else
        context.tr('Неизвестный исполнитель'),
      if (track.album != null && track.album!.isNotEmpty) track.album!,
    ].join(' · ');
    final badges = <String>[
      if (track.codec != null) track.codec!.name.toUpperCase(),
      if (track.cue != null) 'CUE ${track.cue!.trackNumber}',
      if (track.bitrateKbps != null) '${track.bitrateKbps} kbps',
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: OmniMotion.fast,
          curve: OmniMotion.emphasized,
          decoration: BoxDecoration(
            color: background,
            borderRadius: radius,
            border: Border.all(
              color: active
                  ? scheme.primary.withValues(alpha: highlighted ? 0.42 : 0.22)
                  : Colors.transparent,
              width: active ? 1 : 0.6,
            ),
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: radius,
              onTap: widget.onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: OmniSpace.sm,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 28,
                      child: Center(
                        child: highlighted
                            ? Icon(
                                Icons.graphic_eq_rounded,
                                size: 18,
                                color: scheme.primary,
                              )
                            : Text(
                                '${widget.index + 1}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurfaceVariant.withValues(
                                    alpha: 0.8,
                                  ),
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: OmniSpace.xs),
                    OmniArtwork(
                      url: widget.coverUrl,
                      size: 50,
                      radius: OmniRadii.md + 2,
                      fallbackIcon: Icons.music_note_rounded,
                      fallbackLabel: track.title,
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
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.1,
                              color: highlighted
                                  ? scheme.primary
                                  : scheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          if (badges.isNotEmpty) ...[
                            const SizedBox(height: OmniSpace.xxs),
                            Wrap(
                              spacing: OmniSpace.xs,
                              runSpacing: OmniSpace.xxs,
                              children: [
                                for (var i = 0; i < badges.length; i++)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: i == 0
                                          ? scheme.primary.withValues(
                                              alpha: 0.14,
                                            )
                                          : scheme.onSurface.withValues(
                                              alpha: 0.06,
                                            ),
                                      borderRadius: BorderRadius.circular(
                                        OmniRadii.xs,
                                      ),
                                      border: Border.all(
                                        color: i == 0
                                            ? scheme.primary.withValues(
                                                alpha: 0.3,
                                              )
                                            : Colors.transparent,
                                      ),
                                    ),
                                    child: Text(
                                      badges[i],
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w600,
                                        color: i == 0
                                            ? scheme.primary
                                            : scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: OmniSpace.xs),
                    if (track.durationMs > BigInt.zero)
                      Padding(
                        padding: const EdgeInsets.only(right: OmniSpace.xxs),
                        child: Text(
                          formatDuration(
                            Duration(milliseconds: track.durationMs.toInt()),
                          ),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.9,
                            ),
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    IconButton(
                      key: ValueKey('library-favorite-${track.id}'),
                      tooltip: widget.favorite
                          ? context.tr('Убрать из избранного')
                          : context.tr('В избранное'),
                      onPressed: widget.onToggleFavorite,
                      icon: Icon(
                        widget.favorite
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        size: 20,
                        color: widget.favorite
                            ? OmniPalette.brandPink
                            : scheme.onSurfaceVariant.withValues(alpha: 0.8),
                      ),
                      constraints: const BoxConstraints.tightFor(
                        width: 36,
                        height: 36,
                      ),
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.compact,
                    ),
                    const SizedBox(width: OmniSpace.xxs),
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: scheme.primary.withValues(
                          alpha: active ? 0.24 : 0.10,
                        ),
                        border: Border.all(
                          color: scheme.primary.withValues(
                            alpha: active ? 0.45 : 0.16,
                          ),
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.play_arrow_rounded,
                        color: scheme.primary,
                        size: 20,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaylistRow extends StatelessWidget {
  const _PlaylistRow({super.key, required this.playlist, required this.onTap});

  final DbPlaylist playlist;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final fill = isDark
        ? const Color(0xFF0C111C).withValues(alpha: 0.7)
        : scheme.surfaceContainerLow.withValues(alpha: 0.7);
    final border = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : scheme.outlineVariant.withValues(alpha: 0.24);
    final description = (playlist.description ?? '').trim();
    final subtitle = [
      playlist.isSmart ? context.tr('Smart-плейлист') : context.tr('Плейлист'),
      if (description.isNotEmpty) description,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        color: fill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          side: BorderSide(color: border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: OmniSpace.md,
              vertical: OmniSpace.sm,
            ),
            child: Row(
              children: [
                OmniArtwork.placeholder(
                  context,
                  size: 52,
                  radius: OmniRadii.md,
                  icon: Icons.queue_music_rounded,
                ),
                const SizedBox(width: OmniSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        playlist.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CollectionSheet extends StatelessWidget {
  const _CollectionSheet({
    required this.collection,
    required this.scheme,
    required this.onPlay,
    required this.onPlayTrack,
  });

  final _Collection collection;
  final ColorScheme scheme;
  final void Function(List<rust.CanonicalTrack> tracks, {bool shuffle}) onPlay;
  final ValueChanged<int> onPlayTrack;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return FractionallySizedBox(
      heightFactor: 0.84,
      child: Material(
        color: isDark ? const Color(0xFF0B1018) : scheme.surfaceContainerLow,
        borderRadius: OmniRadii.sheet,
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            const SizedBox(height: OmniSpace.sm),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(OmniRadii.pill),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                OmniSpace.xl,
                OmniSpace.lg,
                OmniSpace.xl,
                OmniSpace.sm,
              ),
              child: Row(
                children: [
                  OmniArtwork(
                    url: collection.coverUrl,
                    size: 64,
                    radius: OmniRadii.lg,
                    fallbackIcon: Icons.album_rounded,
                  ),
                  const SizedBox(width: OmniSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          collection.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: OmniSpace.xxs),
                        Text(
                          collection.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: context.tr('Закрыть'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                OmniSpace.xl,
                OmniSpace.xs,
                OmniSpace.xl,
                OmniSpace.md,
              ),
              child: Row(
                children: [
                  FilledButton.icon(
                    key: const ValueKey('library-collection-play'),
                    onPressed: () => onPlay(collection.tracks),
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: Text(context.tr('Слушать все')),
                  ),
                  const SizedBox(width: OmniSpace.sm),
                  OutlinedButton.icon(
                    key: const ValueKey('library-collection-shuffle'),
                    onPressed: () => onPlay(collection.tracks, shuffle: true),
                    icon: const Icon(Icons.shuffle_rounded),
                    label: Text(context.tr('Перемешать')),
                  ),
                ],
              ),
            ),
            Divider(
              height: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.3),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(
                  OmniSpace.lg,
                  OmniSpace.sm,
                  OmniSpace.lg,
                  OmniSpace.xxl,
                ),
                itemCount: collection.tracks.length,
                itemBuilder: (context, index) {
                  final track = collection.tracks[index];
                  return MediaTile(
                    key: ValueKey(
                      'library-collection-track-${track.id}-$index',
                    ),
                    coverUrl: _trackCoverOrNull(track),
                    title: track.title,
                    subtitle: [
                      if (track.artists.isNotEmpty)
                        track.artists.join(', ')
                      else
                        context.tr('Неизвестный исполнитель'),
                      if (track.album != null && track.album!.isNotEmpty)
                        track.album!,
                    ].join(' · '),
                    badges: [
                      if (track.codec != null) track.codec!.name.toUpperCase(),
                      if (track.cue != null) 'CUE ${track.cue!.trackNumber}',
                    ],
                    trailingText: formatDuration(
                      Duration(milliseconds: track.durationMs.toInt()),
                    ),
                    onTap: () => onPlayTrack(index),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyFavoritesCard extends StatelessWidget {
  const _EmptyFavoritesCard({required this.filtered, required this.query});

  final bool filtered;
  final String query;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(OmniSpace.xl),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            OmniPalette.brandPink.withValues(alpha: 0.16),
            scheme.surfaceContainerLow,
            OmniPalette.brandViolet.withValues(alpha: 0.10),
          ],
        ),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: OmniPalette.heroGradient(OmniPalette.brandPink),
            ),
            child: const Icon(
              Icons.favorite_rounded,
              color: Colors.white,
              size: 24,
            ),
          ),
          const SizedBox(width: OmniSpace.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  filtered
                      ? context.trArgs('По запросу «{0}» в избранном пусто', [
                          query.trim(),
                        ])
                      : context.tr('В избранном пока пусто'),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: OmniSpace.xxs),
                Text(
                  filtered
                      ? context.tr(
                          'Измените запрос или откройте список всех треков.',
                        )
                      : context.tr(
                          'Нажмите на сердечко у трека — он появится здесь и всегда будет под рукой.',
                        ),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: scheme.onSurfaceVariant,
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

class _EmptyLibraryCard extends StatelessWidget {
  const _EmptyLibraryCard({required this.onPickFolder});

  final VoidCallback onPickFolder;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(OmniSpace.xl),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          OmniArtwork.placeholder(
            context,
            size: 64,
            radius: OmniRadii.lg,
            icon: Icons.library_music_rounded,
          ),
          const SizedBox(width: OmniSpace.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('В медиатеке пока пусто'),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: OmniSpace.xxs),
                Text(
                  context.tr(
                    'Нажмите «Добавить папку» и выберите локальный каталог. '
                    'Поддержаны FLAC, WAV, MP3, M4A, Opus/OGG и .cue-образы.',
                  ),
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: OmniSpace.md),
                FilledButton.tonalIcon(
                  key: const ValueKey('library-empty-pick-folder'),
                  onPressed: onPickFolder,
                  icon: const Icon(Icons.folder_open_rounded, size: 18),
                  label: Text(context.tr('Добавить папку')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyPlaylistsCard extends StatelessWidget {
  const _EmptyPlaylistsCard({
    required this.filtered,
    required this.query,
    required this.onOpen,
  });

  final bool filtered;
  final String query;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(OmniSpace.xl),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            filtered
                ? context.trArgs('По запросу «{0}» плейлистов нет', [
                    query.trim(),
                  ])
                : context.tr('Плейлистов пока нет'),
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: OmniSpace.xxs),
          Text(
            filtered
                ? context.tr('Измените запрос или откройте раздел плейлистов.')
                : context.tr(
                    'Создайте плейлист или сохраните текущую очередь на странице плейлистов.',
                  ),
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: OmniSpace.md),
          OutlinedButton.icon(
            key: const ValueKey('library-open-playlists'),
            onPressed: onOpen,
            icon: const Icon(Icons.queue_music_rounded, size: 18),
            label: Text(context.tr('Открыть плейлисты')),
          ),
        ],
      ),
    );
  }
}

class _NoResults extends StatelessWidget {
  const _NoResults({required this.query, this.emptyText});

  final String query;
  final String? emptyText;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = query.trim().isEmpty
        ? (emptyText ?? context.tr('Ничего не найдено'))
        : context.trArgs('По запросу «{0}» ничего нет', [query.trim()]);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: OmniSpace.lg),
      child: Row(
        children: [
          Icon(
            Icons.search_off_rounded,
            size: 18,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

class _LibraryBanner extends StatelessWidget {
  const _LibraryBanner({
    required this.text,
    required this.background,
    required this.foreground,
    required this.icon,
  });

  final String text;
  final Color background;
  final Color foreground;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(OmniRadii.lg),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: foreground),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12.5, color: foreground),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScanIssuesTile extends StatelessWidget {
  const _ScanIssuesTile({required this.issues});

  final List<rust.ScanIssue> issues;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: OmniSpace.sm),
        title: Text(
          context.trArgs('Предупреждения сканирования: {0}', [issues.length]),
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        children: [
          for (final issue in issues.take(20))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.warning_amber_rounded, size: 18),
              title: Text(issue.message, style: const TextStyle(fontSize: 12)),
              subtitle: Text(
                issue.path,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    );
  }
}
