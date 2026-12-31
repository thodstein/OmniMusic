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

## 5. Релиз 0.4.0 — рабочий плеер, встроенные публичные ключи, паритет native (2026-12-31)

Причина прохода: пользователь сообщил, что плеер реально не воспроизводит музыку, а публичные
ключи сервисов не заложены «из коробки». Проведена сквозная диагностика (recon Rust / Flutter /
native + живые HTTP-пробы YTM InnerTube) и закрыты найденные первопричины.

### 5.1. Диагностика: почему плеер не играл

| Причина                                                                                                                                                                     | Где было                                                                       | Исправление                                                                                                                                                                                                                                                                   |
| --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| libmpv `http-proxy` получал `socks5://` — FFmpeg ждёт HTTP-прокси; при VPN воспроизведение падало                                                                           | `app/lib/features/player/player_controller.dart` (`socks5://127.0.0.1:<port>`) | Классификатор Rust (`classifyRoute`) решает маршрут до плеера; для `viaProxy` передаётся `http://127.0.0.1:<port>` (sing-box `mixed` inbound), РФ/локальные URL — без прокси; при отсутствии порта — fail-closed ошибка                                                       |
| Android native: ExoPlayer не использовал VPN-прокси                                                                                                                         | `app_android_native/.../PlaybackService.kt`                                    | HTTP-прокси на loopback при работающем sidecar (OkHttp/Media3), без прокси при выключенном VPN; переключение применяется к следующему треку                                                                                                                                   |
| Android native: `DefaultHttpDataSource` без `DefaultDataSource` → `file://`/`content://` не играли                                                                          | `PlaybackService.kt`                                                           | `DefaultDataSource.Factory` поверх HTTP-фабрики                                                                                                                                                                                                                               |
| Android native: заголовки ответа резолвера (User-Agent InnerTube-клиента) терялись; `NativeStreamResult` не содержал `headers`                                              | `uniffi_bridge` `map_stream` + `PlaybackService.kt`                            | UniFFI-контракт дополнен `headers`, `sponsorblockSkipRanges`; Media3 `ResolvingDataSource` применяет `dataSpec.withRequestHeaders(...)`                                                                                                                                       |
| Android native: сохранялись и проигрывались протухшие `googlevideo` URL (избранное/история/resume), в `tracks.local_path` попадал `/videoplayback`                          | `LibraryStore.kt`, `MediaItems.kt`, `PlaybackService.kt`                       | URL/заголовки не персистятся; удалённые треки всегда резолвятся заново (Rust-кэш 10 мин); `localPath` только для `file://`                                                                                                                                                    |
| YTM: клиент `IOS 21.26.4` отвечал `OK` только с cipher-форматами, а `21.x`/`ANDROID_VR`/`VISIONOS`/`TVHTML5` — `LOGIN_REQUIRED`; бот-чек накапливался от повторных запросов | `rust_core/crates/sources/src/ytm.rs`                                          | Клиент `IOS 20.10.4` (реально отдаёт прямые `googlevideo` URL), `key=` в `/player`, глобальный visitor-кэш на процесс, 1 ретрай с новым visitor, кэш резолвов 10 мин (`core_models::stream_cache`), общий ключ кэша для `ytm_resolve` и каскада                               |
| Каскад: Smart Replace перебирал 12 кандидатов × все источники (десятки запросов, усиление бот-чека)                                                                         | `rust_core/crates/resolver/src/lib.rs`                                         | Лимит 3 кандидата, провайдеры с bot-check/proxy-unavailable отключаются для Smart Replace, ошибки компактные                                                                                                                                                                  |
| Flutter: ошибка движка (async `snapshot.error`) не попадала в `PlayerState.error`; сессия/скробблинг стартовали даже при ошибке; UI не предлагал повтор                     | `player_controller.dart`, `mini_player.dart`                                   | Ошибка поднимается в состояние, сессия/трекер стартуют только после реального старта, один авто-повтор с перерезолвом, `retryCurrent()`, MiniPlayer показывает ошибку и кнопку «Повторить»                                                                                    |
| Flutter: при VPN обложки не кэшировались (пропускались), пропадала палитра и artUri уведомления                                                                             | `player_controller.dart::_cacheCover`                                          | Загрузка обложек через loopback HTTP-прокси (`HttpClient.findProxy`) с прежними лимитами/таймаутами                                                                                                                                                                           |
| Flutter: ошибки `playItem` в поиске проглатывались                                                                                                                          | `search_page.dart`                                                             | `await` + SnackBar с понятным сообщением                                                                                                                                                                                                                                      |
| Flutter: радио-плейлисты `.m3u/.pls` игрались как URL потока                                                                                                                | `player_controller.dart`                                                       | `radioResolvePlaylist` перед воспроизведением, явная ошибка при неудаче                                                                                                                                                                                                       |
| VPN: `Auto` без узла молча отправлял зарубежный трафик напрямую (утечка), hot-reload правил не попадал в sidecar, endpoint `route` игнорировался                            | `vpn_engine/config.rs`, `network` `SplitRouter`, `core_api`/`uniffi_bridge`    | Без узла: sing-box outbound `block` для EU/неизвестных, РФ/локальные — direct (fail-closed); `ip_is_private` direct во всех режимах; `SplitRouter`: unknown → proxy, LAN/loopback → direct, hosts из `meta.*` учитываются по `route`; `VpnSettings` из hot-reloadable конфига |
| Публичные ключи не были заложены (Last.fm, AcoustID)                                                                                                                        | `app_settings.dart`, `tracker_controller.dart`, native settings                | `config/public_keys.json` → `core_models::public_keys` + `app/lib/core/public_keys.dart` + `native/PublicKeys.kt`; пустые поля → встроенные публичные ключи приложения, пользовательские токены остаются в secure storage                                                     |

### 5.2. Что реализовано в 0.4.0

| Пункт                                               | Реализация                                                                                                                                                                                                                                                                                                                                                       | Тесты / доказательства                                                                                                                                                        |
| --------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Живой playback-smoke (`cargo xtask playback-smoke`) | `rust_core/crates/core_api/examples/playback_probe.rs` + `tools/xtask/src/commands/playback_smoke.rs`: YTM search→resolve→HTTP 206+audio bytes+magic, catalog→каскад→audio bytes, радио→audio bytes; опционально `--socks-port` для проверки через sidecar                                                                                                       | Живой прогон 2026-12-31: YTM `audio/webm` 206 65536 B, каскад `audio/webm` 206, Radio Record `audio/aac` 200 (см. `docs/VERIFICATION.md` §10)                                 |
| Публичные ключи приложения                          | `config/public_keys.json` (Last.fm key+secret из Metrolist F-Droid, AcoustID key из Harmony, InnerTube web key), `core_models::public_keys` (fallback при пустых значениях), `public_api_keys_json` (FRB/UniFFI), Flutter `PublicKeys`, native `PublicKeys`; в Settings ключи предзаполнены с пометкой «публичный ключ приложения встроен, можно переопределить» | Rust `public_keys` модуль 3 теста, `core_api`/`uniffi_bridge` тесты, Flutter `public_keys_consistency_test.dart` + тест дефолтов, native JVM-тесты                            |
| Рабочий плеер: Flutter                              | HTTP-прокси для mpv, классификация маршрута, авто-повтор/`retryCurrent`, ошибки в MiniPlayer, обложки через прокси, радио-плейлисты, SnackBar ошибок                                                                                                                                                                                                             | Flutter `playback_recovery_test.dart` (7), `followup_test.dart` (обновлён), всего 58 тестов                                                                                   |
| Рабочий плеер: native Android                       | `PlaybackDataSourceFactory.kt` (DefaultDataSource + заголовки + HTTP-прокси), `PlaybackRouting.kt`, повторный resolve без персистентных URL, `LibraryItemCodec.kt`, `VpnPreferences.kt`, `resolveCatalogTrack`/`radioResolvePlaylist`/`publicKeysJson` обёртки, onPlayFromSearch                                                                                 | JVM-тесты (см. `docs/VERIFICATION.md` §10), `assembleDebug`                                                                                                                   |
| VPN fail-closed и маршрутизация                     | sing-box `block` без узла, `ip_is_private` direct, hot-reload VpnSettings, `SplitRouter` fail-safe unknown→proxy, учёт `meta.*.route`, новые EU-суффиксы                                                                                                                                                                                                         | Rust `vpn_engine` 20, `network` 11+; живой тест sidecar: РФ-поток через прокси 200 `audio/aac`, `music.youtube.com` через прокси — обрыв (block), listener только `127.0.0.1` |
| VPN UX                                              | Заголовок показывает «нет узла» (оранжевый) и не запускает прокси без узлов — открывает экран VPN с подсказкой; экран VPN поясняет fail-closed; переключение режимов корректно останавливает/перезапускает sidecar                                                                                                                                               | Flutter widget-тесты (`widget_test.dart`)                                                                                                                                     |
| Native паритет                                      | OPML импорт/экспорт в UI подкастов, «Добавить в плейлист» из плеера/списка, предзаполнение публичных ключей трекеров/AcoustID, каскадный resolve каталога, разрешение радио-плейлистов                                                                                                                                                                           | JVM-тесты + `assembleDebug`                                                                                                                                                   |

### 5.3. Реализовано в 0.5.0 (2026-12-31, после обращения пользователя)

- **Плеер без VPN:** `sources::preview::PreviewSource` (Deezer/iTunes 30-сек превью) в каскаде;
  YTM fast-fail (таймаут 4 с, 3-мин cooldown со сбросом при VPN, tokenless-раунд без visitor,
  ретрай с visitor только при bot-check); cooldown SoundCloud; индивидуальные таймауты
  провайдеров в `meta_aggregator`; `NetworkClient::streaming_client_for_url` для длинных
  потоков (радио-запись, загрузки, подкасты); метка «Превью 30 с» (`resolvedSourceId`).
- **Волна:** сохранение настроек в `app.settings` (mood/vocal/discovery/history), параллельное
  онлайн-расширение пула по курируемым артистам-сидам, фильтр паразитов, `startWave()`,
  редизайн страницы (hero, очередь 4 + «Показать все», настройки под очередью, свёрнутые
  расширенные разделы); Eco/Travel — без сети.
- **Единый поиск:** один запрос по Deezer/iTunes/MusicBrainz/YTM/SoundCloud (+OpenSubsonic),
  фильтр паразитов и сортировка релевантности в `core_api`/`uniffi_bridge`, новый UI с
  подсказками, скелетонами и обложками.
- **Редизайн:** тема M3 Expressive (AMOLED, фикс `.white` TextTheme), десктопный shell (сайдбар,
  топбар, панель «Сейчас играет», док), ambient-фон плеера, вкладки Плеер/Текст/Очередь,
  2-колоночная сетка радио с favicon/монограммами, новая библиотека с поиском/play-all,
  `OmniArtwork`/`CoverCard`/`ShelfHeader`/`AmbientArtworkBackground`/`NowPlayingPanel`.
- **Донорские функции:** полный бэкап/восстановление (SQLite+WAL+settings, опц. шифрование
  Argon2id+AES-GCM, `pending-restore` + бэкап текущей БД), лирика 2.0 (двуязычный вид,
  автоскролл, tap-to-seek, фуллскрин, перевод ru/en/de/es/fr), патч `smtc_windows` (FRB
  codegen 2.11→2.13) — Windows SMTC/медиа-клавиши.
- **Проверки:** `check-all` 19/19 PASS (Rust 222 теста, Flutter 82 теста), живой
  `playback-smoke` (каталог→превью 206, радио 200, YTM direct BLOCK в РФ), E2E
  `playback_live_test` на Windows (каталог/радио/волна реально играют), native build/JVM.
  Дорожная карта 0.6/0.7 и честные ограничения — `docs/PLAN_0_5.md`.

### 5.4. Честные ограничения 0.4.0

- Анонимный InnerTube периодически включает бот-чек по IP при всплеске запросов; приложение
  кэширует резолвы, ретраит один раз и показывает понятную ошибку с подсказкой включить VPN;
  для стабильного доступа нужен рабочий VPN-узел (пользовательский секрет, в репозиторий не
  входит). Cipher-only ответы без прямого URL по-прежнему дают явную ошибку + fallback каскада.
- Публичные ключи Last.fm/AcoustID — клиентские идентификаторы приложения (F-Droid практика);
  ListenBrainz token, Last.fm session key и пароли остаются пользовательскими секретами в
  `flutter_secure_storage` / Android Keystore. Для Last.fm достаточно ввести логин/пароль после
  встроенного ключа; ListenBrainz требует бесплатный пользовательский токен.
- Внешние ограничения без изменений: реальное Android-устройство/DHU/AVRCP, `ffmpeg`,
  `fpcalc`, бенчмарки 10k на устройстве; `sync_server` TLS — через reverse-proxy.
