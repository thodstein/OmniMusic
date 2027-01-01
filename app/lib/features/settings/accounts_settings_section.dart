import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../src/rust/api.dart' as rust;
import 'accounts_controller.dart';
import 'sources_controller.dart';
import 'web_login_page.dart';

/// Settings card for the account centre: Spotify / YouTube Music WebView logins,
/// the Deezer library over the ARL session and local playlist imports.
class AccountsSettingsSection extends ConsumerStatefulWidget {
  const AccountsSettingsSection({super.key});

  @override
  ConsumerState<AccountsSettingsSection> createState() =>
      _AccountsSettingsSectionState();
}

class _AccountsSettingsSectionState
    extends ConsumerState<AccountsSettingsSection> {
  final _spotifyDc = TextEditingController();
  final _spotifyKey = TextEditingController();
  final _youtubeCookie = TextEditingController();
  final _deezerCreateTitle = TextEditingController();
  final _deezerCreateTrackIds = TextEditingController();
  final _deezerPlaylistId = TextEditingController();
  final _deezerTrackIds = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await ref.read(accountsControllerProvider.notifier).ensureLoaded();
      if (!mounted) return;
      await ref.read(sourcesControllerProvider.notifier).ensureLoaded();
    });
  }

  @override
  void dispose() {
    _spotifyDc.dispose();
    _spotifyKey.dispose();
    _youtubeCookie.dispose();
    _deezerCreateTitle.dispose();
    _deezerCreateTrackIds.dispose();
    _deezerPlaylistId.dispose();
    _deezerTrackIds.dispose();
    super.dispose();
  }

  static List<String> _splitIds(String raw) {
    final out = <String>[];
    for (final part in raw.split(RegExp(r'[\s,;]+'))) {
      final value = part.trim();
      if (value.isEmpty || out.contains(value)) continue;
      out.add(value);
    }
    return out;
  }

  static String _spotifyId(rust.CanonicalTrack track) {
    final hint = (track.sourceHints['spotify'] ?? '').trim();
    return hint.isEmpty ? track.id : hint;
  }

  static String _youtubeId(rust.CanonicalTrack track) {
    final hint = (track.sourceHints['youtube'] ?? '').trim();
    return hint.isEmpty ? track.id : hint;
  }

  static String _deezerId(rust.CanonicalTrack track) {
    final hint = (track.sourceHints['deezer'] ?? '').trim();
    return hint.isEmpty ? track.id : hint;
  }

  // ---- navigation / dialogs --------------------------------------------------------------

  Future<void> _openSpotifyLogin() async {
    final controller = ref.read(accountsControllerProvider.notifier);
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => WebLoginPage(
          title: context.tr('Вход в Spotify'),
          description: context.tr(
            'Войдите в аккаунт Spotify — приложение само заберёт cookie sp_dc '
            'из браузера. На компьютере введите cookie вручную.',
          ),
          startUrl: 'https://accounts.spotify.com/login',
          browserUrl: 'https://accounts.spotify.com/login',
          extractor: extractSpotifyCredentials,
          manualFields: [
            const WebLoginManualField(key: 'sp_dc', label: 'sp_dc cookie'),
            WebLoginManualField(
              key: 'sp_key',
              label: context.tr('sp_key cookie (необязательно)'),
              hint: context.tr('оставьте пустым, если браузер не выдал sp_key'),
            ),
          ],
          onSubmit: (values) => controller.loginSpotifyFromForm(
            spDc: values['sp_dc'] ?? '',
            spKey: values['sp_key'] ?? '',
          ),
        ),
      ),
    );
    if (!mounted || result != true) return;
    _spotifyDc.clear();
    _spotifyKey.clear();
  }

  Future<void> _openYoutubeLogin() async {
    final controller = ref.read(accountsControllerProvider.notifier);
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => WebLoginPage(
          title: context.tr('Вход в YouTube Music'),
          description: context.tr(
            'Войдите в аккаунт Google — приложение найдёт cookie music.youtube.com '
            '(нужен SAPISID). На компьютере вставьте cookie вручную.',
          ),
          startUrl:
              'https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube'
              '&passive=true&continue=https%3A%2F%2Fmusic.youtube.com%2F',
          browserUrl: 'https://accounts.google.com/ServiceLogin',
          extractor: extractYoutubeCookie,
          manualFields: [
            WebLoginManualField(
              key: 'cookie',
              label: context.tr('Cookie YouTube Music'),
              hint: context.tr('SAPISID=…; SID=…; HSID=… (одна строка)'),
            ),
          ],
          onSubmit: (values) =>
              controller.loginYoutubeFromForm(values['cookie'] ?? ''),
        ),
      ),
    );
    if (!mounted || result != true) return;
    _youtubeCookie.clear();
  }

  // ---- manual login ---------------------------------------------------------------------

  Future<void> _saveSpotifyManual() async {
    final controller = ref.read(accountsControllerProvider.notifier);
    await controller.loginSpotify(_spotifyDc.text, _spotifyKey.text);
    if (!mounted) return;
    final next = ref.read(accountsControllerProvider);
    if (next.status.spotifyConfigured && next.error == null) {
      _spotifyDc.clear();
      _spotifyKey.clear();
    }
  }

  Future<void> _saveYoutubeManual() async {
    final controller = ref.read(accountsControllerProvider.notifier);
    await controller.loginYoutube(_youtubeCookie.text);
    if (!mounted) return;
    final next = ref.read(accountsControllerProvider);
    if (next.status.youtubeConfigured && next.error == null) {
      _youtubeCookie.clear();
    }
  }

  // ---- Deezer playlist writes -----------------------------------------------------------

  Future<void> _createDeezerPlaylist() async {
    final controller = ref.read(accountsControllerProvider.notifier);
    await controller.createDeezerPlaylist(
      title: _deezerCreateTitle.text,
      trackIds: _splitIds(_deezerCreateTrackIds.text),
    );
    if (!mounted) return;
    if (ref.read(accountsControllerProvider).error == null) {
      _deezerCreateTitle.clear();
      _deezerCreateTrackIds.clear();
    }
  }

  Future<void> _addToDeezerPlaylist() async {
    await ref
        .read(accountsControllerProvider.notifier)
        .addToDeezerPlaylist(
          playlistId: _deezerPlaylistId.text,
          trackIds: _splitIds(_deezerTrackIds.text),
        );
  }

  Future<void> _removeFromDeezerPlaylist() async {
    await ref
        .read(accountsControllerProvider.notifier)
        .removeFromDeezerPlaylist(
          playlistId: _deezerPlaylistId.text,
          trackIds: _splitIds(_deezerTrackIds.text),
        );
  }

  // ---- status texts ---------------------------------------------------------------------

  static String _spotifyStatusText(
    BuildContext context,
    AccountsState accounts,
  ) {
    final status = accounts.status;
    final error = status.spotifyError;
    if (error != null && error.isNotEmpty) return context.tr(error);
    if (!status.spotifyConfigured) {
      return context.tr('Не подключён — лайки и плейлисты Spotify недоступны');
    }
    final name = status.spotifyDisplayName;
    return name != null && name.isNotEmpty
        ? context.trArgs('Подключён: {0}', [name])
        : context.tr('Подключён');
  }

  static String _youtubeStatusText(
    BuildContext context,
    AccountsState accounts,
  ) {
    final status = accounts.status;
    final error = status.youtubeError;
    if (error != null && error.isNotEmpty) return context.tr(error);
    if (!status.youtubeConfigured) {
      return context.tr(
        'Не подключён — лайки и плейлисты YouTube Music недоступны',
      );
    }
    final name = status.youtubeName;
    return name != null && name.isNotEmpty
        ? context.trArgs('Подключён: {0}', [name])
        : context.tr('Подключён');
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(accountsControllerProvider);
    final controller = ref.read(accountsControllerProvider.notifier);
    final sources = ref.watch(sourcesControllerProvider);
    final settings = ref.watch(appSettingsProvider);
    final scheme = Theme.of(context).colorScheme;
    final busy = accounts.busy;

    return _AccountsCard(
      title: context.tr('Аккаунты сервисов'),
      subtitle: context.tr(
        'Вход в Spotify и YouTube Music через WebView, библиотека Deezer по ARL, '
        'импорт лайков и плейлистов в локальные плейлисты. Секреты хранятся только '
        'в защищённом хранилище устройства.',
      ),
      icon: Icons.account_circle_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _SubHeading(context.tr('Статус аккаунтов'))),
              if (busy) ...[
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: OmniSpace.sm),
              ],
              OutlinedButton.icon(
                key: const ValueKey('accounts-refresh'),
                onPressed: busy ? null : controller.load,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(context.tr('Обновить статус')),
              ),
            ],
          ),
          if (accounts.error != null) ...[
            const SizedBox(height: OmniSpace.sm),
            _AccountsBanner(
              key: const ValueKey('accounts-error'),
              text: context.tr(accounts.error!),
              color: scheme.error,
              icon: Icons.error_outline_rounded,
            ),
          ],
          if (accounts.info != null) ...[
            const SizedBox(height: OmniSpace.sm),
            _AccountsBanner(
              key: const ValueKey('accounts-info'),
              text: context.tr(accounts.info!),
              color: scheme.primary,
              icon: Icons.check_circle_outline_rounded,
            ),
          ],
          const SizedBox(height: OmniSpace.md),
          ..._buildSpotify(scheme, accounts, controller, busy),
          const SizedBox(height: OmniSpace.lg),
          const Divider(height: 1),
          const SizedBox(height: OmniSpace.lg),
          ..._buildYoutube(scheme, accounts, controller, busy),
          const SizedBox(height: OmniSpace.lg),
          const Divider(height: 1),
          const SizedBox(height: OmniSpace.lg),
          ..._buildDeezer(scheme, accounts, sources, settings, busy),
        ],
      ),
    );
  }

  List<Widget> _buildSpotify(
    ColorScheme scheme,
    AccountsState accounts,
    AccountsController controller,
    bool busy,
  ) {
    final status = accounts.status;
    final connected = status.spotifyConfigured;
    final profileParts = <String>[
      if ((status.spotifyDisplayName ?? '').isNotEmpty)
        status.spotifyDisplayName!,
      if ((status.spotifyUserId ?? '').isNotEmpty) 'ID ${status.spotifyUserId}',
      if ((accounts.spotifyEmail ?? '').isNotEmpty) accounts.spotifyEmail!,
    ];
    return [
      const _SubHeading('Spotify'),
      Text(
        _spotifyStatusText(context, accounts),
        key: const ValueKey('accounts-spotify-status'),
        style: TextStyle(
          fontSize: 12,
          height: 1.35,
          color: (status.spotifyError ?? '').isNotEmpty
              ? scheme.error
              : scheme.onSurfaceVariant,
        ),
      ),
      if (profileParts.isNotEmpty) ...[
        const SizedBox(height: OmniSpace.xs),
        Text(
          context.trArgs('Профиль: {0}', [profileParts.join(' · ')]),
          key: const ValueKey('accounts-spotify-profile-info'),
          style: TextStyle(
            fontSize: 12,
            height: 1.35,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
      const SizedBox(height: OmniSpace.sm),
      Wrap(
        spacing: OmniSpace.sm,
        runSpacing: OmniSpace.xs,
        children: [
          FilledButton.icon(
            key: const ValueKey('accounts-spotify-web-login'),
            onPressed: busy ? null : _openSpotifyLogin,
            icon: const Icon(Icons.public_rounded, size: 18),
            label: Text(context.tr('Войти через WebView')),
          ),
          OutlinedButton.icon(
            key: const ValueKey('accounts-spotify-profile'),
            onPressed: busy || !connected
                ? null
                : controller.refreshSpotifyProfile,
            icon: const Icon(Icons.person_outline_rounded, size: 18),
            label: Text(context.tr('Профиль')),
          ),
          OutlinedButton.icon(
            key: const ValueKey('accounts-spotify-logout'),
            onPressed: busy || !connected ? null : controller.logoutSpotify,
            icon: const Icon(Icons.logout_rounded, size: 18),
            label: Text(context.tr('Выйти из Spotify')),
          ),
        ],
      ),
      const SizedBox(height: OmniSpace.sm),
      TextField(
        key: const ValueKey('accounts-spotify-sp-dc'),
        controller: _spotifyDc,
        obscureText: true,
        decoration: InputDecoration(
          isDense: true,
          labelText: 'sp_dc cookie',
          hintText: context.tr('значение cookie sp_dc из браузера'),
          prefixIcon: const Icon(Icons.cookie_outlined, size: 18),
        ),
      ),
      const SizedBox(height: OmniSpace.xs),
      TextField(
        key: const ValueKey('accounts-spotify-sp-key'),
        controller: _spotifyKey,
        obscureText: true,
        decoration: InputDecoration(
          isDense: true,
          labelText: context.tr('sp_key cookie (необязательно)'),
          prefixIcon: const Icon(Icons.key_rounded, size: 18),
        ),
      ),
      const SizedBox(height: OmniSpace.sm),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.icon(
          key: const ValueKey('accounts-spotify-save'),
          onPressed: busy ? null : _saveSpotifyManual,
          icon: const Icon(Icons.save_rounded, size: 18),
          label: Text(context.tr('Сохранить')),
        ),
      ),
      const SizedBox(height: OmniSpace.md),
      Text(
        context.tr('Библиотека Spotify'),
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: scheme.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: OmniSpace.xs),
      Wrap(
        spacing: OmniSpace.sm,
        runSpacing: OmniSpace.xs,
        children: [
          OutlinedButton.icon(
            key: const ValueKey('accounts-spotify-import-saved'),
            onPressed: busy || !connected
                ? null
                : controller.importSpotifySaved,
            icon: const Icon(Icons.favorite_rounded, size: 18),
            label: Text(context.tr('Импортировать лайки Spotify')),
          ),
          OutlinedButton.icon(
            key: const ValueKey('accounts-spotify-load-playlists'),
            onPressed: busy || !connected
                ? null
                : controller.loadSpotifyPlaylists,
            icon: const Icon(Icons.queue_music_rounded, size: 18),
            label: Text(context.tr('Плейлисты Spotify')),
          ),
          OutlinedButton.icon(
            key: const ValueKey('accounts-spotify-recommendations'),
            onPressed: busy || !connected
                ? null
                : controller.loadSpotifyRecommendations,
            icon: const Icon(Icons.auto_awesome_rounded, size: 18),
            label: Text(context.tr('Рекомендации Spotify')),
          ),
        ],
      ),
      if (accounts.spotifySavedTracks.isNotEmpty) ...[
        const SizedBox(height: OmniSpace.sm),
        _TrackActionList(
          listKey: const ValueKey('accounts-spotify-saved-list'),
          title: context.tr('Сохранённые треки Spotify'),
          tracks: accounts.spotifySavedTracks,
          idOf: _spotifyId,
          isLiked: (id) => accounts.spotifySavedLikedIds.contains(id),
          actionKeyPrefix: 'accounts-spotify-like',
          likedLabel: context.tr('Убрать лайк'),
          unlikedLabel: context.tr('Лайк'),
          busy: busy,
          onToggle: (id, liked) =>
              controller.setSpotifySaved(trackId: id, saved: liked),
        ),
      ],
      if (accounts.spotifyPlaylists.isNotEmpty) ...[
        const SizedBox(height: OmniSpace.sm),
        _RemotePlaylistList(
          listKey: const ValueKey('accounts-spotify-playlists'),
          playlists: accounts.spotifyPlaylists,
          keyPrefix: 'accounts-spotify-playlist-import',
          busy: busy,
          onImport: (playlist) => controller.importSpotifyPlaylist(
            playlistId: playlist.id,
            name: playlist.name,
          ),
        ),
      ],
    ];
  }

  List<Widget> _buildYoutube(
    ColorScheme scheme,
    AccountsState accounts,
    AccountsController controller,
    bool busy,
  ) {
    final status = accounts.status;
    final connected = status.youtubeConfigured;
    final display = <String>[
      if ((status.youtubeName ?? '').isNotEmpty) status.youtubeName!,
      if ((status.youtubePhotoUrl ?? '').isNotEmpty)
        context.tr('фото профиля загружено'),
    ];
    return [
      const _SubHeading('YouTube Music'),
      Text(
        _youtubeStatusText(context, accounts),
        key: const ValueKey('accounts-youtube-status'),
        style: TextStyle(
          fontSize: 12,
          height: 1.35,
          color: (status.youtubeError ?? '').isNotEmpty
              ? scheme.error
              : scheme.onSurfaceVariant,
        ),
      ),
      if (display.isNotEmpty) ...[
        const SizedBox(height: OmniSpace.xs),
        Text(
          context.trArgs('Профиль: {0}', [display.join(' · ')]),
          key: const ValueKey('accounts-youtube-profile-info'),
          style: TextStyle(
            fontSize: 12,
            height: 1.35,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
      const SizedBox(height: OmniSpace.sm),
      Wrap(
        spacing: OmniSpace.sm,
        runSpacing: OmniSpace.xs,
        children: [
          FilledButton.icon(
            key: const ValueKey('accounts-youtube-web-login'),
            onPressed: busy ? null : _openYoutubeLogin,
            icon: const Icon(Icons.public_rounded, size: 18),
            label: Text(context.tr('Войти через WebView')),
          ),
          OutlinedButton.icon(
            key: const ValueKey('accounts-youtube-profile'),
            onPressed: busy || !connected
                ? null
                : controller.refreshYoutubeProfile,
            icon: const Icon(Icons.person_outline_rounded, size: 18),
            label: Text(context.tr('Профиль')),
          ),
          OutlinedButton.icon(
            key: const ValueKey('accounts-youtube-logout'),
            onPressed: busy || !connected ? null : controller.logoutYoutube,
            icon: const Icon(Icons.logout_rounded, size: 18),
            label: Text(context.tr('Выйти из YouTube Music')),
          ),
        ],
      ),
      const SizedBox(height: OmniSpace.sm),
      TextField(
        key: const ValueKey('accounts-youtube-cookie'),
        controller: _youtubeCookie,
        obscureText: true,
        decoration: InputDecoration(
          isDense: true,
          labelText: context.tr('Cookie YouTube Music'),
          hintText: context.tr('SAPISID=…; SID=…; HSID=… (одна строка)'),
          prefixIcon: const Icon(Icons.cookie_outlined, size: 18),
        ),
      ),
      const SizedBox(height: OmniSpace.sm),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.icon(
          key: const ValueKey('accounts-youtube-save'),
          onPressed: busy ? null : _saveYoutubeManual,
          icon: const Icon(Icons.save_rounded, size: 18),
          label: Text(context.tr('Сохранить')),
        ),
      ),
      const SizedBox(height: OmniSpace.md),
      Text(
        context.tr('Библиотека YouTube Music'),
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: scheme.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: OmniSpace.xs),
      Wrap(
        spacing: OmniSpace.sm,
        runSpacing: OmniSpace.xs,
        children: [
          OutlinedButton.icon(
            key: const ValueKey('accounts-youtube-liked'),
            onPressed: busy || !connected
                ? null
                : controller.importYoutubeLikedSongs,
            icon: const Icon(Icons.thumb_up_rounded, size: 18),
            label: Text(context.tr('Лайки YouTube')),
          ),
          OutlinedButton.icon(
            key: const ValueKey('accounts-youtube-playlists'),
            onPressed: busy || !connected
                ? null
                : controller.loadYoutubePlaylists,
            icon: const Icon(Icons.queue_music_rounded, size: 18),
            label: Text(context.tr('Плейлисты YouTube')),
          ),
          OutlinedButton.icon(
            key: const ValueKey('accounts-youtube-history'),
            onPressed: busy || !connected
                ? null
                : controller.importYoutubeHistory,
            icon: const Icon(Icons.history_rounded, size: 18),
            label: Text(context.tr('История YouTube')),
          ),
        ],
      ),
      if (accounts.youtubeLikedTracks.isNotEmpty) ...[
        const SizedBox(height: OmniSpace.sm),
        _TrackActionList(
          listKey: const ValueKey('accounts-youtube-liked-list'),
          title: context.tr('Последние лайки YouTube'),
          tracks: accounts.youtubeLikedTracks,
          limit: 10,
          idOf: _youtubeId,
          isLiked: (id) => accounts.youtubeLikedIds.contains(id),
          actionKeyPrefix: 'accounts-youtube-like',
          likedLabel: context.tr('Убрать лайк'),
          unlikedLabel: context.tr('Лайк'),
          busy: busy,
          onToggle: (id, liked) =>
              controller.setYoutubeLiked(videoId: id, liked: liked),
        ),
      ],
      if (accounts.youtubePlaylists.isNotEmpty) ...[
        const SizedBox(height: OmniSpace.sm),
        _RemotePlaylistList(
          listKey: const ValueKey('accounts-youtube-playlists-list'),
          playlists: accounts.youtubePlaylists,
          keyPrefix: 'accounts-youtube-playlist-import',
          busy: busy,
          onImport: (playlist) => controller.importYoutubePlaylist(
            playlistId: playlist.id,
            name: playlist.name,
          ),
        ),
      ],
    ];
  }

  List<Widget> _buildDeezer(
    ColorScheme scheme,
    AccountsState accounts,
    SourcesState sources,
    AppSettingsState settings,
    bool busy,
  ) {
    final deezerConnected = sources.deezerLoggedIn;
    final appSettings = ref.read(appSettingsProvider.notifier);
    return [
      const _SubHeading('Deezer'),
      _AccountsSwitch(
        key: const ValueKey('settings-deezer-listen-log'),
        icon: Icons.history_rounded,
        title: context.tr('Журнал прослушиваний Deezer (deezer.log.listen)'),
        subtitle: context.tr(
          'Отправлять прослушанные треки в журнал аккаунта Deezer; работает '
          'только при входе через ARL',
        ),
        value: settings.deezerListenLog,
        onChanged: busy ? null : appSettings.setDeezerListenLog,
      ),
      const SizedBox(height: OmniSpace.sm),
      Text(
        deezerConnected
            ? context.tr('Deezer подключён — библиотека доступна')
            : context.tr(
                'Войдите в Deezer в разделе «Источники», чтобы импортировать '
                'избранное и управлять плейлистами.',
              ),
        key: const ValueKey('accounts-deezer-status'),
        style: TextStyle(
          fontSize: 12,
          height: 1.35,
          color: scheme.onSurfaceVariant,
        ),
      ),
      if (deezerConnected) ...[
        const SizedBox(height: OmniSpace.sm),
        Wrap(
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.xs,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('accounts-deezer-import-favorites'),
              onPressed: busy ? null : _importDeezerFavorites,
              icon: const Icon(Icons.favorite_rounded, size: 18),
              label: Text(context.tr('Импортировать избранное Deezer')),
            ),
            OutlinedButton.icon(
              key: const ValueKey('accounts-deezer-load-playlists'),
              onPressed: busy ? null : _loadDeezerPlaylists,
              icon: const Icon(Icons.queue_music_rounded, size: 18),
              label: Text(context.tr('Плейлисты Deezer')),
            ),
          ],
        ),
        if (accounts.deezerFavoriteTracks.isNotEmpty) ...[
          const SizedBox(height: OmniSpace.sm),
          _TrackActionList(
            listKey: const ValueKey('accounts-deezer-favorites-list'),
            title: context.tr('Избранное Deezer'),
            tracks: accounts.deezerFavoriteTracks,
            idOf: _deezerId,
            isLiked: (id) => accounts.deezerFavoriteLikedIds.contains(id),
            actionKeyPrefix: 'accounts-deezer-like',
            likedLabel: context.tr('Убрать из избранного'),
            unlikedLabel: context.tr('В избранное'),
            busy: busy,
            onToggle: (id, liked) => ref
                .read(accountsControllerProvider.notifier)
                .setDeezerFavorite(trackId: id, liked: liked),
          ),
        ],
        if (accounts.deezerPlaylists.isNotEmpty) ...[
          const SizedBox(height: OmniSpace.sm),
          _RemotePlaylistList(
            listKey: const ValueKey('accounts-deezer-playlists'),
            playlists: accounts.deezerPlaylists,
            keyPrefix: 'accounts-deezer-playlist-import',
            busy: busy,
            onImport: (playlist) => ref
                .read(accountsControllerProvider.notifier)
                .importDeezerPlaylist(
                  playlistId: playlist.id,
                  name: playlist.name,
                ),
          ),
        ],
        const SizedBox(height: OmniSpace.md),
        Text(
          context.tr('Создать плейлист в Deezer'),
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: OmniSpace.xs),
        TextField(
          key: const ValueKey('accounts-deezer-create-title'),
          controller: _deezerCreateTitle,
          decoration: InputDecoration(
            isDense: true,
            labelText: context.tr('Название плейлиста'),
            prefixIcon: const Icon(Icons.playlist_add_rounded, size: 18),
          ),
        ),
        const SizedBox(height: OmniSpace.xs),
        TextField(
          key: const ValueKey('accounts-deezer-create-track-ids'),
          controller: _deezerCreateTrackIds,
          decoration: InputDecoration(
            isDense: true,
            labelText: context.tr(
              'ID треков Deezer через запятую (необязательно)',
            ),
            hintText: '1000001, 1000002',
            prefixIcon: const Icon(Icons.tag_rounded, size: 18),
          ),
        ),
        const SizedBox(height: OmniSpace.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            key: const ValueKey('accounts-deezer-create-playlist'),
            onPressed: busy ? null : _createDeezerPlaylist,
            icon: const Icon(Icons.playlist_add_rounded, size: 18),
            label: Text(context.tr('Создать плейлист в Deezer')),
          ),
        ),
        const SizedBox(height: OmniSpace.md),
        Text(
          context.tr('Изменить плейлист Deezer'),
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: OmniSpace.xs),
        TextField(
          key: const ValueKey('accounts-deezer-playlist-id'),
          controller: _deezerPlaylistId,
          decoration: InputDecoration(
            isDense: true,
            labelText: context.tr('ID плейлиста Deezer'),
            prefixIcon: const Icon(Icons.queue_music_rounded, size: 18),
          ),
        ),
        const SizedBox(height: OmniSpace.xs),
        TextField(
          key: const ValueKey('accounts-deezer-track-ids'),
          controller: _deezerTrackIds,
          decoration: InputDecoration(
            isDense: true,
            labelText: context.tr('ID треков Deezer через запятую'),
            hintText: '1000001, 1000002',
            prefixIcon: const Icon(Icons.tag_rounded, size: 18),
          ),
        ),
        const SizedBox(height: OmniSpace.sm),
        Wrap(
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.xs,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('accounts-deezer-add-to-playlist'),
              onPressed: busy ? null : _addToDeezerPlaylist,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(context.tr('Добавить в плейлист Deezer')),
            ),
            OutlinedButton.icon(
              key: const ValueKey('accounts-deezer-remove-from-playlist'),
              onPressed: busy ? null : _removeFromDeezerPlaylist,
              icon: const Icon(Icons.remove_rounded, size: 18),
              label: Text(context.tr('Убрать из плейлиста Deezer')),
            ),
          ],
        ),
      ],
    ];
  }

  Future<void> _importDeezerFavorites() =>
      ref.read(accountsControllerProvider.notifier).importDeezerFavorites();

  Future<void> _loadDeezerPlaylists() =>
      ref.read(accountsControllerProvider.notifier).loadDeezerPlaylists();
}

bool _isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

class _AccountsCard extends StatelessWidget {
  const _AccountsCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.child,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.xl),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: isDark ? 0.075 : 0.82),
            Colors.white.withValues(alpha: isDark ? 0.045 : 0.66),
          ],
        ),
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.08),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(OmniRadii.md + 2),
                  color: scheme.primary.withValues(alpha: 0.16),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.18),
                  ),
                ),
                child: Icon(icon, size: 22, color: scheme.primary),
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        height: 1.25,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: OmniSpace.xs),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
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

class _SubHeading extends StatelessWidget {
  const _SubHeading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.xs),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
      ),
    );
  }
}

class _AccountsSwitch extends StatelessWidget {
  const _AccountsSwitch({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SwitchListTile(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(OmniRadii.lg),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: OmniSpace.xxs),
      minTileHeight: 64,
      secondary: Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(OmniRadii.md + 2),
          color: scheme.primary.withValues(alpha: 0.16),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.18)),
        ),
        child: Icon(icon, size: 20, color: scheme.primary),
      ),
      title: Text(
        title,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.3,
                color: scheme.onSurfaceVariant,
              ),
            ),
      value: value,
      onChanged: onChanged,
    );
  }
}

class _AccountsBanner extends StatelessWidget {
  const _AccountsBanner({
    super.key,
    required this.text,
    required this.color,
    required this.icon,
  });

  final String text;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12.2))),
        ],
      ),
    );
  }
}

/// Compact list of remote tracks with a like/unlike action per row.
class _TrackActionList extends StatelessWidget {
  const _TrackActionList({
    required this.listKey,
    required this.title,
    required this.tracks,
    required this.idOf,
    required this.isLiked,
    required this.actionKeyPrefix,
    required this.likedLabel,
    required this.unlikedLabel,
    required this.busy,
    required this.onToggle,
    this.limit = 100,
  });

  final Key listKey;
  final String title;
  final List<rust.CanonicalTrack> tracks;
  final String Function(rust.CanonicalTrack) idOf;
  final bool Function(String id) isLiked;
  final String actionKeyPrefix;
  final String likedLabel;
  final String unlikedLabel;
  final bool busy;
  final Future<void> Function(String id, bool liked) onToggle;
  final int limit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final visible = tracks.take(limit).toList();
    return Column(
      key: listKey,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$title · ${tracks.length}',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: scheme.onSurfaceVariant,
          ),
        ),
        for (final track in visible)
          Row(
            children: [
              Expanded(
                child: Text(
                  '${track.title} — ${track.artists.join(', ')}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
              TextButton(
                key: ValueKey('$actionKeyPrefix-${idOf(track)}'),
                onPressed: busy
                    ? null
                    : () {
                        final id = idOf(track);
                        onToggle(id, !isLiked(id));
                      },
                child: Text(isLiked(idOf(track)) ? likedLabel : unlikedLabel),
              ),
            ],
          ),
      ],
    );
  }
}

/// Remote playlist rows with an import action.
class _RemotePlaylistList extends StatelessWidget {
  const _RemotePlaylistList({
    required this.listKey,
    required this.playlists,
    required this.keyPrefix,
    required this.busy,
    required this.onImport,
  });

  final Key listKey;
  final List<RemotePlaylist> playlists;
  final String keyPrefix;
  final bool busy;
  final Future<void> Function(RemotePlaylist playlist) onImport;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      key: listKey,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final playlist in playlists)
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      playlist.subtitleWith(
                        (count) => context.trArgs('{0} трек.', [count]),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              OutlinedButton(
                key: ValueKey('$keyPrefix-${playlist.id}'),
                onPressed: busy ? null : () => onImport(playlist),
                child: Text(context.tr('Импортировать')),
              ),
            ],
          ),
      ],
    );
  }
}
