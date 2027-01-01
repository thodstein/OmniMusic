import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_settings.dart';
import '../../core/artwork_palette.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../../widgets/cover_card.dart';
import '../../widgets/omni_artwork.dart';
import '../../widgets/section_shelf.dart';
import '../library/local_library_controller.dart';
import '../player/player_controller.dart';
import '../radio/radio_catalog.dart';
import '../settings/sources_controller.dart';
import '../wave/wave_controller.dart';
import 'home_charts_controller.dart';

/// Poster cards on the home shelves (Yandex Music / Spotify 2026 scale).
const double _shelfCardSize = 172;
const double _shelfHeight = 236;

class HomeWavePage extends ConsumerWidget {
  const HomeWavePage({super.key});

  static const _maxContentWidth = 1200.0;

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

  void _playLocal(WidgetRef ref, List<rust.CanonicalTrack> tracks, int index) {
    if (index < 0 || index >= tracks.length) return;
    ref.read(playerControllerProvider.notifier).playQueue([
      for (final t in tracks) PlayerQueueItem.fromLocalTrack(t),
    ], startIndex: index);
  }

  void _playRadio(WidgetRef ref, List<RadioStationEntry> stations, int index) {
    if (index < 0 || index >= stations.length) return;
    unawaited(
      ref.read(playerControllerProvider.notifier).playQueue([
        for (final station in stations)
          PlayerQueueItem.fromRadio(
            id: station.id,
            name: station.name,
            streamUrl: station.streamUrl,
            countryCode: station.countryCode,
            codec: station.codec,
            bitrateKbps: station.bitrateKbps,
          ),
      ], startIndex: index),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(localLibraryProvider);
    final player = ref.watch(playerControllerProvider);
    final wave = ref.watch(waveControllerProvider);
    final radio = ref.watch(radioCatalogProvider);
    final seed = ref.watch(artworkPaletteProvider) ?? OmniPalette.brandViolet;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final recent = library.tracks.take(14).toList();
    final now = DateTime.now();
    final selectTab = ref.read(tabIndexProvider.notifier).select;
    final wavePlan = wave.plan;
    final waveTracks = wavePlan == null
        ? const <rust.CanonicalTrack>[]
        : wavePlan.tracks;

    const horizontal = EdgeInsets.symmetric(horizontal: OmniSpace.xxl);

    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.7, -1.0),
                  radius: 1.15,
                  colors: [
                    OmniPalette.vivid(seed)
                        .withValues(alpha: isDark ? 0.26 : 0.14),
                    OmniPalette.shift(
                      seed,
                      40,
                    ).withValues(alpha: isDark ? 0.12 : 0.06),
                    Colors.transparent,
                  ],
                  stops: const [0.0, 0.45, 1.0],
                ),
              ),
            ),
          ),
        ),
        CustomScrollView(
          key: const PageStorageKey('home-scroll'),
          slivers: [
            SliverToBoxAdapter(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: _maxContentWidth),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          OmniSpace.xxl,
                          OmniSpace.xxl,
                          OmniSpace.xxl,
                          OmniSpace.md,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    context.tr(_greeting(now.hour)),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 30,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.6,
                                      height: 1.1,
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                  const SizedBox(height: OmniSpace.xs),
                                  Text(
                                    context.tr('Что послушаем?'),
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: OmniSpace.md),
                            _DateBadge(date: now),
                          ],
                        ),
                      ),
                      Padding(
                        padding: horizontal,
                        child: _WaveHero(
                          seed: seed,
                          wave: wave,
                          onStart: () => ref
                              .read(waveControllerProvider.notifier)
                              .startWave(),
                          onTune: () => context.push('/wave'),
                        ),
                      ),
                      if (wave.error != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            OmniSpace.xxl,
                            OmniSpace.sm,
                            OmniSpace.xxl,
                            0,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.error_outline_rounded,
                                size: 16,
                                color: scheme.error,
                              ),
                              const SizedBox(width: OmniSpace.xs),
                              Expanded(
                                child: Text(
                                  context.tr(wave.error!),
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
                      if (library.error != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            OmniSpace.xxl,
                            OmniSpace.md,
                            OmniSpace.xxl,
                            0,
                          ),
                          child: _LibraryErrorBanner(
                            text: context.tr(library.error!),
                            scheme: scheme,
                          ),
                        ),
                      if (library.scanning)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            OmniSpace.xxl,
                            OmniSpace.md,
                            OmniSpace.xxl,
                            0,
                          ),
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
                              const SizedBox(width: OmniSpace.sm),
                              Text(
                                context.tr('Сканирование медиатеки…'),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          OmniSpace.xxl,
                          OmniSpace.lg,
                          OmniSpace.xxl,
                          0,
                        ),
                        child: _QuickAccessPills(
                          scanning: library.scanning,
                          onScan: () => _pickAndScan(context, ref),
                          onSearch: () => selectTab(1),
                          onRadio: () => selectTab(3),
                        ),
                      ),
                      if (player.current != null)
                        OmniSectionHeader(
                          title: context.tr('Продолжить'),
                          actionLabel: context.tr('Открыть плеер'),
                          onAction: () => context.push('/player'),
                          padding: const EdgeInsets.fromLTRB(
                            OmniSpace.xxl,
                            OmniSpace.xl,
                            OmniSpace.xl,
                            OmniSpace.sm,
                          ),
                        ),
                      if (player.current != null)
                        Padding(
                          padding: horizontal,
                          child: _ContinueCard(
                            player: player,
                            controller: ref.read(
                              playerControllerProvider.notifier,
                            ),
                            isDark: isDark,
                            onOpen: () => context.push('/player'),
                          ),
                        ),
                      if (library.tracks.isEmpty && !library.scanning)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            OmniSpace.xxl,
                            OmniSpace.lg,
                            OmniSpace.xxl,
                            0,
                          ),
                          child: _OnboardingCard(
                            isDark: isDark,
                            onScan: () => _pickAndScan(context, ref),
                            onSearch: () => selectTab(1),
                            onRadio: () => selectTab(3),
                          ),
                        )
                      else if (library.scanning && recent.isEmpty)
                        OmniShelfSkeleton(
                          title: context.tr('Недавние треки'),
                          itemCount: 4,
                          cardSize: _shelfCardSize,
                        )
                      else if (recent.isNotEmpty)
                        OmniSectionShelf(
                          title: context.tr('Недавние треки'),
                          actionLabel: context.tr('Показать все'),
                          onAction: () => selectTab(2),
                          height: _shelfHeight,
                          itemCount: recent.length,
                          itemBuilder: (context, index) {
                            final track = recent[index];
                            final artists = track.artists.isEmpty
                                ? context.tr('Неизвестный исполнитель')
                                : track.artists.join(', ');
                            return CoverCard(
                              key: ValueKey('home-track-${track.id}'),
                              size: _shelfCardSize,
                              coverUrl: _trackCover(track),
                              title: track.title,
                              subtitle: artists,
                              fallbackIcon: Icons.music_note_rounded,
                              onTap: () => _playLocal(ref, recent, index),
                              onPlay: () => _playLocal(ref, recent, index),
                            );
                          },
                        ),
                      if (waveTracks.isNotEmpty)
                        OmniSectionShelf(
                          title: context.tr('Очередь волны'),
                          subtitle: context.trArgs('{0} треков в подборке', [
                            waveTracks.length,
                          ]),
                          actionLabel: context.tr('Настроить'),
                          onAction: () => context.push('/wave'),
                          height: _shelfHeight,
                          itemCount: waveTracks.length > 14
                              ? 14
                              : waveTracks.length,
                          itemBuilder: (context, index) {
                            final track = waveTracks[index];
                            final artists = track.artists.isEmpty
                                ? context.tr('Неизвестный исполнитель')
                                : track.artists.join(', ');
                            return CoverCard(
                              key: ValueKey('home-wave-track-${track.id}'),
                              size: _shelfCardSize,
                              coverUrl: _trackCover(track),
                              title: track.title,
                              subtitle: artists,
                              fallbackIcon: Icons.waves_rounded,
                              onTap: () => ref
                                  .read(waveControllerProvider.notifier)
                                  .playTracks(
                                    waveTracks.sublist(index),
                                    context: 'wave',
                                  ),
                              onPlay: () => ref
                                  .read(waveControllerProvider.notifier)
                                  .playTracks(
                                    waveTracks.sublist(index),
                                    context: 'wave',
                                  ),
                            );
                          },
                        ),
                      _DbTrackShelf(
                        title: context.tr('В этот день'),
                        subtitle: context.trArgs('{0} {1} · прошлые годы', [
                          now.day,
                          context.tr(_DateBadge._months[now.month - 1]),
                        ]),
                        keyPrefix: 'home-on-this-day-',
                        fallbackIcon: Icons.history_toggle_off_rounded,
                        context: 'on_this_day',
                        loader: (ref) async {
                          final db = ref.read(appDatabaseProvider);
                          final today = DateTime.now();
                          return db.onThisDayTracks(
                            month: today.month,
                            day: today.day,
                            currentYear: today.year,
                          );
                        },
                      ),
                      const _ChartsShelf(),
                      _DbTrackShelf(
                        title: context.tr('На репите'),
                        subtitle: context.tr(
                          'Самые частые треки за последние 7 дней',
                        ),
                        keyPrefix: 'home-replay-',
                        fallbackIcon: Icons.repeat_rounded,
                        context: 'replay',
                        loader: (ref) async {
                          final db = ref.read(appDatabaseProvider);
                          final since = DateTime.now()
                              .subtract(const Duration(days: 7))
                              .millisecondsSinceEpoch;
                          final top = await db.topTracksSince(since);
                          if (top.isEmpty) return const [];
                          final tracks = await db.tracksByIds([
                            for (final entry in top) entry.trackId,
                          ]);
                          final byId = {
                            for (final track in tracks) track.id: track,
                          };
                          return [
                            for (final entry in top)
                              if (byId[entry.trackId] != null)
                                byId[entry.trackId]!,
                          ];
                        },
                      ),
                      _DbTrackShelf(
                        title: context.tr('Забытые'),
                        subtitle: context.tr(
                          'Треки, которые не звучали больше 90 дней',
                        ),
                        keyPrefix: 'home-forgotten-',
                        fallbackIcon: Icons.hourglass_bottom_rounded,
                        context: 'forgotten',
                        loader: (ref) async {
                          final db = ref.read(appDatabaseProvider);
                          final since = DateTime.now()
                              .subtract(const Duration(days: 90))
                              .millisecondsSinceEpoch;
                          return db.forgottenTracks(playedSinceMs: since);
                        },
                      ),
                      const _FavoritesShelf(),
                      const _PlaylistsShelf(),
                      radio.when(
                        loading: () => OmniShelfSkeleton(
                          title: context.tr('Радио'),
                          itemCount: 4,
                          cardSize: _shelfCardSize,
                        ),
                        error: (error, stackTrace) => const SizedBox.shrink(),
                        data: (stations) {
                          if (stations.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          final top = stations.take(10).toList();
                          return OmniSectionShelf(
                            title: context.tr('Радио'),
                            subtitle: context.tr('Станции РФ и мира'),
                            actionLabel: context.tr('Показать все'),
                            onAction: () => selectTab(3),
                            height: _shelfHeight,
                            itemCount: top.length,
                            itemBuilder: (context, index) {
                              final station = top[index];
                              final subtitle = [
                                if (station.countryCode.isNotEmpty)
                                  station.countryCode,
                                if (station.tags.isNotEmpty) station.tags.first,
                              ].join(' · ');
                              return CoverCard(
                                key: ValueKey('home-radio-${station.id}'),
                                size: _shelfCardSize,
                                coverUrl: station.faviconUrl,
                                title: station.name,
                                subtitle: subtitle,
                                fallbackIcon: Icons.radio_rounded,
                                badge: station.isRussian ? 'RU' : 'EU',
                                onTap: () => _playRadio(ref, top, index),
                                onPlay: () => _playRadio(ref, top, index),
                              );
                            },
                          );
                        },
                      ),
                      const SizedBox(height: OmniSpace.xxxl),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  static String? _trackCover(rust.CanonicalTrack track) {
    final localCover = track.localCoverPath;
    if (track.coverUrl != null && track.coverUrl!.isNotEmpty) {
      return track.coverUrl;
    }
    if (localCover != null && localCover.isNotEmpty) {
      return Uri.file(localCover).toString();
    }
    return null;
  }
}

class _DateBadge extends StatelessWidget {
  const _DateBadge({required this.date});

  final DateTime date;

  static const _months = [
    'января',
    'февраля',
    'марта',
    'апреля',
    'мая',
    'июня',
    'июля',
    'августа',
    'сентября',
    'октября',
    'ноября',
    'декабря',
  ];

  static const _weekdays = ['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'вс'];

  String _label(BuildContext context) => context.trArgs('{0} {1}, {2}', [
    date.day,
    context.tr(_months[date.month - 1]),
    context.tr(_weekdays[date.weekday - 1]),
  ]);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: OmniSpace.md,
        vertical: OmniSpace.xs,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.calendar_today_rounded,
            size: 13,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: OmniSpace.xs),
          Text(
            _label(context),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact frosted action pills replacing the old boxed quick-action list.
class _QuickAccessPills extends StatelessWidget {
  const _QuickAccessPills({
    required this.scanning,
    required this.onScan,
    required this.onSearch,
    required this.onRadio,
  });

  final bool scanning;
  final VoidCallback onScan;
  final VoidCallback onSearch;
  final VoidCallback onRadio;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(
        children: [
          _GlassPill(
            key: const ValueKey('home-scan-button'),
            icon: Icons.folder_open_rounded,
            label: scanning
                ? context.tr('Сканирование…')
                : context.tr('Сканировать'),
            busy: scanning,
            onTap: scanning ? null : onScan,
          ),
          const SizedBox(width: OmniSpace.sm),
          _GlassPill(
            key: const ValueKey('home-search-button'),
            icon: Icons.search_rounded,
            label: context.tr('Найти музыку'),
            onTap: onSearch,
          ),
          const SizedBox(width: OmniSpace.sm),
          _GlassPill(
            key: const ValueKey('home-radio-button'),
            icon: Icons.radio_rounded,
            label: context.tr('Радио онлайн'),
            onTap: onRadio,
          ),
        ],
      ),
    );
  }
}

class _GlassPill extends StatefulWidget {
  const _GlassPill({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool busy;

  @override
  State<_GlassPill> createState() => _GlassPillState();
}

class _GlassPillState extends State<_GlassPill> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final border = _hover && widget.onTap != null
        ? scheme.primary.withValues(alpha: 0.55)
        : (isDark
              ? Colors.white.withValues(alpha: 0.10)
              : scheme.outlineVariant.withValues(alpha: 0.55));
    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedScale(
        scale: _hover && widget.onTap != null ? 1.03 : 1.0,
        duration: OmniMotion.fast,
        curve: OmniMotion.emphasized,
        child: OmniGlass(
          borderRadius: BorderRadius.circular(OmniRadii.pill),
          blurSigma: 14,
          tintOpacity: isDark ? 0.58 : 0.66,
          borderColor: border,
          shadows: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.26 : 0.06),
              blurRadius: 14,
              offset: const Offset(0, 4),
            ),
          ],
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: widget.onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: OmniSpace.lg,
                  vertical: 10,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.busy)
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: scheme.primary,
                        ),
                      )
                    else
                      Icon(widget.icon, size: 18, color: scheme.primary),
                    const SizedBox(width: OmniSpace.sm),
                    Text(
                      widget.label,
                      style: TextStyle(
                        fontSize: 13,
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
        ),
      ),
    );
  }
}

class _WaveHero extends StatelessWidget {
  const _WaveHero({
    required this.seed,
    required this.wave,
    required this.onStart,
    required this.onTune,
  });

  final Color seed;
  final WaveState wave;
  final VoidCallback onStart;
  final VoidCallback onTune;

  @override
  Widget build(BuildContext context) {
    final planCount = wave.plan?.tracks.length ?? 0;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: OmniPalette.heroGradient(seed),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        boxShadow: OmniShadows.floating(seed, dark: isDark),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -36,
            top: -46,
            child: IgnorePointer(
              child: Container(
                width: 170,
                height: 170,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: OmniPalette.shift(seed, 150).withValues(alpha: 0.32),
                ),
              ),
            ),
          ),
          Positioned(
            right: 8,
            top: 24,
            bottom: 68,
            width: 150,
            child: IgnorePointer(
              child: Align(
                alignment: Alignment.centerRight,
                child: _HomeWaveBars(
                  color: Colors.white.withValues(alpha: 0.78),
                  active: wave.busy,
                  height: 72,
                  width: 150,
                  bars: 17,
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
                    const SizedBox(width: OmniSpace.sm),
                    Expanded(
                      child: Text(
                        context.tr('Моя волна'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 27,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                          height: 1.1,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    if (planCount > 0) ...[
                      const SizedBox(width: OmniSpace.sm),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: OmniSpace.sm,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.20),
                          borderRadius: BorderRadius.circular(OmniRadii.pill),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.18),
                          ),
                        ),
                        child: Text(
                          context.trArgs('{0} треков', [planCount]),
                          maxLines: 1,
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: OmniSpace.xs),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Text(
                    context.tr(
                      'Персональный поток из вашей музыки и каталога — '
                      'подстроится под настроение и историю прослушиваний',
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      color: Colors.white.withValues(alpha: 0.84),
                    ),
                  ),
                ),
                const SizedBox(height: OmniSpace.md),
                Wrap(
                  spacing: OmniSpace.sm,
                  runSpacing: OmniSpace.sm,
                  crossAxisAlignment: WrapCrossAlignment.center,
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
                        padding: const EdgeInsets.symmetric(
                          horizontal: OmniSpace.xl,
                        ),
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
                          : const Icon(Icons.play_arrow_rounded, size: 22),
                      label: Text(
                        wave.busy
                            ? context.tr('Собираем волну…')
                            : context.tr('Слушать волну'),
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('home-tune-wave'),
                      onPressed: wave.busy ? null : onTune,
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
                        padding: const EdgeInsets.symmetric(
                          horizontal: OmniSpace.lg,
                        ),
                      ),
                      icon: const Icon(Icons.tune_rounded, size: 18),
                      label: Text(context.tr('Настроить')),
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

/// Animated hero equalizer: a finite entrance run that loops only while the wave is
/// being generated and settles to a static waveform otherwise. Honours reduced motion.
class _HomeWaveBars extends StatefulWidget {
  const _HomeWaveBars({
    required this.color,
    required this.active,
    this.height = 64,
    this.width,
    this.bars = 17,
  });

  final Color color;
  final bool active;
  final double height;
  final double? width;
  final int bars;

  @override
  State<_HomeWaveBars> createState() => _HomeWaveBarsState();
}

class _HomeWaveBarsState extends State<_HomeWaveBars>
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
  void didUpdateWidget(covariant _HomeWaveBars oldWidget) {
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
          painter: _HomeWaveBarsPainter(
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

class _HomeWaveBarsPainter extends CustomPainter {
  const _HomeWaveBarsPainter({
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
  bool shouldRepaint(covariant _HomeWaveBarsPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.bars != bars;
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
        borderRadius: BorderRadius.circular(OmniRadii.xl),
        side: BorderSide(color: borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(OmniSpace.md),
          child: Row(
            children: [
              OmniArtwork(
                url: current.coverUrl,
                size: 64,
                radius: OmniRadii.md,
                fallbackIcon: Icons.album_rounded,
              ),
              const SizedBox(width: OmniSpace.md),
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
                          ? context.tr('Неизвестный исполнитель')
                          : current.artists.join(', '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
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
              const SizedBox(width: OmniSpace.sm),
              IconButton.filled(
                key: const ValueKey('home-continue-toggle'),
                tooltip: audio.playing
                    ? context.tr('Пауза')
                    : context.tr('Играть'),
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
      padding: const EdgeInsets.all(OmniSpace.xl),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr('Начните слушать'),
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: OmniSpace.xxs),
          Text(
            context.tr(
              'Добавьте свою музыку или откройте онлайн-каталог — всё в одном приложении',
            ),
            style: TextStyle(
              fontSize: 12.5,
              height: 1.35,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: OmniSpace.lg),
          Wrap(
            spacing: OmniSpace.md,
            runSpacing: OmniSpace.md,
            children: [
              _OnboardTile(
                key: const ValueKey('home-empty-scan'),
                icon: Icons.folder_open_rounded,
                title: context.tr('Своя музыка'),
                subtitle: 'FLAC/MP3/CUE',
                isDark: isDark,
                onTap: onScan,
              ),
              _OnboardTile(
                key: const ValueKey('home-empty-search'),
                icon: Icons.search_rounded,
                title: context.tr('Онлайн-поиск'),
                subtitle: 'Deezer · iTunes · YTM',
                isDark: isDark,
                onTap: onSearch,
              ),
              _OnboardTile(
                key: const ValueKey('home-empty-radio'),
                icon: Icons.radio_rounded,
                title: context.tr('Радио'),
                subtitle: context.tr('РФ и мир'),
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
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          side: BorderSide(color: borderColor),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(OmniSpace.md),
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
                const SizedBox(width: OmniSpace.sm),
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
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(OmniRadii.lg),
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
          const SizedBox(width: OmniSpace.sm),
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

/// DB-backed horizontal shelf (On This Day / На репите / Забытые); hidden while empty.
class _DbTrackShelf extends ConsumerStatefulWidget {
  const _DbTrackShelf({
    required this.title,
    required this.subtitle,
    required this.keyPrefix,
    required this.fallbackIcon,
    required this.context,
    required this.loader,
  });

  final String title;
  final String subtitle;
  final String keyPrefix;
  final IconData fallbackIcon;
  final String context;
  final Future<List<rust.CanonicalTrack>> Function(WidgetRef ref) loader;

  @override
  ConsumerState<_DbTrackShelf> createState() => _DbTrackShelfState();
}

class _DbTrackShelfState extends ConsumerState<_DbTrackShelf> {
  late Future<List<rust.CanonicalTrack>> _tracks;

  @override
  void initState() {
    super.initState();
    _tracks = widget.loader(ref);
  }

  void _play(List<rust.CanonicalTrack> tracks, int index) {
    if (index < 0 || index >= tracks.length) return;
    ref.read(playerControllerProvider.notifier).playQueue([
      for (final t in tracks)
        PlayerQueueItem.fromCatalogTrack(t, context: widget.context),
    ], startIndex: index);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<rust.CanonicalTrack>>(
      future: _tracks,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const SizedBox.shrink();
        if (!snapshot.hasData) return const SizedBox.shrink();
        final tracks = snapshot.data!;
        if (tracks.isEmpty) return const SizedBox.shrink();
        return OmniSectionShelf(
          title: widget.title,
          subtitle: widget.subtitle,
          height: _shelfHeight,
          itemCount: tracks.length,
          itemBuilder: (context, index) {
            final track = tracks[index];
            final artists = track.artists.isEmpty
                ? context.tr('Неизвестный исполнитель')
                : track.artists.join(', ');
            return CoverCard(
              key: ValueKey('${widget.keyPrefix}${track.id}'),
              size: _shelfCardSize,
              coverUrl: HomeWavePage._trackCover(track),
              title: track.title,
              subtitle: artists,
              fallbackIcon: widget.fallbackIcon,
              onTap: () => _play(tracks, index),
              onPlay: () => _play(tracks, index),
            );
          },
        );
      },
    );
  }
}

/// Charts shelf (Deezer chart or Apple Music RSS chart) with a provider switch and an
/// Apple Music country picker. Loading, empty and error states are rendered inline so
/// the home screen keeps working even when the charts request fails.
class _ChartsShelf extends ConsumerStatefulWidget {
  const _ChartsShelf();

  @override
  ConsumerState<_ChartsShelf> createState() => _ChartsShelfState();
}

class _ChartsShelfState extends ConsumerState<_ChartsShelf> {
  String? _sourceSignature;
  String? _chartSelection;

  @override
  void initState() {
    super.initState();
    _sourceSignature = _signature(ref.read(sourcesControllerProvider));
    _chartSelection = _selection(ref.read(appSettingsProvider));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _load();
    });
  }

  static String _signature(SourcesState state) => [
    state.deezerLoggedIn,
    state.qobuzConfigured,
    state.monochromeConfigured,
    state.monochromeSessionConfigured,
    state.jiosaavnEnabled,
    state.relaysCount,
    state.previewEnabled,
    state.soundcloudEnabled,
    state.bandcampEnabled,
    state.cascadeOrder.join(','),
  ].join('|');

  static String _selection(AppSettingsState settings) =>
      '${settings.chartProvider}|${settings.chartCountry}';

  void _load() {
    ref.read(homeChartsControllerProvider.notifier).load();
  }

  void _reloadIfSourcesChanged(SourcesState state) {
    final nextSignature = _signature(state);
    if (nextSignature == _sourceSignature) return;
    _sourceSignature = nextSignature;
    if (!mounted) return;
    _load();
  }

  void _reloadIfSelectionChanged(AppSettingsState settings) {
    final nextSelection = _selection(settings);
    if (nextSelection == _chartSelection) return;
    _chartSelection = nextSelection;
    if (!mounted) return;
    _load();
  }

  void _play(List<rust.CanonicalTrack> tracks, int index) {
    if (index < 0 || index >= tracks.length) return;
    ref.read(playerControllerProvider.notifier).playQueue([
      for (final t in tracks)
        PlayerQueueItem.fromCatalogTrack(t, context: 'charts'),
    ], startIndex: index);
  }

  Widget _messageBox({
    required Key key,
    required IconData icon,
    required String text,
    required Color color,
    required Color background,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        OmniSpace.xxl,
        OmniSpace.md,
        OmniSpace.xxl,
        0,
      ),
      child: Container(
        key: key,
        padding: const EdgeInsets.symmetric(
          horizontal: OmniSpace.md,
          vertical: OmniSpace.sm,
        ),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: OmniSpace.sm),
            Expanded(
              child: Text(
                text,
                style: TextStyle(fontSize: 12.5, height: 1.35, color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<SourcesState>(sourcesControllerProvider, (previous, next) {
      _reloadIfSourcesChanged(next);
    });
    ref.listen<AppSettingsState>(appSettingsProvider, (previous, next) {
      _reloadIfSelectionChanged(next);
    });
    final charts = ref.watch(homeChartsControllerProvider);
    final settings = ref.watch(appSettingsProvider);
    final scheme = Theme.of(context).colorScheme;
    final isApple = settings.chartProvider == 'apple';
    final title = isApple
        ? context.tr('Чарты Apple Music')
        : context.tr('Чарты Deezer');
    final tracks = charts.tracks;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            OmniSpace.xxl,
            OmniSpace.xl,
            OmniSpace.xxl,
            0,
          ),
          child: _ChartsControls(
            provider: settings.chartProvider,
            country: settings.chartCountry,
            onProvider: (provider) => ref
                .read(appSettingsProvider.notifier)
                .setChartProvider(provider),
            onCountry: (country) =>
                ref.read(appSettingsProvider.notifier).setChartCountry(country),
          ),
        ),
        if (charts.loading)
          OmniShelfSkeleton(
            title: title,
            itemCount: 4,
            cardSize: _shelfCardSize,
          )
        else if (charts.error != null)
          _messageBox(
            key: const ValueKey('home-charts-error'),
            icon: Icons.error_outline_rounded,
            text: context.tr(charts.error!),
            color: scheme.error,
            background: scheme.error.withValues(alpha: 0.10),
          )
        else if (tracks.isEmpty)
          _messageBox(
            key: const ValueKey('home-charts-empty'),
            icon: Icons.trending_up_rounded,
            text: context.trArgs(
              '{0}: треков пока нет. Выберите другой провайдер или страну.',
              [title],
            ),
            color: scheme.onSurfaceVariant,
            background: scheme.surfaceContainerLow,
          )
        else
          OmniSectionShelf(
            key: const ValueKey('home-charts-shelf'),
            title: title,
            subtitle: context.trArgs('{0} треков', [tracks.length]),
            height: _shelfHeight,
            itemCount: tracks.length,
            itemBuilder: (context, index) {
              final track = tracks[index];
              final artists = track.artists.isEmpty
                  ? context.tr('Неизвестный исполнитель')
                  : track.artists.join(', ');
              return CoverCard(
                key: ValueKey('home-charts-tile-$index'),
                size: _shelfCardSize,
                coverUrl: HomeWavePage._trackCover(track),
                title: track.title,
                subtitle: artists,
                fallbackIcon: Icons.trending_up_rounded,
                onTap: () => _play(tracks, index),
                onPlay: () => _play(tracks, index),
              );
            },
          ),
      ],
    );
  }
}

/// Provider chips («Deezer» / «Apple Music») and the Apple Music country dropdown.
class _ChartsControls extends StatelessWidget {
  const _ChartsControls({
    required this.provider,
    required this.country,
    required this.onProvider,
    required this.onCountry,
  });

  final String provider;
  final String country;
  final ValueChanged<String> onProvider;
  final ValueChanged<String> onCountry;

  /// ISO-3166 storefronts offered for Apple Music RSS charts (`''` = default US).
  static const countries = <(String, String)>[
    ('', 'По умолчанию (US)'),
    ('US', 'США'),
    ('RU', 'Россия'),
    ('GB', 'Великобритания'),
    ('DE', 'Германия'),
    ('FR', 'Франция'),
    ('IT', 'Италия'),
    ('ES', 'Испания'),
    ('JP', 'Япония'),
    ('BR', 'Бразилия'),
    ('KZ', 'Казахстан'),
    ('UA', 'Украина'),
    ('CA', 'Канада'),
    ('AU', 'Австралия'),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isApple = provider == 'apple';
    final known = countries.any((entry) => entry.$1 == country);
    final value = known ? country : '';
    // The home page can be rendered without a Scaffold (embedded shells), so the chips
    // and the dropdown need their own transparent Material ancestor.
    return Material(
      type: MaterialType.transparency,
      child: Wrap(
        spacing: OmniSpace.sm,
        runSpacing: OmniSpace.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ChoiceChip(
            key: const ValueKey('home-charts-provider-deezer'),
            label: const Text('Deezer'),
            selected: !isApple,
            onSelected: (_) => onProvider('deezer'),
          ),
          ChoiceChip(
            key: const ValueKey('home-charts-provider-apple'),
            label: const Text('Apple Music'),
            selected: isApple,
            onSelected: (_) => onProvider('apple'),
          ),
          if (isApple)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(OmniRadii.pill),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: const ValueKey('home-charts-country'),
                  value: value,
                  isDense: true,
                  borderRadius: BorderRadius.circular(OmniRadii.lg),
                  dropdownColor: scheme.surfaceContainerHigh,
                  style: TextStyle(fontSize: 12.5, color: scheme.onSurface),
                  items: [
                    for (final entry in countries)
                      DropdownMenuItem<String>(
                        value: entry.$1,
                        child: Text(
                          context.tr(entry.$2),
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                  ],
                  onChanged: (next) => onCountry(next ?? ''),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Real favourites shelf backed by the `favorites` table; hidden while empty.
class _FavoritesShelf extends ConsumerStatefulWidget {
  const _FavoritesShelf();

  @override
  ConsumerState<_FavoritesShelf> createState() => _FavoritesShelfState();
}

class _FavoritesShelfState extends ConsumerState<_FavoritesShelf> {
  late Future<List<rust.CanonicalTrack>> _favorites;

  @override
  void initState() {
    super.initState();
    _favorites = _load();
  }

  Future<List<rust.CanonicalTrack>> _load() async {
    final db = ref.read(appDatabaseProvider);
    final ids = await db.favoriteTrackIds();
    if (ids.isEmpty) return const [];
    return db.tracksByIds(ids);
  }

  void _play(List<rust.CanonicalTrack> tracks, int index) {
    if (index < 0 || index >= tracks.length) return;
    ref.read(playerControllerProvider.notifier).playQueue([
      for (final t in tracks)
        PlayerQueueItem.fromCatalogTrack(t, context: 'favorites'),
    ], startIndex: index);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<rust.CanonicalTrack>>(
      future: _favorites,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const SizedBox.shrink();
        if (!snapshot.hasData) {
          return OmniShelfSkeleton(
            title: context.tr('Избранное'),
            itemCount: 4,
            cardSize: _shelfCardSize,
          );
        }
        final tracks = snapshot.data!;
        if (tracks.isEmpty) return const SizedBox.shrink();
        return OmniSectionShelf(
          title: context.tr('Избранное'),
          subtitle: context.trArgs('{0} треков', [tracks.length]),
          actionLabel: context.tr('Показать все'),
          onAction: () => ref.read(tabIndexProvider.notifier).select(2),
          height: _shelfHeight,
          itemCount: tracks.length,
          itemBuilder: (context, index) {
            final track = tracks[index];
            final artists = track.artists.isEmpty
                ? context.tr('Неизвестный исполнитель')
                : track.artists.join(', ');
            return CoverCard(
              key: ValueKey('home-favorite-${track.id}'),
              size: _shelfCardSize,
              coverUrl: HomeWavePage._trackCover(track),
              title: track.title,
              subtitle: artists,
              fallbackIcon: Icons.favorite_rounded,
              onTap: () => _play(tracks, index),
              onPlay: () => _play(tracks, index),
            );
          },
        );
      },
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
        if (snapshot.hasError) {
          return const SizedBox.shrink();
        }
        if (!snapshot.hasData) {
          return OmniShelfSkeleton(
            title: context.tr('Плейлисты'),
            itemCount: 4,
            cardSize: _shelfCardSize,
          );
        }
        final items = snapshot.data!;
        if (items.isEmpty) {
          return const SizedBox.shrink();
        }
        return OmniSectionShelf(
          title: context.tr('Плейлисты'),
          actionLabel: context.tr('Показать все'),
          onAction: () => context.push('/playlists'),
          height: _shelfHeight,
          itemCount: items.length,
          itemBuilder: (context, index) {
            final playlist = items[index];
            return CoverCard(
              key: ValueKey('home-playlist-${playlist.id}'),
              size: _shelfCardSize,
              title: playlist.name,
              subtitle: playlist.isSmart
                  ? context.tr('Smart-плейлист')
                  : context.tr('Плейлист'),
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
