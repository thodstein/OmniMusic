# OmniMusic — план /max и релиз 0.2.0

Дата: 2026-12-30. База: `main` `3d639b5` (0.1.2). Цель: проанализировать доноров и открытые
аналоги Spotify/YouTube Music, взять максимум реальных фич и выпустить 0.2.0 без заглушек.

## 1. Что проанализировано

- **Документация проекта:** `01_ТЗ_Музыкальное_приложение_Android_Windows.md`,
  `02_Карта_доноров_и_источники.md`, `03_Инструкция_для_ИИ_агента_AGENT_GUIDE.md`,
  `04_ТЗ_Модуль_Радио_и_доноры.md`, `AGENTS.md`, `PROGRESS.md`, `docs/ARCHITECTURE.md`,
  `docs/AUDIT_REPORT.md`, `docs/REMAINING_WORK_PLAN.md`, `docs/RELEASE_NOTES.md`.
- **Доноры (read-only):** `donors/BloomeeTunes` (офлайн-очередь Last.fm, Smart Replace,
  Material 3 UI), `donors/Metrolist` (ListenBrainz, ForeignLibraryImport, Material 3
  Expressive), `donors/Echo` (`MusicClient`/`TrackerClient`/`LyricsClient`/`RadioClient`),
  `donors/YumaPlayer` (Last.fm, Spotify Daily Mix, InnerTube, DSP), `donors/MusicPod`
  (подкасты/RSS, Radio Browser, Drift/Riverpod), `donors/RadioDroid`, `donors/Transistor`
  (M3U/PLS/XSPF), `donors/sing-box`.
- **Открытые аналоги на GitHub:** Spotube, InnerTune/OuterTune, SimpMusic, ViMusic/Metrolist,
  Harmony Music, BlackHole, Musify, RiMusic, Gramophone, Auxio, Retro Music, Namida, MusicFree,
  YesPlayMusic, spotify-player/ncspot, Pano Scrobbler:
  - скробблинг Last.fm/ListenBrainz с офлайн-очередью, «now playing», порогами 50%/4 мин,
    batch-отправкой и повторами;
  - подкасты/аудиокниги: iTunes Search + RSS/Atom-ленты, подписки, OPML, отдельный плеер;
  - экспорт плейлистов в M3U8/JSON/CSV (импорт уже был);
  - темы: AMOLED/Dark/Light/System, наборы акцентов Material 3, динамические палитры;
  - дополнительные идеи на будущее: Listen Together-совместимость, Discord Rich Presence,
    regex-очистка метаданных скробблера, статистика Wrapped 2.0 с графиками, кастомные
    обложки плейлистов, Android Auto/DHU-приёмка, Smart Downloads, пакетные теги.

## 2. Реализовано в 0.2.0

| Фича                                                                                                                                                             | Где                                                                              | Статус                     |
| ---------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------- | -------------------------- |
| **Last.fm клиент**: `auth.getMobileSession`, `track.updateNowPlaying`, `track.scrobble`, `track.love`, `track.getSimilar` + MD5 `api_sig`                        | `rust_core/crates/trackers`, `core_api`, `uniffi_bridge`                         | done, 7 Rust-тестов        |
| **ListenBrainz клиент**: `validate-token`, `playing_now`, `single`, `import` batch                                                                               | `rust_core/crates/trackers`                                                      | done                       |
| **Офлайн-очередь скробблинга**: `offline_action_queue`, экспоненциальный backoff, `flushQueue`, pending-счётчик                                                  | `app/lib/features/trackers`, `app_database_repo.dart`, `OmniDatabase.kt`         | done, Flutter-тесты        |
| **Авто-скробблинг**: now-playing на старте, scrobble после 50% / 4 мин (unknown) / completion, исключение radio/podcast, только при длительности >30 с           | `player_controller.dart`, `PlaybackService.kt`                                   | done                       |
| **Настройки трекеров**: Last.fm API key/secret/логин/пароль/сессия, ListenBrainz token, переключатели, «Отправить очередь»; секреты в secure storage             | `settings_page.dart`, `NativeScreens.kt` (`TrackerSettingsSection`)              | done (Flutter + native)    |
| **Подкасты и аудиокниги**: iTunes Search API, RSS 2.0 + Atom парсинг (duration, pubDate, enclosure, artwork, HTML-clean), подписки в БД без сохранения audio URL | `sources::podcasts`, `core_models` (`PodcastShow/Episode/Feed`), миграция `0004` | done, 6 Rust-тестов        |
| **UI подкастов**: поиск, подписки, лента эпизодов, воспроизведение через `PlaybackKind.podcast` (resume >20 мин)                                                 | `app/lib/features/podcasts`, маршрут `/podcasts`, меню, Tools                    | done, Flutter-тесты        |
| **Native подкасты**: `PodcastsSection` (поиск, лента, подписки, play через MediaController), OmniCore wrappers                                                   | `NativeScreens.kt`, `OmniCore.kt`                                                | done                       |
| **Экспорт плейлистов**: M3U8/JSON/CSV с round-trip импортом, без stream URL, сохранение в `<storage>/exports`                                                    | `sources::playlist_import`, `core_api`, `uniffi_bridge`, `tools_page.dart`       | done, Rust + Flutter тесты |
| **Темы и оформление**: AMOLED/Dark/Light/System, 5 акцентов Material 3, светлая тема; сохранение в settings                                                      | `core/theme.dart`, `core/app_settings.dart`, `app.dart`, Settings                | done                       |
| **Маршрутизация**: `lastfm`/`listenbrainz` эндпоинты и суффиксы `last.fm`, `audioscrobbler.com`, `listenbrainz.org` в `eu_proxy_suffixes`                        | `config/endpoints_override.json` + synced asset                                  | done                       |
| **Native политика скробблинга**: `ScrobblePolicy`, `NativeScrobbleTracker`, JVM-тесты                                                                            | `TrackerRuntime.kt`, `ScrobblePolicyTest.kt`                                     | done, 5 JVM-тестов         |
| **Миграция 0004**: `podcast_subscriptions`, индекс очереди; append-only                                                                                          | `shared/db_migrations/0004_0_2_trackers_podcasts.sql`                            | done, db-migration-test    |

## 3. Честные ограничения

- Last.fm API key/secret не вшиваются в APK (секреты): пользователь вводит свои ключи
  приложения Last.fm в настройках; ListenBrainz требует только бесплатный user token.
- RSS-фиды и enclosure-CDN произвольных хостов в режиме Auto идут DIRECT (в `eu_proxy_suffixes`
  только известные сервисы); для заблокированных сетей используйте `VpnOnly`.
- `audioscrobbler`/`listenbrainz` требуют сетевого доступа; офлайн-очередь отправляется вручную
  кнопкой или при следующем старте/now-playing.
- Нативное приложение: очереди/плеер подкастов упрощены до поиска/ленты/подписки/воспроизведения
  (без скачивания эпизодов и OPML); скробблинг использует те же правила, что Flutter.
- Не выполнялись (внешние ограничения): приёмка на реальном Android-устройстве/DHU/AVRCP,
  живые `ffmpeg`/`fpcalc`/AcoustID key, бенчмарки RAM/fps на 10k треков; GitHub Actions
  проверяются в CI релиза 0.2.0.

## 4. Релиз 0.3.0 — продолжение /max (2026-12-30)

Дополнительно проанализированы открытые аналоги (Pano Scrobbler — regex-правила и очередь;
Metrolist — статистика/Wrapped и бэкапы; Namida — обложки/темы/плейлисты; SimpMusic — Wrapped и
подкасты; OuterTune — очереди; MusicPod — подкасты/OPML). Реализовано:

| Пункт                                        | Реализация                                                                                                                                                                                                                                                               | Тесты                                                             |
| -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------- |
| Last.fm/ListenBrainz: batch-отправка очереди | `ListenBrainzClient::submit_batch` через `listenbrainz_submit_batch` (Rust/FRB/UniFFI); `TrackerController.flushQueue` собирает все LB-записи в один `listen_type=import`, Last.fm — по одной; native `NativeScrobbleTracker` также батчит LB                            | Rust 10 в `trackers`, Flutter `release_0_3_test`                  |
| Regex-правила метаданных и фильтры           | `trackers::clean_scrobble_metadata`: JSON-массив/объект правил `{field,pattern,replacement}`, флаги `strip_featuring`, `first_artist`, валидация regex; применяется до now-playing/scrobble/очереди (Flutter + native)                                                   | Rust 3 новых теста, Flutter тест правил                           |
| «Люблю»/похожие треки в UI                   | `ToolsPage` карточка Last.fm (похожие треки с воспроизведением, «Люблю»); `PlayerPage` кнопка «Любить в Last.fm»; native wrapper `lastfmLove`                                                                                                                            | Flutter UI/контроллер                                             |
| Экспорт/импорт очереди и настроек трекеров   | `exportQueueJson`/`importQueueJson`, `exportConfigJson`/`importConfigJson` (секреты не экспортируются), кнопки в Settings с диалогами                                                                                                                                    | Flutter `release_0_3_test`                                        |
| Фоновый flush очереди                        | при старте приложения (`AppShell`) и после now-playing; на native — при старте `PlaybackService` и now-playing                                                                                                                                                           | Flutter тест очереди                                              |
| Подкасты: OPML                               | `export_opml`/`parse_opml` (Rust, quick-xml), `podcast_export_opml`/`podcast_parse_opml`, кнопки «Экспорт/Импорт OPML» в `PodcastsPage`                                                                                                                                  | Rust OPML round-trip/дубли, Flutter тест                          |
| Подкасты: кэш/скачивание эпизодов            | `PodcastClient::download_episode` (атомарный `.part` → rename, через `NetworkClient`/VPN), `podcast_download_episode`, кнопка «Скачать» в UI; native `podcastDownloadEpisode` и скачивание в `filesDir/podcasts`                                                         | Rust mock-сервер, Flutter тест (файл + локальное воспроизведение) |
| Подкасты: resume/прослушано                  | миграция `0005`: `podcast_episode_state` (`position_ms`, `played`, `downloaded_path` без audio URL); repo/`OmniDatabase` методы, кнопка «Отметить прослушанным», маркер в списке; локальный файл играется при наличии                                                    | Flutter DB/контроллер тесты, native `MigrationScriptTest`         |
| Плейлисты: управление                        | страница `/playlists`: создание, открытие, удаление, play, reorder ↑/↓, удаление трека, экспорт M3U8/JSON/CSV, «Сохранить очередь как плейлист», экспорт избранного и радиостанций в M3U; `removeTrackFromPlaylist`/`reorderPlaylistTracks`                              | Rust `export_radio_m3u`, Flutter тесты                            |
| Плейлисты: добавление из плеера              | `PlayerPage` кнопка «Добавить в плейлист» (`showAddToPlaylistDialog`: существующий/новый плейлист)                                                                                                                                                                       | Flutter контроллер/диалог                                         |
| Wrapped 2.0                                  | `WrappedStats.top_albums`; `WavePage`: периоды 7/30/365/всё, часовая heatmap, активность по дням, топ-альбомы                                                                                                                                                            | Rust `wave_engine` тест, Flutter                                  |
| Оформление ТОП                               | темы AMOLED/Dark/Light/System + 5 акцентов, `seedOverride` из палитры обложки (`ArtworkPaletteController`), плотность/анимации, фон плеера gradient/plain, настройки в Settings; native `NativeThemeState` + `ThemeSettingsSection` (AMOLED/Dark/Light/System + акценты) | Flutter тесты темы/настроек, native build                         |
| Native паритет                               | `OmniCore` обёртки новых UniFFI-методов; `TrackerPrefs.rulesJson` + очистка метаданных; batch-flush ListenBrainz; `podcastEpisodeStates`/`savePodcastEpisodeState`; `ThemeSettingsSection`                                                                               | JVM 24 теста, `assembleDebug`                                     |

### Честные ограничения 0.3.0

- Last.fm API key/secret и ListenBrainz token — пользовательские секреты в secure storage.
- Native Android: OPML UI и полноценная страница плейлистов/очередей не дублированы (есть
  API-обёртки, скачивание эпизодов, отметка «прослушано», темы, трекеры); ручная приёмка на
  устройстве/DHU/AVRCP, `ffmpeg`/`fpcalc`/AcoustID key, бенчмарки 10k — внешние ограничения.
- Палитра из обложки извлекается на устройстве из локального кэша обложки; при недоступном
  изображении остаётся выбранный пресет.
