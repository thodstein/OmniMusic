import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../widgets/media_tile.dart';
import '../player/player_controller.dart';
import 'radio_catalog.dart';

class RadioPage extends ConsumerStatefulWidget {
  const RadioPage({super.key});

  @override
  ConsumerState<RadioPage> createState() => _RadioPageState();
}

class _RadioPageState extends ConsumerState<RadioPage> {
  RadioFilter _filter = RadioFilter.all;

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(radioCatalogProvider);
    return catalog.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, stack) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('Не удалось загрузить каталог радио: $error'),
        ),
      ),
      data: (stations) {
        final filtered = filterRadioStations(stations, _filter);
        final player = ref.watch(playerControllerProvider);
        return CustomScrollView(
          key: const PageStorageKey('radio-scroll'),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Интернет-радио',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Курируемый офлайн-каталог РФ и мира (${stations.length} станций) — играет через тот же media_kit. '
                      'Полный каталог Radio Browser, ICY, запись эфира, таймер сна и будильники — в отдельном экране.',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.55),
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      key: const ValueKey('radio-open-tools'),
                      onPressed: () => context.push('/radio-tools'),
                      icon: const Icon(Icons.travel_explore_rounded, size: 18),
                      label: const Text('Radio Browser, запись и будильники'),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final entry in const [
                          (RadioFilter.all, 'Все'),
                          (RadioFilter.russia, 'РФ'),
                          (RadioFilter.world, 'ЕС / Мир'),
                          (RadioFilter.lossless, 'Hi-Res FLAC'),
                        ])
                          ChoiceChip(
                            key: ValueKey('radio-filter-${entry.$1.name}'),
                            label: Text(entry.$2),
                            selected: _filter == entry.$1,
                            onSelected: (_) =>
                                setState(() => _filter = entry.$1),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (filtered.isEmpty)
              const SliverPadding(
                padding: EdgeInsets.all(24),
                sliver: SliverToBoxAdapter(
                  child: Text('В этой категории пока нет станций.'),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                sliver: SliverList.builder(
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final station = filtered[index];
                    final item = PlayerQueueItem.fromRadio(
                      id: station.id,
                      name: station.name,
                      streamUrl: station.streamUrl,
                      countryCode: station.countryCode,
                      codec: station.codec,
                      bitrateKbps: station.bitrateKbps,
                    );
                    return MediaTile(
                      key: ValueKey('radio-station-${station.id}'),
                      title: station.name,
                      subtitle:
                          '${station.countryCode} · ${station.tags.join(', ')}',
                      badges: [
                        station.codec,
                        '${station.bitrateKbps} kbps',
                        station.regionRoute == 'DirectRF'
                            ? 'DIRECT'
                            : 'PROXY EU',
                      ],
                      leadingIcon: Icons.radio_rounded,
                      highlighted: player.current?.id == item.id,
                      onTap: () => ref
                          .read(playerControllerProvider.notifier)
                          .playItem(item),
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}
