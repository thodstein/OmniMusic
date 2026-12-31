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
