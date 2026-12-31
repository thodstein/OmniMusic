import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../../widgets/cover_card.dart';
import '../../widgets/omni_artwork.dart';
import '../library/local_library_controller.dart';
import '../player/player_controller.dart';
import '../radio/radio_catalog.dart';
import '../wave/wave_controller.dart';

class HomeWavePage extends ConsumerWidget {
  const HomeWavePage({super.key});

  Future<void> _pickAndScan(BuildContext context, WidgetRef ref) async {
    final picker = ref.read(directoryPickerProvider);
    final path = await picker();
    if (path == null || path.isEmpty) return;
    await ref.read(localLibraryProvider.notifier).scanFolder(path);
  }

  String _greeting(int hour) {
    if (hour >= 5 && hour < 12) return 'Доброе утро';
    if (hour >= 12 && hour < 18) return 'Добрый день';
    if (hour >= 18 && hour < 23) return 'Добрый вечер';
    return 'Доброй ночи';
  }

  void _playLocal(WidgetRef ref, rust.CanonicalTrack track) {
    ref
        .read(playerControllerProvider.notifier)
        .playItem(PlayerQueueItem.fromLocalTrack(track));
  }

  void _playRadio(WidgetRef ref, RadioStationEntry station) {
    final item = PlayerQueueItem.fromRadio(
      id: station.id,
      name: station.name,
      streamUrl: station.streamUrl,
      countryCode: station.countryCode,
      codec: station.codec,
      bitrateKbps: station.bitrateKbps,
    );
    ref.read(playerControllerProvider.notifier).playItem(item);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(localLibraryProvider);
    final player = ref.watch(playerControllerProvider);
    final wave = ref.watch(waveControllerProvider);
    final radio = ref.watch(radioCatalogProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final recent = library.tracks.take(12).toList();
    final now = DateTime.now();
    final selectTab = ref.read(tabIndexProvider.notifier).select;

    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.7, -1.0),
                  radius: 1.1,
                  colors: [
                    scheme.primary.withValues(alpha: 0.16),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),
        CustomScrollView(
          key: const PageStorageKey('home-scroll'),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(24, 24, 20, 8),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _greeting(now.hour),
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.5,
                        height: 1.15,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Что послушаем?',
                      style: TextStyle(
                        fontSize: 13.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonalIcon(
                          key: const ValueKey('home-scan-button'),
                          onPressed: library.scanning
                              ? null
                              : () => _pickAndScan(context, ref),
                          style: FilledButton.styleFrom(
                            shape: const StadiumBorder(),
                          ),
                          icon: library.scanning
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.folder_open_rounded, size: 18),
                          label: Text(
                            library.scanning
                                ? 'Сканирование…'
                                : 'Сканировать папку',
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('home-search-button'),
                          onPressed: () => selectTab(1),
                          style: OutlinedButton.styleFrom(
                            shape: const StadiumBorder(),
                          ),
                          icon: const Icon(Icons.search_rounded, size: 18),
                          label: const Text('Найти музыку'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
              sliver: SliverToBoxAdapter(
                child: _WaveHero(
                  wave: wave,
                  onStart: () =>
                      ref.read(waveControllerProvider.notifier).startWave(),
                  onTune: () => context.push('/wave'),
                ),
              ),
            ),
            if (wave.error != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: scheme.error,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          wave.error!,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.3,
                            color: scheme.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (library.error != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                sliver: SliverToBoxAdapter(
                  child: _LibraryErrorBanner(
                    text: library.error!,
                    scheme: scheme,
                  ),
                ),
              ),
            if (library.scanning)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: scheme.primary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Сканирование медиатеки…',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (player.current != null) ...[
              SliverToBoxAdapter(
                child: ShelfHeader(
                  title: 'Продолжить',
                  actionLabel: 'Открыть плеер',
                  onAction: () => context.push('/player'),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                sliver: SliverToBoxAdapter(
                  child: _ContinueCard(
                    player: player,
                    controller: ref.read(playerControllerProvider.notifier),
                    isDark: isDark,
                    onOpen: () => context.push('/player'),
                  ),
                ),
              ),
            ],
            if (library.tracks.isEmpty && !library.scanning)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                sliver: SliverToBoxAdapter(
                  child: _OnboardingCard(
                    isDark: isDark,
                    onScan: () => _pickAndScan(context, ref),
                    onSearch: () => selectTab(1),
                    onRadio: () => selectTab(3),
                  ),
                ),
              )
            else if (recent.isNotEmpty)
              _Shelf(
                title: 'Недавние треки',
                actionLabel: 'Все',
                onAction: () => selectTab(2),
                height: 214,
                itemCount: recent.length,
                itemBuilder: (context, index) {
                  final track = recent[index];
                  final artists = track.artists.isEmpty
                      ? 'Неизвестный исполнитель'
                      : track.artists.join(', ');
                  return CoverCard(
                    key: ValueKey('home-track-${track.id}'),
                    size: 150,
                    coverUrl: track.coverUrl,
                    title: track.title,
                    subtitle: artists,
                    fallbackIcon: Icons.music_note_rounded,
                    onTap: () => _playLocal(ref, track),
                    onPlay: () => _playLocal(ref, track),
                  );
                },
              ),
            const _PlaylistsShelf(),
            radio.maybeWhen(
              data: (stations) {
                if (stations.isEmpty) {
                  return const SliverToBoxAdapter(child: SizedBox.shrink());
                }
                final top = stations.take(10).toList();
                return _Shelf(
                  title: 'Радио',
                  actionLabel: 'Все',
                  onAction: () => selectTab(3),
                  height: 214,
                  itemCount: top.length,
                  itemBuilder: (context, index) {
                    final station = top[index];
                    final subtitle = [
                      if (station.countryCode.isNotEmpty) station.countryCode,
                      if (station.tags.isNotEmpty) station.tags.first,
                    ].join(' · ');
                    return CoverCard(
                      key: ValueKey('home-radio-${station.id}'),
                      size: 140,
                      coverUrl: station.faviconUrl,
                      title: station.name,
                      subtitle: subtitle,
                      fallbackIcon: Icons.radio_rounded,
                      badge: station.isRussian ? 'RU' : 'EU',
                      onTap: () => _playRadio(ref, station),
                      onPlay: () => _playRadio(ref, station),
                    );
                  },
                );
              },
              orElse: () => const SliverToBoxAdapter(child: SizedBox.shrink()),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      ],
    );
  }
}

class _WaveHero extends StatelessWidget {
  const _WaveHero({
    required this.wave,
    required this.onStart,
    required this.onTune,
  });

  final WaveState wave;
  final VoidCallback onStart;
  final VoidCallback onTune;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 170,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primary.withValues(alpha: 0.72),
            const Color(0xFF1D2B4D),
            scheme.secondary.withValues(alpha: 0.40),
          ],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -26,
            top: -34,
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
            right: 10,
            bottom: -12,
            child: IgnorePointer(
              child: Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.04),
                ),
              ),
            ),
          ),
          Positioned(
            right: 14,
            top: 28,
            child: IgnorePointer(
              child: Icon(
                Icons.waves_rounded,
                size: 110,
                color: Colors.white.withValues(alpha: 0.12),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                      child: const Icon(
                        Icons.waves_rounded,
                        size: 20,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 10),
                    const Text(
                      'Моя волна',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Персональный поток из вашей музыки и каталога',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.3,
                    color: Colors.white.withValues(alpha: 0.75),
                  ),
                ),
                const Spacer(),
                Row(
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('home-open-wave'),
                      onPressed: wave.busy ? null : onStart,
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: const Color(0xFF14141F),
                        disabledBackgroundColor: Colors.white.withValues(
                          alpha: 0.72,
                        ),
                        disabledForegroundColor: const Color(0xFF14141F),
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                      ),
                      icon: wave.busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Color(0xFF14141F),
                              ),
                            )
                          : const Icon(Icons.play_arrow_rounded, size: 20),
                      label: Text(
                        wave.busy ? 'Собираем волну…' : 'Слушать волну',
                      ),
                    ),
                    const SizedBox(width: 6),
                    TextButton(
                      onPressed: onTune,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white.withValues(alpha: 0.72),
                      ),
                      child: const Text('Настроить'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (wave.busy)
            const Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: LinearProgressIndicator(
                minHeight: 2,
                color: Colors.white,
                backgroundColor: Colors.transparent,
              ),
            ),
        ],
      ),
    );
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.player,
    required this.controller,
    required this.isDark,
    required this.onOpen,
  });

  final PlayerState player;
  final PlayerController controller;
  final bool isDark;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final current = player.current;
    if (current == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final audio = player.audio;
    final durationMs = audio.duration.inMilliseconds;
    final progress = durationMs > 0
        ? (audio.position.inMilliseconds / durationMs).clamp(0.0, 1.0)
        : 0.0;
    final cardColor = isDark
        ? const Color(0xFF0C111C)
        : scheme.surfaceContainerLow;
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : scheme.outlineVariant.withValues(alpha: 0.35);
    return Material(
      color: cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              OmniArtwork(
                url: current.coverUrl,
                size: 64,
                radius: 14,
                fallbackIcon: Icons.album_rounded,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      current.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      current.artists.isEmpty
                          ? 'Неизвестный исполнитель'
                          : current.artists.join(', '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        minHeight: 3,
                        value: progress,
                        backgroundColor: scheme.onSurface.withValues(
                          alpha: 0.10,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                key: const ValueKey('home-continue-toggle'),
                tooltip: audio.playing ? 'Пауза' : 'Играть',
                onPressed: controller.togglePlayPause,
                icon: Icon(
                  audio.playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OnboardingCard extends StatelessWidget {
  const _OnboardingCard({
    required this.isDark,
    required this.onScan,
    required this.onSearch,
    required this.onRadio,
  });

  final bool isDark;
  final VoidCallback onScan;
  final VoidCallback onSearch;
  final VoidCallback onRadio;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final cardColor = isDark
        ? const Color(0xFF0A0E16)
        : scheme.surfaceContainerLow;
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : scheme.outlineVariant.withValues(alpha: 0.35);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Начните слушать',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Добавьте свою музыку или откройте онлайн-каталог — всё в одном приложении',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.35,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _OnboardTile(
                key: const ValueKey('home-empty-scan'),
                icon: Icons.folder_open_rounded,
                title: 'Своя музыка',
                subtitle: 'FLAC/MP3/CUE',
                isDark: isDark,
                onTap: onScan,
              ),
              _OnboardTile(
                key: const ValueKey('home-empty-search'),
                icon: Icons.search_rounded,
                title: 'Онлайн-поиск',
                subtitle: 'Deezer · iTunes · YTM',
                isDark: isDark,
                onTap: onSearch,
              ),
              _OnboardTile(
                key: const ValueKey('home-empty-radio'),
                icon: Icons.radio_rounded,
                title: 'Радио',
                subtitle: 'РФ и мир',
                isDark: isDark,
                onTap: onRadio,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _OnboardTile extends StatelessWidget {
  const _OnboardTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.isDark,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool isDark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tileColor = isDark
        ? const Color(0xFF0E1522)
        : scheme.surfaceContainerHigh;
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : scheme.outlineVariant.withValues(alpha: 0.35);
    return SizedBox(
      width: 200,
      child: Material(
        color: tileColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: borderColor),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.primary.withValues(alpha: 0.18),
                  ),
                  child: Icon(icon, size: 20, color: scheme.primary),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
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
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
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

class _LibraryErrorBanner extends StatelessWidget {
  const _LibraryErrorBanner({required this.text, required this.scheme});

  final String text;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: scheme.error.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.error_outline_rounded,
            size: 18,
            color: scheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: scheme.onErrorContainer,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Shelf extends StatelessWidget {
  const _Shelf({
    required this.title,
    required this.actionLabel,
    required this.onAction,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
  });

  final String title;
  final String actionLabel;
  final VoidCallback onAction;
  final double height;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShelfHeader(
            title: title,
            actionLabel: actionLabel,
            onAction: onAction,
          ),
          SizedBox(
            height: height,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: itemCount,
              itemBuilder: (context, index) => Padding(
                padding: EdgeInsets.only(
                  right: index == itemCount - 1 ? 0 : 14,
                ),
                child: itemBuilder(context, index),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PlaylistsShelf extends ConsumerStatefulWidget {
  const _PlaylistsShelf();

  @override
  ConsumerState<_PlaylistsShelf> createState() => _PlaylistsShelfState();
}

class _PlaylistsShelfState extends ConsumerState<_PlaylistsShelf> {
  late Future<List<DbPlaylist>> _playlists;

  @override
  void initState() {
    super.initState();
    _playlists = ref.read(appDatabaseProvider).playlists();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<DbPlaylist>>(
      future: _playlists,
      builder: (context, snapshot) {
        final items = snapshot.data;
        if (items == null || items.isEmpty) {
          return const SliverToBoxAdapter(child: SizedBox.shrink());
        }
        return _Shelf(
          title: 'Плейлисты',
          actionLabel: 'Все',
          onAction: () => context.push('/playlists'),
          height: 214,
          itemCount: items.length,
          itemBuilder: (context, index) {
            final playlist = items[index];
            return CoverCard(
              key: ValueKey('home-playlist-${playlist.id}'),
              size: 150,
              title: playlist.name,
              subtitle: playlist.isSmart ? 'Smart-плейлист' : 'Плейлист',
              fallbackIcon: Icons.queue_music_rounded,
              showPlayBadge: false,
              onTap: () => context.push('/playlists'),
            );
          },
        );
      },
    );
  }
}
