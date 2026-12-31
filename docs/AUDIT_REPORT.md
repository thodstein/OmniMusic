# OmniMusic — отчёт аудита требований, доноров и референсов

- **Дата:** 2026-12-28
- **Область:** Спринт 0 (аудит + инфраструктура) и подготовка Спринта 1
- **Входные документы:** `01_ТЗ_Музыкальное_приложение_Android_Windows.md`,
  `02_Карта_доноров_и_источники.md`, `03_Инструкция_для_ИИ_агента_AGENT_GUIDE.md`,
  `04_ТЗ_Модуль_Радио_и_доноры.md`
- **Референсы:** `reference/BodyBuildHealth` (внешний референс пользователя), локальные проекты
  пользователя OmniForge / NahemShare / OmniCinema (вне этого репозитория), 8 доноров в `donors/`.
- **Статус:** аудит завершён; Спринты 0–1 — `docs/SPRINT_0_1_REPORT.md`, Спринты 2–7 — `docs/SPRINT_2_7_REPORT.md` (локальная верификация; device-smoke и CI-раны не выполнялись).

## 1. Синтез четырёх ТЗ

| Документ                                          | Суть                  | Ключевые требования, принятые в работу                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| ------------------------------------------------- | --------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `01_ТЗ_Музыкальное_приложение_Android_Windows.md` | Продукт и архитектура | Android 8.0+ (API 26) и Windows 10/11 x64; offline-first; без платных подписок и аккаунтов; два клиента (Flutter — основной, Kotlin/Compose/Media3 — резервный) над одним `rust_core`; `CanonicalTrack` без stream URL; `AudioStreamResult` транзиентный; каскадный резолвер и Smart Replace; In-App SOCKS5 VPN (sing-box sidecar, `127.0.0.1:<port>`, Split-Routing РФ DIRECT / ЕС+мир proxy); секреты только в `flutter_secure_storage`; Drift SQLite WAL + FTS5; CrashGuard и бэкап БД перед миграцией; радио, тексты, «Моя волна», DSP, импорт, синхронизация, клипы/аккорды, Android Auto; self-hosted релизы GitHub с `latest.json` и SHA-256. |
| `02_Карта_доноров_и_источники.md`                 | Доноры и протоколы    | Матрица 8 доноров + BodyBuildHealth; что берём/отбрасываем; реестр открытых источников (Deezer Public API, iTunes Search API, MusicBrainz + Cover Art Archive, YTM InnerTube, 6-уровневый каскад аудио, LRCLIB → NetEase → YTM, OpenSubsonic, LAN sync); пул зеркал и circuit breaker; `config/endpoints_override.json`; pinning `sing-box` без сборки Go; курируемый `assets/radio_stations_fallback.json`.                                                                                                                                                                                                                                         |
| `03_Инструкция_для_ИИ_агента_AGENT_GUIDE.md`      | Регламент разработки  | Запрет Python, GMS-free, запрет stream URL в БД, строгие Rust traits, Zero-Mock; структура монорепозитория; 8 обязательных навыков в `.agents/skills/`; `tools/xtask` с 7 командами; дорожная карта Спринтов 0–7 и критерии приёмки; MCP-инструменты (`filesystem`, `github`, `context7`) и нативный adb/PowerShell раннер.                                                                                                                                                                                                                                                                                                                          |
| `04_ТЗ_Модуль_Радио_и_доноры.md`                  | Модуль радио          | Единый аудиотракт `media_kit`; гибридный каталог РФ + мир + FLAC; маршрутизация `DirectRF` / `ProxyEU` / `Auto`; `assets/radio_stations_fallback.json`; DNS SRV `_api._tcp.radio-browser.info`; ICY-метаданные, запись эфира без перекодирования, reconnect/буфер, Sleep Timer; контракт `RadioProvider` и модели `RadioStation` / `IcyMetadataEvent` / `StreamRecordingConfig` в Rust; доноры MusicPod, RadioDroid, Transistor.                                                                                                                                                                                                                     |

## 2. Аудит `reference/BodyBuildHealth`

**Факт:** `reference/BodyBuildHealth` — это **не Flutter-проект**, а веб-приложение на Vite + TypeScript/React
с оболочками Capacitor (Android/iOS) и Electron (Windows) и серверной частью/Supabase
(`package.json`: `health-engine-tz`, зависимости `@capacitor/*`, `vite.config.ts`, `electron-builder.cjs`,
`opencode.json`, `tools/he-verify` на Rust). Прямое копирование кода или UI-паттернов невозможно и не
предполагалось.

**Что взято как принципы (адаптировано под Rust/Flutter):**

| Принцип BodyBuildHealth                                                               | Как применено в OmniMusic                                                                                                                                                                                |
| ------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Нативный guard-CLI на Rust вместо JS-скриптов (`tools/he-verify`, `src/bootstrap.rs`) | `tools/xtask` — единый Rust CLI с алиасом `cargo xtask`; аудиты `no-python`, `secrets`, `skills`, `url-policy`, `structure`, `gms` в `tools/xtask/src/audits.rs`.                                        |
| Короткий `AGENTS.md` как операционная памятка                                         | `AGENTS.md` (≤100 строк): стек, источники истины, команды, запреты, карта каталогов, ссылки на `docs/` и навыки.                                                                                         |
| Проверенные CI-гейты до сборки                                                        | `.github/workflows/ci.yml` и `release.yml`: `cargo xtask check-all` + `gms-audit` как обязательный гейт `verify` перед `android`/`windows`/`release`.                                                    |
| Офлайн-first, секреты вне БД, осознанные permissions в `opencode.json`                | `shared/db_migrations/` + Drift WAL; `flutter_secure_storage` для VPN-секретов; `opencode.json` запрещает правку `donors/**`, `reference/**`, `.env*` (кроме `.env.example`), `*.jks`, `key.properties`. |
| Дисциплина документации (ADR/отчёты/архив решений)                                    | `docs/AUDIT_REPORT.md`, `docs/ARCHITECTURE.md`, `docs/ADR/0001–0004`, `docs/SPRINT_0_1_REPORT.md`, `docs/TOOLCHAIN.md`, `PROGRESS.md`.                                                                   |

**Что не переносилось:** TypeScript/React/Vite, Capacitor, Electron, Supabase, предметная логика здоровья и
фитнеса, npm-скрипты и форматтеры. В OmniMusic нет JS/TS-рантайма; форматирование и проверки — Rust/Dart.

**Flutter-паттерны:** локальные проекты пользователя OmniForge, NahemShare и OmniCinema (вне этого
репозитория) использованы как справочник Flutter-подходов: Riverpod-провайдеры и тестируемый bridge-слой,
`go_router`, AMOLED-тема Material 3, локальный патч `flutter_secure_storage_windows` (см.
`app/packages/flutter_secure_storage_windows/OMNIFORGE_PATCH.md` — замена ATL-макросов на
`MultiByteToWideChar`/`WideCharToMultiByte`), нативные junction-обходы symlink'ов Windows во время разработки.

## 3. Аудит 8 доноров (`donors/`, read-only, gitignored)

Все доноры клонированы в `donors/` (с `.git`, для изучения; исключены из Git через `/donors/` в
`.gitignore`) и **не используются как runtime-зависимости**. Код не копируется целиком; переносятся
протоколы, алгоритмы и структуры с обязательным fixture-тестом (навык `donor-porting-extractor`).

| Донор            | Наблюдаемый стек / структура                                                                     | Что берём / статус                                                                                                                                                                                                                                                                                       | Что отбрасываем                                                                                      |
| ---------------- | ------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| **BloomeeTunes** | Flutter + Rust (`rust/`, `rust_builder/`, FRB, `media_kit`)                                      | Схема связки Flutter ↔ Rust (cargokit/FRB), идеи плагинов, Smart Replace, crossfade/EQ, локальной БД и офлайн-скробблинга. В Спринте 0–1: структура `app/rust_builder` (cargokit) и подход к FRB-фасаду; остальное — Спринты 2–3.                                                                        | Хардкод JioSaavn по умолчанию, динамический загрузчик `.bex`, iOS/web-части.                         |
| **YumaPlayer**   | Kotlin + Jetpack Compose (`app/`, `core/`, `database/`, `lyrics/`, `flaccore/`)                  | Архитектурные идеи резолвера Lossless-релеев, цепочки InnerTube (Opus/AAC), SponsorBlock `music_offtopic`, `AudioSessionId`, Automix; используется для проектирования `sources::ytm` (мультиклиентский player-запрос через InnerTube) и планов Спринтов 2/5.                                             | Монолитный Android-код, кастомные обфускаторы/QuickJS, Compose-экраны; переносится логика в Rust.    |
| **Echo**         | Kotlin / Compose Multiplatform (`common/`, `app/`)                                               | Декомпозиция контрактов `MusicSource`, `LyricsProvider`, `TrackerProvider`, `RadioProvider`, `VpnProvider` — отражена в `rust_core/crates/plugin_traits`.                                                                                                                                                | JVM-загрузчик APK-расширений, JVM-специфика.                                                         |
| **Metrolist**    | Kotlin + Compose (`androidApp/`, `desktopApp/`, `metroproto/`, `listenTogetherProto/`)           | Идеи импорта плейлистов/deep-link, ListenBrainz, Material 3 Expressive; fixture-подход к ответам InnerTube: `rust_core/crates/sources/tests/fixtures/ytm_album_response.json` — урезанный реальный фрагмент альбома из фикстуры Metrolist; импорт плейлистов — Спринт 3.                                 | Жёсткая привязка к YouTube Music как единственному бэкенду, desktop/iOS-обвязка.                     |
| **MusicPod**     | Flutter / Dart (`lib/`, `test/`, `linux/`, `windows/`, `android/`), `media_kit`, Drift, Riverpod | Связка `media_kit` + Riverpod + Drift, идеи Radio Browser-клиента, ICY-метаданных, адаптивной сетки станций и локального каталога. В Спринте 1: паттерн `radio_catalog.dart` / вкладка «Радио» по fallback-каталогу; полноценный Radio Browser/ICY — Спринт 4.                                           | Подкасты, Linux/Ubuntu-упаковка, Yaru-зависимости, парсер mp3.                                       |
| **RadioDroid**   | Android Java/Kotlin (`app/`, `google/`)                                                          | DNS SRV-резолвинг зеркал Radio Browser (`_api._tcp.radio-browser.info`), запись сырого потока, экспоненциальный reconnect, Sleep Timer. В Спринте 0–1: SRV-проверка в `xtask health-smoke` (hickory-resolver); рантайм-модуль `radio_engine` — Спринт 4.                                                 | Устаревший XML-UI, старая MediaSession-обвязка, сервисы Android.                                     |
| **Transistor**   | Android Kotlin (`app/`)                                                                          | Парсеры плейлистов `.m3u/.m3u8/.pls/.xspf`, извлечение конечного stream URL, адаптивная буферизация при Wi-Fi ↔ LTE; перенос в Rust — Спринт 4.                                                                                                                                                          | Android UI, ExoPlayer-обвязка, ярлыки.                                                               |
| **sing-box**     | Go (`cmd/`, `route/`, `option/`, `protocol/`, `dns/`, …)                                         | Только официальные прекомпилированные бинарники версии 1.14.11 как sidecar: `third_party/sing-box/v1.14.11/{windows-x64/sing-box.exe,android-arm64/sing-box}` + `manifest.json` с SHA-256; шаблон конфигурации с loopback `mixed` inbound и `route.rules` по `domain_suffix`. Используется `vpn_engine`. | Сборка Go внутри Cargo/CI, TUN/VpnService/inbound вне loopback, универсальный VPN-UI, `hiddify-app`. |

## 4. Требования → решения и файлы

Легенда статуса: **done** — реализовано в Спринте 0–1 (проверяется гейтами); **done base** — базовый
фундамент реализован, полный объём перенесён в спринт; **planned** — запланировано, честно не реализовано.

| Требование (ТЗ)                                                                                                  | Решение / файл                                                                                                                                                                                                                                                                                                                       | Статус                                                                                     |
| ---------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------ |
| Android 8.0+ и Windows 10/11 x64                                                                                 | `app/android/app/build.gradle.kts` (`minSdk = 26`, `compileSdk/targetSdk = 36`, NDK `28.2.13676358`), `app/windows/`, `rust_core/`                                                                                                                                                                                                   | done                                                                                       |
| GMS-free Android                                                                                                 | `app/android/app/src/main/AndroidManifest.xml` (без GMS-зависимостей), `cargo xtask gms-audit`, `audit_gms` (исключение — только `com.google.android.gms.car.application`)                                                                                                                                                           | done                                                                                       |
| Два клиента над одним ядром                                                                                      | `core_api` (FRB 2.13, `libcore_api`: cdylib/staticlib/rlib) и `uniffi_bridge` (UniFFI 0.33, `omnimusic_uniffi`, Kotlin `dev.thodstein.omnimusic.core`) над общими крейтами; ADR 0001                                                                                                                                                 | done base (нативный клиент — Спринт 7)                                                     |
| Типы без вендор-лока; `CanonicalTrack`; `AudioStreamResult` транзиентный                                         | `rust_core/crates/core_models/src/lib.rs`, зеркала в `core_api/src/api.rs`, `uniffi_bridge/src/lib.rs`; CHECK в `track_sources.remote_id`; `audit_url_policy`                                                                                                                                                                        | done                                                                                       |
| Запрет stream URL в БД                                                                                           | `shared/db_migrations/0001_initial.sql` (`track_sources.remote_id CHECK (instr(remote_id, '://') = 0)`, `tracks.local_path NOT LIKE 'http%'`), `track_sources` в Drift, `db-migration-test`                                                                                                                                          | done                                                                                       |
| Локальный сканер + `.cue` + теги                                                                                 | `rust_core/crates/sources/src/{local_fs.rs,cue.rs}`, `lofty`; `core_api::scan_local_library`; `app/lib/features/library/*`; `db.upsertTracks`                                                                                                                                                                                        | done                                                                                       |
| YTM InnerTube поиск/резолв без ключей                                                                            | `rust_core/crates/sources/src/ytm.rs` (WEB_REMIX поиск, player-клиенты ANDROID_VR → IOS → WEB_REMIX → TVHTML5; выбор Opus/AAC, ошибка при cipher-only), fixtures в `sources/tests/fixtures/`, `core_api::ytm_search/ytm_resolve`, `SearchPage`                                                                                       | done base (кэш/каталог — Спринт 2)                                                         |
| Каскадный резолвер, Smart Replace, дедупликация, фильтр паразитов                                                | `rust_core/crates/resolver/src/lib.rs` (`CascadeResolver`, `resolve_local`, `rank_smart_replace`, `deduplicate_tracks`, `has_unwanted_parasite_marker`); 6 уровней подключаются в Спринте 2                                                                                                                                          | done base                                                                                  |
| Проксирование на уровне приложения, SOCKS5/HTTP, зеркала, circuit breaker                                        | `rust_core/crates/network/src/lib.rs` (`NetworkClient`, `SplitRouter`, `CircuitBreaker`, `EndpointsConfig`), `config/endpoints_override.json`                                                                                                                                                                                        | done                                                                                       |
| In-App SOCKS5 VPN (sing-box sidecar), без TUN/VpnService                                                         | `rust_core/crates/vpn_engine/{lib.rs,config.rs,nodes.rs}`: генерация и валидация loopback-only конфига, spawn `sing-box run -c`, readiness-поллинг, stop + очистка temp, nodes (vless/vmess/trojan/ss/hysteria2/wireguard JSON), probe/select fastest, подписка; ADR 0002                                                            | done base (маршрутизация media_kit — см. риски)                                            |
| Split-Routing РФ DIRECT / ЕС+мир proxy, `VpnMode::{Auto,VpnOnly,DirectOnly}`                                     | `network::SplitRouter::decide`, `vpn_engine::generate_singbox_config` (`domain_suffix` правила, `final`), `core_api::classify_route`, `VpnController`, `VpnHeaderToggle`, `VpnPage`                                                                                                                                                  | done                                                                                       |
| Секреты VPN только в `flutter_secure_storage`                                                                    | `app/lib/core/vpn_secret_store.dart` (`FlutterVpnSecretStore`), локальный патч `app/packages/flutter_secure_storage_windows`                                                                                                                                                                                                         | done                                                                                       |
| sing-box 1.14.11 pinned, без Go в Cargo/CI                                                                       | `third_party/sing-box/manifest.json`, `v1.14.11/{windows-x64/sing-box.exe,android-arm64/sing-box}`, `LICENSE`; `xtask codegen` кладёт Android-бинарник в `app/android/app/src/main/jniLibs/arm64-v8a/libsingbox.so`; `build-release` кладёт `sing-box.exe` рядом с `omnimusic.exe`                                                   | done                                                                                       |
| Drift SQLite: WAL, FTS5, единая схема                                                                            | `shared/db_migrations/0001_initial.sql` (12 обычных таблиц + виртуальная `tracks_fts` и триггеры `tracks_ai/ad/au`), `app/lib/core/database/app_database.dart`; `cargo xtask db-migration-test`; ADR 0003                                                                                                                            | done                                                                                       |
| Бэкап БД перед миграцией                                                                                         | `AppDatabase.backupBeforeOpen` (копия БД + WAL, `omnimusic-pre-migration-<ts>.sqlite`, pruning), `AppDatabase.open`                                                                                                                                                                                                                  | done                                                                                       |
| Аудиопауза/плеер                                                                                                 | `app/lib/audio/audio_engine.dart` (`media_kit` + `audio_service` на Android, `smtc_windows` + `audio_session` на Windows), `PlayerController`, `/player`                                                                                                                                                                             | done base (DSP — Спринт 2, Audio Focus — Спринт 5)                                         |
| UI: Волна / Поиск / Медиатека / Радио, VPN-тумблер, `/player`, `/vpn`, `/diagnostics`                            | `app/lib/app.dart` (go_router), `features/shell/app_shell.dart` (NavigationBar/NavigationRail, AMOLED-тема `core/theme.dart`), `widgets/vpn_header_toggle.dart`, `features/*_page.dart`                                                                                                                                              | done base                                                                                  |
| Радио fallback-каталог                                                                                           | `assets/radio_stations_fallback.json` (12 станций: 4 RU DirectRF, 7 EU/US ProxyEU + FLAC Radio Paradise, 1 DE), `RadioPage` + `radio_catalog.dart`; `health-smoke` валидирует; полный `radio_engine` — Спринт 4                                                                                                                      | done base                                                                                  |
| Горячие эндпоинты                                                                                                | `config/endpoints_override.json` (meta, audio, vpn); синхронизируется в `app/assets/`; встраивается в `core_api`/`vpn_engine`/`uniffi_bridge` через `include_str!`; валидация `health-smoke`                                                                                                                                         | done base (загрузка из сети — Спринт 7 updater)                                            |
| CrashGuard + диагностика                                                                                         | Flutter: `app/lib/core/crash_guard.dart` (`FlutterError.onError`, `PlatformDispatcher.onError`, `runZonedGuarded`); Rust: `core_api::init_crash_guard` (`std::panic::set_hook`, chaining, `crash-<ts>-rust.log`), `list_crash_logs`, `read_crash_log` (лимит 64 КиБ); `DiagnosticsPage`                                              | done                                                                                       |
| Локальные тесты                                                                                                  | Rust unit/fixture-тесты в крейтах и `tools/xtask`; Flutter: `app/test/{controllers_test,database_test,widget_test}.dart` + `support/`; `cargo xtask check-all`                                                                                                                                                                       | done (результаты — в отчёте)                                                               |
| Навыки агента                                                                                                    | `.agents/skills/<8 навыков>/SKILL.md`, проверка `audit:skills` (ровно 8, frontmatter, длина)                                                                                                                                                                                                                                         | done                                                                                       |
| Rust CLI вместо скриптов                                                                                         | `tools/xtask/` (`codegen`, `check-all`, `health-smoke`, `gms-audit`, `build-release`, `db-migration-test`, `apk-size-check`), алиас в `.cargo/config.toml`; ADR 0004                                                                                                                                                                 | done                                                                                       |
| CI/CD и self-hosted релизы                                                                                       | `.github/workflows/ci.yml`, `release.yml` (`verify` → `android` + `windows` → `release`), `xtask build-release` (`latest.json`, `SHA256SUMS`), `apk-size-check` (220 MiB, arm64-v8a, `libcore_api.so` / `libsingbox.so` / `libflutter.so`)                                                                                           | done base (подпись/публикация — при наличии секретов; updater — Спринт 7)                  |
| MCP и локальный adb-раннер                                                                                       | `opencode.json` (`filesystem`, `github` через `GITHUB_PERSONAL_ACCESS_TOKEN`, `context7`), `tools/android/adb-smoke.ps1`, `adb-logcat.ps1`, `tools/README.md`, `docs/TOOLCHAIN.md`                                                                                                                                                   | done                                                                                       |
| Полный 6-уровневый каталог, DSP, загрузки, «Моя волна», тексты, импорт                                           | Спринты 2–3 (ТЗ 01 §4.1–4.5): `meta_aggregator`, `dsp`, `downloader`, `lyrics`, `wave_engine`, `chords_provider`; `features/{dsp,downloads,wave,tools,search}`; миграция `0002_sprints_2_7.sql`                                                                                                                                      | done (локальная верификация; PromoDJ отключён, FLAC→Opus требует `ffmpeg`)                 |
| Полноценное радио (Radio Browser/ICY/запись/Sleep Timer)                                                         | Спринт 4 (ТЗ 04): `radio_engine` (SRV/зеркала, ICY, запись, reconnect/буфер, playlist-парсеры), `features/radio/radio_tools_*`                                                                                                                                                                                                       | done (локальная верификация; live-сеть не проверялась)                                     |
| Android Auto полностью, Car Mode, виджеты, Windows Mini-HUD, Audio Ducking                                       | Спринт 5 (ТЗ 01 §5): Flutter Sleep Timer/A-B loop/crossfade/resume; Android Auto browse tree 4 узла + пагинация + поиск + кастомные кнопки + `ArtworkProvider`; виджет, App Shortcuts, Pocket Lock, кнопки громкости, Car Mode, системные будильники; Windows Mini-HUD, `Ctrl+K`, CLI/intents; Audio Ducking/Smart Pause; Travel/Eco | done (локальная верификация; device/DHU/AVRCP-приёмка не выполнялась)                      |
| E2EE-аккаунт, sync_server, LAN Connect/Handoff/Jam, клипы, аккорды, редактор тегов, будильник, рингтоны, FFT, QR | Спринт 6 (ТЗ 01 §4.5, §4.9–4.10): `sync_engine`, `sync_server/` (rate limiting + security headers), `chords_provider`, `downloader` (tags/editor, waveform/ringtone/audit), `features/{sync,tools,clips,radio,downloads}`, FFT (`dsp`), QR (`qrcode`/`rqrr`), AcoustID adapter                                                       | done (локальная верификация; LAN без TLS/mTLS; `fpcalc`/AcoustID key и `ffmpeg` — внешние) |
| Нативный Android-клиент и апдейтер/самообновление                                                                | Спринт 7 (ТЗ 03 §6): `app_android_native/` (UniFFI Спринтов 2–7 + пересобранный `.so`, `OmniDatabase.kt` shared DB v3 + бэкап + WAL, `SecureSecretStore.kt` Android Keystore AES-GCM, DSP/загрузки/синхронизация/радио/будильники/плейлисты/импорт/аккорды/тексты/Subsonic/updater), `updater` + `features/settings`                 | done (локальная верификация; см. `docs/VERIFICATION.md`)                                   |

## 5. Разрешённые противоречия и трактовки ТЗ

Ниже — осознанные решения, где документы ТЗ противоречат друг другу или допускают разное прочтение.
Каждое зафиксировано, чтобы агенты не «исправляли» его обратно.

1. **URL радиостанций — единственное исключение из запрета URL в БД.**
   ТЗ 03 запрещает прямые URL аудиопотоков в SQLite, а ТЗ 04 (`RadioStation.stream_url`) требует хранить
   поток станции. Решение: `tracks` и `track_sources` не содержат stream URL (CHECK `instr(remote_id,
'://') = 0`, `local_path NOT LIKE 'http%'`); `radio_stations.stream_url` разрешён и проверяется
   `audit_url_policy` как явное исключение. `AudioStreamResult` никогда не сохраняется.
2. **Radio Browser: DNS SRV + fallback-зеркала + локальный каталог.**
   ТЗ 04 требует DNS SRV `_api._tcp.radio-browser.info`; на практике SRV может быть недоступен. Решение:
   SRV (`_api._tcp`, fallback `_http._tcp`) + статические `mirrors` в `config/endpoints_override.json`
   (`all.api`, `de1.api`, `fi1.api`) + встроенный `assets/radio_stations_fallback.json` (12 станций,
   RU/EU/FLAC) для офлайна. `health-smoke` проверяет SRV и API и валидирует fallback локально.
3. **`.agents/skills` — канон расположения навыков.**
   В BodyBuildHealth навыки лежат в `.opencode/skills/`; для OmniMusic канон — `.agents/skills/` с ровно
   8 специализированными навыками (ТЗ 03 §3). `audit_skills` падает при отсутствии, лишнем навыке,
   неверном `name`, коротком описании/теле. OpenCode-конфиг в корне (`opencode.json`) содержит только
   permissions и MCP-серверы; дублирующие каталоги навыков не создаются.
4. **Android Auto: декларация `com.google.android.gms.car.application` — единственное исключение GMS.**
   ТЗ 01 требует полноценный Android Auto, а ТЗ 03 — GMS-free. Решение: в `AndroidManifest.xml` разрешена
   только строка `<meta-data android:name="com.google.android.gms.car.application" .../>` +
   `res/xml/automotive_app_desc.xml` (`<uses name="media"/>`); любые зависимости Play Services/Firebase
   и `google-services` plugin запрещены и ловятся `audit_gms`/`cargo xtask gms-audit`. Car Mode (AVRCP
   1.6) остаётся GMS-free резервом. На Спринт 1 декларация уже в манифесте; Browse Tree/голосовой поиск/
   ContentProvider — Спринт 5.
5. **PowerShell — только локальный dev/adb-раннер, не runtime и не сборка.**
   ТЗ запрещает Python, но допускает PowerShell для Windows-обвязки. Решение: production-runtime и CI
   используют только Rust (`cargo xtask`, `tools/xtask`) и Dart/Flutter; PowerShell допустим в
   `tools/android/*.ps1` для локального `adb` smoke/logcat (не входит в APK/EXE и не заменяет xtask).
   Самообновление Windows в Спринте 7 может использовать автономный скрипт на Rust/PowerShell (ТЗ 01 §4.7),
   но не Python.
6. **Двойные FFI-контракты: FRB (`core_api`) + UniFFI (`uniffi_bridge`) из одних крейтов.**
   ТЗ требует и Flutter-клиент (FRB), и резервный Kotlin-клиент (UniFFI/JNI). Решение: единственный
   источник типов — `core_models`; `core_api` и `uniffi_bridge` — тонкие фасады без бизнес-логики,
   вызывающие `network`, `sources`, `resolver`, `vpn_engine`. FRB-типы зеркалируются (`#[frb(mirror(...))]`),
   UniFFI-типы конвертируются в `Native*` record/enum; оба фасада меняются синхронно и перегенерируются
   `cargo xtask codegen`. См. ADR 0001.
7. **`CanonicalTrack` расширен относительно краткой схемы ТЗ.**
   В ТЗ 03 показан минимальный набор полей. Решение: добавлены `year`, `track_number`,
   `has_clean_version`, `local_cover_path`, `cache_status`, `bitrate_kbps`, `container`, `codec`,
   `added_at_ms` и `cue: Option<CueSlice>` — они нужны для локального сканера, CUE-нарезки, Drift-схемы и
   отображения качества. `source_hints` — `HashMap<String, String>` только с remote ID/именами (не URL);
   БД дополнительно запрещает `://` в `track_sources.remote_id`.
8. **Windows-артефакт на Спринте 0–1 — portable ZIP с `omnimusic.exe` внутри.**
   ТЗ 01 упоминает EXE-установщик и portable-архив. Для self-hosted релизов без сторонних установщиков
   принят portable ZIP (`omnimusic-<ver>-windows-x64.zip` с `omnimusic.exe` + `sing-box.exe`), как в
   `APP_GUIDE`/`self-hosted-release-ops`; EXE-установщик/автообновление — Спринт 7 (updater). Это
   осознанное сужение объёма Спринта 1, отражённое в `PROGRESS.md`.
9. **Android-сборка: только `arm64-v8a`, подпись — постоянным keystore из GitHub Secrets.**
   `build-release` собирает `flutter build apk --release --target-platform android-arm64 --split-per-abi`;
   `apk-size-check` отклоняет APK с другими ABI и без `lib/arm64-v8a/{libcore_api.so,libsingbox.so,libflutter.so}`.
   Локальная сборка без `app/android/key.properties` подписывается debug-ключом (Gradle fallback) — это
   допустимо только для локальной отладки, не для релиза; CI-релиз падает на guard-шаге, если хотя бы один
   из секретов `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`,
   `ANDROID_KEY_PASSWORD` пуст.

## 6. Открытые расхождения и риски, выявленные аудитом

- **`latest.json`:** `tools/xtask/src/commands/build_release.rs` фактически генерирует
  `assets: { android_arm64: {...}, windows_x64: {...} }` (объект), а `self-hosted-release-ops/SKILL.md`
  содержит пример со списком `assets: [...]`. Каноном на Спринт 0–1 считается реальный вывод
  `build-release` (и `release.yml` пересобирает манифест через `--pack-only`); клиентский updater
  (Спринт 7) и навык должны быть приведены к одному формату.
- **`app_android_native/` в работе у другого агента:** к 2026-12-28 там есть каркас: Gradle-проект
  (`settings.gradle.kts`, `build.gradle.kts`, wrapper), базовые Kotlin-файлы (`MainActivity.kt`,
  `PlaybackService.kt`, `LibraryStore.kt`, `CoverArtProvider.kt`, `RadioCatalog.kt`, `OmniCore.kt`),
  `AndroidManifest.xml`, `automotive_app_desc.xml`, сгенерированный
  `core/omnimusic_uniffi.kt` и синхронизированные ассеты (`assets/db_migrations/0001_initial.sql`,
  `assets/radio_stations_fallback.json`). Это заготовка Спринта 7, а не завершённый клиент; её приёмка и
  тесты — на стороне отдельного агента, в проверяемый объём Спринта 0–1 Flutter-клиента она не входит.
- **Live-источники и YTM:** InnerTube нестабилен (cipher-only ответы, смена client-версий). Сейчас
  cipher-only ответ даёт явную ошибку без поддельного потока; n-param/signature обход не реализован —
  кандидат в Спринт 2 вместе с lossless-релеями и YouTube video-fallback.
- **VPN и медиапоток:** локальный SOCKS5-прокси используется Rust-сетевым клиентом (`YtmSource`,
  подписка, проверки); интеграция прокси в `media_kit`/libmpv для воспроизводимого аудиопотока в Спринте 1
  отсутствует и должна быть закрыта до эксплуатации VPN-сценария (Спринт 2).
- **Размер артефактов:** sing-box ~74 МБ (Windows) и Android-бинарник внутри `libsingbox.so`; порог
  `apk-size-check` 220 MiB нужно контролировать при добавлении `media_kit`/libmpv и будущих зависимостей.
- **`docs/RELEASE_NOTES.md`**: создан 2026-12-29 (см. также `docs/VERIFICATION.md`).

## 7. Addendum 2026-12-29 — закрытие остатка Спринтов 2–7

Аудит остатка зафиксирован в `docs/REMAINING_WORK_PLAN.md` (R-01…R-33). Доработки и проверки:

- **R-01:** live `cargo xtask health-smoke` выполнен дважды 2026-12-29: Deezer, iTunes, LRCLIB,
  Radio Browser SRV/API — OK; YTM в первом прогоне был недоступен напрямую (региональная
  блокировка, ожидаемо VPN), в повторном перед релизом — OK (`search renderers present`).
- **R-02:** Windows portable ZIP пересобран, EXE startup-smoke пройден (процесс жив 8 с).
- **R-04/R-05/R-06:** репозиторий переведён в **public**; CI `52447218759` (`check-all` +
  `native-android`) — success после замены `android-actions/setup-android@v3` на предустановленный
  Android SDK раннера; тег `v0.1.0` и GitHub Release с APK/ZIP/`latest.json`/`SHA256SUMS`
  опубликованы; APK подписан релизным ключом из GitHub Secrets; коммиты и тег подписаны
  локальным SSH-ключом (см. `docs/VERIFICATION.md` §5).
- **R-07:** `.github/workflows/ci.yml` содержит job `native-android` (JDK 21, NDK, `cargo ndk`,
  `gradlew :app:testDebugUnitTest :app:assembleDebug`).
- **R-08…R-23, R-25, R-26, R-29, R-30:** реализованы в Rust/Flutter/нативном Android и покрыты
  тестами (см. `docs/VERIFICATION.md`, `PROGRESS.md`, `docs/SPRINT_2_7_REPORT.md` §8.1).
- **R-24:** `sync_server` получил rate limiting (per-IP/per-username, 429 + Retry-After,
  только неуспешные попытки по username — без lockout DoS), security-заголовки и 22 теста;
  деплой — `docs/SYNC_SERVER_DEPLOY.md`.
- **R-27/R-28/R-33:** YTM cipher-only — явная ошибка + fallback каскада; PromoDJ отключён
  осознанно; slskd/Telegram — только флаги; OpenSubsonic — отдельный режим; `ffmpeg`/`fpcalc`
  опциональны с явными ошибками; реальные WAV-фикстуры покрывают анализ/спектр/теги/рингтон.
- **R-31/R-32:** отчётность синхронизирована; известно внешнее ограничение по бенчмаркам на
  реальном устройстве (нет устройства; unit/widget-тесты и миграции проходят).
- **Радио fallback:** 12 станций валидируются по схеме/маршрутам, но их доступность не проверяется живым
  smoke (проверка формата и Radio Browser API); URL могут устаревать.

### 0.2.0 (/max, 2026-12-30)

- Требование ТЗ `TrackerProvider`/Last.fm/ListenBrainz закрыто реальными клиентами
  (`rust_core/crates/trackers`), офлайн-очередью и UI (Settings Flutter + native Tools).
- Добавлены подкасты/аудиокниги (iTunes Search, RSS/Atom, `podcast_subscriptions`, `/podcasts`,
  native `PodcastsSection`), экспорт плейлистов M3U8/JSON/CSV, темы AMOLED/Dark/Light/System
  и 5 акцентов Material 3, маршрутизация Last.fm/ListenBrainz через in-app proxy.
- План и честные ограничения — `docs/MAX_PLAN.md`, `docs/VERIFICATION.md` §8.

### 0.3.0 (/max, продолжение, 2026-12-30)

- Закрыты остатки плана 0.2.0: regex-правила и батч-отправка скробблов, экспорт/импорт очереди,
  похожие треки/«Люблю» в UI, OPML и скачивание подкастов, состояние эпизодов (миграция 0005),
  управление плейлистами (страница `/playlists`, reorder/удаление, экспорт избранного и радио),
  Wrapped 2.0 (top_albums, периоды, heatmap/daily), палитра из обложки/плотность/анимации/фон
  плеера, native-темы и паритет API.
- Подробности — `docs/MAX_PLAN.md` §4, `docs/VERIFICATION.md` §9, `docs/RELEASE_NOTES.md` 0.3.0.

### 0.4.0 (рабочий плеер, ключи, fail-closed VPN, 2026-12-31)

- Плеер: Flutter — HTTP-прокси для mpv по классификатору маршрута, ошибки движка в UI, авто-повтор
  и `retryCurrent`, обложки через прокси, радио-плейлисты; YTM — `IOS 20.10.4`, `key=`, visitor-кэш,
  кэш резолвов, ограниченный Smart Replace; native — OkHttp-прокси и `DefaultDataSource`,
  заголовки потока через `ResolvingDataSource`, без персистентных URL, `resolveCatalogTrack`.
- VPN: без узла `auto` блокирует EU/unknown (fail-closed), РФ/локальные direct, hot-reload
  VpnSettings, `SplitRouter` unknown→proxy, учёт `meta.*.route`; UI «нет узла» и переход на экран VPN.
- Ключи: `config/public_keys.json` — публичные клиентские ключи Last.fm, AcoustID, InnerTube
  встроены в Rust/Flutter/native и используются при пустых полях; пользовательские секреты — только
  secure storage. `cargo xtask playback-smoke` — живая проверка воспроизведения.
- Детали — `docs/MAX_PLAN.md` §5, `docs/VERIFICATION.md` §10, `docs/RELEASE_NOTES.md` 0.4.0.

### 0.5.0 (плеер без VPN, единый поиск, «Моя волна» 2.0, редизайн, 2026-12-31)

- Плеер: каскад дополнен `PreviewSource` (30-сек превью Deezer/iTunes) — музыка играет даже при
  заблокированном YouTube; YTM fast-fail/cooldown и tokenless-раунд; cooldown SoundCloud;
  индивидуальные таймауты мета-каталога; потоковые загрузки без общего таймаута; метка
  «Превью 30 с». Живой E2E на Windows: каталог→превью, радио, волна (33 трека) — играют.
- «Моя волна»: настройки сохраняются, онлайн-подбор по артистам-сидам, фильтр паразитов,
  новый экран и `startWave()`.
- Единый поиск по всем источникам с дедупликацией/релевантностью; новый UI.
- Редизайн: M3 Expressive тема (исправлен тёмный базовый TextTheme), десктопный shell с
  сайдбаром/панелью «Сейчас играет»/доком, ambient-фон плеера, вкладки, радио-сетка, библиотека.
- Доноры: полный бэкап/восстановление приложения (Argon2id+AES-GCM опционально), лирика 2.0
  (билингв/автоскролл/tap-to-seek/фуллскрин/перевод), патч `smtc_windows` (SMTC/медиа-клавиши).
- Детали — `docs/RELEASE_NOTES.md` 0.5.0, `docs/VERIFICATION.md` §11, `docs/PLAN_0_5.md`.
