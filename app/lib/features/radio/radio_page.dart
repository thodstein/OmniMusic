import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../widgets/omni_artwork.dart';
import '../player/player_controller.dart';
import 'radio_catalog.dart';

const _stationGradients = <List<Color>>[
  [Color(0xFF7C5CFF), Color(0xFF28D7C0)],
  [Color(0xFFFF7A59), Color(0xFFFFB020)],
  [Color(0xFF22C7E8), Color(0xFF3B82F6)],
  [Color(0xFF10B981), Color(0xFF6EE7B7)],
  [Color(0xFFE056C8), Color(0xFF7C5CFF)],
];

String _flagEmoji(String countryCode) {
  final upper = countryCode.trim().toUpperCase();
  if (upper.length != 2) return '';
  final first = upper.codeUnitAt(0);
  final second = upper.codeUnitAt(1);
  if (first < 65 || first > 90 || second < 65 || second > 90) return '';
  return String.fromCharCodes([0x1F1E6 + first - 65, 0x1F1E6 + second - 65]);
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

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  List<RadioStationEntry> _applyQuery(List<RadioStationEntry> stations) {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return stations;
    return stations.where((station) {
      return station.name.toLowerCase().contains(query) ||
          station.countryCode.toLowerCase().contains(query) ||
          station.codec.toLowerCase().contains(query) ||
          station.tags.any((tag) => tag.toLowerCase().contains(query));
    }).toList();
  }

  Future<void> _play(RadioStationEntry station) async {
    final item = PlayerQueueItem.fromRadio(
      id: station.id,
      name: station.name,
      streamUrl: station.streamUrl,
      countryCode: station.countryCode,
      codec: station.codec,
      bitrateKbps: station.bitrateKbps,
    );
    try {
      await ref.read(playerControllerProvider.notifier).playItem(item);
      final playbackError = ref.read(playerControllerProvider).error;
      if (playbackError != null && playbackError.trim().isNotEmpty) {
        throw StateError(playbackError);
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('Не удалось включить радио: $error')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(radioCatalogProvider);
    return catalog.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, stack) => _buildErrorState(context),
      data: (stations) {
        final scheme = Theme.of(context).colorScheme;
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final filtered = _applyQuery(filterRadioStations(stations, _filter));
        final player = ref.watch(playerControllerProvider);
        final controller = ref.read(playerControllerProvider.notifier);

        return LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 760;
            return CustomScrollView(
              key: const PageStorageKey('radio-scroll'),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Радио',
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
                          'Станции России и мира · прямое вещание',
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          key: const ValueKey('radio-search-field'),
                          controller: _queryController,
                          textInputAction: TextInputAction.search,
                          onChanged: (value) => setState(() => _query = value),
                          decoration: InputDecoration(
                            hintText: 'Найти станцию или жанр',
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: _query.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: 'Очистить',
                                    onPressed: () {
                                      _queryController.clear();
                                      setState(() => _query = '');
                                    },
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 18,
                                    ),
                                  ),
                            filled: true,
                            fillColor: isDark
                                ? const Color(0xFF0D121C)
                                : scheme.surfaceContainerLow,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 16,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(18),
                              borderSide: BorderSide(
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.08)
                                    : scheme.outlineVariant.withValues(
                                        alpha: 0.35,
                                      ),
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(18),
                              borderSide: BorderSide(
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.08)
                                    : scheme.outlineVariant.withValues(
                                        alpha: 0.35,
                                      ),
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(18),
                              borderSide: BorderSide(
                                color: scheme.primary.withValues(alpha: 0.55),
                                width: 1.4,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final entry in const [
                                (RadioFilter.all, 'Все'),
                                (RadioFilter.russia, 'Россия'),
                                (RadioFilter.world, 'Мир'),
                                (RadioFilter.lossless, 'Lossless/FLAC'),
                              ]) ...[
                                ChoiceChip(
                                  key: ValueKey(
                                    'radio-filter-${entry.$1.name}',
                                  ),
                                  label: Text(entry.$2),
                                  selected: _filter == entry.$1,
                                  onSelected: (_) =>
                                      setState(() => _filter = entry.$1),
                                ),
                                const SizedBox(width: 8),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 4),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            key: const ValueKey('radio-open-tools'),
                            onPressed: () => context.push('/radio-tools'),
                            icon: const Icon(
                              Icons.travel_explore_rounded,
                              size: 18,
                            ),
                            label: const Text('Инструменты радио'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (filtered.isEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        children: [
                          Container(
                            width: 72,
                            height: 72,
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
                            child: Icon(
                              Icons.radio_rounded,
                              size: 32,
                              color: scheme.primary,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'Ничего не нашлось',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: scheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Измените запрос или выберите другую категорию.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: scheme.onSurfaceVariant,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (wide)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 20, 28),
                    sliver: SliverGrid(
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            mainAxisExtent: 112,
                            crossAxisSpacing: 12,
                            mainAxisSpacing: 10,
                          ),
                      delegate: SliverChildBuilderDelegate((context, index) {
                        final station = filtered[index];
                        final isCurrent =
                            player.current?.id == 'radio:${station.id}';
                        return _StationCard(
                          key: ValueKey('radio-station-${station.id}'),
                          station: station,
                          selected: isCurrent,
                          playing: isCurrent && player.audio.playing,
                          onTap: () => _play(station),
                          onToggle: controller.togglePlayPause,
                        );
                      }, childCount: filtered.length),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 20, 28),
                    sliver: SliverList.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final station = filtered[index];
                        final isCurrent =
                            player.current?.id == 'radio:${station.id}';
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _StationCard(
                            key: ValueKey('radio-station-${station.id}'),
                            station: station,
                            selected: isCurrent,
                            playing: isCurrent && player.audio.playing,
                            onTap: () => _play(station),
                            onToggle: controller.togglePlayPause,
                          ),
                        );
                      },
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildErrorState(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Container(
          key: const ValueKey('radio-error'),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: scheme.errorContainer.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: scheme.error.withValues(alpha: 0.35)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.radio_rounded, color: scheme.error, size: 30),
              const SizedBox(height: 10),
              Text(
                'Не удалось загрузить каталог радио',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                  color: scheme.onErrorContainer,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Проверьте подключение и попробуйте ещё раз.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: scheme.onErrorContainer.withValues(alpha: 0.80),
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                key: const ValueKey('radio-retry'),
                onPressed: () => ref.invalidate(radioCatalogProvider),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StationCard extends StatefulWidget {
  const _StationCard({
    super.key,
    required this.station,
    required this.selected,
    required this.playing,
    required this.onTap,
    required this.onToggle,
  });

  final RadioStationEntry station;
  final bool selected;
  final bool playing;
  final VoidCallback onTap;
  final VoidCallback onToggle;

  @override
  State<_StationCard> createState() => _StationCardState();
}

class _StationCardState extends State<_StationCard> {
  bool _hovered = false;

  String get _routeLabel {
    switch (widget.station.regionRoute) {
      case 'DirectRF':
        return 'РФ';
      case 'ProxyEU':
        return 'VPN';
      default:
        return 'Авто';
    }
  }

  String get _meta {
    final station = widget.station;
    final flag = _flagEmoji(station.countryCode);
    final country = station.countryCode.trim().toUpperCase();
    return [
      if (country.isNotEmpty) '$flag $country'.trim(),
      if (station.codec.trim().isNotEmpty) station.codec.trim(),
      if (station.bitrateKbps > 0) '${station.bitrateKbps} kbps',
    ].join(' · ');
  }

  Widget _buildAvatar(BuildContext context) {
    final station = widget.station;
    final favicon = station.faviconUrl?.trim() ?? '';
    if (favicon.isNotEmpty) {
      return OmniArtwork(
        url: favicon,
        size: 56,
        radius: 16,
        fallbackIcon: Icons.radio_rounded,
      );
    }
    final name = station.name.trim();
    final hash = name.codeUnits.fold<int>(
      0,
      (acc, code) => (acc * 31 + code) & 0x7fffffff,
    );
    final colors = _stationGradients[hash % _stationGradients.length];
    final letter = name.isEmpty
        ? '?'
        : String.fromCharCode(name.runes.first).toUpperCase();
    return Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        letter,
        style: const TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w800,
          color: Colors.white,
        ),
      ),
    );
  }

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
        ? scheme.primary.withValues(alpha: 0.45)
        : _hovered
        ? scheme.primary.withValues(alpha: 0.25)
        : idleBorder;
    final cardColor = widget.selected
        ? Color.lerp(baseColor, scheme.primary, 0.14)!
        : baseColor;

    return Material(
      color: cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTap,
        onHover: (hover) {
          if (_hovered != hover) setState(() => _hovered = hover);
        },
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              _buildAvatar(context),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            station.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                              height: 1.2,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        if (widget.selected) ...[
                          const SizedBox(width: 6),
                          Icon(
                            widget.playing
                                ? Icons.graphic_eq_rounded
                                : Icons.radio_button_checked_rounded,
                            size: 16,
                            color: scheme.primary,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        _Chip(label: _routeLabel, emphasized: widget.selected),
                        for (final tag in station.tags.take(2))
                          _Chip(label: tag),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              IconButton.filled(
                key: ValueKey('radio-play-${station.id}'),
                tooltip: widget.selected && widget.playing
                    ? 'Пауза'
                    : 'Слушать',
                style: IconButton.styleFrom(
                  minimumSize: const Size(44, 44),
                  maximumSize: const Size(44, 44),
                  padding: EdgeInsets.zero,
                  backgroundColor: scheme.primary,
                  foregroundColor: scheme.onPrimary,
                ),
                onPressed: widget.selected ? widget.onToggle : widget.onTap,
                icon: Icon(
                  widget.selected && widget.playing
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

class _Chip extends StatelessWidget {
  const _Chip({required this.label, this.emphasized = false});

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
        borderRadius: BorderRadius.circular(7),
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
