import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../player/player_controller.dart';
import 'radio_catalog.dart';
import 'station_sheet.dart';

String _pluralStations(BuildContext context, int count) {
  final mod10 = count % 10;
  final mod100 = count % 100;
  if (mod10 == 1 && mod100 != 11) {
    return context.trArgs('{0} станция', [count]);
  }
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
    return context.trArgs('{0} станции', [count]);
  }
  return context.trArgs('{0} станций', [count]);
}

class RadioPage extends ConsumerStatefulWidget {
  const RadioPage({super.key});

  @override
  ConsumerState<RadioPage> createState() => _RadioPageState();
}

class _RadioPageState extends ConsumerState<RadioPage> {
  final TextEditingController _queryController = TextEditingController();
  RadioFilter _filter = RadioFilter.all;
  String _query = '';
  String? _genre;

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  List<RadioStationEntry> _applyFilters(
    List<RadioStationEntry> stations,
    List<RadioStationEntry> filtered,
  ) {
    var result = filtered;
    final genre = _genre;
    if (genre != null) {
      final needle = genre.toLowerCase();
      result = result
          .where(
            (station) =>
                station.tags.any((tag) => tag.trim().toLowerCase() == needle),
          )
          .toList();
    }
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return result;
    return result.where((station) {
      return station.name.toLowerCase().contains(query) ||
          station.countryCode.toLowerCase().contains(query) ||
          station.codec.toLowerCase().contains(query) ||
          station.tags.any((tag) => tag.toLowerCase().contains(query));
    }).toList();
  }

  List<String> _topTags(List<RadioStationEntry> stations) {
    final counts = <String, int>{};
    for (final station in stations) {
      for (final raw in station.tags) {
        final tag = raw.trim();
        if (tag.isEmpty) continue;
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    final entries = counts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        if (byCount != 0) return byCount;
        return a.key.toLowerCase().compareTo(b.key.toLowerCase());
      });
    return entries.take(10).map((entry) => entry.key).toList();
  }

  PlayerQueueItem _queueItemFor(RadioStationEntry station) {
    return PlayerQueueItem.fromRadio(
      id: station.id,
      name: station.name,
      streamUrl: station.streamUrl,
      countryCode: station.countryCode,
      codec: station.codec,
      bitrateKbps: station.bitrateKbps,
    );
  }

  /// Starts playback of [station] inside the visible station list so next/previous
  /// switch between the stations the user currently sees.
  Future<void> _play(
    RadioStationEntry station, {
    List<RadioStationEntry> queue = const [],
  }) async {
    final items = [for (final entry in queue) _queueItemFor(entry)];
    var startIndex = queue.indexWhere((entry) => entry.id == station.id);
    if (startIndex < 0) {
      items.insert(0, _queueItemFor(station));
      startIndex = 0;
    }
    try {
      await ref
          .read(playerControllerProvider.notifier)
          .playQueue(items, startIndex: startIndex);
      final playbackError = ref.read(playerControllerProvider).error;
      if (playbackError != null && playbackError.trim().isNotEmpty) {
        throw StateError(playbackError);
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            context.trArgs('Не удалось включить радио: {0}', [error]),
          ),
        ),
      );
    }
  }

  Future<void> _openStationSheet(
    RadioStationEntry station,
    List<RadioStationEntry> catalog,
    List<RadioStationEntry> queue,
  ) {
    return showRadioStationSheet(
      context: context,
      station: station,
      catalog: catalog,
      onPlay: (next) => _play(next, queue: queue),
    );
  }

  void _resetFilters() {
    _queryController.clear();
    setState(() {
      _query = '';
      _filter = RadioFilter.all;
      _genre = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(radioCatalogProvider);
    return catalog.when(
      loading: () => const _RadioLoadingSkeleton(),
      error: (error, stack) =>
          _RadioErrorState(onRetry: () => ref.invalidate(radioCatalogProvider)),
      data: (stations) {
        final scheme = Theme.of(context).colorScheme;
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final filtered = _applyFilters(
          stations,
          filterRadioStations(stations, _filter),
        );
        final genres = _topTags(stations);
        final player = ref.watch(playerControllerProvider);
        final controller = ref.read(playerControllerProvider.notifier);

        return Stack(
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(-0.8, -1.0),
                      radius: 1.15,
                      colors: [
                        scheme.primary.withValues(alpha: isDark ? 0.16 : 0.10),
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
                final columns = contentWidth >= 1000
                    ? 4
                    : contentWidth >= 600
                    ? 3
                    : 2;
                const spacing = OmniSpace.md;
                final tileWidth =
                    (contentWidth - spacing * (columns - 1)) / columns;
                final extent = tileWidth + 92;

                return CustomScrollView(
                  key: const PageStorageKey('radio-scroll'),
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        side,
                        OmniSpace.lg,
                        side,
                        OmniSpace.sm,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _RadioHero(
                              stationCount: stations.length,
                              losslessCount: stations
                                  .where((station) => station.isLossless)
                                  .length,
                              onOpenTools: () => context.push('/radio-tools'),
                            ),
                            const SizedBox(height: OmniSpace.md),
                            _RadioSearchField(
                              controller: _queryController,
                              query: _query,
                              onChanged: (value) =>
                                  setState(() => _query = value),
                              onClear: () {
                                _queryController.clear();
                                setState(() => _query = '');
                              },
                            ),
                            const SizedBox(height: OmniSpace.md),
                            _RadioChipBar(
                              filter: _filter,
                              genre: _genre,
                              genres: genres,
                              onFilterChanged: (value) =>
                                  setState(() => _filter = value),
                              onGenreChanged: (value) =>
                                  setState(() => _genre = value),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (filtered.isEmpty)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          side,
                          OmniSpace.xxl,
                          side,
                          OmniSpace.xxl,
                        ),
                        sliver: SliverToBoxAdapter(
                          child: _RadioEmptyState(
                            hasActiveFilters:
                                _query.trim().isNotEmpty ||
                                _filter != RadioFilter.all ||
                                _genre != null,
                            onReset: _resetFilters,
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          side,
                          OmniSpace.xs,
                          side,
                          OmniSpace.xxl,
                        ),
                        sliver: SliverGrid(
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: columns,
                                mainAxisExtent: extent,
                                crossAxisSpacing: spacing,
                                mainAxisSpacing: spacing,
                              ),
                          delegate: SliverChildBuilderDelegate((
                            context,
                            index,
                          ) {
                            final station = filtered[index];
                            final isCurrent =
                                player.current?.id == 'radio:${station.id}';
                            return _StationCard(
                              key: ValueKey('radio-station-${station.id}'),
                              station: station,
                              tileWidth: tileWidth,
                              selected: isCurrent,
                              playing: isCurrent && player.audio.playing,
                              onTap: () => _play(station, queue: filtered),
                              onToggle: controller.togglePlayPause,
                              onOpenDetails: () => _openStationSheet(
                                station,
                                stations,
                                filtered,
                              ),
                            );
                          }, childCount: filtered.length),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        );
      },
    );
  }
}

class _RadioHero extends StatelessWidget {
  const _RadioHero({
    required this.stationCount,
    required this.losslessCount,
    required this.onOpenTools,
  });

  final int stationCount;
  final int losslessCount;
  final VoidCallback onOpenTools;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final titleBlock = Column(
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
                color: Colors.white.withValues(alpha: 0.14),
              ),
              child: const Icon(
                Icons.radio_rounded,
                size: 20,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: OmniSpace.md),
            Text(
              context.tr('Радио'),
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
                height: 1.15,
                color: isDark ? Colors.white : scheme.onSurface,
              ),
            ),
          ],
        ),
        const SizedBox(height: OmniSpace.xs),
        Text(
          context.tr('Станции России и мира · прямое вещание'),
          style: TextStyle(
            fontSize: 13,
            color: (isDark ? Colors.white : scheme.onSurface).withValues(
              alpha: 0.78,
            ),
          ),
        ),
        const SizedBox(height: OmniSpace.sm),
        Wrap(
          spacing: OmniSpace.xs,
          runSpacing: OmniSpace.xs,
          children: [
            _HeroStatChip(
              icon: Icons.podcasts_rounded,
              label: _pluralStations(context, stationCount),
            ),
            if (losslessCount > 0)
              _HeroStatChip(
                icon: Icons.auto_awesome_rounded,
                label: '$losslessCount FLAC',
              ),
          ],
        ),
      ],
    );
    final toolsButton = OutlinedButton.icon(
      key: const ValueKey('radio-open-tools'),
      onPressed: onOpenTools,
      style: OutlinedButton.styleFrom(
        shape: const StadiumBorder(),
        foregroundColor: isDark ? Colors.white : scheme.onSurface,
        side: BorderSide(
          color: (isDark ? Colors.white : scheme.onSurface).withValues(
            alpha: 0.24,
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
      icon: const Icon(Icons.travel_explore_rounded, size: 18),
      label: Text(context.tr('Инструменты радио')),
    );

    final base = scheme.surfaceContainerHigh;
    final vivid = OmniPalette.vivid(scheme.primary);
    final accent = OmniPalette.shift(scheme.primary, 42);
    final deep = OmniPalette.shift(scheme.primary, -52, lightness: 0.26);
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
        border: Border.all(
          color: (isDark ? Colors.white : scheme.primary).withValues(
            alpha: 0.14,
          ),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -24,
            top: -36,
            child: IgnorePointer(
              child: Container(
                width: 148,
                height: 148,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
              ),
            ),
          ),
          Positioned(
            right: 18,
            bottom: -16,
            child: IgnorePointer(
              child: Icon(
                Icons.graphic_eq_rounded,
                size: 112,
                color: Colors.white.withValues(alpha: 0.08),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              OmniSpace.xl,
              OmniSpace.lg,
              OmniSpace.xl,
              OmniSpace.lg,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth < 520) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      titleBlock,
                      const SizedBox(height: OmniSpace.md),
                      toolsButton,
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: titleBlock),
                    const SizedBox(width: OmniSpace.lg),
                    toolsButton,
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

class _RadioSearchField extends StatelessWidget {
  const _RadioSearchField({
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
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final idleBorder = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : scheme.outlineVariant.withValues(alpha: 0.35);
    return TextField(
      key: const ValueKey('radio-search-field'),
      controller: controller,
      textInputAction: TextInputAction.search,
      onChanged: onChanged,
      decoration: InputDecoration(
        hintText: context.tr('Найти станцию или жанр'),
        prefixIcon: const Icon(Icons.search_rounded),
        suffixIcon: query.isEmpty
            ? null
            : IconButton(
                tooltip: context.tr('Очистить'),
                onPressed: onClear,
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
        filled: true,
        fillColor: isDark
            ? const Color(0xFF0D121C)
            : scheme.surfaceContainerLow,
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniRadii.xl),
          borderSide: BorderSide(color: idleBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniRadii.xl),
          borderSide: BorderSide(color: idleBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniRadii.xl),
          borderSide: BorderSide(
            color: scheme.primary.withValues(alpha: 0.55),
            width: 1.4,
          ),
        ),
      ),
    );
  }
}

class _RadioChipBar extends StatelessWidget {
  const _RadioChipBar({
    required this.filter,
    required this.genre,
    required this.genres,
    required this.onFilterChanged,
    required this.onGenreChanged,
  });

  final RadioFilter filter;
  final String? genre;
  final List<String> genres;
  final ValueChanged<RadioFilter> onFilterChanged;
  final ValueChanged<String?> onGenreChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    Widget chip({
      required Key key,
      required String label,
      required bool selected,
      required VoidCallback onTap,
      IconData? icon,
    }) {
      return Padding(
        padding: const EdgeInsets.only(right: OmniSpace.sm),
        child: ChoiceChip(
          key: key,
          label: Text(label),
          avatar: icon == null
              ? null
              : Icon(
                  icon,
                  size: 15,
                  color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
                ),
          selected: selected,
          showCheckmark: false,
          onSelected: (_) => onTap(),
          shape: const StadiumBorder(),
          side: BorderSide(
            color: selected
                ? Colors.transparent
                : isDark
                ? Colors.white.withValues(alpha: 0.10)
                : scheme.outlineVariant.withValues(alpha: 0.45),
          ),
          selectedColor: scheme.primary,
          backgroundColor: isDark
              ? Colors.white.withValues(alpha: 0.05)
              : scheme.surfaceContainerLow,
          labelStyle: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
            color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
          ),
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        ),
      );
    }

    final filters = [
      (RadioFilter.all, context.tr('Все')),
      (RadioFilter.russia, context.tr('Россия')),
      (RadioFilter.world, context.tr('Мир')),
      (RadioFilter.lossless, 'Lossless/FLAC'),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final entry in filters)
            chip(
              key: ValueKey('radio-filter-${entry.$1.name}'),
              label: entry.$2,
              selected: filter == entry.$1,
              onTap: () => onFilterChanged(entry.$1),
            ),
          if (genres.isNotEmpty)
            Container(
              width: 1,
              height: 22,
              margin: const EdgeInsets.only(
                left: OmniSpace.xxs,
                right: OmniSpace.md,
              ),
              color: (isDark ? Colors.white : scheme.outlineVariant).withValues(
                alpha: isDark ? 0.12 : 0.45,
              ),
            ),
          for (final tag in genres)
            chip(
              key: ValueKey('radio-genre-$tag'),
              label: '#$tag',
              icon: Icons.tag_rounded,
              selected: genre == tag,
              onTap: () => onGenreChanged(genre == tag ? null : tag),
            ),
        ],
      ),
    );
  }
}

class _RadioEmptyState extends StatelessWidget {
  const _RadioEmptyState({
    required this.hasActiveFilters,
    required this.onReset,
  });

  final bool hasActiveFilters;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                scheme.primary.withValues(alpha: 0.35),
                scheme.secondary.withValues(alpha: 0.20),
              ],
            ),
          ),
          child: Icon(Icons.radio_rounded, size: 34, color: scheme.primary),
        ),
        const SizedBox(height: OmniSpace.md),
        Text(
          context.tr('Ничего не нашлось'),
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: OmniSpace.xxs),
        Text(
          hasActiveFilters
              ? context.tr('Измените запрос или выберите другую категорию.')
              : context.tr('Каталог радио пока пуст.'),
          textAlign: TextAlign.center,
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
        ),
        if (hasActiveFilters) ...[
          const SizedBox(height: OmniSpace.md),
          OutlinedButton.icon(
            key: const ValueKey('radio-empty-reset'),
            onPressed: onReset,
            style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
            icon: const Icon(Icons.filter_alt_off_rounded, size: 18),
            label: Text(context.tr('Сбросить фильтры')),
          ),
        ],
      ],
    );
  }
}

class _RadioErrorState extends StatelessWidget {
  const _RadioErrorState({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(OmniSpace.xxl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Container(
            key: const ValueKey('radio-error'),
            padding: const EdgeInsets.all(OmniSpace.xl),
            decoration: BoxDecoration(
              color: scheme.errorContainer.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(OmniRadii.xxl),
              border: Border.all(color: scheme.error.withValues(alpha: 0.35)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.error.withValues(alpha: 0.18),
                  ),
                  child: Icon(
                    Icons.radio_rounded,
                    color: scheme.error,
                    size: 28,
                  ),
                ),
                const SizedBox(height: OmniSpace.md),
                Text(
                  context.tr('Не удалось загрузить каталог радио'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    color: scheme.onErrorContainer,
                  ),
                ),
                const SizedBox(height: OmniSpace.xs),
                Text(
                  context.tr('Проверьте подключение и попробуйте ещё раз.'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: scheme.onErrorContainer.withValues(alpha: 0.80),
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: OmniSpace.lg),
                FilledButton.icon(
                  key: const ValueKey('radio-retry'),
                  style: FilledButton.styleFrom(shape: const StadiumBorder()),
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(context.tr('Повторить')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RadioLoadingSkeleton extends StatefulWidget {
  const _RadioLoadingSkeleton();

  @override
  State<_RadioLoadingSkeleton> createState() => _RadioLoadingSkeletonState();
}

class _RadioLoadingSkeletonState extends State<_RadioLoadingSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final base = isDark
        ? Colors.white.withValues(alpha: 0.07)
        : scheme.onSurface.withValues(alpha: 0.07);

    return LayoutBuilder(
      builder: (context, constraints) {
        final side = math.max(OmniSpace.lg, (constraints.maxWidth - 1200) / 2);
        final contentWidth = math.max(0.0, constraints.maxWidth - side * 2);
        final columns = contentWidth >= 1000
            ? 4
            : contentWidth >= 600
            ? 3
            : 2;
        final tileWidth =
            (contentWidth - OmniSpace.md * (columns - 1)) / columns;

        Widget block({
          double? width,
          required double height,
          double radius = 16,
        }) {
          return Container(
            width: width,
            height: height,
            decoration: BoxDecoration(
              color: base,
              borderRadius: BorderRadius.circular(radius),
            ),
          );
        }

        return FadeTransition(
          opacity: Tween<double>(
            begin: 0.55,
            end: 1.0,
          ).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)),
          child: SingleChildScrollView(
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              side,
              OmniSpace.lg,
              side,
              OmniSpace.xxl,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                block(height: 122, radius: OmniRadii.xxl),
                const SizedBox(height: OmniSpace.md),
                block(height: 48, radius: OmniRadii.lg),
                const SizedBox(height: OmniSpace.md),
                Row(
                  children: [
                    block(width: 72, height: 30, radius: 999),
                    const SizedBox(width: OmniSpace.sm),
                    block(width: 90, height: 30, radius: 999),
                    const SizedBox(width: OmniSpace.sm),
                    block(width: 70, height: 30, radius: 999),
                  ],
                ),
                const SizedBox(height: OmniSpace.lg),
                Wrap(
                  spacing: OmniSpace.md,
                  runSpacing: OmniSpace.md,
                  children: [
                    for (var i = 0; i < columns * 2; i++)
                      SizedBox(
                        width: tileWidth,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            block(
                              width: tileWidth,
                              height: tileWidth,
                              radius: OmniRadii.xl,
                            ),
                            const SizedBox(height: OmniSpace.sm),
                            block(
                              width: tileWidth * 0.7,
                              height: 14,
                              radius: 7,
                            ),
                            const SizedBox(height: OmniSpace.xs),
                            block(
                              width: tileWidth * 0.5,
                              height: 11,
                              radius: 6,
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _StationCard extends StatefulWidget {
  const _StationCard({
    super.key,
    required this.station,
    required this.tileWidth,
    required this.selected,
    required this.playing,
    required this.onTap,
    required this.onToggle,
    required this.onOpenDetails,
  });

  final RadioStationEntry station;
  final double tileWidth;
  final bool selected;
  final bool playing;
  final VoidCallback onTap;
  final VoidCallback onToggle;
  final VoidCallback onOpenDetails;

  @override
  State<_StationCard> createState() => _StationCardState();
}

class _StationCardState extends State<_StationCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final station = widget.station;
    final baseColor = isDark
        ? const Color(0xFF0C111C)
        : scheme.surfaceContainerLow;
    final idleBorder = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : scheme.outlineVariant.withValues(alpha: 0.35);
    final borderColor = widget.selected
        ? scheme.primary.withValues(alpha: 0.55)
        : _hovered
        ? scheme.primary.withValues(alpha: 0.30)
        : idleBorder;
    final cardColor = widget.selected
        ? Color.lerp(baseColor, scheme.primary, 0.14)!
        : baseColor;
    final meta = radioStationMeta(station);
    final tags = station.tags
        .map((tag) => tag.trim())
        .where((tag) => tag.isNotEmpty)
        .take(3)
        .join(' · ');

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
            borderRadius: BorderRadius.circular(OmniRadii.xxl),
            border: Border.all(color: borderColor),
            boxShadow: [
              if (widget.selected)
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.26),
                  blurRadius: 20,
                  spreadRadius: -4,
                  offset: const Offset(0, 8),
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
              onTap: widget.onTap,
              onLongPress: widget.onOpenDetails,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: widget.tileWidth,
                    height: widget.tileWidth,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        RadioStationArtwork(
                          station: station,
                          size: widget.tileWidth,
                          radius: 0,
                        ),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.center,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.42),
                              ],
                            ),
                          ),
                        ),
                        Positioned(
                          left: OmniSpace.sm,
                          top: OmniSpace.sm,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.58),
                              borderRadius: OmniRadii.pillAll,
                              border: Border.all(
                                color: widget.selected
                                    ? scheme.primary.withValues(alpha: 0.72)
                                    : Colors.white.withValues(alpha: 0.18),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: widget.playing
                                        ? const Color(0xFFFF4D5A)
                                        : widget.selected
                                        ? scheme.primary
                                        : Colors.white.withValues(alpha: 0.78),
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  widget.selected
                                      ? (widget.playing
                                            ? context.tr('В эфире')
                                            : context.tr('На паузе'))
                                      : 'LIVE',
                                  style: const TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.4,
                                    height: 1.1,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Positioned(
                          right: OmniSpace.sm,
                          top: OmniSpace.sm,
                          child: Material(
                            color: Colors.black.withValues(alpha: 0.48),
                            shape: const CircleBorder(),
                            child: IconButton(
                              key: ValueKey('radio-details-${station.id}'),
                              tooltip: context.tr('О станции'),
                              onPressed: widget.onOpenDetails,
                              icon: const Icon(
                                Icons.info_outline_rounded,
                                size: 17,
                                color: Colors.white,
                              ),
                              constraints: const BoxConstraints.tightFor(
                                width: 32,
                                height: 32,
                              ),
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ),
                        Positioned(
                          right: OmniSpace.sm,
                          bottom: OmniSpace.sm,
                          child: IconButton.filled(
                            key: ValueKey('radio-play-${station.id}'),
                            tooltip: widget.selected && widget.playing
                                ? context.tr('Пауза')
                                : context.tr('Слушать'),
                            style: IconButton.styleFrom(
                              minimumSize: const Size(42, 42),
                              maximumSize: const Size(42, 42),
                              padding: EdgeInsets.zero,
                              backgroundColor: scheme.primary,
                              foregroundColor: scheme.onPrimary,
                              elevation: 4,
                            ),
                            onPressed: widget.selected
                                ? widget.onToggle
                                : widget.onTap,
                            icon: Icon(
                              widget.selected && widget.playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      OmniSpace.md,
                      OmniSpace.sm,
                      OmniSpace.md,
                      OmniSpace.sm,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          station.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            height: 1.22,
                            letterSpacing: -0.1,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 11.5,
                            height: 1.3,
                          ),
                        ),
                        const SizedBox(height: 5),
                        SizedBox(
                          height: 18,
                          child: Row(
                            children: [
                              _TagChip(
                                label: context.tr(
                                  radioRouteLabel(station.regionRoute),
                                ),
                                emphasized: widget.selected,
                              ),
                              if (tags.isNotEmpty) ...[
                                const SizedBox(width: OmniSpace.xs),
                                Expanded(
                                  child: Text(
                                    tags,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ],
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
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({required this.label, this.emphasized = false});

  final String label;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: emphasized
            ? scheme.primary.withValues(alpha: 0.18)
            : scheme.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(OmniRadii.xs),
        border: Border.all(
          color: emphasized
              ? scheme.primary.withValues(alpha: 0.40)
              : isDark
              ? Colors.white.withValues(alpha: 0.08)
              : scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          height: 1.2,
          color: emphasized ? scheme.primary : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
