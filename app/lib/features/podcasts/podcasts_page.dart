import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../src/rust/api.dart' as rust;
import 'podcasts_controller.dart';

const double _maxContentWidth = 1100;

String _pluralSubscriptions(BuildContext context, int count) {
  final mod10 = count % 10;
  final mod100 = count % 100;
  if (mod10 == 1 && mod100 != 11) {
    return context.trArgs('{0} подписка', [count]);
  }
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
    return context.trArgs('{0} подписки', [count]);
  }
  return context.trArgs('{0} подписок', [count]);
}

String _pluralEpisodes(BuildContext context, int count) {
  final mod10 = count % 10;
  final mod100 = count % 100;
  if (mod10 == 1 && mod100 != 11) {
    return context.trArgs('{0} эпизод', [count]);
  }
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
    return context.trArgs('{0} эпизода', [count]);
  }
  return context.trArgs('{0} эпизодов', [count]);
}

InputDecoration _fieldDecoration(
  BuildContext context, {
  required String label,
  String? hint,
  Widget? prefixIcon,
}) {
  final scheme = Theme.of(context).colorScheme;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final idle = OutlineInputBorder(
    borderRadius: BorderRadius.circular(OmniRadii.lg),
    borderSide: BorderSide(
      color: isDark
          ? Colors.white.withValues(alpha: 0.10)
          : scheme.outlineVariant.withValues(alpha: 0.6),
    ),
  );
  return InputDecoration(
    isDense: true,
    labelText: context.tr(label),
    hintText: hint == null ? null : context.tr(hint),
    prefixIcon: prefixIcon,
    filled: true,
    fillColor: isDark
        ? Colors.white.withValues(alpha: 0.04)
        : scheme.surfaceContainerLow,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
    border: idle,
    enabledBorder: idle,
    focusedBorder: idle.copyWith(
      borderSide: BorderSide(
        color: scheme.primary.withValues(alpha: 0.65),
        width: 1.4,
      ),
    ),
  );
}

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

  Future<void> _showOpmlExport(PodcastsController controller) async {
    final opml = controller.exportOpml();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.xxl),
        ),
        title: Text(dialogContext.tr('OPML подписок')),
        content: SizedBox(
          width: 520,
          child: Container(
            padding: const EdgeInsets.all(OmniSpace.md),
            decoration: BoxDecoration(
              color: Theme.of(dialogContext).colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(OmniRadii.md),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                opml,
                style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace'),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(dialogContext.tr('Закрыть')),
          ),
        ],
      ),
    );
  }

  Future<void> _showOpmlImport(
    BuildContext context,
    PodcastsController controller,
  ) async {
    final input = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.xxl),
        ),
        title: Text(dialogContext.tr('Импорт OPML')),
        content: SizedBox(
          width: 520,
          child: TextField(
            key: const ValueKey('podcasts-opml-import-field'),
            controller: input,
            maxLines: 6,
            decoration: _fieldDecoration(
              dialogContext,
              label: 'OPML',
              hint: '<opml version="2.0"><body><outline xmlUrl="..."/></body></opml>',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(dialogContext.tr('Отмена')),
          ),
          FilledButton(
            key: const ValueKey('podcasts-opml-import-confirm'),
            style: FilledButton.styleFrom(shape: const StadiumBorder()),
            onPressed: () async {
              try {
                await controller.importOpml(input.text.trim());
                if (dialogContext.mounted) Navigator.of(dialogContext).pop();
              } catch (error) {
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(context.trArgs('OPML: {0}', [error]))),
                );
              }
            },
            child: Text(dialogContext.tr('Импортировать')),
          ),
        ],
      ),
    );
    input.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(podcastsControllerProvider);
    final controller = ref.read(podcastsControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final feed = state.feed;
    final showEmpty =
        state.results.isEmpty && state.subscriptions.isEmpty && feed == null;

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
                (constraints.maxWidth - _maxContentWidth) / 2,
              );
              return SingleChildScrollView(
                key: const PageStorageKey('podcasts-scroll'),
                padding: EdgeInsets.fromLTRB(
                  side,
                  OmniSpace.sm,
                  side,
                  OmniSpace.xxxl,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PageHero(
                      icon: Icons.podcasts_rounded,
                      title: context.tr('Подкасты и аудиокниги'),
                      subtitle: context.tr(
                        'iTunes Search, RSS-ленты и офлайн-эпизоды',
                      ),
                      chips: [
                        _HeroStatChip(
                          icon: Icons.subscriptions_rounded,
                          label: _pluralSubscriptions(
                            context,
                            state.subscriptions.length,
                          ),
                        ),
                        if (state.results.isNotEmpty)
                          _HeroStatChip(
                            icon: Icons.travel_explore_rounded,
                            label: context.trArgs('Найдено: {0}', [
                              state.results.length,
                            ]),
                          ),
                        if (state.busy)
                          _HeroStatChip(
                            icon: Icons.hourglass_top_rounded,
                            label: context.tr('Загрузка…'),
                          ),
                      ],
                    ),
                    if (state.error != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: context.tr(state.error!),
                        color: scheme.error,
                        icon: Icons.error_outline_rounded,
                      ),
                    ],
                    if (state.info != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: context.tr(state.info!),
                        color: scheme.primary,
                        icon: Icons.check_circle_outline_rounded,
                      ),
                    ],
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.search_rounded,
                      title: context.tr('Поиск подкастов'),
                      subtitle: context.tr(
                        'Найдите шоу или аудиокнигу в каталоге iTunes и подпишитесь на ленту.',
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final field = TextField(
                                key: const ValueKey('podcasts-query'),
                                controller: _query,
                                textInputAction: TextInputAction.search,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Название подкаста или аудиокниги',
                                  hint: 'Название подкаста или аудиокниги',
                                  prefixIcon: const Icon(
                                    Icons.podcasts_rounded,
                                    size: 20,
                                  ),
                                ),
                                onSubmitted: (_) =>
                                    controller.search(_query.text),
                              );
                              final button = _PrimaryButton(
                                key: const ValueKey('podcasts-search'),
                                onPressed: state.busy
                                    ? null
                                    : () => controller.search(_query.text),
                                icon: Icons.search_rounded,
                                label: context.tr('Найти'),
                              );
                              if (constraints.maxWidth < 520) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    field,
                                    const SizedBox(height: OmniSpace.sm),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: button,
                                    ),
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: field),
                                  const SizedBox(width: OmniSpace.sm),
                                  button,
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _GhostButton(
                                key: const ValueKey('podcasts-opml-export'),
                                onPressed: () => _showOpmlExport(controller),
                                icon: Icons.upload_file_rounded,
                                label: context.tr('Экспорт OPML'),
                              ),
                              _GhostButton(
                                key: const ValueKey('podcasts-opml-import'),
                                onPressed: () =>
                                    _showOpmlImport(context, controller),
                                icon: Icons.download_rounded,
                                label: context.tr('Импорт OPML'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (state.results.isNotEmpty) ...[
                      const SizedBox(height: OmniSpace.lg),
                      _GlassCard(
                        icon: Icons.travel_explore_rounded,
                        title: context.tr('Результаты поиска'),
                        subtitle: context.trArgs('Найдено шоу: {0}', [
                          state.results.length,
                        ]),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final show in state.results)
                              _ShowResultCard(
                                key: ValueKey('podcast-result-${show.id}'),
                                show: show,
                                busy: state.busy,
                                subscribed: controller.isSubscribed(
                                  show.feedUrl,
                                ),
                                onOpen: () => controller.openFeed(show.feedUrl),
                                onSubscribe: () => controller.subscribe(show),
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (state.subscriptions.isNotEmpty) ...[
                      const SizedBox(height: OmniSpace.lg),
                      _GlassCard(
                        icon: Icons.subscriptions_rounded,
                        title: context.tr('Мои подписки'),
                        subtitle: _pluralSubscriptions(
                          context,
                          state.subscriptions.length,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final row in state.subscriptions)
                              _SubscriptionRow(
                                key: ValueKey('podcast-sub-${row['feed_url']}'),
                                title: '${row['title']}',
                                author: '${row['author'] ?? ''}',
                                busy: state.busy,
                                onOpen: () =>
                                    controller.openFeed('${row['feed_url']}'),
                                onUnsubscribe: () => controller.unsubscribe(
                                  '${row['feed_url']}',
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (feed != null) ...[
                      const SizedBox(height: OmniSpace.lg),
                      _FeedHeader(
                        feed: feed,
                        busy: state.busy,
                        subscribed: controller.isSubscribed(feed.show_.feedUrl),
                        onSubscribe: () => controller.subscribeFeed(feed),
                      ),
                      const SizedBox(height: OmniSpace.md),
                      _GlassCard(
                        icon: Icons.queue_music_rounded,
                        title: context.tr('Эпизоды'),
                        subtitle: _pluralEpisodes(
                          context,
                          feed.episodes.length,
                        ),
                        child: feed.episodes.isEmpty
                            ? Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: OmniSpace.lg,
                                ),
                                child: Center(
                                  child: Text(
                                    context.tr('В ленте нет эпизодов'),
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  for (final episode in feed.episodes)
                                    _EpisodeRow(
                                      key: ValueKey(
                                        'podcast-episode-${episode.id}',
                                      ),
                                      episode: episode,
                                      played:
                                          state.episodeStates[episode
                                              .id]?['played'] ==
                                          true,
                                      downloaded:
                                          (state.episodeStates[episode
                                                      .id]?['downloaded_path']
                                                  as String?)
                                              ?.isNotEmpty ==
                                          true,
                                      busy: state.busy,
                                      onPlay: () =>
                                          controller.playEpisode(episode),
                                      onDownload: () =>
                                          controller.downloadEpisode(
                                            feed.show_.feedUrl,
                                            episode,
                                          ),
                                      onTogglePlayed: () =>
                                          controller.setEpisodePlayed(
                                            feed.show_.feedUrl,
                                            episode.id,
                                            !(state.episodeStates[episode
                                                    .id]?['played'] ==
                                                true),
                                          ),
                                    ),
                                ],
                              ),
                      ),
                    ],
                    if (showEmpty) ...[
                      const SizedBox(height: OmniSpace.lg),
                      _GlassCard(
                        icon: Icons.podcasts_rounded,
                        title: context.tr('Начните слушать'),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: OmniSpace.lg,
                          ),
                          child: _EmptyState(
                            icon: Icons.podcasts_rounded,
                            title: context.tr('Подкастов пока нет'),
                            message: context.tr(
                              'Найдите подкаст через iTunes Search или откройте сохранённую подписку',
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _ShowResultCard extends StatelessWidget {
  const _ShowResultCard({
    super.key,
    required this.show,
    required this.busy,
    required this.subscribed,
    required this.onOpen,
    required this.onSubscribe,
  });

  final rust.PodcastShow show;
  final bool busy;
  final bool subscribed;
  final VoidCallback onOpen;
  final VoidCallback onSubscribe;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final info = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Artwork(
          url: show.artworkUrl,
          size: 56,
          fallbackIcon: Icons.podcasts_rounded,
          seed: show.title,
        ),
        const SizedBox(width: OmniSpace.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                show.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  height: 1.25,
                  color: isDark ? Colors.white : scheme.onSurface,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                '${show.author}${show.episodeCount > 0 ? ' · ${context.trArgs('{0} эп.', [show.episodeCount])}' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
    final actions = Wrap(
      spacing: OmniSpace.sm,
      runSpacing: OmniSpace.sm,
      children: [
        _GhostButton(
          key: ValueKey('podcast-open-${show.id}'),
          onPressed: busy ? null : onOpen,
          icon: Icons.rss_feed_rounded,
          label: context.tr('Лента'),
        ),
        if (subscribed)
          _GhostButton(
            key: ValueKey('podcast-subscribe-${show.id}'),
            onPressed: onSubscribe,
            icon: Icons.check_rounded,
            label: context.tr('Подписан'),
          )
        else
          _PrimaryButton(
            key: ValueKey('podcast-subscribe-${show.id}'),
            onPressed: onSubscribe,
            icon: Icons.add_rounded,
            label: context.tr('Подписаться'),
          ),
      ],
    );
    return Container(
      margin: const EdgeInsets.only(bottom: OmniSpace.sm),
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.black.withValues(alpha: 0.05),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 540) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                info,
                const SizedBox(height: OmniSpace.md),
                actions,
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: info),
              const SizedBox(width: OmniSpace.md),
              actions,
            ],
          );
        },
      ),
    );
  }
}

class _SubscriptionRow extends StatelessWidget {
  const _SubscriptionRow({
    super.key,
    required this.title,
    required this.author,
    required this.busy,
    required this.onOpen,
    required this.onUnsubscribe,
  });

  final String title;
  final String author;
  final bool busy;
  final VoidCallback onOpen;
  final VoidCallback onUnsubscribe;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.only(bottom: OmniSpace.sm),
      padding: const EdgeInsets.symmetric(
        horizontal: OmniSpace.md,
        vertical: OmniSpace.sm,
      ),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.black.withValues(alpha: 0.05),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(OmniRadii.md),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  scheme.primary.withValues(alpha: 0.26),
                  scheme.primary.withValues(alpha: 0.08),
                ],
              ),
            ),
            child: Icon(
              Icons.subscriptions_rounded,
              size: 20,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: OmniSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: isDark ? Colors.white : scheme.onSurface,
                  ),
                ),
                if (author.trim().isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    author,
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
          IconButton(
            tooltip: context.tr('Открыть ленту'),
            onPressed: busy ? null : onOpen,
            icon: Icon(Icons.rss_feed_rounded, size: 20, color: scheme.primary),
          ),
          IconButton(
            tooltip: context.tr('Отписаться'),
            onPressed: onUnsubscribe,
            icon: Icon(
              Icons.delete_outline_rounded,
              size: 20,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _FeedHeader extends StatelessWidget {
  const _FeedHeader({
    required this.feed,
    required this.busy,
    required this.subscribed,
    required this.onSubscribe,
  });

  final rust.PodcastFeed feed;
  final bool busy;
  final bool subscribed;
  final VoidCallback onSubscribe;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.all(OmniSpace.lg),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.primary,
              isDark ? 0.40 : 0.24,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              const Color(0xFF1D2B4D),
              isDark ? 0.46 : 0.16,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.secondary,
              isDark ? 0.28 : 0.18,
            )!,
          ],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final header = Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Artwork(
                    url: feed.show_.artworkUrl,
                    size: 84,
                    fallbackIcon: Icons.podcasts_rounded,
                    seed: feed.show_.title,
                  ),
                  const SizedBox(width: OmniSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          feed.show_.title,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                            height: 1.2,
                            color: foreground,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          feed.show_.author,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: foreground.withValues(alpha: 0.78),
                          ),
                        ),
                        if (feed.show_.description.isNotEmpty) ...[
                          const SizedBox(height: OmniSpace.sm),
                          Text(
                            feed.show_.description,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.4,
                              color: foreground.withValues(alpha: 0.80),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              );
              final subscribeButton = subscribed
                  ? null
                  : _PrimaryButton(
                      key: const ValueKey('podcasts-subscribe-feed'),
                      onPressed: busy ? null : onSubscribe,
                      icon: Icons.add_rounded,
                      label: context.tr('Подписаться'),
                    );
              if (constraints.maxWidth < 560) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    header,
                    if (subscribeButton != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      subscribeButton,
                    ],
                  ],
                );
              }
              if (subscribeButton == null) return header;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: header),
                  const SizedBox(width: OmniSpace.md),
                  _PrimaryButton(
                    key: const ValueKey('podcasts-subscribe-feed'),
                    onPressed: busy ? null : onSubscribe,
                    icon: Icons.add_rounded,
                    label: context.tr('Подписаться'),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    super.key,
    required this.episode,
    required this.played,
    required this.downloaded,
    required this.busy,
    required this.onPlay,
    required this.onDownload,
    required this.onTogglePlayed,
  });

  final rust.PodcastEpisode episode;
  final bool played;
  final bool downloaded;
  final bool busy;
  final VoidCallback onPlay;
  final VoidCallback onDownload;
  final VoidCallback onTogglePlayed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final flags = [
      if (played) context.tr('Прослушано'),
      if (downloaded) context.tr('Скачано'),
    ];
    final meta =
        '${_formatDate(context, episode.publishedAtMs)}'
        '${episode.durationMs > BigInt.zero ? ' · ${_formatDuration(episode.durationMs.toInt())}' : ''}'
        '${flags.isEmpty ? '' : ' · ${flags.join(' · ')}'}';
    return Container(
      margin: const EdgeInsets.only(bottom: OmniSpace.sm),
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.black.withValues(alpha: 0.05),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(OmniRadii.pill),
                  onTap: onPlay,
                  child: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          scheme.primary.withValues(
                            alpha: played ? 0.22 : 0.95,
                          ),
                          Color.lerp(
                            scheme.primary,
                            scheme.secondary,
                            0.7,
                          )!.withValues(alpha: played ? 0.14 : 0.95),
                        ],
                      ),
                    ),
                    child: Icon(
                      played ? Icons.check_rounded : Icons.play_arrow_rounded,
                      size: 22,
                      color: played ? scheme.primary : scheme.onPrimary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(OmniRadii.md),
                  onTap: onPlay,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          episode.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            height: 1.25,
                            color: isDark ? Colors.white : scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          meta,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        if (episode.description.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            episode.description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                key: ValueKey('podcast-download-${episode.id}'),
                tooltip: downloaded
                    ? context.tr('Скачано')
                    : context.tr('Скачать эпизод'),
                onPressed: busy || downloaded ? null : onDownload,
                icon: Icon(
                  downloaded
                      ? Icons.download_done_rounded
                      : Icons.download_rounded,
                  size: 20,
                  color: downloaded
                      ? const Color(0xFF34D399)
                      : scheme.onSurfaceVariant,
                ),
              ),
              IconButton(
                key: ValueKey('podcast-played-${episode.id}'),
                tooltip: played
                    ? context.tr('Отметить непрослушанным')
                    : context.tr('Отметить прослушанным'),
                onPressed: onTogglePlayed,
                icon: Icon(
                  played
                      ? Icons.check_box_rounded
                      : Icons.check_box_outline_blank_rounded,
                  size: 20,
                  color: played ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Artwork extends StatelessWidget {
  const _Artwork({
    required this.url,
    required this.size,
    required this.fallbackIcon,
    required this.seed,
  });

  final String? url;
  final double size;
  final IconData fallbackIcon;
  final String seed;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(
      size >= 72 ? OmniRadii.lg : OmniRadii.md,
    );
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: OmniPalette.aurora(_seedColor(seed)),
        ),
      ),
      child: Icon(
        fallbackIcon,
        size: size * 0.42,
        color: Colors.white.withValues(alpha: 0.92),
      ),
    );
    final source = url;
    if (source == null || source.trim().isEmpty) return fallback;
    return ClipRRect(
      borderRadius: radius,
      child: Image.network(
        source,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

Color _seedColor(String seed) {
  const palette = [
    OmniPalette.brandViolet,
    OmniPalette.brandPink,
    OmniPalette.brandTeal,
    Color(0xFFFF9F43),
    Color(0xFF4D96FF),
  ];
  var hash = 0;
  for (final unit in seed.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return palette[hash % palette.length];
}

class _PageHero extends StatelessWidget {
  const _PageHero({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.chips = const [],
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.primary,
              isDark ? 0.42 : 0.28,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              const Color(0xFF1D2B4D),
              isDark ? 0.50 : 0.18,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.secondary,
              isDark ? 0.30 : 0.20,
            )!,
          ],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -22,
            top: -34,
            child: IgnorePointer(
              child: Container(
                width: 140,
                height: 140,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
              ),
            ),
          ),
          Positioned(
            right: 18,
            bottom: -12,
            child: IgnorePointer(
              child: Icon(
                icon,
                size: 104,
                color: Colors.white.withValues(alpha: 0.09),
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
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(
                          alpha: isDark ? 0.14 : 0.42,
                        ),
                      ),
                      child: Icon(icon, size: 20, color: foreground),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                          height: 1.15,
                          color: foreground,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.xs),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 13,
                    color: foreground.withValues(alpha: 0.78),
                  ),
                ),
                if (chips.isNotEmpty) ...[
                  const SizedBox(height: OmniSpace.sm),
                  Wrap(
                    spacing: OmniSpace.xs,
                    runSpacing: OmniSpace.xs,
                    children: chips,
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

class _GlassCard extends StatelessWidget {
  const _GlassCard({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.child,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.all(OmniSpace.lg),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.06)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(OmniRadii.md),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      scheme.primary.withValues(alpha: 0.26),
                      scheme.primary.withValues(alpha: 0.08),
                    ],
                  ),
                ),
                child: Icon(icon, size: 19, color: scheme.primary),
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                        color: foreground,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.lg),
          child,
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      children: [
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                scheme.primary.withValues(alpha: isDark ? 0.35 : 0.22),
                scheme.secondary.withValues(alpha: 0.18),
              ],
            ),
          ),
          child: Icon(icon, size: 30, color: scheme.primary),
        ),
        const SizedBox(height: OmniSpace.md),
        Text(
          title,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w800,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: OmniSpace.xxs),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final radius = OmniRadii.pillAll;
    return Opacity(
      opacity: enabled ? 1 : 0.42,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.primary,
              Color.lerp(scheme.primary, scheme.secondary, 0.75)!,
            ],
          ),
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.30),
                    blurRadius: 18,
                    spreadRadius: -4,
                    offset: const Offset(0, 8),
                  ),
                ]
              : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: radius,
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18, color: scheme.onPrimary),
                    const SizedBox(width: OmniSpace.sm),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      color: scheme.onPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      height: 1.2,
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

class _GhostButton extends StatelessWidget {
  const _GhostButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: foreground,
        disabledForegroundColor: foreground.withValues(alpha: 0.38),
        backgroundColor: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.7),
        side: BorderSide(color: foreground.withValues(alpha: 0.16)),
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        minimumSize: const Size(0, 44),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18),
            const SizedBox(width: OmniSpace.sm),
          ],
          Text(label),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.color, required this.icon});

  final String text;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _formatDate(BuildContext context, int? epochMs) {
  if (epochMs == null || epochMs <= 0) return context.tr('Дата неизвестна');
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
