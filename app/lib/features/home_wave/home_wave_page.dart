import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/providers.dart';
import '../../widgets/media_tile.dart';
import '../library/local_library_controller.dart';
import '../player/player_controller.dart';
import '../vpn/vpn_controller.dart';

class HomeWavePage extends ConsumerWidget {
  const HomeWavePage({super.key});

  Future<void> _pickAndScan(BuildContext context, WidgetRef ref) async {
    final picker = ref.read(directoryPickerProvider);
    final path = await picker();
    if (path == null || path.isEmpty) return;
    await ref.read(localLibraryProvider.notifier).scanFolder(path);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(localLibraryProvider);
    final vpn = ref.watch(vpnControllerProvider);
    final player = ref.watch(playerControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    final recent = library.tracks.take(30).toList();

    return CustomScrollView(
      key: const PageStorageKey('home-scroll'),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          sliver: SliverToBoxAdapter(
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    scheme.primary.withValues(alpha: 0.55),
                    const Color(0xFF1B2C4F),
                    scheme.secondary.withValues(alpha: 0.28),
                  ],
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.waves_rounded, size: 30),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Моя волна',
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.28),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Text(
                          'Taste Engine',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Персональный бесконечный поток без подписок. Taste Engine, Harmonic Automix, Wrapped-итоги, '
                    'радар релизов и умные плейлисты доступны на отдельном экране «Моя волна».',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.86),
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        key: const ValueKey('home-open-wave'),
                        onPressed: () => context.push('/wave'),
                        icon: const Icon(Icons.auto_awesome_rounded),
                        label: const Text('Открыть волну'),
                      ),
                      FilledButton.icon(
                        key: const ValueKey('home-scan-button'),
                        onPressed: library.scanning
                            ? null
                            : () => _pickAndScan(context, ref),
                        icon: library.scanning
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.folder_open_rounded),
                        label: Text(
                          library.scanning
                              ? 'Сканирование…'
                              : 'Сканировать папку',
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: () =>
                            ref.read(tabIndexProvider.notifier).select(2),
                        icon: const Icon(Icons.library_music_rounded),
                        label: const Text('Медиатека'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () =>
                            ref.read(tabIndexProvider.notifier).select(3),
                        icon: const Icon(Icons.radio_rounded),
                        label: const Text('Радио'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: _StatCard(
                    label: 'Треков в медиатеке',
                    value: '${library.tracks.length}',
                    icon: Icons.library_music_rounded,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _StatCard(
                    label: 'VPN-прокси',
                    value: vpn.isRunning ? '${vpn.status.proxyPort}' : 'выкл',
                    icon: vpn.isRunning
                        ? Icons.shield_rounded
                        : Icons.shield_outlined,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _StatCard(
                    label: 'Очередь',
                    value: '${player.queue.length}',
                    icon: Icons.queue_music_rounded,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (library.error != null)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            sliver: SliverToBoxAdapter(
              child: _Banner(text: library.error!, color: Colors.redAccent),
            ),
          ),
        if (library.lastRoot != null)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            sliver: SliverToBoxAdapter(
              child: Text(
                'Последнее сканирование: ${library.lastRoot}'
                '${library.issues.isEmpty ? '' : ' · предупреждений: ${library.issues.length}'}',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.5),
                  fontSize: 12,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        const SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
          sliver: SliverToBoxAdapter(
            child: Text(
              'Недавние треки',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
          ),
        ),
        if (recent.isEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            sliver: SliverToBoxAdapter(
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: const Color(0xFF0B0F17),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(
                  'Медиатека пуста. Нажмите «Сканировать папку» и выберите каталог с музыкой — поддержаны FLAC, WAV, '
                  'MP3, AAC/M4A, Opus/OGG и виртуальные треки из .cue-листов.',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.66),
                    height: 1.4,
                  ),
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            sliver: SliverList.builder(
              itemCount: recent.length,
              itemBuilder: (context, index) {
                final track = recent[index];
                final item = PlayerQueueItem.fromLocalTrack(track);
                final isCurrent = player.current?.id == item.id;
                final badges = <String>[
                  if (track.codec != null) track.codec!.name.toUpperCase(),
                  if (track.cue != null) 'CUE',
                  if (track.bitrateKbps != null) '${track.bitrateKbps} kbps',
                ];
                return MediaTile(
                  title: track.title,
                  subtitle: [
                    if (track.artists.isNotEmpty)
                      track.artists.join(', ')
                    else
                      'Неизвестный исполнитель',
                    if (track.album != null) track.album!,
                  ].join(' · '),
                  badges: badges,
                  trailingText: formatDuration(
                    Duration(milliseconds: track.durationMs.toInt()),
                  ),
                  highlighted: isCurrent,
                  onTap: () => ref
                      .read(playerControllerProvider.notifier)
                      .playItem(item),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0B0F17),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 8),
          Text(
            value,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.55),
              fontSize: 11.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        text,
        style: TextStyle(color: color.shade100, fontSize: 12.5),
      ),
    );
  }
}

extension on Color {
  Color get shade100 => this;
}
