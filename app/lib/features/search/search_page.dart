import 'dart:async';
import 'dart:convert';
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_intents.dart';
import '../../core/artwork_palette.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../core/providers.dart';
import '../../core/secret_store.dart';
import '../../core/source_labels.dart';
import '../../src/rust/api.dart' as rust;
import '../../widgets/media_tile.dart';
import '../../widgets/omni_artwork.dart';
import '../../widgets/section_shelf.dart';
import '../player/player_controller.dart';
import '../vpn/vpn_controller.dart';

const _suggestions = ['Daft Punk', 'Кино', 'The Weeknd', 'Radiohead'];

class _GenreTile {
  const _GenreTile(this.label, this.seed, this.icon);

  final String label;
  final Color seed;
  final IconData icon;
}

const _genres = <_GenreTile>[
  _GenreTile('Поп', Color(0xFFFF4D8D), Icons.auto_awesome_rounded),
  _GenreTile('Рок', Color(0xFFE0453A), Icons.bolt_rounded),
  _GenreTile('Электроника', Color(0xFF15B8A6), Icons.graphic_eq_rounded),
  _GenreTile('Хип-хоп', Color(0xFFF08A24), Icons.mic_rounded),
  _GenreTile('R&B', Color(0xFF8B5CF6), Icons.nightlife_rounded),
  _GenreTile('Джаз', Color(0xFF2F6FED), Icons.piano_rounded),
  _GenreTile('Классика', Color(0xFFB08D57), Icons.music_note_rounded),
  _GenreTile('Инди', Color(0xFF22A565), Icons.explore_rounded),
  _GenreTile('Русское', Color(0xFF5267E8), Icons.public_rounded),
];

/// In-memory recent searches backed by the existing `settings` table so the
/// list survives restarts without introducing a new settings field.
class RecentSearchesController extends Notifier<List<String>> {
  static const storageKey = 'search.recent';
  static const _limit = 8;

  @override
  List<String> build() => const [];

  Future<void> load() async {
    try {
      final raw = await ref.read(appDatabaseProvider).getSetting(storageKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final items = decoded
          .whereType<String>()
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .take(_limit)
          .toList();
      state = items;
    } catch (error) {
      // Corrupt or unavailable recent-search cache is ignored.
      debugPrint(
        'OmniMusic: recent search load skipped (${error.runtimeType})',
      );
    }
  }

  Future<void> add(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return;
    final next = [
      clean,
      ...state.where((entry) => entry.toLowerCase() != clean.toLowerCase()),
    ].take(_limit).toList();
    state = next;
    await _persist();
  }

  Future<void> clear() async {
    if (state.isEmpty) return;
    state = const [];
    await _persist();
  }

  Future<void> _persist() async {
    try {
      await ref
          .read(appDatabaseProvider)
          .setSetting(storageKey, jsonEncode(state));
    } catch (error) {
      // Persistence is best-effort; the in-memory list still applies.
      debugPrint(
        'OmniMusic: recent search persist skipped (${error.runtimeType})',
      );
    }
  }
}

final recentSearchesProvider =
    NotifierProvider<RecentSearchesController, List<String>>(
      RecentSearchesController.new,
    );

class _SearchHit {
  const _SearchHit({required this.track, required this.isSubsonic});

  final rust.CanonicalTrack track;
  final bool isSubsonic;
}

class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  String _subsonicBase = '';
  String _subsonicUser = '';
  String _subsonicPassword = '';
  List<_SearchHit> _results = const [];
  bool _loading = false;
  String? _error;
  String? _notice;
  String? _searchedFor;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await ref.read(recentSearchesProvider.notifier).load();
      if (!mounted) return;
      await _reloadSubsonic();
    });
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _reloadSubsonic() async {
    try {
      final secrets = ref.read(secretStoreProvider);
      final base = (await secrets.read('subsonic.baseUrl') ?? '').trim();
      final user = (await secrets.read('subsonic.username') ?? '').trim();
      final pass = await secrets.read('subsonic.password') ?? '';
      if (!mounted) return;
      _subsonicBase = base;
      _subsonicUser = user;
      _subsonicPassword = pass;
    } catch (error) {
      // Secure storage may be unavailable before the platform channel is ready.
      debugPrint(
        'OmniMusic: subsonic credentials load skipped (${error.runtimeType})',
      );
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChanged);
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    return (
      proxyPort == null ? rust.VpnMode.directOnly : rust.VpnMode.auto,
      proxyPort,
    );
  }

  Future<void> _search() async {
    final query = _controller.text.trim();
    if (query.isEmpty || _loading) return;
    unawaited(ref.read(recentSearchesProvider.notifier).add(query));
    setState(() {
      _loading = true;
      _error = null;
      _notice = null;
      _searchedFor = query;
      _results = const [];
    });
    final (mode, proxyPort) = _route();
    final bridge = ref.read(coreBridgeProvider);
    final db = ref.read(appDatabaseProvider);
    await _reloadSubsonic();
    final hasSubsonic = _subsonicBase.isNotEmpty && _subsonicUser.isNotEmpty;

    final collected = <_SearchHit>[];
    final seenIds = <String>{};
    final seenKeys = <String>{};
    final notes = <String>[];
    var anyProviderOk = false;
    var catalogFailed = false;

    void addTracks(List<rust.CanonicalTrack> tracks, {bool subsonic = false}) {
      for (final track in tracks) {
        final key =
            '${track.title.trim().toLowerCase()}|'
            '${track.artists.join(',').trim().toLowerCase()}';
        if (seenIds.contains(track.id) || seenKeys.contains(key)) continue;
        seenIds.add(track.id);
        seenKeys.add(key);
        collected.add(_SearchHit(track: track, isSubsonic: subsonic));
      }
    }

    Future<void> runCatalog() async {
      try {
        final response = await bridge.catalogSearch(
          query: query,
          limit: 30,
          mode: mode,
          socksPort: proxyPort,
          includeYtm: true,
        );
        final responseOk =
            response.tracks.isNotEmpty ||
            response.providersOk.isNotEmpty ||
            response.providerErrors.isEmpty;
        if (responseOk) {
          anyProviderOk = true;
        } else {
          catalogFailed = true;
        }
        addTracks(response.tracks);
        for (final track in response.tracks.take(30)) {
          try {
            await db.saveTrackSearchCache(
              trackKey:
                  '${track.title.trim().toLowerCase()}|'
                  '${track.artists.join(',').trim().toLowerCase()}',
              title: track.title,
              artist: track.artists.isEmpty ? '' : track.artists.first,
            );
          } catch (error) {
            debugPrint('OmniMusic: search cache write skipped: $error');
          }
        }
      } catch (error) {
        debugPrint('OmniMusic: catalog search failed: $error');
        catalogFailed = true;
      }
    }

    Future<void> runSubsonic() async {
      if (!hasSubsonic) return;
      try {
        final tracks = await bridge.opensubsonicSearch(
          baseUrl: _subsonicBase,
          username: _subsonicUser,
          password: _subsonicPassword,
          query: query,
          limit: 20,
          mode: mode,
          socksPort: proxyPort,
        );
        anyProviderOk = true;
        addTracks(tracks, subsonic: true);
      } catch (error) {
        debugPrint(
          'OmniMusic: OpenSubsonic search failed (${error.runtimeType})',
        );
        notes.add(
          'OpenSubsonic сейчас недоступен — показаны результаты остальных источников.',
        );
      }
    }

    await Future.wait([runCatalog(), runSubsonic()]);

    if (collected.isEmpty) {
      try {
        final fallback = await bridge.ytmSearch(
          query: query,
          limit: 20,
          mode: mode,
          socksPort: proxyPort,
        );
        anyProviderOk = true;
        addTracks(fallback);
      } catch (error) {
        debugPrint('OmniMusic: YTM search fallback failed: $error');
        // Catalog and fallback both failed; try the TTL-search cache below.
      }
    }

    if (collected.isEmpty) {
      try {
        final cached = await db.searchCachedTracks(query: query, limit: 20);
        if (cached.isNotEmpty) {
          anyProviderOk = true;
          addTracks(cached);
          notes.add('Офлайн-результаты из локального кэша поиска.');
          await db.pruneTrackSearchCache();
        }
      } catch (error) {
        debugPrint('OmniMusic: search cache read skipped: $error');
      }
    }

    if (catalogFailed && collected.isNotEmpty) {
      notes.add('Часть источников временно недоступна.');
    }

    String? error;
    if (collected.isEmpty && !anyProviderOk) {
      error = 'Не удалось выполнить поиск. Проверьте подключение и попробуйте ещё раз.';
    }

    if (!mounted) return;
    setState(() {
      _loading = false;
      _results = collected;
      _error = error;
      _notice = notes.isEmpty
          ? null
          : notes.map((note) => context.tr(note)).join(' ');
    });
  }

  Future<void> _runSuggestion(String query) async {
    _controller.text = query;
    await _search();
  }

  void _clearSearch() {
    _controller.clear();
    setState(() {
      _results = const [];
      _error = null;
      _notice = null;
      _searchedFor = null;
      _loading = false;
    });
    _focus.requestFocus();
  }

  PlayerQueueItem _queueItemFor(_SearchHit hit) {
    final track = hit.track;
    if (hit.isSubsonic) {
      return PlayerQueueItem.fromSubsonicTrack(
        track,
        baseUrl: _subsonicBase,
        username: _subsonicUser,
        password: _subsonicPassword,
      );
    }
    if (track.localPath != null && track.localPath!.isNotEmpty) {
      return PlayerQueueItem.fromLocalTrack(track, context: 'search');
    }
    return PlayerQueueItem.fromCatalogTrack(track, context: 'search');
  }

  Future<void> _play(_SearchHit hit) async {
    final player = ref.read(playerControllerProvider.notifier);
    // Queue the whole result set from the tapped entry so next/previous and auto-advance work.
    final queue = [for (final h in _results) _queueItemFor(h)];
    var startIndex = _results.indexWhere(
      (h) => h.track.id == hit.track.id && h.isSubsonic == hit.isSubsonic,
    );
    if (startIndex < 0) {
      startIndex = 0;
      queue.insert(0, _queueItemFor(hit));
    }
    try {
      await player.playQueue(queue, startIndex: startIndex);
      final playbackError = ref.read(playerControllerProvider).error;
      if (playbackError != null && playbackError.trim().isNotEmpty) {
        throw StateError(playbackError);
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            context.trArgs('Не удалось воспроизвести: {0}', [error]),
          ),
        ),
      );
    }
  }

  static String _sourceLabel(rust.CanonicalTrack track) =>
      sourceLabelForHints(track.sourceHints, localPath: track.localPath);

  String _sourceFor(_SearchHit hit) =>
      hit.isSubsonic ? 'OpenSubsonic' : _sourceLabel(hit.track);

  Widget _suggestionsWrap({String keyPrefix = 'search-suggestion'}) {
    return Wrap(
      spacing: OmniSpace.sm,
      runSpacing: OmniSpace.sm,
      alignment: WrapAlignment.center,
      children: [
        for (final suggestion in _suggestions)
          ActionChip(
            key: ValueKey('$keyPrefix-$suggestion'),
            avatar: const Icon(Icons.search_rounded, size: 16),
            label: Text(suggestion),
            onPressed: _loading ? null : () => _runSuggestion(suggestion),
          ),
      ],
    );
  }

  Widget _recentWrap(List<String> recent) {
    if (recent.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              context.tr('Недавние запросы'),
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: OmniSpace.xxs),
            IconButton(
              key: const ValueKey('search-recent-clear'),
              tooltip: context.tr('Очистить историю поиска'),
              visualDensity: VisualDensity.compact,
              onPressed: () =>
                  ref.read(recentSearchesProvider.notifier).clear(),
              icon: const Icon(Icons.close_rounded, size: 16),
            ),
          ],
        ),
        Wrap(
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.sm,
          alignment: WrapAlignment.center,
          children: [
            for (final query in recent)
              ActionChip(
                key: ValueKey('search-recent-$query'),
                avatar: const Icon(Icons.history_rounded, size: 16),
                label: Text(query),
                onPressed: _loading ? null : () => _runSuggestion(query),
              ),
          ],
        ),
        const SizedBox(height: OmniSpace.lg),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(pendingSearchQueryProvider, (previous, next) {
      if (next == null || next.trim().isEmpty) return;
      _controller.text = next.trim();
      ref.read(pendingSearchQueryProvider.notifier).consume();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _search();
      });
    });
    final player = ref.watch(playerControllerProvider);
    final recent = ref.watch(recentSearchesProvider);
    final paletteSeed =
        ref.watch(artworkPaletteProvider) ?? OmniPalette.brandViolet;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final hasQuery = _searchedFor != null;
    final fieldFill = isDark
        ? const Color(0xFF0D121C)
        : scheme.surfaceContainerLow;
    final fieldBorder = _focus.hasFocus
        ? scheme.primary.withValues(alpha: 0.55)
        : (isDark
              ? Colors.white.withValues(alpha: 0.08)
              : scheme.outlineVariant.withValues(alpha: 0.35));
    final hasResults = !_loading && _results.isNotEmpty;
    // A single hit is rendered as a regular result row; the editorial top card only
    // appears when there is something to compare it against.
    final topHit = hasResults && _results.length > 1 ? _results.first : null;

    return CustomScrollView(
      key: const PageStorageKey('search-scroll'),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            OmniSpace.xxl,
            OmniSpace.xl,
            OmniSpace.xxl,
            OmniSpace.sm,
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('Поиск'),
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.9,
                    height: 1.1,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: OmniSpace.xxs),
                Text(
                  context.tr('Треки, исполнители и альбомы из всех источников'),
                  style: TextStyle(
                    fontSize: 13.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: OmniSpace.md),
                OmniGlass(
                  borderRadius: BorderRadius.circular(24),
                  blurSigma: 18,
                  padding: EdgeInsets.zero,
                  color: fieldFill.withValues(alpha: isDark ? 0.72 : 0.86),
                  borderColor: fieldBorder,
                  shadows: _focus.hasFocus
                      ? [
                          BoxShadow(
                            color: scheme.primary.withValues(alpha: 0.16),
                            blurRadius: 20,
                            offset: const Offset(0, 6),
                          ),
                        ]
                      : null,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 60),
                    alignment: Alignment.center,
                    child: TextField(
                      key: const ValueKey('search-field'),
                      controller: _controller,
                      focusNode: _focus,
                      textInputAction: TextInputAction.search,
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _search(),
                      style: TextStyle(fontSize: 15.5, color: scheme.onSurface),
                      decoration: InputDecoration(
                        hintText: context.tr('Трек, исполнитель или альбом'),
                        hintStyle: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 14.5,
                        ),
                        prefixIcon: Icon(
                          Icons.search_rounded,
                          color: scheme.onSurfaceVariant,
                        ),
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_controller.text.isNotEmpty)
                              IconButton(
                                key: const ValueKey('search-clear'),
                                tooltip: context.tr('Очистить'),
                                onPressed: _clearSearch,
                                icon: Icon(
                                  Icons.close_rounded,
                                  size: 20,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            IconButton(
                              key: const ValueKey('search-submit'),
                              tooltip: context.tr('Найти'),
                              onPressed: _loading ? null : _search,
                              icon: _loading
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Icon(
                                      Icons.arrow_forward_rounded,
                                      color: scheme.primary,
                                    ),
                            ),
                          ],
                        ),
                        filled: false,
                        isDense: true,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 18,
                        ),
                      ),
                    ),
                  ),
                ),
                if (recent.isNotEmpty &&
                    (_loading || hasResults || _error != null))
                  Padding(
                    padding: const EdgeInsets.only(top: OmniSpace.md),
                    child: _recentWrap(recent),
                  ),
              ],
            ),
          ),
        ),
        if (_notice != null)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              OmniSpace.xxl,
              OmniSpace.xs,
              OmniSpace.xxl,
              OmniSpace.xs,
            ),
            sliver: SliverToBoxAdapter(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: OmniSpace.md,
                  vertical: OmniSpace.sm,
                ),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(OmniRadii.md),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: OmniSpace.sm),
                    Expanded(
                      child: Text(
                        _notice!,
                        key: const ValueKey('search-notice'),
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (_loading)
          SliverPadding(
            padding: const EdgeInsets.only(top: OmniSpace.md),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const OmniSkeletonList(itemCount: 5),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: OmniSpace.xxl,
                    ),
                    child: Text(
                      context.tr('Ищем по каталогам…'),
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (!_loading && _error != null)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              OmniSpace.xl,
              OmniSpace.md,
              OmniSpace.xl,
              OmniSpace.md,
            ),
            sliver: SliverToBoxAdapter(
              child: Container(
                key: const ValueKey('search-error'),
                padding: const EdgeInsets.all(OmniSpace.lg),
                decoration: BoxDecoration(
                  color: scheme.errorContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(OmniRadii.xl),
                  border: Border.all(
                    color: scheme.error.withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.wifi_off_rounded,
                          color: scheme.error,
                          size: 22,
                        ),
                        const SizedBox(width: OmniSpace.md),
                        Expanded(
                          child: Text(
                            context.tr(_error!),
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.35,
                              color: scheme.onErrorContainer,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.md),
                    FilledButton.tonalIcon(
                      key: const ValueKey('search-retry'),
                      onPressed: _search,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(context.tr('Повторить')),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (topHit != null)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              OmniSpace.xl,
              OmniSpace.sm,
              OmniSpace.xl,
              OmniSpace.xs,
            ),
            sliver: SliverToBoxAdapter(
              child: _TopResultCard(
                hit: topHit,
                source: _sourceFor(topHit),
                seed: paletteSeed,
                highlighted: player.current?.track?.id == topHit.track.id,
                onPlay: () => _play(topHit),
              ),
            ),
          ),
        if (hasResults) ...[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              OmniSpace.xxl,
              OmniSpace.md,
              OmniSpace.xxl,
              OmniSpace.sm,
            ),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      context.tr('Результаты'),
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  Text(
                    context.trArgs('{0} треков', [_results.length]),
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              OmniSpace.xl,
              OmniSpace.xs,
              OmniSpace.xl,
              OmniSpace.xl,
            ),
            sliver: SliverList.builder(
              itemCount: topHit != null ? _results.length - 1 : _results.length,
              itemBuilder: (context, index) {
                final hit = _results[index + (topHit != null ? 1 : 0)];
                final track = hit.track;
                final subtitle = [
                  if (track.artists.isNotEmpty)
                    track.artists.join(', ')
                  else
                    context.tr('Неизвестный исполнитель'),
                  if (track.album != null && track.album!.isNotEmpty)
                    track.album!,
                ].join(' · ');
                final source = _sourceFor(hit);
                return MediaTile(
                  key: ValueKey('search-result-${track.id}'),
                  coverUrl: track.coverUrl,
                  title: track.title,
                  subtitle: subtitle,
                  badges: [
                    source,
                    if (track.isExplicit) 'Explicit',
                    if (!hit.isSubsonic && track.hasCleanVersion) 'Clean',
                  ],
                  trailingText: track.durationMs > BigInt.zero
                      ? formatDuration(
                          Duration(milliseconds: track.durationMs.toInt()),
                        )
                      : null,
                  highlighted: player.current?.track?.id == track.id,
                  onTap: () => _play(hit),
                );
              },
            ),
          ),
        ],
        if (!_loading && _error == null && _results.isEmpty)
          SliverLayoutBuilder(
            builder: (context, constraints) {
              final remaining =
                  (constraints.viewportMainAxisExtent -
                          constraints.precedingScrollExtent)
                      .clamp(0.0, double.infinity);
              return SliverToBoxAdapter(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: remaining),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      OmniSpace.xxl,
                      OmniSpace.xs,
                      OmniSpace.xxl,
                      OmniSpace.xxl,
                    ),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 560),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Center(
                              child: Container(
                                width: 56,
                                height: 56,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: OmniPalette.heroGradient(
                                    paletteSeed,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: OmniPalette.vivid(paletteSeed)
                                          .withValues(alpha: 0.30),
                                      blurRadius: 20,
                                      spreadRadius: -6,
                                      offset: const Offset(0, 6),
                                    ),
                                  ],
                                ),
                                child: const Icon(
                                  Icons.search_rounded,
                                  size: 26,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            const SizedBox(height: OmniSpace.sm),
                            Text(
                              hasQuery
                                  ? context.trArgs(
                                      'По запросу «{0}» ничего не найдено',
                                      [_searchedFor],
                                    )
                                  : context.tr('Найдите любую музыку'),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.4,
                                color: scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: OmniSpace.xs),
                            Text(
                              hasQuery
                                  ? context.tr(
                                      'Попробуйте изменить запрос или выберите один из вариантов.',
                                    )
                                  : context.tr(
                                      'Треки, исполнители и альбомы из каталога, YouTube Music и ваших источников — в одной выдаче.',
                                    ),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 13,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: OmniSpace.md),
                            if (!hasQuery) _recentWrap(recent),
                            if (!hasQuery) ...[
                              Text(
                                context.tr('Популярные запросы'),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: OmniSpace.sm),
                            ],
                            _suggestionsWrap(),
                            if (!hasQuery) ...[
                              const SizedBox(height: OmniSpace.xl),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      context.tr('Жанры и настроения'),
                                      style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: -0.2,
                                        color: scheme.onSurface,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    context.tr('Нажмите, чтобы искать'),
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: OmniSpace.sm),
                              _GenresBrowse(
                                onSelected: (label) => _runSuggestion(label),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

class _TopResultCard extends StatelessWidget {
  const _TopResultCard({
    required this.hit,
    required this.source,
    required this.seed,
    required this.highlighted,
    required this.onPlay,
  });

  final _SearchHit hit;
  final String source;
  final Color seed;
  final bool highlighted;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final track = hit.track;
    final artists = track.artists.isEmpty
        ? context.tr('Неизвестный исполнитель')
        : track.artists.join(', ');
    final fill = isDark ? const Color(0xFF0C111C) : scheme.surfaceContainerLow;
    final vivid = OmniPalette.vivid(seed);
    final secondary = OmniPalette.shift(seed, 42);
    final radius = BorderRadius.circular(24);
    final gradientColors = isDark
        ? [
            Color.lerp(fill, vivid, 0.55)!,
            Color.lerp(fill, secondary, 0.24)!,
            fill.withValues(alpha: 0.94),
          ]
        : [
            Color.lerp(scheme.surfaceContainerLow, vivid, 0.24)!,
            Color.lerp(scheme.surfaceContainerLow, secondary, 0.12)!,
            scheme.surfaceContainerLow,
          ];

    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: isDark ? 0.16 : 0.55),
                borderRadius: OmniRadii.pillAll,
                border: Border.all(
                  color: Colors.white.withValues(alpha: isDark ? 0.20 : 0.5),
                ),
              ),
              child: Text(
                context.tr('Лучший результат'),
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.4,
                  color: isDark ? Colors.white : scheme.onSurface,
                ),
              ),
            ),
            const SizedBox(width: OmniSpace.xs),
            Flexible(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.08),
                  borderRadius: OmniRadii.pillAll,
                ),
                child: Text(
                  source,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.86)
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: OmniSpace.xs),
        Text(
          track.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.w800,
            height: 1.18,
            letterSpacing: -0.3,
            color: isDark ? Colors.white : scheme.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          artists,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            color: isDark
                ? Colors.white.withValues(alpha: 0.78)
                : scheme.onSurfaceVariant,
          ),
        ),
      ],
    );

    final playButton = FilledButton.icon(
      key: const ValueKey('search-top-play'),
      onPressed: onPlay,
      style: FilledButton.styleFrom(
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
      icon: const Icon(Icons.play_arrow_rounded, size: 22),
      label: Text(context.tr('Слушать')),
    );

    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Material(
          key: ValueKey('search-result-${track.id}'),
          color: Colors.transparent,
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: gradientColors,
                stops: const [0.0, 0.55, 1.0],
              ),
              border: Border.all(
                color: highlighted
                    ? scheme.primary.withValues(alpha: 0.60)
                    : Colors.white.withValues(alpha: isDark ? 0.10 : 0.35),
              ),
            ),
            child: InkWell(
              onTap: onPlay,
              borderRadius: radius,
              child: Stack(
                children: [
                  Positioned(
                    right: -40,
                    top: -60,
                    child: IgnorePointer(
                      child: Container(
                        width: 180,
                        height: 180,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [
                              vivid.withValues(alpha: isDark ? 0.42 : 0.24),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(OmniSpace.lg),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        if (constraints.maxWidth < 440) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  OmniArtwork(
                                    url: track.coverUrl,
                                    size: 76,
                                    radius: 20,
                                    fallbackIcon: Icons.music_note_rounded,
                                  ),
                                  const SizedBox(width: OmniSpace.md),
                                  Expanded(child: info),
                                ],
                              ),
                              const SizedBox(height: OmniSpace.md),
                              SizedBox(
                                width: double.infinity,
                                child: playButton,
                              ),
                            ],
                          );
                        }
                        return Row(
                          children: [
                            OmniArtwork(
                              url: track.coverUrl,
                              size: 88,
                              radius: 20,
                              fallbackIcon: Icons.music_note_rounded,
                            ),
                            const SizedBox(width: OmniSpace.lg),
                            Expanded(child: info),
                            const SizedBox(width: OmniSpace.md),
                            playButton,
                          ],
                        );
                      },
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

class _GenresBrowse extends StatelessWidget {
  const _GenresBrowse({required this.onSelected});

  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final genres = [
      for (final genre in _genres)
        _GenreTile(context.tr(genre.label), genre.seed, genre.icon),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        const spacing = OmniSpace.sm + 2;
        final width = constraints.maxWidth;
        final half = (width - spacing) / 2;
        final odd = genres.length.isOdd;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (var i = 0; i < genres.length; i++)
              SizedBox(
                width: odd && i == genres.length - 1 ? width : half,
                height: 70,
                child: _GenreCard(
                  key: ValueKey('search-genre-${genres[i].label}'),
                  genre: genres[i],
                  onTap: () => onSelected(genres[i].label),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _GenreCard extends StatefulWidget {
  const _GenreCard({super.key, required this.genre, required this.onTap});

  final _GenreTile genre;
  final VoidCallback onTap;

  @override
  State<_GenreCard> createState() => _GenreCardState();
}

class _GenreCardState extends State<_GenreCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final genre = widget.genre;
    final radius = BorderRadius.circular(OmniRadii.xl);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedScale(
        scale: _hovered ? 1.02 : 1.0,
        duration: OmniMotion.fast,
        curve: OmniMotion.emphasized,
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: OmniPalette.heroGradient(genre.seed),
            ),
            child: InkWell(
              onTap: widget.onTap,
              borderRadius: radius,
              child: Stack(
                children: [
                  Positioned(
                    right: -6,
                    bottom: -14,
                    child: IgnorePointer(
                      child: Icon(
                        genre.icon,
                        size: 82,
                        color: Colors.white.withValues(alpha: 0.18),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 12,
                    top: 12,
                    child: IgnorePointer(
                      child: Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white.withValues(alpha: 0.18),
                        ),
                        child: Icon(
                          genre.icon,
                          size: 14,
                          color: Colors.white.withValues(alpha: 0.92),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      OmniSpace.md,
                      0,
                      OmniSpace.md,
                      0,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        genre.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                          color: Colors.white,
                        ),
                      ),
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
