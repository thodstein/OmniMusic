import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_intents.dart';
import '../../core/core_bridge.dart';
import '../../core/secret_store.dart';
import '../../src/rust/api.dart' as rust;
import '../../widgets/media_tile.dart';
import '../player/player_controller.dart';
import '../vpn/vpn_controller.dart';

enum SearchProvider { youtube, catalog, subsonic }

class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  final TextEditingController _subsonicBase = TextEditingController();
  final TextEditingController _subsonicUser = TextEditingController();
  final TextEditingController _subsonicPassword = TextEditingController();
  SearchProvider _provider = SearchProvider.youtube;
  List<rust.CanonicalTrack> _results = const [];
  List<String> _providersOk = const [];
  List<String> _providerErrors = const [];
  bool _loading = false;
  String? _error;
  String? _searchedFor;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadSubsonic());
  }

  Future<void> _loadSubsonic() async {
    try {
      final secrets = ref.read(secretStoreProvider);
      final base = await secrets.read('subsonic.baseUrl') ?? '';
      final user = await secrets.read('subsonic.username') ?? '';
      final pass = await secrets.read('subsonic.password') ?? '';
      if (!mounted) return;
      if (base.isNotEmpty) _subsonicBase.text = base;
      if (user.isNotEmpty) _subsonicUser.text = user;
      if (pass.isNotEmpty) _subsonicPassword.text = pass;
    } catch (_) {
      // Secure storage may be unavailable before the platform channel is ready.
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _subsonicBase.dispose();
    _subsonicUser.dispose();
    _subsonicPassword.dispose();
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
    setState(() {
      _loading = true;
      _error = null;
      _searchedFor = query;
      _results = const [];
      _providersOk = const [];
      _providerErrors = const [];
    });
    final (mode, proxyPort) = _route();
    final bridge = ref.read(coreBridgeProvider);
    try {
      switch (_provider) {
        case SearchProvider.youtube:
          final tracks = await bridge.ytmSearch(
            query: query,
            limit: 20,
            mode: mode,
            socksPort: proxyPort,
          );
          if (!mounted) return;
          setState(() {
            _results = tracks;
            _loading = false;
            _error = tracks.isEmpty
                ? 'Ничего не найдено в YouTube Music'
                : null;
          });
        case SearchProvider.catalog:
          final response = await bridge.catalogSearch(
            query: query,
            limit: 30,
            mode: mode,
            socksPort: proxyPort,
            includeYtm: true,
          );
          if (!mounted) return;
          setState(() {
            _results = response.tracks;
            _providersOk = response.providersOk;
            _providerErrors = response.providerErrors;
            _loading = false;
            _error = response.tracks.isEmpty
                ? 'Мета-каталог не нашёл совпадений'
                : null;
          });
        case SearchProvider.subsonic:
          final base = _subsonicBase.text.trim();
          final user = _subsonicUser.text.trim();
          final pass = _subsonicPassword.text;
          if (base.isEmpty || user.isEmpty) {
            if (!mounted) return;
            setState(() {
              _loading = false;
              _error = 'Укажите URL и пользователя OpenSubsonic';
            });
            return;
          }
          final tracks = await bridge.opensubsonicSearch(
            baseUrl: base,
            username: user,
            password: pass,
            query: query,
            limit: 20,
            mode: mode,
            socksPort: proxyPort,
          );
          try {
            final secrets = ref.read(secretStoreProvider);
            await secrets.write('subsonic.baseUrl', base);
            await secrets.write('subsonic.username', user);
            await secrets.write('subsonic.password', pass);
          } catch (_) {}
          if (!mounted) return;
          setState(() {
            _results = tracks;
            _loading = false;
            _error = tracks.isEmpty
                ? 'OpenSubsonic не вернул результатов'
                : null;
          });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Поиск не удался: $e';
      });
    }
  }

  Future<void> _play(rust.CanonicalTrack track) async {
    final player = ref.read(playerControllerProvider.notifier);
    final PlayerQueueItem item;
    switch (_provider) {
      case SearchProvider.youtube:
        item = PlayerQueueItem.fromYoutubeTrack(track);
      case SearchProvider.catalog:
        item = PlayerQueueItem.fromCatalogTrack(track, context: 'catalog');
      case SearchProvider.subsonic:
        item = PlayerQueueItem.fromSubsonicTrack(
          track,
          baseUrl: _subsonicBase.text.trim(),
          username: _subsonicUser.text.trim(),
          password: _subsonicPassword.text,
        );
    }
    try {
      await player.playItem(item);
      final playbackError = ref.read(playerControllerProvider).error;
      if (playbackError != null && playbackError.trim().isNotEmpty) {
        throw StateError(playbackError);
      }
    } catch (error) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(
        SnackBar(content: Text('Не удалось воспроизвести: $error')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final vpn = ref.watch(vpnControllerProvider);
    ref.listen<String?>(pendingSearchQueryProvider, (previous, next) {
      if (next == null || next.trim().isEmpty) return;
      _controller.text = next.trim();
      ref.read(pendingSearchQueryProvider.notifier).consume();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _search();
      });
    });
    return CustomScrollView(
      key: const PageStorageKey('search-scroll'),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final entry in const [
                      (
                        SearchProvider.youtube,
                        'YouTube Music',
                        'search-provider-youtube',
                      ),
                      (
                        SearchProvider.catalog,
                        'Мета-каталог + Smart Replace',
                        'search-provider-catalog',
                      ),
                      (
                        SearchProvider.subsonic,
                        'OpenSubsonic',
                        'search-provider-subsonic',
                      ),
                    ])
                      ChoiceChip(
                        key: ValueKey(entry.$3),
                        label: Text(entry.$2),
                        selected: _provider == entry.$1,
                        onSelected: (_) => setState(() {
                          _provider = entry.$1;
                          _error = null;
                          _results = const [];
                          _providersOk = const [];
                          _providerErrors = const [];
                        }),
                      ),
                  ],
                ),
                if (_provider == SearchProvider.subsonic) ...[
                  const SizedBox(height: 8),
                  TextField(
                    key: const ValueKey('search-subsonic-base'),
                    controller: _subsonicBase,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'URL сервера (https://music.example.org)',
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('search-subsonic-user'),
                          controller: _subsonicUser,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Логин',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const ValueKey('search-subsonic-pass'),
                          controller: _subsonicPassword,
                          obscureText: true,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Пароль',
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('search-field'),
                  controller: _controller,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _search(),
                  decoration: InputDecoration(
                    hintText: 'Исполнитель, трек или альбом',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: IconButton(
                      key: const ValueKey('search-submit'),
                      tooltip: 'Найти',
                      onPressed: _loading ? null : _search,
                      icon: _loading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.arrow_forward_rounded),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _provider == SearchProvider.youtube
                      ? 'Каталог: YouTube Music InnerTube (WEB_REMIX), без аккаунта и подписки. '
                            '${vpn.isRunning ? 'Запрос идёт через встроенный SOCKS5-прокси 127.0.0.1:${vpn.status.proxyPort}.' : 'VPN выключен — запрос идёт напрямую; для зарубежных источников включите VPN в шапке.'}'
                      : _provider == SearchProvider.catalog
                      ? 'Единый мета-каталог (Deezer, iTunes, MusicBrainz, SoundCloud, Bandcamp, Lossless-реле и YTM) с каскадным разрешением и Smart Replace при недоступности источника.'
                      : 'OpenSubsonic/Navidrome: логин и пароль хранятся только в защищённом хранилище ОС.',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.55),
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
                if (_providersOk.isNotEmpty || _providerErrors.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    [
                      if (_providersOk.isNotEmpty)
                        'Ответили: ${_providersOk.join(', ')}',
                      if (_providerErrors.isNotEmpty)
                        'Ошибки: ${_providerErrors.join('; ')}',
                    ].join(' · '),
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.5),
                      fontSize: 11,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_error != null)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            sliver: SliverToBoxAdapter(
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.redAccent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: Colors.redAccent.withValues(alpha: 0.35),
                  ),
                ),
                child: Text(_error!, style: const TextStyle(fontSize: 13)),
              ),
            ),
          ),
        if (_loading)
          const SliverPadding(
            padding: EdgeInsets.all(28),
            sliver: SliverToBoxAdapter(
              child: Center(child: CircularProgressIndicator()),
            ),
          ),
        if (!_loading && _results.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            sliver: SliverList.builder(
              itemCount: _results.length,
              itemBuilder: (context, index) {
                final track = _results[index];
                final subtitle = [
                  if (track.artists.isNotEmpty)
                    track.artists.join(', ')
                  else
                    'Неизвестный исполнитель',
                  if (track.album != null) track.album!,
                ].join(' · ');
                final providerBadge = switch (_provider) {
                  SearchProvider.youtube => 'YTM',
                  SearchProvider.catalog => 'Meta · Smart Replace',
                  SearchProvider.subsonic => 'OpenSubsonic',
                };
                return MediaTile(
                  key: ValueKey('search-result-${track.id}'),
                  title: track.title,
                  subtitle: subtitle,
                  badges: [
                    providerBadge,
                    if (track.sourceHints.isNotEmpty)
                      track.sourceHints.keys.take(2).join(', '),
                    if (track.isExplicit) 'Explicit',
                    if (track.hasCleanVersion) 'Clean',
                    if (track.sourceHints['youtube'] != null &&
                        _provider == SearchProvider.youtube)
                      track.sourceHints['youtube']!,
                  ],
                  trailingText: track.durationMs > BigInt.zero
                      ? formatDuration(
                          Duration(milliseconds: track.durationMs.toInt()),
                        )
                      : null,
                  onTap: () => _play(track),
                );
              },
            ),
          ),
        if (!_loading && _results.isEmpty && _error == null)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
            sliver: SliverToBoxAdapter(
              child: Text(
                _searchedFor == null
                    ? 'Введите запрос и нажмите Enter. Результаты можно сразу воспроизводить: аудиопоток разрешается в Rust-ядре через InnerTube, а media_kit играет его без браузера.'
                    : 'Введите новый запрос.',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.55),
                  height: 1.4,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
