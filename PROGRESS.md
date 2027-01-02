# PROGRESS — OmniMusic

Обновлено: 2026-12-29. Детали и доказательства — в
[docs/SPRINT_0_1_REPORT.md](docs/SPRINT_0_1_REPORT.md),
[docs/SPRINT_2_7_REPORT.md](docs/SPRINT_2_7_REPORT.md),
[docs/REMAINING_WORK_PLAN.md](docs/REMAINING_WORK_PLAN.md),
[docs/VERIFICATION.md](docs/VERIFICATION.md); архитектура — [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md);
аудит требований — [docs/AUDIT_REPORT.md](docs/AUDIT_REPORT.md).

| Спринт     | Фокус                                                                                                                                                                                                                                                                                                                                                                                  | Статус                                                 | Артефакты / примечания                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| ---------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **0**      | Аудит 4 ТЗ, `reference/BodyBuildHealth` и 8 доноров; 8 навыков; `tools/xtask`; каркас монорепо; `shared/db_migrations/`; docs; CI/CD; MCP-конфиг                                                                                                                                                                                                                                       | **done**                                               | `docs/AUDIT_REPORT.md`, `.agents/skills/`, `tools/xtask/`, `shared/db_migrations/`, `.github/workflows/`, `opencode.json`, `tools/android/`                                                                                                                                                                                                                                                                                                                         |
| **1** (P0) | Скелет Flutter+Rust (FRB/UniFFI), `media_kit`, Drift/SQLite (WAL+FTS5), локальный сканер + CUE, YTM InnerTube (fixtures), In-App SOCKS5 VPN на sing-box sidecar + Split-Routing, `flutter_secure_storage`, CrashGuard, UI-вкладки и VPN-экран                                                                                                                                          | **done (локальная верификация)**                       | `rust_core/crates/*`, `app/`, `config/endpoints_override.json`, `assets/radio_stations_fallback.json`, `third_party/sing-box/v1.14.11/`, `dist/`, `docs/SPRINT_0_1_REPORT.md`; device-smoke, CI-раны и публичный Release требуют внешнего окружения                                                                                                                                                                                                                 |
| **2** (P0) | Полный каталог (`meta_aggregator`: Deezer/iTunes/MusicBrainz + YTM), lossless-релеи, YouTube video-to-audio + SponsorBlock, SoundCloud/Bandcamp, «Вечный сейф»; DSP (ReplayGain/LUFS, 10-полосный EQ, AutoEQ, DRC, Skip Silence, USB DAC, micro-fade, mono/balance); Smart Pre-cache; downloader (`lofty`, `.lrc`); Storage Manager; аудит; FFT/анализ BPM/тональности; редактор тегов | **done (локальная верификация)**                       | `meta_aggregator`, `dsp`, `downloader`, `wave_engine`, `features/dsp`, `features/downloads`, `features/search`, `features/tools` (теги); PromoDJ осознанно отключён; FLAC→Opus и не-WAV анализ требуют `ffmpeg`; YTM cipher-only даёт явную ошибку + fallback каскада                                                                                                                                                                                               |
| **3** (P0) | «Моя волна» (`wave_engine`: Taste Engine, BPM/Camelot Automix, Incognito, Release Radar, Local Wrapped, Smart Playlists, заполнение `track_features`); каскад текстов LRCLIB → NetEase → YTM, перевод, lyrics search, синхронный текст в плеере; импорт плейлистов/deep-links с созданием плейлиста/треков; главы; `eq_presets`/`auto_eq_cache`; `offline_action_queue` worker         | **done (локальная верификация)**                       | `wave_engine`, `lyrics`, `chords_provider`, `features/wave`, `features/tools`, `features/player/lyrics_panel.dart`; миграции `0002`/`0003`; тесты `followup_test.dart`, `followup_ui_test.dart`                                                                                                                                                                                                                                                                     |
| **4** (P0) | Полноценное интернет-радио (`radio_engine`): Radio Browser API + DNS SRV в рантайме, каталог/поиск, ICY-метаданные, запись эфира без перекодирования, reconnect/буфер, Sleep Timer с fade-out и Shake-to-extend, «В медиатеку»/«Скачать версию», фингерпринтинг (fpcalc + AcoustID), now-playing log, системные будильники                                                             | **done (локальная верификация)**                       | `radio_engine`, `features/radio/radio_tools_*`, `app/android/.../AlarmReceiver.kt`; live health-smoke 2026-12-29: Radio Browser SRV/API OK; распознавание требует `fpcalc` + AcoustID key; fpcalc/AcoustID без них возвращают явную ошибку                                                                                                                                                                                                                          |
| **5** (P1) | Android Auto (Browse Tree 4 узла с пагинацией, `onPlayFromSearch`, кастомные кнопки, локальный `ContentProvider` обложек, Car Mode + AVRCP 1.6); виджеты Android, кнопки громкости, Pocket Lock, App Shortcuts; Windows Mini-HUD, `Ctrl+K`; Audio Ducking/Smart Pause, глобальный Sleep Timer, Travel/Eco, Intents/CLI, Now Playing Log                                                | **done (локальная верификация; device/DHU — вручную)** | Flutter: `audio_engine.dart` (interruption/ducking), `player_controller.dart` (fade/shake/browse tree/custom actions), `platform_services.dart`, виджет/шорткаты/будильники/Pocket Lock/Car Mode/PiP (`app/android/...`), Windows HUD (`flutter_window.cpp`), `app_intents.dart`, `features/player/{hud_page,car_mode_page,audio_visualizer,lyrics_panel}.dart`; нативный клиент — см. Спринт 7. Приёмка на реальном устройстве/DHU не выполнялась (нет устройства) |
| **6** (P1) | Аккаунт и E2EE-синхронизация (`sync_server/` на Rust + rate limiting, GitHub/WebDAV, LAN discovery/Connect/Handoff/Jam); клипы/PiP, аккорды/табы, HQ-обложки и редактор тегов (`lofty`), Vocal Remover, умный будильник, рингтон-каттер, аудит медиатеки, FFT-визуализатор, QR-перенос (encode + локальный decode)                                                                     | **done (локальная верификация)**                       | `sync_engine` (LAN UDP discovery responder), `sync_server/` (6 unit + 16 integration), `chords_provider`, `features/{sync,tools,clips,radio,downloads}`, `qr_page.dart`; LAN — TCP/UDP discovery без TLS/mTLS, секреты в secure storage; распознавание радио требует внешних `fpcalc`/AcoustID key; устройство не проверялось                                                                                                                                       |
| **7** (P2) | Резервный нативный Android-клиент (`app_android_native/`: Compose + Media3 + UniFFI); апдейтер (`latest.json`/SHA-256, Android FileProvider, Windows atomic replace); финальный релизный конвейер                                                                                                                                                                                      | **done (локальная верификация)**                       | `app_android_native/`: UniFFI-методы Спринтов 2–7 + расширенные обёртки, `OmniDatabase.kt` (shared DB v3 + бэкап + WAL + FTS5-fallback), `SecureSecretStore.kt`, DSP/загрузки/синхронизация/радио/будильники/плейлисты/импорт/аккорды/тексты/Subsonic/updater; JVM-тесты и `assembleDebug`; апдейтер: `updater` + `features/settings`; `cargo xtask build-release`/`apk-size-check`                                                                                 |

Легенда статусов: **done** — реализовано и покрыто локальными гейтами; **done (локальная верификация)** —
код готов, локальные прогоны/сборки зафиксированы в `docs/VERIFICATION.md` и
`docs/SPRINT_2_7_REPORT.md`, но внешние проверки (CI-раны GitHub, реальное устройство/DHU, живая
сеть за VPN) не выполнялись или ограничены средой; **partial** — функциональность реализована частично;
**planned** — не реализовано, честно обозначено.

## Внешние ограничения (не код)

- **GitHub Actions:** после перевода репозитория в public раннеры заработали: CI `52447218759`
  (`check-all` + `native-android`) — success; `release.yml` запускается по тегу `v0.1.0`.
- **Android-устройство / Android Auto DHU / AVRCP:** нет подключённого устройства/эмулятора/DHU;
  код и unit-тесты готовы, ручная приёмка остаётся внешним шагом.
- **Подпись релиза:** APK подписан релизным ключом CN=OmniMusic; keystore вне репозитория,
  `key.properties` gitignored, секреты `ANDROID_KEYSTORE_*` настроены в GitHub Secrets.
  Коммиты и тег `v0.1.0` подписаны локальным SSH-ключом (GitHub-аккаунт не содержит его —
  нужен scope `admin:ssh_signing_key`, поэтому подпись на GitHub unverified).
- **Репозиторий:** публичный (`https://github.com/thodstein/OmniMusic`); тег `v0.1.0` и
  GitHub Release опубликованы, URL из `latest.json` доступны анонимно.
- **Внешние утилиты:** `ffmpeg` (FLAC→Opus, анализ не-WAV), `fpcalc` + AcoustID application key
  (распознавание радио) — опциональны, при отсутствии возвращается явная ошибка.
- **Нативный Android-клиент:** LAN только discovery, будильники/Sleep Timer в foreground,
  OpenSubsonic без воспроизведения, DSP только EQ+preamp, нет Chromaprint/QR-скана; 24 JVM-теста,
  `assembleDebug` OK.

## 0.2.0 — /max (2026-12-30)

Проанализированы доноры и открытые аналоги Spotify/YouTube Music (план — `docs/MAX_PLAN.md`).
Добавлены: скробблинг Last.fm + ListenBrainz с офлайн-очередью и повторами (Rust `trackers`,
Flutter `TrackerController`/Settings, native `TrackerRuntime`), подкасты/аудиокниги (iTunes
Search + RSS/Atom, миграция `0004` `podcast_subscriptions`, страница `/podcasts` в Flutter и
`PodcastsSection` в native, `PlaybackKind.podcast`), экспорт плейлистов M3U8/JSON/CSV с
round-trip и сохранением в `<storage>/exports`, темы AMOLED/Dark/Light/System + 5 акцентов
Material 3, маршрутизация `last.fm`/`audioscrobbler.com`/`listenbrainz.org` через in-app proxy.
Тесты: Rust `sources` 46 + `trackers` 7, Flutter 42 (`release_0_2_test.dart` 6), native JVM 24
(`ScrobblePolicyTest` 5), `cargo xtask check-all` 19/19 PASS. Релиз `0.2.0` (tag `v0.2.0`).

## 0.3.0 — /max, продолжение (2026-12-30)

Повторный проход /max по плану `docs/MAX_PLAN.md` §4 + новые открытые аналоги (Pano Scrobbler,
Metrolist, Namida, SimpMusic, OuterTune, MusicPod):

- Last.fm/ListenBrainz: batch-импорт очереди LB, regex-правила очистки метаданных (Flutter +
  native), экспорт/импорт очереди и настроек, «Люблю» и похожие треки в UI, фоновый flush.
- Подкасты: OPML импорт/экспорт, скачивание эпизодов через NetworkClient, миграция `0005`
  (`podcast_episode_state`), отметка «прослушано», локальное воспроизведение скачанного.
- Плейлисты: страница `/playlists` с созданием/удалением/reorder/удалением треков, экспорт
  M3U8/JSON/CSV, сохранение очереди, экспорт избранного и радио в M3U, «Добавить в плейлист»
  из плеера.
- Wrapped 2.0: `top_albums`, периоды 7/30/365/всё, часовая heatmap и активность по дням.
- Оформление: палитра из обложки, плотность, анимации, фон плеера; native темы
  (AMOLED/Dark/Light/System + 5 акцентов) без GMS.
- Тесты: `trackers` 10, `sources` 50, Flutter 48 (`release_0_3_test.dart` 6), native JVM 24;
  `cargo xtask check-all` 19/19 PASS, `db-migration-test` 5 миграций/0 issues. Релиз `0.3.0`
  (tag `v0.3.0`). Внешние ограничения: устройство/DHU/AVRCP, `ffmpeg`/`fpcalc`/AcoustID key,
  бенчмарки 10k, пользовательские ключи Last.fm, упрощённый native OPML/плейлисты.

## 1.0.0 — закрытие backlog §10: аккаунты сервисов, WebView-логины, Flow-тюнеры, чарты Apple, импорт плейлистов, RSS, локализация ru/en, микрофон (2027-01-01)

Цель: выполнить весь backlog `docs/PLAN_0_5.md` §10 (п. 1–5) на production-уровне, без «частично».

- **WebView-логины (Flutter + native):** Deezer (`deezer.com/login`, cookie `arl`), Qobuz
  (`play.qobuz.com/login`, JS-скан `localStorage`/`sessionStorage`/`document.cookie` на
  `user_auth_token`), Spotify (`accounts.spotify.com`, `sp_dc`/`sp_key`), YouTube Music (Google
  ServiceLogin, cookie `SAPISID`); allowlist https-хостов, отключение file/content-доступа,
  очистка cookie WebView после входа и при logout; ручной ввод на Windows/desktop; в Flutter —
  MethodChannel `dev.thodstein.omnimusic/cookies` в `MainActivity.kt`. Валидация только через
  Rust, секреты только в secure storage.
- **Deezer full (ARL):** GraphQL pipe (`auth.deezer.com/login/arl?jo=p&rto=c&i=c`,
  `pipe.deezer.com/api`, renew/401-retry), серверные Flow-тюнеры (`deezer_flow_tuners_json`,
  `deezer_flow_tracks_with_tuner`), библиотека (избранное/плейлисты/треки), запись
  (`deezer_set_favorite`, `deezer_create_playlist`, `deezer_add_to_playlist`,
  `deezer_remove_from_playlist`), `deezer_log_listen` (тумблер «Журнал прослушиваний Deezer»,
  вызов из плеера Flutter и native `onMediaItemTransition`).
- **Spotify-аккаунт:** отдельный крейт `rust_core/crates/accounts` (TOTP/base32/HMAC-SHA1,
  `sp_dc`/`sp_key`, профиль, лайки, плейлисты, рекомендации, Canvas URL, color-lyrics,
  `spotify_set_saved`), общий кэш авторизации на процесс (не долбит GitHub gist на каждый вызов),
  Flutter/native UI (секции аккаунтов, Canvas-видео в Now Playing / карточке native, Spotify-
  лирика как fallback в пайплайне лирики).
- **YouTube-аккаунт:** SAPISID-валидация, `SAPISIDHASH`, профиль, лайки/плейлисты/история,
  `youtube_set_liked` — по явным кнопкам в Flutter и native.
- **Чарты и RSS:** `ChartProvider::{Deezer,AppleMusic}` (`catalog_charts_provider`, Apple RSS
  `rss.applemarketingtools.com`, страна ISO-2 в любом регистре), переключатель провайдера/страны
  на главной Flutter и в WaveTab native; `youtube_rss_fetch` (`@handle`/URL/`UC…`) + UI списка
  видео и сохранения в плейлист.
- **Импорт плейлистов Spotify/Apple Music/Deezer/Tidal/Amazon Music:** `detect_service_link_json`
  (без сети) + `import_service_playlist` (публичные ссылки, фикстуры, ручная проверка редиректов
  без SSRF), импорт в локальную БД с дедупликацией треков (`track_sources`) и переиспользованием
  плейлиста (Flutter и native), в native — вне UI-потока (`Dispatchers.IO`).
- **Лирика:** автосдвиг таймингов при пропуске интро SponsorBlock (`computeLyricsAutoOffsetMs`,
  `autoLyricsOffset`, бейдж «Авто … (интро)», переключатель в настройках), tap-to-seek/караоке
  учитывают суммарный offset.
- **UI/UX-полировка:** плавающий перетаскиваемый мини-плеер (`floatingMiniPlayer`), ленточные
  акценты полок (`ribbonShelves`), объяснение алгоритма волны + пресеты «Фокус/Открытия/Комфорт»
  - текущие настройки волны.
- **Микрофонное распознавание:** `mic_fingerprint_pcm_json` (Chromaprint без `fpcalc`), запись PCM
  `record` в Flutter и `AudioRecord` в native, AcoustID-поиск, авто-стоп 10 с, `RECORD_AUDIO`,
  остановка записи при уходе с экрана (Flutter) и `DisposableEffect` (native), «Найти и включить».
- **Локализация ru/en (ARB):** `app/lib/l10n/app_ru.arb` + `app_en.arb` (~1600 сообщений, ru —
  язык-источник, fallback на исходную строку), `context.tr`/`trArgs`, `cargo xtask l10n`
  (валидация паритета/плейсхолдеров/кириллицы/`@`-ключей + встраивание английского каталога в
  Dart), шаг `l10n:catalogs` в `check-all`, переключатель языка System/Русский/English,
  `GlobalMaterialLocalizations`/`GlobalWidgetsLocalizations`/`GlobalCupertinoLocalizations`.
- **Native Android паритет:** 35 новых UniFFI-обёрток в `OmniCore.kt`, секции аккаунтов/Deezer
  Flow/библиотеки/импорта/RSS/микрофона, Canvas-фон, чарты, 145 новых строк ru/en
  (`strings_1_0.xml` + `values-en`), `LocalizationParityTest`, JVM-тесты (см. ниже).
- **Проверки 1.0.0:** `cargo xtask check-all` — **21/21 PASS** (`check-all: ALL PASSED`):
  Rust `rust_core` **694 теста** в 69 бинарниках/сьютах, `xtask` 30, `sync_server` 32, 0 failed;
  Flutter — **424 теста** (`flutter test --no-pub --concurrency=1`), `flutter analyze` чисто;
  `l10n:catalogs` (1602 сообщения в синхроне); native — **115 JVM-тестов** в 12 сьютах
  (`:app:testDebugUnitTest --offline`, `LocalizationParityTest` 3/3); `cargo xtask health-smoke`
  (live) — все 7 источников OK; ревью 1.0.0 (P1–P3) закрыто (см. `docs/VERIFICATION.md` §19.3);
  релиз `1.0.0` (подписанный коммит `086fded`, tag `v1.0.0`; CI `53136768967` success, Release
  `53136773700` success, GitHub Release `v1.0.0`; хеши и доказательства — `docs/VERIFICATION.md`
  §19.4). Provenance — `THIRD_PARTY_NOTICES.md`.
- **Честные ограничения 1.0.0:** живые аккаунты сервисов и реальный микрофон в среде сборки
  недоступны (mock/fixture-тесты); WebView-рендер на устройстве не проверялся; серверное Deezer
  History API отсутствует в донорах; на Windows нет встроенного WebView-логина (ручной ввод);
  динамические сообщения об ошибках с подстановками и ошибки Rust-ядра на английской локали
  остаются на русском; Qobuz-токен из WebView зависит от структуры localStorage веб-плеера
  (fallback — ручной ввод); Canvas в native выводится в карточке «Сейчас играет»; внешние
  ограничения прежние (устройство/DHU/AVRCP, живой YouTube из РФ).

## 1.0.0 — полевая проверка на Android-устройстве: keyless полные треки (Muzofond), параллельный каскад, «Моя волна», YTM IPv6-фолбэк (2027-01-02)

Цель: «установил и слушай полный контент» на реальном телефоне без ключей и VPN — без 30-секундных
превью, полные треки RU и EU исполнителей, рабочая «Моя волна» с пресетами.

- **Muzofond (keyless полные MP3 320k):** `sources/muzofond.rs` — HTML-поиск `/music/{query}` с
  fallback-запросами, парсинг карточек, только `https://*.muzofond.fm`, в hints/БД только числовой
  id (URL в памяти ≤512), фильтр < 35 c, resolve по hint и по метаданным (title/artist/длительность
  ±12 c, иначе `NotFound`); в каскаде перед `preview`, статус JSON, настройки Flutter/native.
- **Превью выключены по умолчанию** (`preview_fallback.enabled=false`), `run_download` отклоняет
  `source_id=preview`; `uniffi_bridge` тест обновлён.
- **Параллельный hedged-каскад в `resolver`:** одновременный запуск источников, окно 1.5 c для
  более приоритетных, таймаут 12 c; новые тесты (зависший источник, приоритет в окне, отказ
  валидатора).
- **«Моя волна»:** пресеты «Русская волна»/«Европейская волна», смешанные RU/EU сиды,
  EU-сиды по настроениям для иностранной волны, исключённые исполнители не попадают в сиды,
  исправление `_onlineSeeds` (ключи `artist:`/`track:<uuid>` больше не идут в каталог сырыми),
  двухволновое расширение каталога (второй батч при < 12 новых кандидатов + запасные артисты),
  разнообразие исполнителей в `wave_engine` (≤ 2 трека на артиста при пуле ≥ 4 артистов),
  обновлённое сообщение, авто-скип недоступных карточек каталога в `PlayerController`
  (сокращённая ошибка), тесты `wave_seeds_test.dart` (2) и `playback_recovery_test.dart`.
- **Audius (keyless):** `sources/audius.rs` — публичный поиск `api.audius.co`, 302 на подписанный
  MP3 creator-node, строгий матчинг (artist+title, ±8 c, без ремиксов/каверов); в каскаде после
  Muzofond, статус/настройки Flutter и native, тесты 4; анализ кандидатов — `docs/SOURCES_ANALYSIS.md`.
- **YTM по мотивам BloodyTube (MIT):** IPv6-фолбэк для InnerTube POST при транспортной
  ошибке/bot-check (`is_global_ipv6`, AAAA-резолв, `post_json_via_ipv6`, cooldown 60 c),
  запасной endpoint `visitor_id`, актуальные версии WEB_REMIX/WEB; тесты 39 (`ytm`).
- **Валидатор потока:** при `clen` в URL (googlevideo) параллельно проверяется `Range` последних
  2 байт с требованием `206` — обрезанные потоки отбрасываются; тест в `core_api`.
- **Чарты Apple:** хост `rss.marketingtools.apple.com`, дублирующий hint `itunes`, обогащение
  iTunes lookup (album/duration/year/ISRC/обложка) + тест; ранжирование каталога (artist/title
  exact выше каверов, штраф live/remix) + тесты.
- **Сборка/устройство:** Cargokit NDK r28 `-mfix-cortex-a53-843419` → `-Wl,...,`; Gradle heap
  8G→3G + kotlin daemon 1G; локальный release-APK arm64 (67 157 140 байт, свежий
  `libcore_api.so`), проверен на OPPO CPH2725 (Android 16): поиск/волна/радио/настройки — полные
  треки > 30 c (51–176 c), «Моя волна» 27 треков (Макс Корж), Muzofond/превью-выкл в UI, поиск
  «Daft Punk» → Daft Punk сверху. Подробно — `docs/VERIFICATION.md` §20.
- **Проверки:** `cargo xtask check-all` — **21/21 PASS** (rust_core 712 тестов в 69 блоках,
  xtask 30, sync_server 32, flutter 427, см. §20.2); `sources` 160 (`muzofond` 4, `audius` 4,
  `ytm` 39), `resolver` 9, `core_api` 32, `wave_engine` 9; native `NativeSourcesCodecTest`
  BUILD SUCCESSFUL; Android-сборка и проверка на OPPO CPH2725 выполнены дважды (после Muzofond и
  после Audius/волны).
- **Честные ограничения:** YouTube без VPN с РФ-egress недоступен (с активным VPN работает);
  SoundCloud HLS-сегменты CloudFront на этом egress не отдаются; Bandcamp — challenge; Muzofond —
  публичный HTML без API; живые аккаунты и микрофон не проверялись; локальный APK подписан
  локальным ключом (релиз — CI).

## 0.9.0 — источники полных треков: JioSaavn, Deezer full (ARL/Blowfish/Flow), Qobuz FLAC, Monochrome FLAC; максимум из OpenDeezer/ReFreezer/Spotui/Muzify/NouTube/Metrolist (2027-01-01)

Цель: убрать зависимость от 30-сек превью и взять максимум функций/настроек из перечисленных
репозиториев.

- **Новые источники:** `sources/jiosaavn.rs` (keyless полные 320/160 AAC DESC-дешифрование),
  `crates/deezer_full` (ARL-вход, MP3 128/320/FLAC, Blowfish BF_CBC_STRIPE, loopback-прокси с
  Range, Flow-радио, обновление сессии), `sources/qobuz.rs` (вход email/пароль/токен, MD5-подпись
  getFileUrl, FLAC/Hi-Res/MP3), `sources/monochrome.rs` (сессия/relay-серверы, FLAC STREAMINFO).
- **Каскад/поиск/чарты:** порядок `relays → deezer → qobuz → monochrome → ytm → yt_video →
soundcloud → bandcamp → jiosaavn → preview`; единый `catalog_search` с дедупликацией подсказок
  и cooldown; `catalog_charts` (Deezer top-30); инвалидация `stream_cache` и очистка
  proxy-маршрутов при смене источников.
- **UI/настройки:** Flutter Settings → «Источники» и native Tools → «Источники» (ARL, Qobuz
  email/пароль/токен, Monochrome сессия/relay, статусы, порядок каскада), автоконфигурация при
  старте и повтор при VPN; секреты только в secure storage; «Flow Deezer» в «Моей волне»;
  полка «Чарты Deezer» на главной; детерминированные подписи источников в поиске; native
  поиск/резолв/загрузка через общий core_api-каскад с `source_hints`.
- **Проверки 0.9.0:** `cargo xtask check-all` — 20/20 PASS (Rust 626 тестов в 68 сьютах,
  Flutter 262 теста, analyze чисто); native JVM 81 тест (11 сьютов); `cargo xtask health-smoke`
  (live): JioSaavn OK, Monochrome OK, YTM BLOCK (ожидаемо без VPN); релиз `0.9.0`
  (tag `v0.9.0`); доказательства — `docs/VERIFICATION.md` §18. Provenance —
  `THIRD_PARTY_NOTICES.md`.
- **Остаётся из репозиториев (честный backlog, см. `docs/PLAN_0_5.md` §10):** WebView-логин
  Deezer/Qobuz, серверные Flow-тюнеры, Spotify/YouTube-аккаунты, Apple Music RSS-чарты,
  автосдвиг лирики при пропуске интро, импорт Spotify/Apple/Deezer/Tidal, ARB-локализация ru/en,
  микрофонное распознавание; внешние ограничения — устройство/DHU/AVRCP, живой YouTube из РФ.

## 0.8.1 — закрытие хвостов 0.8.0: авто-синхронизация, Smart-редактор, отмена загрузок, DIAL, native TLS/LAN и виджет (2027-01-01)

Цель: закрыть честный список ограничений 0.8.0, кроме Flutter-локализации ARB и распознавания с
микрофона, и устранить находки ревью.

- **MPD `consume`:** `PlayerState.consume`/`setConsume`, удаление завершённого трека в
  `_onCompleted` с защитой от гонки (`_playGeneration`/индекс до `await _finalizeSession`),
  repeat all/one, полный сброс состояния при опустении очереди (`_haltPlaybackAfterQueueEnd`),
  команда MPD `flags consume`; тесты `mpd_consume_test.dart`.
- **Авто-синхронизация:** `AppSettings.autoSyncEnabled/autoSyncIntervalMinutes`, таймер и повтор
  при возобновлении в `SyncController` (единый владелец — контроллер), `Future<bool>? _inFlight`
  для параллельных `syncNow`, тихий режим без UI-шума; снимок из живых таблиц
  (`collectLocalSyncDocuments`: playlists с треками, favorites, settings/theme) + LWW-слияние
  с `sync_documents`, дайджест FNV-1a `sync.lastPushDigest`, применение remote-документов в
  таблицы (`applySyncedPlaylist`/`applySyncedFavorite`/удаления), статусы ошибок/авторизации;
  карточка «Автосинхронизация» на экране синхронизации; тесты `auto_sync_smart_playlist_test.dart`.
- **Smart-плейлисты:** `smart_rules.dart` (поля/операторы/JSON v1/валидация/оценка), визуальный
  редактор в `playlists_page.dart` (match all/any, строки правил, живой предпросмотр, ошибки),
  кэш контекста и превью в `PlaylistsController`; совместимость с legacy Wave-правилами
  (`LegacySmartRules`, `evaluateLegacySmartRules`, баннер и заметки, преобразование в v1 только
  по сохранению), Dart-оценка v1 в Wave «Подобрать»; тесты `smart_playlist_compat_test.dart`.
- **Отмена загрузок:** `Downloader::download_cancellable` (select на заголовках, чанковое
  копирование, очистка `.part`), реестр в `core_api` по уникальному `cancel_key`
  (`download_track_cancellable`, `download_cancel(cancel_key)`, `download_is_active`), неизменный
  `download_track` для прекэша; контроллер использует ключи попыток, точная классификация
  `download cancelled`, поздняя отмена/пауза не скрывает готовый файл; тесты Rust и Flutter.
- **Cast DIAL:** `cast/src/dial.rs` (`fetch_dial_apps`, `dial_launch`, лимит тела 64 КБ,
  валидация имени/URL), `core_api` (`cast_dial_apps`, `cast_dial_launch`, `no_proxy`), UI
  «DIAL-приложения» в «Расширениях» и сброс busy при смене устройства.
- **Native Android:** UniFFI TLS/LAN (`sync_*_tls`, `sync_probe_tls`, `sync_spki_fingerprint_pem`,
  `lan_pairing_*`, `lan_server_start_authenticated` с LAN-IP и сериализацией start/stop,
  `lan_server_set_state_json`, `lan_client_*`), Kotlin-обёртки и экран синхронизации
  (TLS-режим/SPKI-пин, LAN-сервер/клиент, Ping, получить/отправить состояние), виджет
  `OmniWidgetProvider` + `widget_omni.xml` (`exported=false`, фильтрация transport-действий,
  `STOP_FOREGROUND_REMOVE`), JVM-тесты `NativeSyncCodecTest`/`OmniWidgetStateTest`.
- **Проверки 0.8.1:** `cargo xtask check-all` — **20/20 PASS** (Rust 494 теста в 61 сьюте,
  Flutter 232 теста, analyze без замечаний); native `gradlew :app:testDebugUnitTest` —
  **BUILD SUCCESSFUL** (69 JVM-тестов, 10 сьютов); `cargo xtask bench` — 10/10 метрик; релиз
  `0.8.1` (tag `v0.8.1`); доказательства — `docs/VERIFICATION.md` §17.
- **Остаётся невыполненным (честно):** Flutter-локализация ru/en через ARB (UI на русском,
  native ru/en готов), распознавание с микрофона; внешние ограничения — устройство/DHU/AVRCP,
  живой YouTube из РФ, ручная визуальная проверка Windows-трея/HUD.

## 0.8.0 — экосистема и полный плеер: плагины, Cast/Discord/MPD, лирика 2.0, загрузки 2.0 (2027-01-01)

Повод: «Доделывай все полностью, потом проверь на заглушки и все исправь, мне нужно полностью
готовое приложение».

- **Плагины и расширения:** крейт `plugins` (Boa JS, лимиты, `omni.fetch` через `NetworkClient`,
  ed25519-подпись, репозиторий, capability), `core_api`/FRB, экран «Расширения» (плагины +
  доверенные ключи, Cast/DLNA, Discord, MPD).
- **Cast/Discord/MPD/Clash:** новые крейты `cast` (SSDP/UPnP/DLNA + локальный HTTP Range-сервер
  с токеном), `discord_rpc` (IPC, reconnect, opt-in), `mpd` (MPD 0.23.5, idle/notify); Clash API
  sing-box на loopback с секретом, read-only снимок и delay-тест в «Диагностике»; mDNS-анонс
  `_omnimusic._tcp.local.`, проверка fingerprint, отзыв устройства/ротация пейринга; pinned TLS
  клиента синхронизации через in-app SOCKS5.
- **Лирика 2.0:** word-level TTML/YRC + LRC/plain, sidecar `.ttml/.yrc/.lrc`, караоке, романизация
  (ru/ja/zh), сдвиг ±, opt-in AI-перевод (OpenAI-совместимый endpoint, ключ в secure storage).
- **Загрузки 2.0:** персистентная очередь `downloads`, альбом/плейлист/избранное, дедуп,
  параллельность 1–3, пауза/возобновление/отмена/повтор/очистка.
- **Радио/волна/плеер:** «В этот день», «На репите», «Забытые»; бан-лист UI; маркеры глав; чипы
  Избранное/История; импорт M3U/PLS; fade-in будильника; живые ICY-титры в `now_playing_log`;
  фоновый autofill `track_features`; спектральный LRU-кэш PCM; quick-mute; sleep fade; spatial
  width + реверб в DSP; убран stub `start_stream_recording` из трейта.
- **UX:** Canvas-арт, Share Card PNG, онбординг, плотный desktop, темы (импорт/экспорт), настройки
  Windows (трей, close-to-tray, глобальные медиа-клавиши, click-through HUD, C++ runner).
- **Native Android:** AlarmManager + boot + уведомления/запуск, QS Tile, Android TV (leanback,
  banner), полный en-перевод строк, JVM-тесты (AlarmScheduler 12, LocalizationParity 3 и др.).
- **Проверки/релиз 0.8.0:** `check-all` **20/20 PASS** (Rust 470, Flutter 186), `bench` 10/10,
  `flutter build windows --release` — `Built ... omnimusic.exe`, native JVM 53 теста; коммит
  `800b273`, тег `v0.8.0`, CI run `53046045044` и Release run `53046085919` — **success**;
  APK `51 632 409` б (SHA-256 `7d43d497…7077`), ZIP `73 449 737` б (SHA-256 `644d893e…5ee5`);
  детали — `docs/VERIFICATION.md` §16.4.
- **Честные остатки 0.8.0:** Flutter-локаль ru/en не завершена (только native); авто-синк/офлайн-
  дельта и native TLS/LAN UI; MPD `consume`; отмена активной загрузки помечает и игнорирует
  результат; Cast — DLNA без DIAL; микрофонное распознавание, native-виджеты, визуальный редактор
  Smart-playlists; живой device/DHU/AVRCP и C++ Windows-сборка проверяются только CI/вручную.

## 0.7.0 — экосистема: зеркала YTM, без ffmpeg/fpcalc, TLS/LAN, кроссфейд и кэш (2026-12-31)

Повод: «Выполни ТЗ и план полностью» (P0/P1-хвосты и P2-направление 0.7.0 из `docs/PLAN_0_5.md`).

- **YouTube Music:** `YtmSettings` из `config/endpoints_override.json` (клиенты InnerTube, таймауты,
  `budget_ms`), резервные зеркала Piped/Invidious с cooldown по зеркалу и общим egress-бюджетом,
  диагностика (`YtmDiagnostics`: попытки/успехи/ошибки по клиентам и зеркалам) в «Диагностике»
  с кнопкой сброса; фикстуры `ytm_piped_streams.json`/`ytm_invidious_video.json`, mock-серверы в тестах.
- **Трекеры:** `trackers` — Last.fm `auth.getToken`/`auth.getSession` + коды ошибок 4/9/14/29/33,
  `validate_token_info`, AcoustID с user key и ошибкой 21; Flutter-мастер `TrackerWizard`
  (3 вкладки: Last.fm web-auth + парольный fallback, ListenBrainz, AcoustID) из настроек;
  распознавание радио передаёт `acoustid.user_key`; тесты `tracker_auth_test.dart` (8).
- **Без ffmpeg:** новые крейты `transcode` (symphonia 0.6, rubato 5.2, `opus-pure` 0.2.7: Ogg/Opus
  RFC 7845, R128 LUFS/true-peak/BPM) и `fingerprint` (`chromaprint-next`, golden-вектор);
  `downloader::compress_flac_to_opus` и `decode_audio_mono` работают без ffmpeg (ffmpeg опционален),
  `radio_engine` считает Chromaprint в процессе (`fingerprint_file_json`/`fingerprint_pcm_i16`),
  `core_api::radio_fpcalc_json` больше не запускает `fpcalc`.
- **TLS/LAN:** `sync_server` — `axum-server`+rustls, `--tls-cert/--tls-key/--self-signed`,
  `OMNIMUSIC_SYNC_TLS=off|pem|self-signed|acme` (ACME явно не вкомпилирован → явная ошибка),
  HSTS при TLS, SPKI fingerprint; `sync_engine::tls_pin` (Pinned/SelfSigned rustls verifier:
  pin + hostname + срок, без `danger_accept_invalid_certs`), `verify_tls` до отправки пароля,
  `sync_*_tls`/`sync_probe_tls` в `core_api`/FRB; `sync_engine::lan` — HMAC-SHA256 подпись
  (`cmd\nbody\nnonce\nts`), nonce-кэш (TTL 120 c, cap 4096), окно ±60 c, TLS-pin, реальный `jamMode`,
  LWW с tie-break, лимиты строки/таймауты; Flutter `CoreBridge` + `SyncController` (TLS mode/pin,
  «Проверить TLS», LAN pairing, QR `omnimusic://pair?...&pairing=...`), тест `sync_security_test.dart`.
- **Плеер/библиотека:** реальный кроссфейд 0–12 с (`CrossfadeEnvelope`), micro-fade 5–30 мс на
  pause/resume/seek/старт, Smart Pre-cache (следующие 3 трека через VPN-маршрут), Incognito
  (без истории/taste/скробблов/радио-лога), Smart Autoplay (≤20 треков, стоп после 3 пустых),
  TTL-кэш `track_search_cache` (чтение в поиске и офлайн-fallback, prune), UI-переключатели в
  «Волне» и плеере; тест `player_features_test.dart` (9); `dsp_page` слайдеры приведены к 0–12 с / 5–30 мс.
- **Бенчмарки:** standalone `benches/` (10 метрик, бюджеты), `cargo xtask bench --out`,
  `app/integration_test/benchmark_test.dart`, `docs/PERFORMANCE.md`, CI job `bench` с артефактом.
- **Гигиена:** `audit:empty-catch` в `check-all` (пустые `catch` в `app/lib` запрещены — 6 мест
  заменены на комментарий + `debugPrint`); убран мёртвый `binary_in_path`.
- **Версии:** Flutter `0.7.0+11`, native 11/0.7.0, Rust workspace `0.7.0`, `kBackupAppVersion=0.7.0`.
- **Проверки/релиз:** `check-all` **20/20 PASS** (Rust 295, Flutter 104), `bench` 10/10 метрик,
  коммит `e8857e6`, подписанный тег `v0.7.0`; CI run `52976935661` (`check-all`, `native-android`,
  `bench`) и Release run `52977146348` — **success**; APK `47 670 831` байт (SHA-256 `bacae3e0…ae42`),
  ZIP `69 030 673` байт (SHA-256 `edb233bc…4020`); детали — `docs/VERIFICATION.md` §15.
- **Честные ограничения 0.7.0:** ACME не вкомпилирован (нужен внешний прокси/Caddy); mDNS-анонс
  `_omnimusic._tcp.local` и отзыв устройств из §4.6 не добавлены (UDP discovery сохранён);
  `Pinned`-клиент sync использует собственный reqwest-клиент (не через in-app SOCKS); P2-хвосты
  плана (WASM/QuickJS-плагины, MPD/TV/Car App/DeviceConnect, Clash API, Discord RPC, полный
  native-паритет DSP/TLS/QR, i18n ru/en, Windows tray/3-колонка) остаются следующими шагами;
  устройство/DHU/AVRCP и живой YouTube из РФ не проверялись (нет устройства/сети).

## 0.6.1 — автообновления: загрузка → SHA-256 → установка (2026-12-31)

Повод: «Обновления не устанавливаются автоматически».

- Причины: пустой URL latest.json (проверка шла через GitHub API без SHA-256 → скачивание
  заблокировано), отсутствие шага установки после скачивания на Android и Windows, отсутствие
  автопроверки при запуске.
- Исправлено: `UpdateController` + `UpdateSheet` (автопроверка при запуске, скачивание, SHA-256,
  установка в один тап); Android — `FileProvider` + `installUpdate`/`openInstallPermissionSettings`
  в `MainActivity`, автопродолжение после выдачи разрешения; Windows — `updaterPrepareWindows` +
  `updaterLaunchWindowsScript` и автоперезапуск; в настройках latest.json по умолчанию заполнен и
  добавлена кнопка «Установить обновление»; тест `updater_install_test.dart`.
- Версии: Flutter `0.6.1+10`, native 10/0.6.1, Rust `0.6.1`.
- **Проверки/релиз:** `check-all` 19/19 PASS (Rust 229, Flutter 84); коммит `31bb29d`, подписанный
  тег `v0.6.1`; CI run `52952142924` и Release run `52952148311` — success; APK `45 846 271` байт
  (SHA-256 `49716e5c…772d`), ZIP `66 933 989` байт (SHA-256 `1ca60e29…b5fe`); детали —
  `docs/VERIFICATION.md` §14.
- **Важно:** на уже установленной версии 0.6.0 (и старше) шага установки ещё нет — обновление
  до 0.6.1 нужно один раз установить вручную из GitHub Release; все последующие обновления
  (0.6.2+) будут проверяться и устанавливаться автоматически из приложения.

## 0.6.0 — полный редизайн, полные треки, настройки волны (2026-12-31)

Повод: «дизайн лет 10 назад», «музыка 30 секунд», «переключение треков не работает», «нужны
настройки моей волны и функции».

- **Полные треки:** `ytm.rs` переведён на протокол Metrolist/YumaPlayer (`VISIONOS 0.1` первым,
  `IOS_PRODUCER` muxed MP4, `ANDROID_VR`/`IOS`/`VISIONOS 1.02`/`TVHTML5`), visitor из
  `sw.js_data`, заголовки по клиенту, `cver`-патч, отсечение preview-форматов (< 90 c), короткая
  пауза при HTML-блоке Google; `soundcloud.rs` — браузерные заголовки, TTL/ротация `client_id`,
  лучший progressive-транскодинг, срок URL; превью Deezer/iTunes перенесено в конец каскада
  (после Bandcamp); валидатор проверяет префикс потока (HTML/JSON → отказ).
- **Очередь и переключение:** поиск, медиатека, главная, радио и плейлисты формируют очередь из
  всего списка с выбранного трека; next/prev и автопереход работают.
- **Дизайн:** Poppins (OFL) во всей теме, динамическая палитра обложки по умолчанию, общий
  `AuroraBackdrop`; переработаны все экраны (главная, волна, поиск с жанровыми плитками,
  медиатека с «Избранным» и сердцами из БД, радио + sheet, плейлисты, плеер с полноэкранным
  градиентом/свайпом обложки/избранным, стеклянные мини-плеер и панель, настройки, DSP, VPN,
  синхронизация, диагностика с bottom-sheet логом, загрузки, подкасты, инструменты, QR, клипы,
  HUD, инструменты радио, car mode).
- **«Моя волна»:** все настроения/вокал/новизна/окно истории/исключения артистов/пресеты с
  сохранением.
- **Android:** `MainActivity : AudioServiceActivity`, keep-правила для media-drawable,
  `ic_stat_omni`, неблокирующий кэш обложки, запрос POST_NOTIFICATIONS, `vpn_set_temp_dir`.
- **Проверки:** `check-all` 19/19 PASS (Rust 229, Flutter 82); release-APK 0.6.0 — v1/v2/v3,
  media-drawable сохранены, `apk-size-check: OK`; Windows-сборка и визуальная проверка.
- **Релиз:** коммит `6f6f285`, подписанный тег `v0.6.0`; CI run `52939580564` и Release run
  `52939585739` — success; APK `45 832 888` байт (SHA-256 `08410275…e7e7`), ZIP `66 918 647`
  байт (SHA-256 `a9225237…adf8`); детали — `docs/VERIFICATION.md` §13.

## 0.5.1 — установка APK на Huawei/HarmonyOS: подпись V1+V2+V3 (2026-12-31)

- **Проблема:** на Huawei P70 Pro APK 0.5.0 не устанавливался — «В ходе анализа в установочном
  пакете не обнаружены сертификаты»; `apksigner verify` показал `v1=false v2=true v3=false`
  (AGP при minSdk 26 отключает JAR-подпись, а HarmonyOS читает сертификат из V1).
- **Исправление:** `enableV1Signing/enableV2Signing/enableV3Signing` в release signingConfig
  обоих Android-проектов; `apk-size-check` теперь требует V1+V2+V3 (разбор `META-INF` и APK
  Signing Block, 6 тестов); `release.yml` проверяет все три схемы через `apksigner verify --verbose`.
- **Версии:** Flutter `0.5.1+8`, native versionCode 8 / 0.5.1, Rust `0.5.1`; schema v5.
- **Проверки:** `check-all` 19/19 PASS (Rust 225, Flutter 82); старый APK 0.5.0 отклонён
  гейтом (`v1=false v2=true v3=false`); локальная релизная сборка — `v1=true v2=true v3=true`
  (сертификат `CN=OmniMusic`, SHA-256 `b7591ce3…35d5`), `apk-size-check: OK`.
- **Релиз:** коммит `6f01c41`, подписанный тег `v0.5.1`; CI run `52913843693` и Release run
  `52913850341` — success; APK `45 168 961` байт (SHA-256 `b7f65617…6f7b`), ZIP `66 254 461`
  байт (SHA-256 `941d49c8…95ce`); скачанный APK — `v1/v2/v3 = true`, версия 0.5.1 (2008). Детали
  — `docs/VERIFICATION.md` §12.

## 0.5.0 — плеер без VPN, единый поиск, «Моя волна» 2.0, редизайн (2026-12-31)

После обращения пользователя («плеер не работает, волна не работает и не настраивается,
интерфейс слабый»):

- **Плеер работает в любой сети:** каскад дополнен `PreviewSource` (30-сек превью Deezer/iTunes),
  YTM fast-fail/cooldown + tokenless-раунд, cooldown SoundCloud, таймауты провайдеров
  мета-каталога, потоковые загрузки без общего таймаута; метка «Превью 30 с».
- **«Моя волна»:** сохранение настроек, параллельный онлайн-подбор по артистам-сидам,
  фильтр паразитов, `startWave()`, новая страница (очередь 4 + «Показать все», настройки под
  очередью, расширенные разделы свёрнуты), Eco/Travel без сети.
- **Единый поиск:** один запрос по всем источникам, релевантность и фильтр паразитов, новый UI.
- **Редизайн:** M3 Expressive тема (фикс тёмного TextTheme), десктопный shell (сайдбар, панель
  «Сейчас играет», док), ambient-фон плеера, вкладки, радио-сетка с favicon/монограммами,
  библиотека с поиском/play-all, `OmniArtwork`/`CoverCard`/`AmbientArtworkBackground`.
- **Доноры:** полный бэкап/восстановление (Argon2id+AES-GCM опционально), лирика 2.0,
  патч `smtc_windows` (Windows SMTC/медиа-клавиши).
- **Проверки:** `check-all` 19/19 PASS (Rust 222, Flutter 82), живой `playback-smoke`
  (превью 206 + радио 200; YTM direct BLOCK в РФ), E2E `playback_live_test` Windows PASS,
  native build/JVM. Дорожная карта 0.6/0.7 — `docs/PLAN_0_5.md`.
- **Релиз:** коммит `fb83126`, подписанный тег `v0.5.0`; CI run `52903892079` и Release run
  `52903897705` — success; ассеты (APK 45 158 978 байт, ZIP 66 254 622 байт) и хеши — в
  `docs/VERIFICATION.md` §11.4.

## 0.4.0 — рабочий плеер, публичные ключи, паритет native (2026-12-31)

Повторный проход /max после обращения пользователя: «плеер реально не работает, все ключи должны
быть заложены». Проведена сквозная диагностика Rust/Flutter/native и живые HTTP-пробы.

- **Плеер Flutter:** mpv получает HTTP-прокси `http://127.0.0.1:<port>` (вместо несовместимого
  `socks5://`) только для URL, которые классификатор Rust отправил через proxy; РФ/локальные — без
  прокси; ошибки движка доходят до UI, сессия/скробблинг стартуют только после реального старта,
  один авто-повтор с перерезолвом, кнопка «Повторить» в MiniPlayer, SnackBar ошибок в поиске,
  обложки через loopback-прокси, разрешение радио-плейлистов `.m3u/.pls`.
- **Плеер native Android:** `DefaultDataSource` + OkHttp-прокси на loopback при работающем VPN,
  заголовки потока через `ResolvingDataSource`, `NativeStreamResult.headers`/`sponsorblock` в
  UniFFI, повторный резолв вместо протухших URL, `localPath` только для `file://`,
  `resolveCatalogTrack`/`radioResolvePlaylist`/`publicKeysJson` обёртки, OPML и «Добавить в плейлист».
- **YTM InnerTube:** клиент `IOS 20.10.4` (прямые `googlevideo` URL), `key=` в player-запросе,
  глобальный visitor-кэш, кэш резолвов 10 мин (`core_models::stream_cache`), общий ключ для
  `ytm_resolve` и каскада, ограничение Smart Replace (3 кандидата, отключение bot-check провайдеров).
- **VPN/маршрутизация:** fail-closed без узла (`block` outbound для EU/unknown), `ip_is_private`
  direct во всех режимах, `SplitRouter` unknown→proxy, учёт `meta.*.route`, горячий VpnSettings из
  конфига; UI заголовка показывает «нет узла» и ведёт на экран VPN вместо запуска без узла.
- **Публичные ключи приложения:** `config/public_keys.json` + `core_models::public_keys` +
  Flutter/нативные константы; Last.fm (key/secret), AcoustID, InnerTube web key встроены и
  используются при пустых полях; пользовательские токены/пароли — только secure storage.
- **Проверка:** `cargo xtask playback-smoke` (YTM/каскад/радио — HTTP 206/200 + audio bytes),
  `check-all`, `health-smoke`, `db-migration-test`, `gms-audit`, native build/JVM, CI/Release `0.4.0`.
  Детали — `docs/MAX_PLAN.md` §5, `docs/VERIFICATION.md` §10, `docs/RELEASE_NOTES.md` 0.4.0.
