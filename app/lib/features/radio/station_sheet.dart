import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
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

const _countryNames = <String, String>{
  'RU': 'Россия',
  'US': 'США',
  'DE': 'Германия',
  'GB': 'Великобритания',
  'FR': 'Франция',
  'IT': 'Италия',
  'ES': 'Испания',
  'NL': 'Нидерланды',
  'UA': 'Украина',
  'KZ': 'Казахстан',
  'BY': 'Беларусь',
  'PL': 'Польша',
  'CA': 'Канада',
  'AU': 'Австралия',
  'JP': 'Япония',
  'CH': 'Швейцария',
  'SE': 'Швеция',
  'NO': 'Норвегия',
  'FI': 'Финляндия',
  'CZ': 'Чехия',
  'TR': 'Турция',
  'BR': 'Бразилия',
  'IN': 'Индия',
  'CN': 'Китай',
  'KR': 'Южная Корея',
};

String radioFlagEmoji(String countryCode) {
  final upper = countryCode.trim().toUpperCase();
  if (upper.length != 2) return '';
  final first = upper.codeUnitAt(0);
  final second = upper.codeUnitAt(1);
  if (first < 65 || first > 90 || second < 65 || second > 90) return '';
  return String.fromCharCodes([0x1F1E6 + first - 65, 0x1F1E6 + second - 65]);
}

String radioCountryName(String countryCode) {
  final upper = countryCode.trim().toUpperCase();
  if (upper.isEmpty) return 'Страна не указана';
  return _countryNames[upper] ?? upper;
}

String radioRouteLabel(String regionRoute) {
  switch (regionRoute) {
    case 'DirectRF':
      return 'РФ';
    case 'ProxyEU':
      return 'VPN';
    default:
      return 'Авто';
  }
}

List<Color> radioStationGradient(String name) {
  final clean = name.trim();
  final hash = clean.codeUnits.fold<int>(
    0,
    (acc, code) => (acc * 31 + code) & 0x7fffffff,
  );
  return _stationGradients[hash % _stationGradients.length];
}

String radioStationLetter(String name) {
  final clean = name.trim();
  if (clean.isEmpty) return '?';
  return String.fromCharCode(clean.runes.first).toUpperCase();
}

String radioStationMeta(RadioStationEntry station) {
  final flag = radioFlagEmoji(station.countryCode);
  final country = station.countryCode.trim().toUpperCase();
  return [
    if (country.isNotEmpty) '$flag $country'.trim(),
    if (station.codec.trim().isNotEmpty) station.codec.trim(),
    if (station.bitrateKbps > 0) '${station.bitrateKbps} kbps',
  ].join(' · ');
}

/// Station logo tile: favicon (when present) over a station-tinted gradient, otherwise a
/// gradient monogram. Never renders a network image without a branded fallback.
class RadioStationArtwork extends StatelessWidget {
  const RadioStationArtwork({
    super.key,
    required this.station,
    this.size = 56,
    this.radius = 16,
  });

  final RadioStationEntry station;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final gradient = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: radioStationGradient(station.name),
    );
    final favicon = station.faviconUrl?.trim() ?? '';
    if (favicon.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          gradient: gradient,
        ),
        alignment: Alignment.center,
        child: Text(
          radioStationLetter(station.name),
          style: TextStyle(
            fontSize: (size * 0.38).clamp(14.0, 110.0),
            fontWeight: FontWeight.w800,
            height: 1,
            color: Colors.white,
          ),
        ),
      );
    }
    final logoSize = size * 0.58;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(decoration: BoxDecoration(gradient: gradient)),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.white.withValues(alpha: 0.10),
                    Colors.black.withValues(alpha: 0.18),
                  ],
                ),
              ),
            ),
            Center(
              child: OmniArtwork(
                url: favicon,
                size: logoSize,
                radius: (radius * 0.55).clamp(8.0, 28.0),
                fit: BoxFit.contain,
                fallbackIcon: Icons.radio_rounded,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showRadioStationSheet({
  required BuildContext context,
  required RadioStationEntry station,
  required List<RadioStationEntry> catalog,
  required Future<void> Function(RadioStationEntry station) onPlay,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    builder: (_) =>
        _StationSheet(station: station, catalog: catalog, onPlay: onPlay),
  );
}

class _StationSheet extends ConsumerWidget {
  const _StationSheet({
    required this.station,
    required this.catalog,
    required this.onPlay,
  });

  final RadioStationEntry station;
  final List<RadioStationEntry> catalog;
  final Future<void> Function(RadioStationEntry station) onPlay;

  List<RadioStationEntry> _relatedStations() {
    final tags = station.tags
        .map((tag) => tag.trim().toLowerCase())
        .where((tag) => tag.isNotEmpty)
        .toSet();
    if (tags.isEmpty) return const [];
    return catalog
        .where(
          (other) =>
              other.id != station.id &&
              other.tags.any((tag) => tags.contains(tag.trim().toLowerCase())),
        )
        .take(6)
        .toList();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final player = ref.watch(playerControllerProvider);
    final controller = ref.read(playerControllerProvider.notifier);
    final isCurrent = player.current?.id == 'radio:${station.id}';
    final isPlaying = isCurrent && player.audio.playing;
    final related = _relatedStations();
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final meta = radioStationMeta(station);
    final stationColors = radioStationGradient(station.name);
    final heroPrimary = stationColors.first;
    final heroSecondary = stationColors.last;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    final muted = isDark
        ? Colors.white.withValues(alpha: 0.74)
        : scheme.onSurfaceVariant;

    return Container(
      key: const ValueKey('station-sheet'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0B0F17) : scheme.surfaceContainerLow,
        borderRadius: OmniRadii.sheet,
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.10)
              : scheme.outlineVariant.withValues(alpha: 0.40),
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: 260,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomCenter,
                    colors: [
                      heroPrimary.withValues(alpha: isDark ? 0.62 : 0.34),
                      heroSecondary.withValues(alpha: isDark ? 0.34 : 0.16),
                      Colors.transparent,
                    ],
                    stops: const [0.0, 0.55, 1.0],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: -70,
            top: -90,
            child: IgnorePointer(
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      heroSecondary.withValues(alpha: isDark ? 0.40 : 0.22),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              OmniSpace.xl,
              OmniSpace.sm,
              OmniSpace.xl,
              OmniSpace.xl + bottomInset,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: foreground.withValues(alpha: 0.42),
                      borderRadius: OmniRadii.pillAll,
                    ),
                  ),
                ),
                const SizedBox(height: OmniSpace.xs),
                Row(
                  children: [
                    if (isCurrent)
                      _Pill(
                        icon: isPlaying
                            ? Icons.graphic_eq_rounded
                            : Icons.radio_button_checked_rounded,
                        label: isPlaying
                            ? context.tr('В эфире')
                            : context.tr('На паузе'),
                        emphasized: true,
                      )
                    else
                      _Pill(
                        icon: Icons.podcasts_rounded,
                        label: context.tr('Прямой эфир'),
                      ),
                    const Spacer(),
                    IconButton(
                      key: const ValueKey('station-sheet-close'),
                      tooltip: context.tr('Закрыть'),
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: Icon(Icons.close_rounded, color: foreground),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.sm),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(32),
                        boxShadow: [
                          BoxShadow(
                            color: heroPrimary.withValues(alpha: 0.45),
                            blurRadius: 26,
                            spreadRadius: -6,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                      child: RadioStationArtwork(
                        station: station,
                        size: 136,
                        radius: 30,
                      ),
                    ),
                    const SizedBox(width: OmniSpace.lg),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            station.name,
                            style: TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.w800,
                              height: 1.15,
                              letterSpacing: -0.4,
                              color: foreground,
                            ),
                          ),
                          if (meta.isNotEmpty) ...[
                            const SizedBox(height: OmniSpace.xs),
                            Text(
                              meta,
                              style: TextStyle(fontSize: 12.5, color: muted),
                            ),
                          ],
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.xs,
                            runSpacing: OmniSpace.xs,
                            children: [
                              _Pill(
                                icon: Icons.public_rounded,
                                label: context.tr(
                                  radioCountryName(station.countryCode),
                                ),
                              ),
                              if (station.codec.trim().isNotEmpty)
                                _Pill(
                                  icon: Icons.high_quality_rounded,
                                  label: station.codec.trim(),
                                ),
                              if (station.bitrateKbps > 0)
                                _Pill(
                                  icon: Icons.speed_rounded,
                                  label: '${station.bitrateKbps} kbps',
                                ),
                              _Pill(
                                icon: Icons.route_rounded,
                                label: context.trArgs('Маршрут: {0}', [
                                  context.tr(
                                    radioRouteLabel(station.regionRoute),
                                  ),
                                ]),
                              ),
                              if (station.isLossless)
                                const _Pill(
                                  icon: Icons.auto_awesome_rounded,
                                  label: 'Lossless',
                                  emphasized: true,
                                ),
                              for (final tag in station.tags)
                                _TagChip(label: tag),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.xl),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        key: const ValueKey('station-sheet-play'),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                          shape: const StadiumBorder(),
                        ),
                        onPressed: isCurrent
                            ? () => controller.togglePlayPause()
                            : () async {
                                await onPlay(station);
                              },
                        icon: Icon(
                          isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                        label: Text(
                          isPlaying
                              ? context.tr('Пауза')
                              : isCurrent
                              ? context.tr('Продолжить')
                              : context.tr('Слушать'),
                        ),
                      ),
                    ),
                    if (isCurrent) ...[
                      const SizedBox(width: OmniSpace.sm),
                      OutlinedButton.icon(
                        key: const ValueKey('station-sheet-stop'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 48),
                          shape: const StadiumBorder(),
                        ),
                        onPressed: () => controller.stop(),
                        icon: const Icon(Icons.stop_rounded),
                        label: Text(context.tr('Стоп')),
                      ),
                    ],
                  ],
                ),
                if (station.homepage?.trim().isNotEmpty ?? false) ...[
                  const SizedBox(height: OmniSpace.lg),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(OmniSpace.md),
                    decoration: BoxDecoration(
                      color: scheme.onSurface.withValues(alpha: 0.04),
                      borderRadius: OmniRadii.card,
                      border: Border.all(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.06)
                            : scheme.outlineVariant.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.link_rounded,
                          size: 18,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: OmniSpace.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                context.tr('Сайт станции'),
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 2),
                              SelectableText(
                                station.homepage!.trim(),
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (related.isNotEmpty) ...[
                  const SizedBox(height: OmniSpace.xl),
                  Text(
                    context.tr('Похожие станции'),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                      color: foreground,
                    ),
                  ),
                  const SizedBox(height: OmniSpace.xs),
                  for (final other in related)
                    Padding(
                      padding: const EdgeInsets.only(top: OmniSpace.xs),
                      child: _RelatedStationTile(
                        station: other,
                        onTap: () async {
                          await onPlay(other);
                          if (context.mounted) Navigator.of(context).maybePop();
                        },
                      ),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RelatedStationTile extends StatelessWidget {
  const _RelatedStationTile({required this.station, required this.onTap});

  final RadioStationEntry station;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final meta = radioStationMeta(station);
    return Material(
      key: ValueKey('station-sheet-related-${station.id}'),
      color: (isDark ? const Color(0xFF121826) : scheme.surfaceContainerLow)
          .withValues(alpha: isDark ? 0.72 : 0.9),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        side: BorderSide(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: OmniSpace.sm,
            vertical: OmniSpace.sm,
          ),
          child: Row(
            children: [
              RadioStationArtwork(station: station, size: 48, radius: 14),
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
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: OmniSpace.sm),
              Icon(
                Icons.play_circle_fill_rounded,
                color: scheme.primary,
                size: 28,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, this.icon, this.emphasized = false});

  final String label;
  final IconData? icon;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = emphasized ? scheme.primary : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: emphasized
            ? scheme.primary.withValues(alpha: 0.16)
            : scheme.onSurface.withValues(alpha: 0.06),
        borderRadius: OmniRadii.pillAll,
        border: Border.all(
          color: emphasized
              ? scheme.primary.withValues(alpha: 0.40)
              : isDark
              ? Colors.white.withValues(alpha: 0.08)
              : scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: foreground),
            const SizedBox(width: 4),
          ],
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

class _TagChip extends StatelessWidget {
  const _TagChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.secondary.withValues(alpha: 0.12),
        borderRadius: OmniRadii.pillAll,
      ),
      child: Text(
        '#$label',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          height: 1.2,
          color: scheme.secondary,
        ),
      ),
    );
  }
}
