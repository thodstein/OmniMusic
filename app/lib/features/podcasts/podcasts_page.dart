import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'podcasts_controller.dart';

class PodcastsPage extends ConsumerStatefulWidget {
  const PodcastsPage({super.key});

  @override
  ConsumerState<PodcastsPage> createState() => _PodcastsPageState();
}

class _PodcastsPageState extends ConsumerState<PodcastsPage> {
  final _query = TextEditingController();

  @override
  void initState() {
    super.initState();
    Future.microtask(
      () => ref.read(podcastsControllerProvider.notifier).loadSubscriptions(),
    );
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(podcastsControllerProvider);
    final controller = ref.read(podcastsControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final feed = state.feed;
    return Scaffold(
      appBar: AppBar(title: const Text('Подкасты и аудиокниги')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (state.error != null)
            _Banner(text: state.error!, color: Colors.redAccent),
          if (state.info != null)
            _Banner(text: state.info!, color: scheme.primary),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('podcasts-query'),
                      controller: _query,
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'Название подкаста или аудиокниги',
                        prefixIcon: Icon(Icons.podcasts_rounded, size: 20),
                      ),
                      onSubmitted: (_) => controller.search(_query.text),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('podcasts-search'),
                    onPressed: state.busy
                        ? null
                        : () => controller.search(_query.text),
                    child: const Text('Найти'),
                  ),
                ],
              ),
            ),
          ),
          if (state.results.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Результаты поиска',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final show in state.results)
              Card(
                key: ValueKey('podcast-result-${show.id}'),
                child: ListTile(
                  leading: show.artworkUrl == null
                      ? const Icon(Icons.podcasts_rounded)
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.network(
                            show.artworkUrl!,
                            width: 48,
                            height: 48,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) =>
                                const Icon(Icons.podcasts_rounded),
                          ),
                        ),
                  title: Text(
                    show.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${show.author}${show.episodeCount > 0 ? ' · ${show.episodeCount} эп.' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Wrap(
                    spacing: 6,
                    children: [
                      OutlinedButton(
                        key: ValueKey('podcast-open-${show.id}'),
                        onPressed: state.busy
                            ? null
                            : () => controller.openFeed(show.feedUrl),
                        child: const Text('Лента'),
                      ),
                      FilledButton.tonal(
                        key: ValueKey('podcast-subscribe-${show.id}'),
                        onPressed: () => controller.subscribe(show),
                        child: Text(
                          controller.isSubscribed(show.feedUrl)
                              ? 'Подписан'
                              : 'Подписаться',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
          if (state.subscriptions.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Мои подписки',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final row in state.subscriptions)
              Card(
                key: ValueKey('podcast-sub-${row['feed_url']}'),
                child: ListTile(
                  leading: const Icon(Icons.subscriptions_rounded),
                  title: Text('${row['title']}'),
                  subtitle: Text(
                    '${row['author'] ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Открыть ленту',
                        onPressed: state.busy
                            ? null
                            : () => controller.openFeed('${row['feed_url']}'),
                        icon: const Icon(Icons.rss_feed_rounded),
                      ),
                      IconButton(
                        tooltip: 'Отписаться',
                        onPressed: () =>
                            controller.unsubscribe('${row['feed_url']}'),
                        icon: const Icon(Icons.delete_outline_rounded),
                      ),
                    ],
                  ),
                ),
              ),
          ],
          if (feed != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        feed.show_.title,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Text(
                        feed.show_.author,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.65),
                        ),
                      ),
                    ],
                  ),
                ),
                if (!controller.isSubscribed(feed.show_.feedUrl))
                  OutlinedButton(
                    key: const ValueKey('podcasts-subscribe-feed'),
                    onPressed: state.busy
                        ? null
                        : () => controller.subscribeFeed(feed),
                    child: const Text('Подписаться'),
                  ),
              ],
            ),
            if (feed.show_.description.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  feed.show_.description,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            const SizedBox(height: 8),
            if (feed.episodes.isEmpty)
              const Text('В ленте нет эпизодов')
            else
              for (final episode in feed.episodes)
                Card(
                  key: ValueKey('podcast-episode-${episode.id}'),
                  child: ListTile(
                    leading: const Icon(Icons.play_circle_outline_rounded),
                    title: Text(
                      episode.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${_formatDate(episode.publishedAtMs)}'
                      '${episode.durationMs > BigInt.zero ? ' · ${_formatDuration(episode.durationMs.toInt())}' : ''}'
                      '${episode.description.isEmpty ? '' : '\n${episode.description}'}',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    isThreeLine: episode.description.isNotEmpty,
                    onTap: () => controller.playEpisode(episode),
                    trailing: const Icon(Icons.play_arrow_rounded),
                  ),
                ),
          ],
          if (state.results.isEmpty &&
              state.subscriptions.isEmpty &&
              feed == null)
            Padding(
              padding: const EdgeInsets.only(top: 40),
              child: Column(
                children: [
                  Icon(
                    Icons.podcasts_rounded,
                    size: 56,
                    color: Colors.white.withValues(alpha: 0.25),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Найдите подкаст через iTunes Search или откройте сохранённую подписку',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

String _formatDate(int? epochMs) {
  if (epochMs == null || epochMs <= 0) return 'Дата неизвестна';
  final date = DateTime.fromMillisecondsSinceEpoch(epochMs);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)}';
}

String _formatDuration(int ms) {
  final total = (ms / 1000).round();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: const TextStyle(fontSize: 12)),
    );
  }
}
