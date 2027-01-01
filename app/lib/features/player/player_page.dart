import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_settings.dart';
import '../../core/artwork_palette.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../core/platform_services.dart';
import '../../core/providers.dart';
import '../../widgets/ambient_background.dart';
import '../../widgets/media_tile.dart';
import '../../widgets/omni_artwork.dart';
import '../../widgets/spotify_canvas_overlay.dart';
import '../playlists/playlist_actions.dart';
import '../share/share_card.dart';
import '../trackers/tracker_controller.dart';
import 'audio_visualizer.dart';
import 'lyrics_panel.dart';
import 'player_controller.dart';
import 'queue_panel.dart';

/// Tab descriptors for the mobile player tab row and the wide right-hand pane.
class _PlayerTabSpec {
  const _PlayerTabSpec({
    required this.value,
    required this.label,
    required this.icon,
  });

  final int value;
  final String label;
  final IconData icon;
}

const _mobileTabs = <_PlayerTabSpec>[
  _PlayerTabSpec(
    value: 0,
    label: 'Плеер',
    icon: Icons.play_circle_outline_rounded,
  ),
  _PlayerTabSpec(value: 1, label: 'Текст', icon: Icons.lyrics_outlined),
  _PlayerTabSpec(value: 2, label: 'Очередь', icon: Icons.queue_music_rounded),
];

const _wideTabs = <_PlayerTabSpec>[
  _PlayerTabSpec(value: 2, label: 'Очередь', icon: Icons.queue_music_rounded),
  _PlayerTabSpec(value: 1, label: 'Текст', icon: Icons.lyrics_outlined),
  _PlayerTabSpec(value: 3, label: 'Инфо', icon: Icons.info_outline_rounded),
];

class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({super.key});

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends ConsumerState<PlayerPage> {
  static const double _topBarHeight = 64;
  static const double _wideBreakpoint = 980;
  static const double _queueRowExtent = 62;

  /// 0 = player (mobile), 1 = lyrics, 2 = queue, 3 = track info (wide right pane).
  int _tab = 0;
  bool _volumeVisible = false;
  bool _sleepChipsVisible = true;

  void _openSearch() {
    ref.read(tabIndexProvider.notifier).select(1);
    final navigator = Navigator.maybeOf(context);
    if (navigator != null && navigator.canPop()) navigator.pop();
  }

  void _selectTab(int next) {
    if (_tab == next) return;
    setState(() => _tab = next);
    if (next == 1 && !ref.read(playerControllerProvider).lyricsVisible) {
      unawaited(ref.read(playerControllerProvider.notifier).toggleLyrics());
    }
  }

  void _toggleLyricsFromAppBar() {
    final controller = ref.read(playerControllerProvider.notifier);
    final willShow = !ref.read(playerControllerProvider).lyricsVisible;
    unawaited(controller.toggleLyrics());
    if (willShow && _tab != 1) {
      setState(() => _tab = 1);
    }
  }

  void _closePlayer() {
    final navigator = Navigator.maybeOf(context);
    if (navigator != null && navigator.canPop()) {
      navigator.pop();
      return;
    }
    GoRouter.maybeOf(context)?.go('/');
  }

  Future<void> _openHud() async {
    await ref.read(platformServicesProvider).setDesktopHud(enabled: true);
    if (mounted) unawaited(context.push('/hud'));
  }

  void _openDsp() {
    final router = GoRouter.maybeOf(context);
    if (router == null) return;
    unawaited(router.push('/dsp'));
  }

  void _toggleVisualizer() {
    final current = ref.read(appSettingsProvider).visualizerMode;
    final next = current == 'off' ? 'economy' : 'off';
    unawaited(ref.read(appSettingsProvider.notifier).setVisualizerMode(next));
  }

  Future<void> _love(PlayerQueueItem item) async {
    final tracker = ref.read(trackerControllerProvider.notifier);
    await tracker.love(item.artists.join(', '), item.title);
    if (!mounted) return;
    final state = ref.read(trackerControllerProvider);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(context.tr(state.info ?? state.error ?? 'Last.fm')),
      ),
    );
  }

  void _clearQueue() {
    final controller = ref.read(playerControllerProvider.notifier);
    unawaited(controller.stop());
  }

  Future<void> _saveQueueAsPlaylist() async {
    final controller = ref.read(playerControllerProvider.notifier);
    final nameController = TextEditingController();
    final rawName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.tr('Сохранить очередь в плейлист')),
        content: TextField(
          key: const ValueKey('player-save-queue-name'),
          controller: nameController,
          autofocus: true,
          decoration: InputDecoration(
            isDense: true,
            hintText: dialogContext.tr('Название плейлиста'),
          ),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(dialogContext.tr('Отмена')),
          ),
          FilledButton(
            key: const ValueKey('player-save-queue-confirm'),
            onPressed: () =>
                Navigator.of(dialogContext).pop(nameController.text),
            child: Text(dialogContext.tr('Сохранить')),
          ),
        ],
      ),
    );
    nameController.dispose();
    if (rawName == null) return;
    if (!mounted) return;
    final name = rawName.trim().isEmpty
        ? context.tr('Очередь')
        : rawName.trim();
    String message;
    try {
      final playlistId = await controller.saveQueueAsPlaylist(name);
      if (!mounted) return;
      message = playlistId == null
          ? context.tr(
              'В очереди нет треков, которые можно сохранить в плейлист',
            )
          : context.trArgs('Очередь сохранена в плейлист «{0}»', [name]);
    } catch (error) {
      if (!mounted) return;
      message = context.trArgs('Не удалось сохранить очередь: {0}', [error]);
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  /// Effective duration for the share card: live audio duration wins over metadata.
  Duration _shareDuration(PlayerState player, PlayerQueueItem item) {
    final audio = player.audio.duration;
    if (audio > Duration.zero) return audio;
    return item.duration ?? Duration.zero;
  }

  /// Renders the «Сейчас играет» share card and opens the preview sheet.
  Future<void> _openShareCard() async {
    final player = ref.read(playerControllerProvider);
    final item = player.current;
    if (item == null) return;
    final scheme = Theme.of(context).colorScheme;
    final hasCover = item.coverUrl?.trim().isNotEmpty ?? false;
    final palette = ref.read(artworkPaletteProvider);
    final seed = (hasCover ? palette : null) ?? scheme.primary;
    final duration = _shareDuration(player, item);
    final position = player.audio.position;
    final progress = duration > Duration.zero
        ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final Uint8List png;
    try {
      png = await renderShareCardPng(
        ShareCardData(
          title: item.title,
          artist: item.artists.join(', '),
          album: item.album,
          progress: progress,
          positionLabel: duration > Duration.zero
              ? formatShareClock(position)
              : '',
          durationLabel: duration > Duration.zero
              ? formatShareClock(duration)
              : '',
          seed: seed,
        ),
        tr: context.tr,
      );
    } catch (error) {
      debugPrint('OmniMusic: share card render failed (${error.runtimeType})');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('Не удалось построить карточку трека')),
        ),
      );
      return;
    }
    if (!mounted) return;
    await _showShareCardSheet(png);
  }

  Future<void> _showShareCardSheet(Uint8List png) async {
    final viewportHeight = MediaQuery.sizeOf(context).height;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            OmniSpace.xl,
            OmniSpace.sm,
            OmniSpace.xl,
            OmniSpace.xl,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                sheetContext.tr('Карточка «Сейчас играет»'),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.2,
                ),
              ),
              const SizedBox(height: OmniSpace.md),
              Flexible(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: viewportHeight * 0.58),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(OmniRadii.xl),
                    child: Image.memory(
                      png,
                      key: const ValueKey('share-card-preview'),
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => Padding(
                        padding: const EdgeInsets.all(OmniSpace.xl),
                        child: Text(
                          sheetContext.tr(
                            'Не удалось показать превью карточки',
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: OmniSpace.lg),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('share-card-close'),
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      child: Text(sheetContext.tr('Закрыть')),
                    ),
                  ),
                  const SizedBox(width: OmniSpace.sm),
                  Expanded(
                    child: FilledButton.icon(
                      key: const ValueKey('share-card-save'),
                      onPressed: () => _saveShareCardPng(png),
                      icon: const Icon(Icons.download_rounded, size: 18),
                      label: Text(sheetContext.tr('Сохранить PNG')),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _saveShareCardPng(Uint8List png) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final path = await saveShareCardPng(png, ref.read(storageRootProvider));
      await Clipboard.setData(ClipboardData(text: path));
      if (!mounted) return;
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            context.trArgs(
              'PNG сохранён: {0} · Путь скопирован в буфер обмена',
              [path],
            ),
          ),
        ),
      );
    } catch (error) {
      debugPrint('OmniMusic: share card save failed (${error.runtimeType})');
      if (!mounted) return;
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            context.trArgs('Не удалось сохранить PNG: {0}', [error]),
          ),
        ),
      );
    }
  }

  void _handleOverflow(String action, PlayerQueueItem? item) {
    final settings = ref.read(appSettingsProvider.notifier);
    switch (action) {
      case 'save-queue':
        unawaited(_saveQueueAsPlaylist());
      case 'clear-queue':
        _clearQueue();
      case 'share-card':
        unawaited(_openShareCard());
      case 'lastfm-love':
        if (item != null) unawaited(_love(item));
      case 'toggle-incognito':
        unawaited(
          settings.setIncognito(!ref.read(appSettingsProvider).incognito),
        );
      case 'toggle-autoplay':
        unawaited(
          settings.setSmartAutoplay(
            !ref.read(appSettingsProvider).smartAutoplay,
          ),
        );
    }
  }

  Future<void> _toggleFavorite() async {
    await ref.read(playerControllerProvider.notifier).toggleFavorite();
  }

  @override
  Widget build(BuildContext context) {
    final player = ref.watch(playerControllerProvider);
    final visualizerMode = ref.watch(
      appSettingsProvider.select((settings) => settings.visualizerMode),
    );
    final incognito = ref.watch(
      appSettingsProvider.select((settings) => settings.incognito),
    );
    final smartAutoplay = ref.watch(
      appSettingsProvider.select((settings) => settings.smartAutoplay),
    );
    final item = player.current;
    final scheme = Theme.of(context).colorScheme;
    final hasCover = item?.coverUrl?.trim().isNotEmpty ?? false;
    final palette = ref.watch(artworkPaletteProvider);
    final seed = (hasCover ? palette : null) ?? scheme.primary;
    final canvasSpotifyId = item?.track?.sourceHints['spotify'];
    final canvasTrackKey = item == null ? null : '${item.kind.name}:${item.id}';

    ref.listen<PlayerState>(playerControllerProvider, (previous, next) {
      if (next.lyricsVisible &&
          !(previous?.lyricsVisible ?? false) &&
          _tab != 1) {
        setState(() => _tab = 1);
      }
    });

    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: AmbientArtworkBackground(
            artworkUrl: item?.coverUrl,
            blurSigma: 72,
            opacity: 0.85,
          ),
        ),
        Positioned.fill(
          child: SpotifyCanvasOverlay(
            spotifyId: canvasSpotifyId,
            trackKey: canvasTrackKey,
          ),
        ),
        Scaffold(
          backgroundColor: Colors.transparent,
          extendBodyBehindAppBar: true,
          appBar: _buildTopBar(
            context,
            player,
            item,
            scheme,
            seed,
            incognito: incognito,
            smartAutoplay: smartAutoplay,
          ),
          body: item == null
              ? SafeArea(child: _buildEmptyState(context, scheme))
              : _buildContent(
                  context,
                  player,
                  item,
                  scheme,
                  visualizerMode,
                  seed,
                ),
        ),
      ],
    );
  }

  PreferredSizeWidget _buildTopBar(
    BuildContext context,
    PlayerState player,
    PlayerQueueItem? item,
    ColorScheme scheme,
    Color seed, {
    required bool incognito,
    required bool smartAutoplay,
  }) {
    final badge = item?.sourceBadge?.trim();
    final favorite = item != null && player.currentFavorite;
    final canFavorite =
        item != null && (item.track != null || item.kind == PlaybackKind.local);
    return AppBar(
      toolbarHeight: _topBarHeight,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      foregroundColor: Colors.white,
      centerTitle: false,
      titleSpacing: 0,
      leadingWidth: 54,
      leading: Padding(
        padding: const EdgeInsets.only(left: OmniSpace.sm),
        child: _GlassIconButton(
          key: const ValueKey('player-back'),
          tooltip: context.tr('Назад'),
          icon: Icons.keyboard_arrow_down_rounded,
          iconSize: 26,
          onPressed: _closePlayer,
        ),
      ),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.tr('Сейчас играет'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.1,
              color: Colors.white,
            ),
          ),
          if (badge != null && badge.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                context.tr(badge),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: Colors.white.withValues(alpha: 0.62),
                ),
              ),
            ),
          if (incognito)
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Row(
                key: const ValueKey('incognito-badge'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.visibility_off_rounded,
                    size: 12,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    context.tr('Инкогнито'),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: scheme.primary,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
      actions: [
        _GlassIconButton(
          key: const ValueKey('player-add-playlist'),
          tooltip: context.tr('Добавить в плейлист'),
          icon: Icons.playlist_add_rounded,
          onPressed: item == null
              ? null
              : () => showAddToPlaylistDialog(context, ref, item),
        ),
        const SizedBox(width: OmniSpace.xxs + 2),
        _GlassIconButton(
          key: const ValueKey('player-love'),
          tooltip: favorite
              ? context.tr('Убрать из избранного')
              : context.tr('В избранное'),
          icon: favorite
              ? Icons.favorite_rounded
              : Icons.favorite_border_rounded,
          active: favorite,
          activeColor: OmniPalette.vivid(seed),
          onPressed: canFavorite ? _toggleFavorite : null,
        ),
        const SizedBox(width: OmniSpace.xxs + 2),
        _GlassIconButton(
          key: const ValueKey('player-lyrics-toggle'),
          tooltip: context.tr('Текст песни'),
          icon: player.lyricsVisible
              ? Icons.lyrics_rounded
              : Icons.lyrics_outlined,
          active: player.lyricsVisible,
          onPressed: item == null ? null : _toggleLyricsFromAppBar,
        ),
        PopupMenuButton<String>(
          key: const ValueKey('player-overflow'),
          tooltip: context.tr('Ещё'),
          enabled: item != null,
          color: const Color(0xFF101724),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(OmniRadii.lg),
          ),
          onSelected: (action) => _handleOverflow(action, item),
          itemBuilder: (_) => [
            PopupMenuItem<String>(
              key: const ValueKey('player-incognito-toggle'),
              value: 'toggle-incognito',
              child: Row(
                children: [
                  Icon(
                    incognito
                        ? Icons.visibility_off_rounded
                        : Icons.visibility_off_outlined,
                    size: 20,
                  ),
                  const SizedBox(width: OmniSpace.sm),
                  Flexible(
                    child: Text(
                      incognito
                          ? context.tr('Инкогнито: вкл')
                          : context.tr('Инкогнито: выкл'),
                    ),
                  ),
                ],
              ),
            ),
            PopupMenuItem<String>(
              key: const ValueKey('player-autoplay-toggle'),
              value: 'toggle-autoplay',
              child: Row(
                children: [
                  Icon(
                    smartAutoplay
                        ? Icons.auto_awesome_rounded
                        : Icons.auto_awesome_outlined,
                    size: 20,
                  ),
                  const SizedBox(width: OmniSpace.sm),
                  Flexible(
                    child: Text(
                      smartAutoplay
                          ? context.tr('Smart Autoplay: вкл')
                          : context.tr('Smart Autoplay: выкл'),
                    ),
                  ),
                ],
              ),
            ),
            PopupMenuItem<String>(
              key: const ValueKey('player-share-card'),
              value: 'share-card',
              enabled: item != null,
              child: Row(
                children: [
                  const Icon(Icons.ios_share_rounded, size: 20),
                  const SizedBox(width: OmniSpace.sm),
                  Flexible(child: Text(context.tr('Поделиться'))),
                ],
              ),
            ),
            PopupMenuItem<String>(
              key: const ValueKey('player-lastfm-love'),
              value: 'lastfm-love',
              enabled: item != null,
              child: Row(
                children: [
                  const Icon(Icons.favorite_border_rounded, size: 20),
                  const SizedBox(width: OmniSpace.sm),
                  Flexible(child: Text(context.tr('Любить в Last.fm'))),
                ],
              ),
            ),
            PopupMenuItem<String>(
              key: const ValueKey('player-save-queue'),
              value: 'save-queue',
              child: Row(
                children: [
                  const Icon(Icons.playlist_add_check_rounded, size: 20),
                  const SizedBox(width: OmniSpace.sm),
                  Flexible(child: Text(context.tr('Сохранить очередь'))),
                ],
              ),
            ),
            PopupMenuItem<String>(
              key: const ValueKey('player-clear-queue'),
              value: 'clear-queue',
              enabled: player.queue.isNotEmpty,
              child: Row(
                children: [
                  const Icon(Icons.clear_all_rounded, size: 20),
                  const SizedBox(width: OmniSpace.sm),
                  Flexible(child: Text(context.tr('Очистить очередь'))),
                ],
              ),
            ),
          ],
          icon: Icon(
            Icons.more_vert_rounded,
            size: 22,
            color: item == null
                ? Colors.white.withValues(alpha: 0.32)
                : Colors.white,
          ),
        ),
        if (Platform.isWindows)
          Padding(
            padding: const EdgeInsets.only(left: OmniSpace.xxs),
            child: _GlassIconButton(
              key: const ValueKey('player-hud'),
              tooltip: 'Mini-HUD (Ctrl+H)',
              icon: Icons.picture_in_picture_alt_rounded,
              onPressed: _openHud,
            ),
          ),
        const SizedBox(width: OmniSpace.sm),
      ],
    );
  }

  Widget _buildEmptyState(BuildContext context, ColorScheme scheme) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(OmniSpace.xxl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Container(
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.46),
              borderRadius: BorderRadius.circular(OmniRadii.xxl),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        scheme.primary.withValues(alpha: 0.85),
                        scheme.secondary.withValues(alpha: 0.55),
                      ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.35),
                        blurRadius: 28,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.graphic_eq_rounded,
                    size: 44,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: OmniSpace.xl),
                Text(
                  context.tr('Ничего не играет'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: OmniSpace.sm),
                Text(
                  context.tr(
                    'Выберите трек в медиатеке, найдите песню или включите радиостанцию — плеер продолжит с того места, где вы остановились.',
                  ),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.70),
                    fontSize: 13.5,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: OmniSpace.xl),
                FilledButton.icon(
                  key: const ValueKey('player-empty-search'),
                  onPressed: _openSearch,
                  icon: const Icon(Icons.search_rounded),
                  label: Text(context.tr('Открыть поиск')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    PlayerState player,
    PlayerQueueItem item,
    ColorScheme scheme,
    String visualizerMode,
    Color seed,
  ) {
    final controller = ref.read(playerControllerProvider.notifier);
    final errorText = player.error ?? player.audio.error;
    final hasError = errorText != null && errorText.trim().isNotEmpty;
    final media = MediaQuery.of(context);
    final topPad = media.padding.top + _topBarHeight;
    final bottomPad = media.padding.bottom + OmniSpace.xxl;

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= _wideBreakpoint;
        if (wide) {
          return _buildWideContent(
            context,
            constraints,
            player,
            item,
            controller,
            scheme,
            visualizerMode,
            seed,
            hasError: hasError,
            errorText: errorText,
            topPad: topPad,
            bottomPad: bottomPad,
          );
        }
        return _buildCompactContent(
          context,
          constraints,
          player,
          item,
          controller,
          scheme,
          visualizerMode,
          seed,
          hasError: hasError,
          errorText: errorText,
          topPad: topPad,
          bottomPad: bottomPad,
        );
      },
    );
  }

  Widget _buildCompactContent(
    BuildContext context,
    BoxConstraints constraints,
    PlayerState player,
    PlayerQueueItem item,
    PlayerController controller,
    ColorScheme scheme,
    String visualizerMode,
    Color seed, {
    required bool hasError,
    required String? errorText,
    required double topPad,
    required double bottomPad,
  }) {
    final width = constraints.maxWidth;
    final horizontal = width < 420 ? OmniSpace.lg : OmniSpace.xxl;
    final coverSize = math.min(width - 48, 380.0).clamp(150.0, 380.0);
    final queueHeight = (player.queue.length * _queueRowExtent + 78).clamp(
      150.0,
      420.0,
    );
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    final Widget header;
    if (_tab == 0) {
      header = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: _ArtworkStage(
              coverUrl: item.coverUrl,
              size: coverSize,
              seed: seed,
              onNext: controller.next,
              onPrevious: controller.previous,
            ),
          ),
          const SizedBox(height: OmniSpace.xl),
          _TrackHeading(item: item, player: player, centered: true),
        ],
      );
    } else {
      header = _CompactNowPlayingHeader(item: item, seed: seed);
    }

    final Widget tabContent;
    if (_tab == 1) {
      tabContent = Padding(
        padding: const EdgeInsets.only(top: OmniSpace.md),
        child: _buildLyricsTab(context, player, scheme),
      );
    } else if (_tab == 2) {
      tabContent = Padding(
        padding: const EdgeInsets.only(top: OmniSpace.md),
        child: QueuePanel(height: queueHeight),
      );
    } else {
      tabContent = _buildMobilePlayerControls(
        player: player,
        controller: controller,
        scheme: scheme,
        seed: seed,
        visualizerMode: visualizerMode,
      );
    }

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        horizontal,
        topPad + OmniSpace.xs,
        horizontal,
        bottomPad,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              if (hasError) ...[
                const SizedBox(height: OmniSpace.md),
                _ErrorBanner(
                  errorText: errorText!,
                  onRetry: controller.retryCurrent,
                ),
              ],
              const SizedBox(height: OmniSpace.lg),
              _PlayerTabsPill(
                segments: _mobileTabs,
                selectedValue: _tab,
                onSelected: _selectTab,
              ),
              AnimatedSwitcher(
                duration: reduceMotion ? Duration.zero : OmniMotion.normal,
                switchInCurve: OmniMotion.emphasized,
                switchOutCurve: OmniMotion.standard,
                child: KeyedSubtree(
                  key: ValueKey<int>(_tab),
                  child: tabContent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Player controls block shared by the mobile «Плеер» tab and the wide left column.
  Widget _buildMobilePlayerControls({
    required PlayerState player,
    required PlayerController controller,
    required ColorScheme scheme,
    required Color seed,
    required String visualizerMode,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: OmniSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ProgressSection(player: player, controller: controller, seed: seed),
          const SizedBox(height: OmniSpace.sm),
          _TransportRow(
            player: player,
            controller: controller,
            scheme: scheme,
            seed: seed,
          ),
          const SizedBox(height: OmniSpace.lg),
          _buildSecondaryActions(player, controller, scheme, visualizerMode),
          if (_volumeVisible) ...[
            const SizedBox(height: OmniSpace.sm),
            _VolumeSlider(
              player: player,
              controller: controller,
              scheme: scheme,
            ),
          ],
          if (visualizerMode != 'off') AudioVisualizer(height: 64),
          if (_sleepChipsVisible) ...[
            const SizedBox(height: OmniSpace.lg),
            _SleepTimerChips(player: player, controller: controller),
          ],
        ],
      ),
    );
  }

  Widget _buildWideContent(
    BuildContext context,
    BoxConstraints constraints,
    PlayerState player,
    PlayerQueueItem item,
    PlayerController controller,
    ColorScheme scheme,
    String visualizerMode,
    Color seed, {
    required bool hasError,
    required String? errorText,
    required double topPad,
    required double bottomPad,
  }) {
    final coverSize = math
        .min(
          math.min(constraints.maxWidth * 0.27, constraints.maxHeight * 0.4),
          380.0,
        )
        .clamp(170.0, 380.0);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        OmniSpace.xxl,
        topPad,
        OmniSpace.xxl,
        bottomPad,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1240),
          child: SizedBox.expand(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  flex: 6,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(
                      right: OmniSpace.xxl,
                      bottom: OmniSpace.lg,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: _ArtworkStage(
                            coverUrl: item.coverUrl,
                            size: coverSize,
                            seed: seed,
                            onNext: controller.next,
                            onPrevious: controller.previous,
                          ),
                        ),
                        const SizedBox(height: OmniSpace.xxl),
                        _TrackHeading(
                          item: item,
                          player: player,
                          centered: false,
                        ),
                        if (hasError) ...[
                          const SizedBox(height: OmniSpace.md),
                          _ErrorBanner(
                            errorText: errorText!,
                            onRetry: controller.retryCurrent,
                          ),
                        ],
                        const SizedBox(height: OmniSpace.xl),
                        _ProgressSection(
                          player: player,
                          controller: controller,
                          seed: seed,
                        ),
                        const SizedBox(height: OmniSpace.sm),
                        _TransportRow(
                          player: player,
                          controller: controller,
                          scheme: scheme,
                          seed: seed,
                        ),
                        const SizedBox(height: OmniSpace.lg),
                        _buildSecondaryActions(
                          player,
                          controller,
                          scheme,
                          visualizerMode,
                        ),
                        if (_volumeVisible) ...[
                          const SizedBox(height: OmniSpace.sm),
                          _VolumeSlider(
                            player: player,
                            controller: controller,
                            scheme: scheme,
                          ),
                        ],
                        if (visualizerMode != 'off')
                          AudioVisualizer(height: 64),
                        if (_sleepChipsVisible) ...[
                          const SizedBox(height: OmniSpace.lg),
                          _SleepTimerChips(
                            player: player,
                            controller: controller,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                Expanded(
                  flex: 5,
                  child: _buildRightPane(context, player, item, seed),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRightPane(
    BuildContext context,
    PlayerState player,
    PlayerQueueItem item,
    Color seed,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final selectedValue = _tab == 1 ? 1 : (_tab == 2 ? 2 : 3);
    final aurora = OmniPalette.aurora(seed);
    final Widget content;
    if (_tab == 1) {
      content = SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: OmniSpace.lg),
        child: _buildLyricsTab(context, player, scheme),
      );
    } else if (_tab == 2) {
      content = QueuePanel();
    } else {
      content = SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: OmniSpace.lg),
        child: _InfoPanel(item: item, player: player),
      );
    }
    return Container(
      padding: const EdgeInsets.all(OmniSpace.lg),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
              aurora[0].withValues(alpha: 0.14),
              Colors.black.withValues(alpha: 0.30),
            ),
            Color.alphaBlend(
              aurora[1].withValues(alpha: 0.08),
              Colors.black.withValues(alpha: 0.24),
            ),
            Colors.black.withValues(alpha: 0.26),
          ],
        ),
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        boxShadow: [
          BoxShadow(
            color: aurora[0].withValues(alpha: 0.10),
            blurRadius: 40,
            spreadRadius: -12,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PlayerTabsPill(
            segments: _wideTabs,
            selectedValue: selectedValue,
            onSelected: _selectTab,
          ),
          const SizedBox(height: OmniSpace.md),
          Expanded(child: content),
        ],
      ),
    );
  }

  Widget _buildSecondaryActions(
    PlayerState player,
    PlayerController controller,
    ColorScheme scheme,
    String visualizerMode,
  ) {
    final visualizerOn = visualizerMode != 'off';
    final volumeIcon = player.volume <= 0.001
        ? Icons.volume_off_rounded
        : (player.volume < 0.5
              ? Icons.volume_down_rounded
              : Icons.volume_up_rounded);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _GlassIconButton(
          key: const ValueKey('player-action-queue'),
          tooltip: context.tr('Очередь'),
          icon: Icons.queue_music_rounded,
          active: _tab == 2,
          onPressed: () => _selectTab(_tab == 2 ? 0 : 2),
        ),
        _GlassIconButton(
          key: const ValueKey('player-action-lyrics'),
          tooltip: context.tr('Текст песни'),
          icon: Icons.lyrics_rounded,
          active: _tab == 1,
          onPressed: _toggleLyricsFromAppBar,
        ),
        _GlassIconButton(
          key: const ValueKey('player-action-volume'),
          tooltip: context.tr('Громкость'),
          icon: volumeIcon,
          active: _volumeVisible,
          onPressed: () => setState(() => _volumeVisible = !_volumeVisible),
        ),
        _GlassIconButton(
          key: const ValueKey('player-quick-mute'),
          tooltip: player.quickMuted
              ? context.tr('Включить звук')
              : context.tr('Быстрое приглушение (до смены трека)'),
          icon: player.quickMuted
              ? Icons.volume_off_rounded
              : Icons.volume_mute_rounded,
          active: player.quickMuted,
          onPressed: controller.toggleQuickMute,
        ),
        _GlassIconButton(
          key: const ValueKey('player-action-sleep'),
          tooltip: context.tr('Таймер сна'),
          icon: Icons.bedtime_rounded,
          active: _sleepChipsVisible || player.hasSleepTimer,
          onPressed: () =>
              setState(() => _sleepChipsVisible = !_sleepChipsVisible),
        ),
        _GlassIconButton(
          key: const ValueKey('player-action-dsp'),
          tooltip: context.tr('Эквалайзер и DSP'),
          icon: Icons.tune_rounded,
          onPressed: _openDsp,
        ),
        _GlassIconButton(
          key: const ValueKey('player-action-visualizer'),
          tooltip: visualizerOn
              ? context.tr('Скрыть визуализатор')
              : context.tr('Показать визуализатор'),
          icon: Icons.equalizer_rounded,
          active: visualizerOn,
          onPressed: _toggleVisualizer,
        ),
      ],
    );
  }

  Widget _buildLyricsTab(
    BuildContext context,
    PlayerState player,
    ColorScheme scheme,
  ) {
    final controller = ref.read(playerControllerProvider.notifier);
    if (!player.lyricsVisible) {
      return Container(
        padding: const EdgeInsets.all(OmniSpace.md),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(OmniRadii.xl),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: _LyricsPrompt(
          player: player,
          scheme: scheme,
          onFetch: controller.fetchLyrics,
          onShow: controller.toggleLyrics,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PlayerLyricsPanel(maxHeight: 260),
        if (player.lyrics == null && !player.lyricsLoading)
          Padding(
            padding: const EdgeInsets.only(top: OmniSpace.sm),
            child: Center(
              child: FilledButton.tonalIcon(
                key: const ValueKey('player-lyrics-fetch'),
                onPressed: controller.fetchLyrics,
                icon: const Icon(Icons.search_rounded, size: 18),
                label: Text(context.tr('Найти текст')),
              ),
            ),
          ),
      ],
    );
  }
}

class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.active = false,
    this.iconSize = 22,
    this.activeColor,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool active;
  final double iconSize;
  final Color? activeColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = activeColor ?? scheme.primary;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      iconSize: iconSize,
      style: IconButton.styleFrom(
        minimumSize: const Size(38, 38),
        padding: EdgeInsets.zero,
        backgroundColor: active
            ? accent.withValues(alpha: 0.30)
            : Colors.white.withValues(alpha: 0.08),
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white.withValues(alpha: 0.32),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.pill),
          side: BorderSide(
            color: active
                ? accent.withValues(alpha: 0.55)
                : Colors.white.withValues(alpha: 0.06),
          ),
        ),
      ),
      icon: Icon(icon),
    );
  }
}

/// Swipeable artwork stage: horizontal swipes past ~60 px (or a quick fling) change the track,
/// matching the gesture language of Yandex Music / Spotify.
class _ArtworkStage extends StatefulWidget {
  const _ArtworkStage({
    required this.coverUrl,
    required this.size,
    required this.seed,
    required this.onNext,
    required this.onPrevious,
  });

  final String? coverUrl;
  final double size;
  final Color seed;
  final VoidCallback onNext;
  final VoidCallback onPrevious;

  @override
  State<_ArtworkStage> createState() => _ArtworkStageState();
}

class _ArtworkStageState extends State<_ArtworkStage> {
  static const double _swipeThreshold = 60;
  static const double _flingVelocity = 320;

  double _dragDx = 0;

  void _onDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final dx = _dragDx;
    setState(() => _dragDx = 0);
    if (velocity.abs() >= _flingVelocity) {
      if (velocity < 0) {
        widget.onNext();
      } else {
        widget.onPrevious();
      }
      return;
    }
    if (dx.abs() < _swipeThreshold) return;
    if (dx < 0) {
      widget.onNext();
    } else {
      widget.onPrevious();
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final offset = _dragDx.clamp(-80.0, 80.0);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: (_) => setState(() => _dragDx = 0),
      onHorizontalDragUpdate: (details) =>
          setState(() => _dragDx += details.delta.dx),
      onHorizontalDragEnd: _onDragEnd,
      onHorizontalDragCancel: () => setState(() => _dragDx = 0),
      child: AnimatedContainer(
        duration: reduceMotion ? Duration.zero : OmniMotion.fast,
        curve: OmniMotion.emphasized,
        transform: Matrix4.translationValues(offset * 0.35, 0, 0)
          ..rotateZ(offset / 80 * 0.03),
        child: _ArtworkCard(
          coverUrl: widget.coverUrl,
          size: widget.size,
          seed: widget.seed,
        ),
      ),
    );
  }
}

class _ArtworkCard extends StatelessWidget {
  const _ArtworkCard({
    required this.coverUrl,
    required this.size,
    required this.seed,
  });

  final String? coverUrl;
  final double size;
  final Color seed;

  @override
  Widget build(BuildContext context) {
    const radius = 30.0;
    final glow = OmniPalette.vivid(seed);
    final accent = OmniPalette.shift(seed, 42);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: glow.withValues(alpha: 0.44),
            blurRadius: size * 0.17,
            spreadRadius: size * 0.01,
            offset: Offset(0, size * 0.075),
          ),
          BoxShadow(
            color: accent.withValues(alpha: 0.22),
            blurRadius: size * 0.24,
            spreadRadius: -size * 0.02,
            offset: Offset(0, size * 0.04),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.58),
            blurRadius: 34,
            offset: const Offset(0, 18),
          ),
        ],
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: OmniArtwork(
        url: coverUrl,
        size: size,
        radius: radius,
        fallbackIcon: Icons.album_rounded,
        heroTag: 'now-playing-art',
      ),
    );
  }
}

/// Compact context header shown above the lyrics/queue tabs on phones.
class _CompactNowPlayingHeader extends StatelessWidget {
  const _CompactNowPlayingHeader({required this.item, required this.seed});

  final PlayerQueueItem item;
  final Color seed;

  @override
  Widget build(BuildContext context) {
    final aurora = OmniPalette.aurora(seed);
    return Container(
      padding: const EdgeInsets.all(OmniSpace.sm),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            aurora[0].withValues(alpha: 0.14),
            Colors.white.withValues(alpha: 0.04),
          ],
        ),
        borderRadius: BorderRadius.circular(OmniRadii.xl),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          OmniArtwork(
            url: item.coverUrl,
            size: 52,
            radius: 14,
            fallbackIcon: Icons.album_rounded,
          ),
          const SizedBox(width: OmniSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.artists.isEmpty
                      ? context.tr('Неизвестный исполнитель')
                      : item.artists.map((a) => context.tr(a)).join(', '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TrackHeading extends StatelessWidget {
  const _TrackHeading({
    required this.item,
    required this.player,
    required this.centered,
  });

  final PlayerQueueItem item;
  final PlayerState player;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final textAlign = centered ? TextAlign.center : TextAlign.start;
    final alignment = centered
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;
    final lossless = _isLosslessCodec(item.codecLabel);
    return Column(
      crossAxisAlignment: alignment,
      children: [
        Text(
          item.title,
          textAlign: textAlign,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: centered ? 26 : 28,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.6,
            height: 1.12,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: OmniSpace.xs),
        Text(
          item.artists.isEmpty
              ? context.tr('Неизвестный исполнитель')
              : item.artists.map((a) => context.tr(a)).join(', '),
          textAlign: textAlign,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            color: Colors.white.withValues(alpha: 0.75),
          ),
        ),
        const SizedBox(height: OmniSpace.md),
        Wrap(
          alignment: centered ? WrapAlignment.center : WrapAlignment.start,
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.xs,
          children: [
            if (item.album != null && item.album!.trim().isNotEmpty)
              _InfoChip(item.album!.trim()),
            if (item.sourceBadge != null)
              _InfoChip(context.tr(item.sourceBadge!)),
            if (item.codecLabel != null) _InfoChip(item.codecLabel!),
            if (item.bitrateKbps != null && item.bitrateKbps! > 0)
              _InfoChip('${item.bitrateKbps} kbps'),
            if (lossless) const _InfoChip('Lossless', highlighted: true),
            if (player.resolvedSourceId == 'preview')
              _InfoChip(
                context.tr('Превью 30 с'),
                key: const ValueKey('player-preview-badge'),
                highlighted: true,
              ),
            if (item.bitrateKbps != null &&
                item.bitrateKbps! > 0 &&
                item.bitrateKbps! < 96)
              _InfoChip(context.tr('Низкий битрейт')),
            if (item.cue != null) _InfoChip('CUE ${item.cue!.trackNumber}'),
          ],
        ),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.errorText, required this.onRetry});

  final String errorText;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('player-error'),
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: Colors.redAccent.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: Colors.redAccent,
            size: 20,
          ),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              context.tr(errorText),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                color: Colors.white.withValues(alpha: 0.86),
              ),
            ),
          ),
          const SizedBox(width: OmniSpace.xs),
          OutlinedButton(
            key: const ValueKey('player-retry'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: BorderSide(color: Colors.white.withValues(alpha: 0.28)),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: onRetry,
            child: Text(context.tr('Повторить')),
          ),
        ],
      ),
    );
  }
}

class _PlayerTabsPill extends StatelessWidget {
  const _PlayerTabsPill({
    required this.segments,
    required this.selectedValue,
    required this.onSelected,
  });

  final List<_PlayerTabSpec> segments;
  final int selectedValue;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    var selectedIndex = segments.indexWhere((s) => s.value == selectedValue);
    if (selectedIndex < 0) selectedIndex = 0;
    return Container(
      key: const ValueKey('player-tabs'),
      height: 44,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.32),
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final segmentWidth = constraints.maxWidth / segments.length;
          return Stack(
            fit: StackFit.expand,
            children: [
              AnimatedPositioned(
                duration: reduceMotion ? Duration.zero : OmniMotion.normal,
                curve: OmniMotion.emphasized,
                left: segmentWidth * selectedIndex,
                top: 0,
                bottom: 0,
                width: segmentWidth,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(OmniRadii.pill),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        scheme.primary,
                        Color.lerp(scheme.primary, scheme.secondary, 0.65)!,
                      ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.36),
                        blurRadius: 14,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                children: [
                  for (var i = 0; i < segments.length; i++)
                    Expanded(
                      child: Semantics(
                        button: true,
                        selected: i == selectedIndex,
                        child: InkWell(
                          key: ValueKey('player-tab-${segments[i].value}'),
                          borderRadius: BorderRadius.circular(OmniRadii.pill),
                          onTap: () => onSelected(segments[i].value),
                          child: Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    segments[i].icon,
                                    size: 17,
                                    color: Colors.white.withValues(
                                      alpha: i == selectedIndex ? 1 : 0.72,
                                    ),
                                  ),
                                  const SizedBox(width: OmniSpace.xs),
                                  Text(
                                    context.tr(segments[i].label),
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white.withValues(
                                        alpha: i == selectedIndex ? 1 : 0.72,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Position of a chapter start on the progress bar as a 0..1 fraction.
double chapterPositionFraction(int startMs, int durationMs) {
  if (durationMs <= 0 || startMs <= 0) return 0.0;
  final fraction = startMs / durationMs;
  if (!fraction.isFinite) return 0.0;
  return fraction.clamp(0.0, 1.0).toDouble();
}

class _ProgressSection extends ConsumerStatefulWidget {
  const _ProgressSection({
    required this.player,
    required this.controller,
    required this.seed,
  });

  final PlayerState player;
  final PlayerController controller;
  final Color seed;

  @override
  ConsumerState<_ProgressSection> createState() => _ProgressSectionState();
}

class _ProgressSectionState extends ConsumerState<_ProgressSection> {
  String? _trackId;
  List<DbChapter> _chapters = const [];

  @override
  void initState() {
    super.initState();
    _trackId = widget.player.current?.id;
    _loadChapters(_trackId);
  }

  @override
  void didUpdateWidget(covariant _ProgressSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextId = widget.player.current?.id;
    if (nextId != _trackId) {
      _trackId = nextId;
      _chapters = const [];
      _loadChapters(nextId);
    }
  }

  Future<void> _loadChapters(String? trackId) async {
    if (trackId == null || trackId.isEmpty) return;
    try {
      final loaded = await ref.read(appDatabaseProvider).chapters(trackId);
      if (!mounted || _trackId != trackId) return;
      setState(() => _chapters = loaded);
    } catch (error) {
      if (!mounted || _trackId != trackId) return;
      debugPrint('OmniMusic: chapters load skipped (${error.runtimeType})');
      setState(() => _chapters = const []);
    }
  }

  DbChapter? _activeChapter(int positionMs) {
    if (_chapters.isEmpty) return null;
    DbChapter active = _chapters.first;
    for (final chapter in _chapters) {
      if (chapter.startMs <= positionMs) {
        active = chapter;
      } else {
        break;
      }
    }
    return active;
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final controller = widget.controller;
    final audio = player.audio;
    final aurora = OmniPalette.aurora(widget.seed);
    final durationMs = audio.duration.inMilliseconds;
    final maxMs = durationMs > 0 ? durationMs : 1;
    final valueMs = audio.position.inMilliseconds.clamp(0, maxMs);
    final chapters = _chapters;
    final activeChapter = _activeChapter(audio.position.inMilliseconds);
    final timeStyle = TextStyle(
      color: Colors.white.withValues(alpha: 0.62),
      fontSize: 12,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            return Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    trackShape: _GlowSliderTrackShape(
                      glowColor: aurora[0],
                      accentColor: aurora[1],
                    ),
                    activeTrackColor: aurora[0],
                    inactiveTrackColor: Colors.white.withValues(alpha: 0.16),
                    thumbColor: Colors.white,
                    overlayColor: aurora[0].withValues(alpha: 0.20),
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 7,
                      elevation: 6,
                      pressedElevation: 10,
                    ),
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: 18,
                    ),
                    showValueIndicator: ShowValueIndicator.never,
                  ),
                  child: Slider(
                    key: const ValueKey('player-progress'),
                    min: 0,
                    max: maxMs.toDouble(),
                    value: valueMs.toDouble(),
                    onChanged: (value) =>
                        controller.seek(Duration(milliseconds: value.round())),
                  ),
                ),
                if (chapters.isNotEmpty && durationMs > 0)
                  for (var i = 0; i < chapters.length; i++)
                    Positioned(
                      left:
                          (chapterPositionFraction(
                                        chapters[i].startMs,
                                        durationMs,
                                      ) *
                                      width -
                                  6)
                              .clamp(0.0, math.max(0.0, width - 12)),
                      top: 2,
                      bottom: 2,
                      child: Tooltip(
                        message: chapters[i].title,
                        child: GestureDetector(
                          key: ValueKey('player-chapter-marker-$i'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () => controller.seek(
                            Duration(milliseconds: chapters[i].startMs),
                          ),
                          child: SizedBox(
                            width: 12,
                            child: Center(
                              child: Container(
                                width: 2,
                                height: 14,
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.78),
                                  borderRadius: BorderRadius.circular(1),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
              ],
            );
          },
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: OmniSpace.xxs),
          child: Row(
            children: [
              Text(formatDuration(audio.position), style: timeStyle),
              Expanded(
                child: activeChapter == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Text(
                          '• ${activeChapter.title}',
                          key: const ValueKey('player-chapter-label'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: timeStyle,
                        ),
                      ),
              ),
              _SeekChip(
                key: const ValueKey('player-seek-back'),
                label: context.tr('−15 с'),
                tooltip: context.tr('Назад на 15 секунд'),
                onTap: () => controller.seekBy(const Duration(seconds: -15)),
              ),
              const SizedBox(width: OmniSpace.xs),
              _SeekChip(
                key: const ValueKey('player-seek-forward'),
                label: context.tr('+30 с'),
                tooltip: context.tr('Вперёд на 30 секунд'),
                onTap: () => controller.seekBy(const Duration(seconds: 30)),
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(formatDuration(audio.duration), style: timeStyle),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _GlowSliderTrackShape extends SliderTrackShape with BaseSliderTrackShape {
  const _GlowSliderTrackShape({
    required this.glowColor,
    required this.accentColor,
  });

  final Color glowColor;
  final Color accentColor;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    final trackRect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    if (trackRect.width <= 0 || trackRect.height <= 0) return;
    final canvas = context.canvas;
    final radius = Radius.circular(trackRect.height / 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(trackRect, radius),
      Paint()..color = Colors.white.withValues(alpha: 0.16),
    );
    final dx = thumbCenter.dx.clamp(trackRect.left, trackRect.right);
    final activeRect = textDirection == TextDirection.rtl
        ? Rect.fromLTRB(dx, trackRect.top, trackRect.right, trackRect.bottom)
        : Rect.fromLTRB(trackRect.left, trackRect.top, dx, trackRect.bottom);
    if (activeRect.width <= 0.5) return;
    final activeRRect = RRect.fromRectAndRadius(activeRect, radius);
    canvas.drawRRect(
      activeRRect.inflate(0.5),
      Paint()
        ..color = glowColor.withValues(alpha: 0.55)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
    );
    canvas.drawRRect(
      activeRRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [glowColor, accentColor],
        ).createShader(activeRect),
    );
  }
}

class _SeekChip extends StatelessWidget {
  const _SeekChip({
    super.key,
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(OmniRadii.pill),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: Colors.white.withValues(alpha: 0.82),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

class _TransportRow extends StatelessWidget {
  const _TransportRow({
    required this.player,
    required this.controller,
    required this.scheme,
    required this.seed,
  });

  final PlayerState player;
  final PlayerController controller;
  final ColorScheme scheme;
  final Color seed;

  @override
  Widget build(BuildContext context) {
    final repeatLabel = switch (player.repeatMode) {
      QueueRepeatMode.off => context.tr('Повтор выключен'),
      QueueRepeatMode.all => context.tr('Повтор всех треков'),
      QueueRepeatMode.one => context.tr('Повтор текущего трека'),
    };
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _SecondaryTransportButton(
          key: const ValueKey('player-shuffle'),
          tooltip: player.shuffleEnabled
              ? context.tr('Перемешивание включено')
              : context.tr('Перемешивание'),
          icon: Icons.shuffle_rounded,
          active: player.shuffleEnabled,
          scheme: scheme,
          onPressed: controller.toggleShuffle,
        ),
        IconButton(
          key: const ValueKey('player-prev'),
          tooltip: context.tr('Предыдущий'),
          iconSize: 34,
          color: Colors.white,
          onPressed: controller.previous,
          icon: const Icon(Icons.skip_previous_rounded),
        ),
        _PlayPauseButton(player: player, controller: controller, seed: seed),
        IconButton(
          key: const ValueKey('player-next'),
          tooltip: context.tr('Следующий'),
          iconSize: 34,
          color: Colors.white,
          onPressed: controller.next,
          icon: const Icon(Icons.skip_next_rounded),
        ),
        _SecondaryTransportButton(
          key: const ValueKey('player-repeat'),
          tooltip: repeatLabel,
          icon: player.repeatMode == QueueRepeatMode.one
              ? Icons.repeat_one_rounded
              : Icons.repeat_rounded,
          active: player.repeatMode != QueueRepeatMode.off,
          scheme: scheme,
          onPressed: controller.cycleRepeatMode,
        ),
      ],
    );
  }
}

class _SecondaryTransportButton extends StatelessWidget {
  const _SecondaryTransportButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.active,
    required this.scheme,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final bool active;
  final ColorScheme scheme;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      iconSize: 23,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        minimumSize: const Size(42, 42),
        padding: EdgeInsets.zero,
        foregroundColor: active
            ? scheme.primary
            : Colors.white.withValues(alpha: 0.72),
        backgroundColor: active
            ? scheme.primary.withValues(alpha: 0.16)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.pill),
        ),
      ),
      icon: Icon(icon),
    );
  }
}

class _PlayPauseButton extends StatelessWidget {
  const _PlayPauseButton({
    required this.player,
    required this.controller,
    required this.seed,
  });

  final PlayerState player;
  final PlayerController controller;
  final Color seed;

  @override
  Widget build(BuildContext context) {
    final audio = player.audio;
    final loading = player.loading || audio.buffering;
    final aurora = OmniPalette.aurora(seed);
    final gradientStart = aurora[0];
    final gradientEnd = aurora[1];
    final iconColor = gradientStart.computeLuminance() > 0.55
        ? const Color(0xFF0A0C12)
        : Colors.white;
    return Container(
      width: 76,
      height: 76,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [gradientStart, gradientEnd],
        ),
        boxShadow: [
          BoxShadow(
            color: gradientStart.withValues(alpha: 0.50),
            blurRadius: 28,
            spreadRadius: 1,
            offset: const Offset(0, 8),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('player-play-pause'),
          customBorder: const CircleBorder(),
          onTap: player.loading ? null : () => controller.togglePlayPause(),
          child: Center(
            child: loading
                ? SizedBox(
                    width: 28,
                    height: 28,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.6,
                      color: iconColor,
                    ),
                  )
                : Icon(
                    audio.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: 40,
                    color: iconColor,
                  ),
          ),
        ),
      ),
    );
  }
}

class _VolumeSlider extends StatelessWidget {
  const _VolumeSlider({
    required this.player,
    required this.controller,
    required this.scheme,
  });

  final PlayerState player;
  final PlayerController controller;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final volume = player.volume.clamp(0.0, 1.0);
    return Row(
      children: [
        Icon(
          volume <= 0.001
              ? Icons.volume_off_rounded
              : (volume < 0.5
                    ? Icons.volume_down_rounded
                    : Icons.volume_up_rounded),
          size: 19,
          color: Colors.white.withValues(alpha: 0.72),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: scheme.primary,
              inactiveTrackColor: Colors.white.withValues(alpha: 0.16),
              thumbColor: Colors.white,
              overlayColor: scheme.primary.withValues(alpha: 0.18),
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              showValueIndicator: ShowValueIndicator.never,
            ),
            child: Slider(
              key: const ValueKey('player-volume'),
              min: 0,
              max: 1,
              value: volume,
              onChanged: controller.setVolume,
            ),
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(
            '${(volume * 100).round()}%',
            textAlign: TextAlign.end,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: Colors.white.withValues(alpha: 0.62),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

class _InfoPanel extends StatelessWidget {
  const _InfoPanel({required this.item, required this.player});

  final PlayerQueueItem item;
  final PlayerState player;

  @override
  Widget build(BuildContext context) {
    final duration = item.duration;
    final sampleRate = player.audio.detectedSampleRateHz;
    final rows = <(String, String)>[
      (
        context.tr('Исполнитель'),
        item.artists.isEmpty
            ? context.tr('Неизвестный исполнитель')
            : item.artists.map((a) => context.tr(a)).join(', '),
      ),
      (
        context.tr('Альбом'),
        (item.album?.trim().isNotEmpty ?? false) ? item.album! : '—',
      ),
      (
        context.tr('Длительность'),
        duration == null ? '—' : formatDuration(duration),
      ),
      (
        context.tr('Источник'),
        item.sourceBadge == null ? '—' : context.tr(item.sourceBadge!),
      ),
      (context.tr('Тип'), _kindLabel(context, item.kind)),
      (
        context.tr('Кодек'),
        item.codecLabel ?? player.audio.detectedFormat ?? '—',
      ),
      (
        context.tr('Битрейт'),
        item.bitrateKbps != null && item.bitrateKbps! > 0
            ? '${item.bitrateKbps} kbps'
            : '—',
      ),
      if (sampleRate != null && sampleRate > 0)
        (
          context.tr('Частота'),
          context.trArgs('{0} кГц', [(sampleRate / 1000).toStringAsFixed(1)]),
        ),
      if (item.cue != null)
        ('CUE', context.trArgs('Трек {0}', [item.cue!.trackNumber])),
      (context.tr('Контекст'), _contextLabel(context, item.context)),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.tr('Информация о треке'),
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: Colors.white.withValues(alpha: 0.92),
          ),
        ),
        const SizedBox(height: OmniSpace.sm),
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: OmniSpace.md,
            vertical: OmniSpace.xs,
          ),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(OmniRadii.lg),
            border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
          ),
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    color: Colors.white.withValues(alpha: 0.06),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 104,
                        child: Text(
                          rows[i].$1,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: Colors.white.withValues(alpha: 0.54),
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          rows[i].$2,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Colors.white.withValues(alpha: 0.90),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _LyricsPrompt extends StatelessWidget {
  const _LyricsPrompt({
    required this.player,
    required this.scheme,
    required this.onFetch,
    required this.onShow,
  });

  final PlayerState player;
  final ColorScheme scheme;
  final Future<void> Function({String? translateTo}) onFetch;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        if (player.lyricsLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: OmniSpace.sm),
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else
          Icon(
            Icons.lyrics_outlined,
            size: 30,
            color: Colors.white.withValues(alpha: 0.55),
          ),
        const SizedBox(height: OmniSpace.sm),
        Text(
          player.lyricsError != null
              ? context.tr(player.lyricsError!)
              : context.tr(
                  player.lyricsLoading
                      ? 'Ищем текст…'
                      : player.lyrics != null
                      ? 'Текст загружен'
                      : 'Текст песни ещё не загружен',
                ),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.70),
            fontSize: 12.5,
            height: 1.35,
          ),
        ),
        const SizedBox(height: OmniSpace.md),
        if (!player.lyricsLoading)
          player.lyrics != null
              ? FilledButton.tonalIcon(
                  key: const ValueKey('player-lyrics-show'),
                  onPressed: onShow,
                  icon: const Icon(Icons.lyrics_rounded, size: 18),
                  label: Text(context.tr('Показать текст')),
                )
              : FilledButton.tonalIcon(
                  key: const ValueKey('player-lyrics-fetch'),
                  onPressed: onFetch,
                  icon: const Icon(Icons.search_rounded, size: 18),
                  label: Text(context.tr('Найти текст')),
                ),
      ],
    );
  }
}

class _SleepTimerChips extends StatelessWidget {
  const _SleepTimerChips({required this.player, required this.controller});

  final PlayerState player;
  final PlayerController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(
            left: OmniSpace.xxs,
            bottom: OmniSpace.xs,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.bedtime_outlined,
                size: 16,
                color: Colors.white.withValues(alpha: 0.62),
              ),
              const SizedBox(width: OmniSpace.xs),
              Text(
                context.tr('Таймер сна'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.white.withValues(alpha: 0.62),
                ),
              ),
            ],
          ),
        ),
        Wrap(
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.xs,
          alignment: WrapAlignment.center,
          children: [
            ActionChip(
              key: const ValueKey('player-sleep-15'),
              avatar: Icon(
                Icons.bedtime_rounded,
                size: 16,
                color: scheme.primary,
              ),
              label: Text(context.tr('Сон 15 мин')),
              onPressed: () =>
                  controller.setSleepTimer(const Duration(minutes: 15)),
            ),
            ActionChip(
              key: const ValueKey('player-sleep-30'),
              label: Text(context.tr('30 мин')),
              onPressed: () =>
                  controller.setSleepTimer(const Duration(minutes: 30)),
            ),
            ActionChip(
              key: const ValueKey('player-sleep-track'),
              label: Text(context.tr('После трека')),
              onPressed: () => controller.setSleepTimer(
                Duration.zero,
                afterCurrentTrack: true,
              ),
            ),
            if (player.hasSleepTimer)
              ActionChip(
                key: const ValueKey('player-sleep-cancel'),
                avatar: const Icon(Icons.close_rounded, size: 16),
                label: Text(
                  player.sleepEndsAtMs != null
                      ? context.trArgs('Осталось {0}', [
                          formatDuration(
                            Duration(
                              milliseconds:
                                  (player.sleepEndsAtMs! -
                                          DateTime.now().millisecondsSinceEpoch)
                                      .clamp(0, 1 << 40),
                            ),
                          ),
                        ])
                      : context.tr('После трека'),
                ),
                onPressed: controller.cancelSleepTimer,
              ),
            if (player.sleepEndsAtMs != null)
              ActionChip(
                key: const ValueKey('player-sleep-extend'),
                avatar: const Icon(Icons.more_time_rounded, size: 16),
                label: Text(
                  player.sleepExtends > 0
                      ? context.trArgs('+5 мин ({0})', [player.sleepExtends])
                      : context.tr('+5 мин'),
                ),
                onPressed: () =>
                    controller.extendSleepTimer(const Duration(minutes: 5)),
              ),
          ],
        ),
      ],
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip(this.label, {super.key, this.highlighted = false});

  final String label;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: highlighted
            ? scheme.secondary.withValues(alpha: 0.24)
            : Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(OmniRadii.sm),
        border: Border.all(
          color: highlighted
              ? scheme.secondary.withValues(alpha: 0.50)
              : Colors.white.withValues(alpha: 0.10),
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: highlighted
              ? Colors.white
              : Colors.white.withValues(alpha: 0.72),
        ),
      ),
    );
  }
}

bool _isLosslessCodec(String? codecLabel) {
  final label = codecLabel?.trim().toUpperCase() ?? '';
  return label == 'FLAC' ||
      label == 'ALAC' ||
      label == 'WAV' ||
      label == 'AIFF' ||
      label == 'DSD';
}

String _kindLabel(BuildContext context, PlaybackKind kind) => switch (kind) {
  PlaybackKind.local => context.tr('Локальный файл'),
  PlaybackKind.youtube => 'YouTube Music',
  PlaybackKind.radio => context.tr('Интернет-радио'),
  PlaybackKind.catalog => context.tr('Онлайн-каталог'),
  PlaybackKind.subsonic => 'OpenSubsonic',
  PlaybackKind.podcast => context.tr('Подкаст'),
};

String _contextLabel(BuildContext context, String source) => switch (source) {
  'library' => context.tr('Медиатека'),
  'search' => context.tr('Поиск'),
  'playlist' => context.tr('Плейлист'),
  'wave' => context.tr('Моя волна'),
  'smart_playlist' => context.tr('Smart-плейлист'),
  'subsonic' => 'OpenSubsonic',
  'radio' => context.tr('Радио'),
  'podcast' => context.tr('Подкасты'),
  'similar' => context.tr('Похожие треки'),
  'lan' => context.tr('Сеть (LAN)'),
  _ => context.tr('Плеер'),
};
