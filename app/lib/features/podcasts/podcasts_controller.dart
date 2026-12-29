import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../player/player_controller.dart';
import '../vpn/vpn_controller.dart';

class PodcastsState {
  const PodcastsState({
    this.results = const [],
    this.subscriptions = const [],
    this.feed,
    this.episodeStates = const {},
    this.busy = false,
    this.error,
    this.info,
  });

  final List<rust.PodcastShow> results;
  final List<Map<String, Object?>> subscriptions;
  final rust.PodcastFeed? feed;
  final Map<String, Map<String, Object?>> episodeStates;
  final bool busy;
  final String? error;
  final String? info;

  PodcastsState copyWith({
    List<rust.PodcastShow>? results,
    List<Map<String, Object?>>? subscriptions,
    rust.PodcastFeed? feed,
    bool clearFeed = false,
    Map<String, Map<String, Object?>>? episodeStates,
    bool? busy,
    String? error,
    String? info,
    bool clearMessages = false,
  }) => PodcastsState(
    results: results ?? this.results,
    subscriptions: subscriptions ?? this.subscriptions,
    feed: clearFeed ? null : (feed ?? this.feed),
    episodeStates: episodeStates ?? this.episodeStates,
    busy: busy ?? this.busy,
    error: clearMessages ? null : (error ?? this.error),
    info: clearMessages ? null : (info ?? this.info),
  );
}

class PodcastsController extends Notifier<PodcastsState> {
  late CoreBridge _bridge;

  @override
  PodcastsState build() {
    _bridge = ref.watch(coreBridgeProvider);
    return const PodcastsState();
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    return (
      proxyPort == null ? rust.VpnMode.directOnly : rust.VpnMode.auto,
      proxyPort,
    );
  }

  Future<void> loadSubscriptions() async {
    try {
      final rows = await ref.read(appDatabaseProvider).podcastSubscriptions();
      state = state.copyWith(subscriptions: rows);
    } catch (error) {
      state = state.copyWith(error: 'Подкасты: $error');
    }
  }

  Future<void> search(String query) async {
    final text = query.trim();
    if (text.isEmpty) return;
    state = state.copyWith(busy: true, clearMessages: true, results: const []);
    try {
      final (mode, proxyPort) = _route();
      final results = await _bridge.podcastSearch(
        query: text,
        limit: 20,
        mode: mode,
        socksPort: proxyPort,
      );
      state = state.copyWith(
        busy: false,
        results: results,
        info: results.isEmpty
            ? 'Подкасты не найдены'
            : 'Найдено: ${results.length}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Поиск подкастов: $error');
    }
  }

  Future<void> openFeed(String feedUrl, {bool showFeed = true}) async {
    state = state.copyWith(busy: true, clearMessages: true);
    try {
      final (mode, proxyPort) = _route();
      final feed = await _bridge.podcastFetchFeed(
        feedUrl: feedUrl,
        mode: mode,
        socksPort: proxyPort,
      );
      final db = ref.read(appDatabaseProvider);
      await db.touchPodcastSubscription(feedUrl);
      final episodeStates = await db.podcastEpisodeStates(feedUrl);
      state = state.copyWith(
        busy: false,
        feed: showFeed ? feed : state.feed,
        episodeStates: episodeStates,
        info: 'Эпизодов: ${feed.episodes.length}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Лента подкаста: $error');
    }
  }

  Future<void> subscribe(rust.PodcastShow show) async {
    final db = ref.read(appDatabaseProvider);
    await db.savePodcastSubscription(
      feedUrl: show.feedUrl,
      title: show.title,
      author: show.author,
      artworkUrl: show.artworkUrl,
      description: show.description,
    );
    await loadSubscriptions();
    state = state.copyWith(info: 'Подписка добавлена: ${show.title}');
  }

  Future<void> subscribeFeed(rust.PodcastFeed feed) async {
    final show = feed.show_;
    await ref
        .read(appDatabaseProvider)
        .savePodcastSubscription(
          feedUrl: show.feedUrl,
          title: show.title,
          author: show.author,
          artworkUrl: show.artworkUrl,
          description: show.description,
        );
    await loadSubscriptions();
    state = state.copyWith(info: 'Подписка добавлена: ${show.title}');
  }

  Future<void> unsubscribe(String feedUrl) async {
    await ref.read(appDatabaseProvider).deletePodcastSubscription(feedUrl);
    await loadSubscriptions();
    if (state.feed?.show_.feedUrl == feedUrl) {
      state = state.copyWith(clearFeed: true, info: 'Подписка удалена');
    } else {
      state = state.copyWith(info: 'Подписка удалена');
    }
  }

  bool isSubscribed(String feedUrl) =>
      state.subscriptions.any((row) => row['feed_url'] == feedUrl);

  Future<void> playEpisode(rust.PodcastEpisode episode) async {
    final downloaded =
        state.episodeStates[episode.id]?['downloaded_path'] as String?;
    final audioUrl =
        downloaded != null &&
            downloaded.isNotEmpty &&
            File(downloaded).existsSync()
        ? Uri.file(downloaded).toString()
        : episode.audioUrl;
    await ref
        .read(playerControllerProvider.notifier)
        .playPodcastEpisode(
          id: episode.id,
          title: episode.title,
          showTitle: episode.showTitle,
          audioUrl: audioUrl,
          artworkUrl: episode.artworkUrl,
          durationMs: episode.durationMs.toInt(),
        );
    state = state.copyWith(info: 'Воспроизведение: ${episode.title}');
  }

  /// Exports current subscriptions as OPML 2.0.
  String exportOpml() {
    final shows = <rust.PodcastShow>[
      for (final row in state.subscriptions)
        rust.PodcastShow(
          id: 'feed:${row['feed_url']}',
          title: '${row['title'] ?? 'Podcast'}',
          author: '${row['author'] ?? ''}',
          feedUrl: '${row['feed_url']}',
          artworkUrl: row['artwork_url'] as String?,
          description: '${row['description'] ?? ''}',
          episodeCount: 0,
        ),
    ];
    return _bridge.podcastExportOpml(shows: shows);
  }

  /// Parses OPML and saves outlines as subscriptions; returns imported count.
  Future<int> importOpml(String xml) async {
    final shows = _bridge.podcastParseOpml(xml: xml);
    final db = ref.read(appDatabaseProvider);
    for (final show in shows) {
      await db.savePodcastSubscription(
        feedUrl: show.feedUrl,
        title: show.title,
        author: show.author,
        artworkUrl: show.artworkUrl,
        description: show.description,
      );
    }
    await loadSubscriptions();
    state = state.copyWith(info: 'Импортировано подписок: ${shows.length}');
    return shows.length;
  }

  /// Downloads an episode enclosure into app storage and remembers its local path.
  Future<String?> downloadEpisode(
    String feedUrl,
    rust.PodcastEpisode episode,
  ) async {
    state = state.copyWith(busy: true, clearMessages: true);
    try {
      final root = ref.read(storageRootProvider);
      final safeId = episode.id.replaceAll(RegExp(r'[^\w.-]'), '_');
      final path = p.join(root, 'podcasts', '$safeId.mp3');
      final (mode, proxyPort) = _route();
      final written = await _bridge.podcastDownloadEpisode(
        audioUrl: episode.audioUrl,
        destPath: path,
        mode: mode,
        socksPort: proxyPort,
      );
      final db = ref.read(appDatabaseProvider);
      await db.savePodcastEpisodeState(
        feedUrl: feedUrl,
        episodeId: episode.id,
        downloadedPath: path,
      );
      final states = await db.podcastEpisodeStates(feedUrl);
      state = state.copyWith(
        busy: false,
        episodeStates: states,
        info:
            'Скачано: ${episode.title} (${(written.toInt() / 1024).round()} КБ)',
      );
      return path;
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Скачивание эпизода: $error');
      return null;
    }
  }

  /// Marks an episode as listened/unlistened.
  Future<void> setEpisodePlayed(
    String feedUrl,
    String episodeId,
    bool played,
  ) async {
    final db = ref.read(appDatabaseProvider);
    await db.savePodcastEpisodeState(
      feedUrl: feedUrl,
      episodeId: episodeId,
      played: played,
      positionMs: played ? 0 : null,
    );
    final states = await db.podcastEpisodeStates(feedUrl);
    state = state.copyWith(episodeStates: states);
  }
}

final podcastsControllerProvider =
    NotifierProvider<PodcastsController, PodcastsState>(PodcastsController.new);
