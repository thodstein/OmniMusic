# OmniMusic — архитектура (Спринт 0–1)

- **Статус:** актуально для реализованного объёма Спринтов 0–1 (2026-12-28).
- **Границы:** документ описывает только то, что реально есть в репозитории. Возможности Спринтов 2–7
  перечислены в конце как «Границы реализации» и в `PROGRESS.md`.
- **Связанные документы:** `docs/ADR/0001-frb-uniffi-dual-bridge.md`,
  `0002-in-app-socks5-singbox-sidecar.md`, `0003-single-source-sql-migrations.md`,
  `0004-no-python-rust-xtask.md`, `docs/TOOLCHAIN.md`, `docs/SPRINT_0_1_REPORT.md`.

## 1. Обзор монорепозитория

```mermaid
flowchart TB
  subgraph Clients["Клиенты"]
    FL["app/ — Flutter 3.50.3 (Android + Windows)<br/>Riverpod · go_router · media_kit · Drift"]
    NA["app_android_native/ — Kotlin / Compose / Media3<br/>(Спринт 7, UniFFI)"]
  end

  subgraph Bridges["FFI-фасады"]
    FRB["core_api (libcore_api)<br/>flutter_rust_bridge 2.13.0"]
    UNI["uniffi_bridge (libomnimusic_uniffi)<br/>UniFFI 0.33 → dev.thodstein.omnimusic.core"]
  end

  subgraph Core["rust_core/ workspace"]
    CM["core_models<br/>контракты данных"]
    PT["plugin_traits<br/>MusicSource · LyricsProvider · RadioProvider · VpnProvider"]
    NET["network<br/>reqwest + rustls, SplitRouter, CircuitBreaker, endpoints"]
    SRC["sources<br/>local_fs (+CUE, lofty) · ytm InnerTube"]
    RES["resolver<br/>CascadeResolver, Smart Replace, dedupe"]
    VPN["vpn_engine<br/>sing-box sidecar, loopback-only config, nodes"]
  end

  subgraph Data["Данные и конфиги"]
    DB[("SQLite WAL + FTS5<br/>shared/db_migrations/0001_initial.sql")]
    CFG["config/endpoints_override.json"]
    RADIO["assets/radio_stations_fallback.json"]
    SB["third_party/sing-box/v1.14.11/<br/>windows-x64/sing-box.exe<br/>android-arm64/sing-box"]
  end

  subgraph Tooling["Инструменты"]
    XT["tools/xtask (Rust CLI, cargo xtask)"]
    GH[".github/workflows/{ci,release}.yml"]
    PW["tools/android/*.ps1<br/>(локальный adb)"]
  end

  FL -->|"FRB generated<br/>app/lib/src/rust/*"| FRB
  FL -->|"MethodChannel nativeLibraryDir"| FL
  NA -.->|"Kotlin bindings"| UNI
  FRB --> CM
  FRB --> NET
  FRB --> SRC
  FRB --> RES
  FRB --> VPN
  UNI --> CM
  UNI --> NET
  UNI --> SRC
  UNI --> RES
  UNI --> VPN
  RES --> PT
  SRC --> PT
  SRC --> CM
  NET --> CM
  VPN --> NET
  VPN -.->|"spawn run -c (loopback only)"| SB
  FRB -.->|include_str!| CFG
  VPN -.->|include_str!| CFG
  FL --> DB
  FL --> RADIO
  UNI -.-> DB
  XT --> DB
  XT --> CFG
  XT --> RADIO
  XT --> SB
  GH --> XT
```

**Ключевые инварианты:**

- Вся бизнес-логика — в Rust-крейтах; `core_api` и `uniffi_bridge` не содержат собственной логики, а
  только фасады/маппинг типов и единый рантайм-слот (`OnceLock`/`Mutex`) для VPN.
- Dart никогда не обращается к внешним API напрямую: сетевые вызовы идут через `flutter_rust_bridge`.
- `CanonicalTrack` не содержит stream URL; URL/путь живёт только в транзиентном `AudioStreamResult`.
- Секреты VPN — только в `flutter_secure_storage` (Android Keystore / Windows Credential Manager).
- В рантайме, скриптах и CI нет Python; сборка и проверки — `cargo xtask`.

## 2. Поток данных Dart ↔ flutter_rust_bridge ↔ core_api ↔ крейты

### 2.1. Запуск приложения (`app/lib/main.dart`)

```mermaid
sequenceDiagram
  participant Main as main.dart
  participant Crash as CrashGuard (Dart)
  participant FRB as RustLib / core_api
  participant DB as AppDatabase (Drift)
  participant MK as media_kit
  participant UI as ProviderScope + OmniMusicApp

  Main->>Crash: install(crashDir) + runZonedGuarded
  Main->>FRB: RustLib.init()
  Main->>FRB: initCrashGuard(crashDir) → panic hook
  Main->>DB: loadBundledMigrations() (assets/db_migrations/*.sql)
  Main->>DB: AppDatabase.open(dbPath, migrations, backupDir)
  Note over DB: backupBeforeOpen → копия БД+WAL, prune до 5<br/>PRAGMA WAL / foreign_keys=ON / synchronous=NORMAL<br/>миграции по user_version в BEGIN IMMEDIATE
  Main->>MK: MediaKit.ensureInitialized()
  Main->>MK: MediaKitAudioEngine.initialize()
  Main->>UI: runApp(ProviderScope overrides...)
```

`CrashGuard.install` ставит обработчики `FlutterError.onError` и `PlatformDispatcher.instance.onError`,
`runZonedGuarded` ловит ошибки bootstrap/зоны; отчёты пишутся в `<ApplicationSupport>/crashes/crash-<ms>-<source>.log`.
Rust-хук пишет `crash-<ms>-rust.log`. `DiagnosticsPage` читает список через
`core_api::list_crash_logs` и содержимое через `read_crash_log` (защита от path traversal, лимит 64 КиБ).

### 2.2. Граница `CoreBridge` и функции `core_api`

`app/lib/core/core_bridge.dart` определяет абстрактный `CoreBridge` (подменяется фейком в тестах) и
`NativeCoreBridge`, который вызывает сгенерированные функции из `app/lib/src/rust/api.dart`.

| Функция `core_api` (`rust_core/crates/core_api/src/api.rs`)        | Делегирует в                         | Назначение                                                                  |
| ------------------------------------------------------------------ | ------------------------------------ | --------------------------------------------------------------------------- |
| `core_version()` (sync)                                            | `CARGO_PKG_VERSION`                  | Версия ядра в диагностике                                                   |
| `init_crash_guard(log_dir)` / `list_crash_logs` / `read_crash_log` | `std::panic::set_hook` + ФС          | Rust panic hook и чтение crash-логов                                        |
| `classify_route(host_or_url, mode)` (sync)                         | `network::SplitRouter::decide`       | Классификация `RfDirect` / `EuProxy` / `DirectGlobal` и решение `via_proxy` |
| `scan_local_library(root)`                                         | `sources::scan_directory`            | Скан аудио/CUE → `LocalScanReport` (`CanonicalTrack` + `ScanIssue`)         |
| `ytm_search(query, limit, mode, socks_port)`                       | `sources::YtmSource::search_tracks`  | Анонимный поиск YTM через `NetworkClient`                                   |
| `ytm_resolve(video_id, mode, socks_port, max_bitrate_kbps)`        | `sources::YtmSource::resolve_video`  | Резолв прямого аудиопотока (`AudioStreamResult`)                            |
| `vpn_resolve_binary()` (sync)                                      | `vpn_engine::resolve_singbox_binary` | Поиск закреплённого `sing-box`                                              |
| `vpn_initialize(binary_path)`                                      | `vpn_engine::VpnEngine::new`         | Создание/замена движка в глобальном слоте                                   |
| `vpn_start(mode, port, node_payload)`                              | `VpnEngine::start`                   | Генерация конфига, запуск sidecar, ожидание готовности                      |
| `vpn_stop()`                                                       | `VpnEngine::stop`                    | Остановка процесса, удаление временного конфига с секретами                 |
| `vpn_status()` (sync) / `vpn_nodes()` (sync)                       | `VpnEngine::status/nodes`            | Статус и список узлов (без секретов)                                        |
| `vpn_set_nodes(payload)`                                           | `VpnEngine::set_nodes`               | Парсинг share-ссылок / sing-box JSON                                        |
| `vpn_refresh_nodes(url)` / `vpn_fetch_subscription(url)`           | `VpnEngine::refresh_nodes` / reqwest | Обновление подписки (payload до 2 МБ)                                       |
| `vpn_select_fastest_node()`                                        | `VpnEngine::select_fastest_node`     | TCP-probe узлов и выбор быстрейшего                                         |
| `vpn_validate_config(json_config)` (sync)                          | `validate_loopback_only_config`      | Проверка, что конфиг только loopback mixed/socks/http                       |

**Типы:** `core_models` — единственный источник истины. Для FRB типы зеркалируются атрибутами
`#[flutter_rust_bridge::frb(mirror(...))]` (`_CanonicalTrack`, `_AudioStreamResult`, `_VpnStatus`,
`_RouteDecision`, …) и перегенерируются через `flutter_rust_bridge_codegen generate` из `app/` по
`app/flutter_rust_bridge.yaml` (см. `cargo xtask codegen`). Сгенерированные файлы:
`app/lib/src/rust/api.dart`, `frb_generated*.dart`, `rust_core/crates/core_api/src/frb_generated.rs`.
Rust-библиотека `libcore_api` собирается `cargokit` (`app/rust_builder/`) на Android/Windows.

**Потоки в UI:**

- `LocalLibraryController.scanFolder(root)` → `CoreBridge.scanLocalLibrary` → `AppDatabase.upsertTracks`
  (дедупликация по `local_path + title + cue_track_number`, `source_hints` пишутся в `track_sources`
  после проверки, что это не URL) → `recentTracks()` / `searchTracks()`.
- `SearchPage` → `CoreBridge.ytmSearch(query, limit, mode, socksPort)`; `mode = auto` и активный порт,
  если VPN запущен, иначе `directOnly`; результаты воспроизводятся через `PlayerController` →
  `ytmResolve` → `AudioStreamResult` → `MediaKitAudioEngine.play`.
- `PlayerController._resolve`: локальный трек → `file://` URI + cue `startPosition`/`endPosition`;
  YTM → `ytmResolve`; радио → прямой `streamUrl` из fallback-каталога.

### 2.3. Сетевой слой (`network`)

- `EndpointsConfig::from_json` валидирует `config/endpoints_override.json`: `schema_version == 1`,
  `meta.{deezer,itunes,musicbrainz,ytm,lrclib,radio_browser,sponsorblock}`, https-`base_url`/`mirrors`,
  `route`, `vpn.listen_host == "127.0.0.1"`, порт `1024..=65535`, непересекающиеся `rf_direct_suffixes` /
  `eu_proxy_suffixes` с обязательными суффиксами.
- `NetworkClient` держит два `reqwest::Client` (напрямую и через SOCKS5 `socks5h://127.0.0.1:<port>`,
  фича `socks` + `rustls-tls`) и выбирает клиент по `SplitRouter::decide(host, mode)`.
- `SplitRouter`: точное совпадение суффикса или поддомен через `.`; RF-суффиксы приоритетнее EU;
  неизвестные хосты — `DirectGlobal` (напрямую). `VpnOnly` → всегда proxy; `DirectOnly` → всегда напрямую.
- `CircuitBreaker`: порог последовательных ошибок на хост (5xx/429/сетевые) и время открытия; `get_json_mirrors`
  перебирает кандидатов по порядку.
- `YtmSource` использует `NetworkClient::client_for_url` для POST InnerTube (`/youtubei/v1/search`,
  `/youtubei/v1/player`); при problem с прокси возвращается `SourceError::ProxyUnavailable`.

## 3. UniFFI-фасад и нативный Android-клиент

- Крейт `rust_core/crates/uniffi_bridge`: `[lib] name = "omnimusic_uniffi"`, `crate-type = ["cdylib",
"staticlib", "rlib"]`, UniFFI 0.33, `uniffi::setup_scaffolding!()`; конфиг `tools/uniffi.toml`
  (`[defaults.bindings.kotlin] package_name = "dev.thodstein.omnimusic.core"`, `cdylib_name =
"omnimusic_uniffi"`).
- `NativeCore` (единый объект) повторяет поверхность `core_api`: `core_version`, `scan_local_library`,
  `search_ytm`, `resolve_ytm`, `classify_route`, `vpn_validate_config`, `vpn_initialize`, `vpn_start`,
  `vpn_stop`, `vpn_status`, `vpn_set_nodes`, `vpn_refresh_nodes`, `vpn_select_fastest_node`.
  Возвращает UniFFI-типы `NativeTrack`, `NativeScanReport`,
  `NativeStreamResult`, `NativeRouteDecision`, `NativeVpnStatus`, `NativeVpnNode`.
- `cargo xtask codegen` (без `--skip-uniffi`) собирает `uniffi_bridge`, находит `omnimusic_uniffi.dll`
  (Windows) / `libomnimusic_uniffi.so` (Linux) / `.dylib` в `rust_core/target/debug`, запускает
  `cargo run -p uniffi_bridge --bin uniffi-bindgen -- generate <lib> --language kotlin --out-dir
app_android_native/app/src/main/java --no-format --config tools/uniffi.toml`.
- Кодогенерация уже выполнена: `app_android_native/app/src/main/java/dev/thodstein/omnimusic/core/omnimusic_uniffi.kt`.
  В `app_android_native/` другим агентом ведётся каркас нативного клиента (Gradle-проект,
  `MainActivity.kt`, `PlaybackService.kt`, `LibraryStore.kt`, `CoverArtProvider.kt`, `RadioCatalog.kt`,
  `OmniCore.kt`, `AndroidManifest.xml`, `automotive_app_desc.xml`, синхронизированные ассеты); это
  заготовка Спринта 7, не входящая в проверяемый объём Спринта 0–1 Flutter-клиента.
- Оба фасада (FRB и UniFFI) обязаны меняться синхронно при изменении `core_models`/контрактов
  (навык `rust-ffi-bridge-architect`, ADR 0001).

## 4. Каталог, резолвер, источники и радио fallback

### 4.1. Канонические модели (`core_models`)

- `CanonicalTrack`: `id`, `title`, `artists`, `album`, `year`, `track_number`, `duration_ms`, `isrc`,
  `is_explicit`, `has_clean_version`, `cover_url`, `local_cover_path`, `local_path`, `cache_status`
  (`none`/`metadata`/`cached`/`downloaded`), `bitrate_kbps`, `container`, `codec`, `added_at_ms`,
  `source_hints`, `cue: Option<CueSlice>`. Stream URL отсутствует.
- `AudioStreamResult` (транзиентный): `url_or_path`, `codec`, `container`, `bitrate_kbps`,
  `sample_rate_hz`, `bit_depth`, `replay_gain_db`, `source_id`, `is_lossless`,
  `sponsorblock_skip_ranges`, `headers`, `expires_at_ms`.
- `CueSlice`: `cue_path`, `track_number`, `index00_ms`, `index01_ms`, `end_ms`, `file_name`.
- Дополнительные контракты будущих спринтов уже определены: `QualityProfile`, `SearchFilter`, `WaveMood`,
  `VocalMode`, `WaveConfig`, `TasteProfile`, `PlaybackHistoryEvent`, `LyricsLine`, `LyricsPayload`,
  `RegionRoute`, `RadioStation`, `IcyMetadataEvent`, `StreamRecordingConfig`, `TimeRange`.

### 4.2. Локальный сканер (`sources::local_fs`, `sources::cue`)

- Рекурсивный обход (`walkdir`), расширения FLAC/WAV/MP3/M4A/AAC/OGG/OPUS/ALAC/AIFF.
- Метаданные — `lofty` (`Probe`), при отсутствии тегов — имя файла; ошибки отдельных файлов попадают в
  `LocalScanReport.issues`, не прерывая скан.
- `.cue` парсится (`parse_cue`): `PERFORMER`/`TITLE`/`FILE`/`TRACK`, `INDEX 00/01`, вычисление `end_ms`
  для каждого трека по следующему `INDEX 01`; треки образа получают `CueSlice`, `local_path` указывает
  на аудиофайл, `cue_path`/`cue_file_name` — на `.cue`. Воспроизведение использует `startPosition =
index01_ms`, `endPosition = end_ms` (см. `PlayerController._resolve`).

### 4.3. YTM InnerTube (`sources::ytm`)

- Поиск: `POST https://music.youtube.com/youtubei/v1/search?prettyPrint=false` с `WEB_REMIX` context и
  browser-like UA; парсер поддерживает `musicResponsiveListItemRenderer` и `videoRenderer`, извлекает
  `videoId`, заголовок, артистов, альбом, длительность, обложку; `source_hints["youtube"] = videoId`.
- Резолв: `POST /youtubei/v1/player` с перебором клиентов `ANDROID_VR` → `IOS` → `WEB_REMIX` →
  `TVHTML5_SIMPLY_EMBEDDED_PLAYER`. Выбирается лучший Opus/AAC аудиоформат с учётом
  `QualityProfile.max_bitrate_kbps`; возвращаются URL + `headers` (UA/Origin/Referer) + `expires_at_ms`.
  Ответ только с `signatureCipher`/`n`-параметром → явная ошибка `SourceError::Parse`/`Unsupported`
  (поддельный поток не возвращается).
- Fixtures (`rust_core/crates/sources/tests/fixtures/`): search, album excerpt (из фикстуры Metrolist),
  player с прямыми потоками, cipher-only. Тесты: парсинг, выбор Opus, bitrate cap, cipher-only ошибка,
  non-OK playability, парсер длительности, пустой запрос без сети.
- Ограничение: `source_id = "youtube"` ключ в `source_hints`; фактические домаенные изменения YTM
  потребуют обновления парсера/клиентов (Спринт 2).

### 4.4. Резолвер (`resolver`) — фундамент, включаемый в Спринте 2

- `CascadeResolver::resolve`: уровень 1 — локальный файл (`resolve_local`), далее — упорядоченный список
  `Arc<dyn MusicSource>` (сейчас можно передать `YtmSource`). Ошибки провайдера не прерывают каскад,
  а накапливаются в `attempts`; `ProxyUnavailable` фиксирует причину; при исчерпании — `CascadeExhausted`.
- `rank_smart_replace`: жёсткие фильтры — паразитные маркеры (`cover` как слово, `tribute`, `karaoke`,
  `instrumental`, `slowed`, `reverb`, `sped up`, `nightcore`) и дельта длительности > 5 с; скоринг —
  ISRC (+100), точное нормализованное название (+80), пересечение токенов, артист (+20/+10), дельта
  ≤ 3 с (+45) / ≤ 5 с (+35), Explicit-политика (+30 / −40), локальный файл (+5).
- `deduplicate_tracks`: ключ `dedup_key()`, слияние `source_hints` и выбор более качественной записи
  (explicit > clean, downloaded/cached > metadata).
- Уровни 2–6 (lossless-релеи, YouTube video-to-audio + SponsorBlock, РФ/underground, OpenSubsonic/slskd/
  Telegram) в коде ещё не реализованы; секции `audio.lossless_relays: []`, `ru_sources.promodj.enabled=false`,
  `optional_bridges.*.enabled=false` в `endpoints_override.json` это отражают.

### 4.5. Радио fallback (Спринт 1)

- `assets/radio_stations_fallback.json` (копия в `app/assets/`): 12 станций — 4 РФ (`DirectRF`), 7 EU/US
  (`ProxyEU`, включая FLAC Radio Paradise), 1 DE; поля `id`, `name`, `stream_url`, `homepage`,
  `favicon_url`, `country_code`, `tags`, `codec`, `bitrate_kbps`, `region_route`, `is_custom`.
- `RadioPage` читает ассет через `radioCatalogProvider`, фильтры `all/russia/world/lossless`, запуск
  воспроизведения через `PlayerController.fromRadio` (поток играет через `media_kit`).
- Валидация формата/маршрутов/наличия RU, EU и FLAC — в `tools/xtask/src/commands/health_smoke.rs`
  (`validate_radio_fallback`), входит в `check-all` (локальная часть).
- `plugin_traits::RadioProvider` и модели `RadioStation`/`IcyMetadataEvent`/`StreamRecordingConfig`
  зарезервированы под `radio_engine` (Спринт 4); Radio Browser DNS SRV пока проверяется только в
  `health-smoke` (hickory-resolver).

### 4.6. Эндпоинты и hot-override

`config/endpoints_override.json` (синхронизируется в `app/assets/endpoints_override.json` через
`cargo xtask codegen`; проверяется `validate_endpoints` и `audit_structure`):

- `meta`: база + зеркала + маршрут + таймаут для Deezer, iTunes, MusicBrainz, YTM, LRCLIB, Radio Browser
  (SRV + fallback-зеркала), SponsorBlock; все `eu_proxy`;
- `audio`: пустой `lossless_relays`, `yt_video_fallback`, РФ-секция, `optional_bridges` (выключены);
- `vpn`: `listen_host=127.0.0.1`, `default_port=10808`, `split_routing`: `rf_direct_suffixes`
  (`.ru`/`.xn--p1ai`, yandex, vk, mail.ru, sber, ozon, wildberries, kinopoisk, ivi, rutube, hostingradio,
  promodj и др.) и `eu_proxy_suffixes` (youtube/googlevideo/ytimg/ggpht, soundcloud/sndcdn, bandcamp,
  lrclib, github/githubusercontent, deezer/dzcdn, itunes/mzstatic, musicbrainz/coverartarchive,
  radio-browser, sponsor.ajay.app, somafm, radioparadise и др.).
- В `core_api`, `vpn_engine`, `uniffi_bridge` конфиг встроен через `include_str!` (офлайн-дефолт).
  Сетевое горячее обновление файла (updater/кнопка «Обновить») — Спринт 7.

## 5. VPN sidecar и Split-Routing

См. ADR 0002. Компоненты: `rust_core/crates/vpn_engine/` (`lib.rs`, `config.rs`, `nodes.rs`),
`network::SplitRouter`, `core_api::{vpn_*}`, `app/lib/features/vpn/{vpn_controller.dart,vpn_page.dart}`,
`app/lib/widgets/vpn_header_toggle.dart`, `app/lib/core/vpn_secret_store.dart`.

### 5.1. Sidecar и закреплённые бинарники

- `third_party/sing-box/manifest.json`: версия `1.14.11`, revision, SHA-256 архивов и бинарников:
  `windows-x64/sing-box.exe` (73 859 584 байт) и `android-arm64/sing-box` (74 286 872 байт), лицензия
  GPL-3.0-or-later. Go не компилируется ни в Cargo, ни в CI.
- Android: `cargo xtask codegen` копирует `android-arm64/sing-box` →
  `app/android/app/src/main/jniLibs/arm64-v8a/libsingbox.so` (имя `.so` нужно упаковщику APK; файл —
  исполняемый ELF sidecar, не линкуется). `app/android/app/build.gradle.kts` включает
  `packaging.jniLibs.useLegacyPackaging = true`, `android:extractNativeLibs="true"`; `MainActivity`
  отдаёт `applicationInfo.nativeLibraryDir` через MethodChannel `dev.thodstein.omnimusic/native`;
  `VpnController` передаёт `<nativeLibraryDir>/libsingbox.so` в `vpnInitialize`.
- Windows: `cargo xtask build-release` копирует `windows-x64/sing-box.exe` в каталог рядом с
  `omnimusic.exe` перед упаковкой ZIP. `vpn_resolve_binary` ищет бинарник в порядке:
  `OMNIMUSIC_SINGBOX_BIN` → каталог текущего exe (`sing-box.exe`, `sing-box/windows-x64/sing-box.exe`,
  `third_party/sing-box/windows-x64/sing-box.exe`; на не-Windows — `libsingbox.so`, `sing-box`) → dev-fallback
  в репозитории `third_party/sing-box/v1.14.11/...`.
- `VpnHeaderToggle` — быстрый тумблер в шапке (короткое нажатие — toggle, долгое — `/vpn`), статус
  показывает `127.0.0.1:<port>`, пинг и имя узла.

### 5.2. Генерация конфига и валидация

`vpn_engine::config::generate_singbox_config(mode, socks_port, node_outbound, split)`:

- `DirectOnly` → ошибка (движок не запускает sidecar; `VpnEngine::start` останавливает процесс и
  возвращает статус `Stopped` с режимом `DirectOnly`).
- `VpnOnly` требует узел; иначе `InvalidConfig`.
- Inbound всегда один: `{"type":"mixed","tag":"omni-in","listen":"127.0.0.1","listen_port":socks_port}`.
- Outbounds: `direct` и (если узел задан) `proxy` с копией JSON-объекта узла (разрешены типы `vless`,
  `vmess`, `trojan`, `shadowsocks`, `hysteria2`, `wireguard`, `http`, `socks`).
- `Auto`: правила `route.rules` с `domain_suffix` из `rf_direct_suffixes` → `direct`, из
  `eu_proxy_suffixes` → `proxy` (если узел есть); `route.final` = `proxy` при наличии узла, иначе `direct`
  (получается loopback-прокси, который ходит напрямую, без падения). `VpnOnly`: правил нет, final = proxy.
- `validate_loopback_only_config` вызывается и при генерации, и в `core_api::vpn_validate_config`:
  требует `inbounds` непустой, только `mixed`/`socks`/`http` на `127.0.0.1`/`::1` с валидным портом,
  наличие `direct` outbound, запрет `tun`/`redirect`/`tproxy`, проверку ссылок `route.rules/final` на
  существующие outbound-теги и защиту от строк `"type":"tun"`/`"auto_route":true`.

### 5.3. Жизненный цикл процесса

```mermaid
sequenceDiagram
  participant Ctl as VpnController (Dart)
  participant Sec as flutter_secure_storage
  participant Core as core_api / vpn_engine
  participant SB as sing-box sidecar

  Ctl->>Sec: read mode / port / nodes / subscription
  Ctl->>Core: vpn_initialize(<nativeLibraryDir>/libsingbox.so | resolved)
  Ctl->>Core: vpn_set_nodes(savedNodes) (если есть)
  Ctl->>Core: vpn_start(mode, port, nodePayload?)
  Core->>Core: stop_locked() + generate/validate config
  Core->>SB: spawn sing-box run -c <temp>/config.json (CREATE_NO_WINDOW)
  loop до 8 с каждые 100 мс
    Core->>SB: TCP connect 127.0.0.1:port
  end
  SB-->>Core: порт открыт
  Core-->>Ctl: VpnStatus(Running, active_node, latency, node_count)
  Ctl->>Ctl: toggle() → vpnStop() при повторном нажатии
  Core->>SB: kill + wait
  Core->>Core: удалить временный каталог (config.json + stderr.log)
```

- Temp-каталог с `config.json` (содержит секреты узлов) и `sing-box.stderr.log` создаётся на запуск и
  удаляется при `stop`, при ошибке запуска/ready-timeout и при обнаружении завершения процесса в `status()`.
- Готовность: `TcpStream::connect(127.0.0.1:port)` каждые 100 мс, таймаут 8 с; при раннем выходе или
  таймауте возвращается ошибка с хвостом stderr, статус `Error`.
- `refresh_nodes(url)` скачивает подписку (20 с таймаут) и парсит; `vpn_fetch_subscription` ограничивает
  тело 2 МБ; `VpnController.refreshAndSelectFastest` сохраняет payload в secure storage, вызывает
  `vpnSetNodes`, затем `vpnSelectFastestNode` (TCP-connect к каждому узлу, таймаут 2 с, конкурентно) и
  при необходимости перезапускает прокси.
- `parse_nodes`: share-ссылки `vless://`, `vmess://`, `trojan://`, `ss://`, `hysteria2://`/`hy2://`
  (WireGuard share-ссылки явно отклоняются — поддерживается только JSON-форма) и sing-box JSON
  (`outbounds` массив или объект конфига); результат — `VpnNode` с outbound JSON и сводкой
  `VpnNodeSummary` (id, label, protocol, host, port, latency_ms).

### 5.4. Split-Routing и режимы

| Режим        | `classify_route`                                                                                                     | `generate_singbox_config`                                                                    |
| ------------ | -------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| `Auto`       | RF-суффикс → `RfDirect`, `via_proxy=false`; EU-суффикс → `EuProxy`, `via_proxy=true`; иначе `DirectGlobal`, напрямую | `domain_suffix` правила: RF → `direct`, EU → `proxy`; final `proxy` при узле, иначе `direct` |
| `VpnOnly`    | всегда `via_proxy=true`                                                                                              | правил нет, final `proxy`; без узла ошибка                                                   |
| `DirectOnly` | всегда `via_proxy=false`                                                                                             | sidecar не запускается, процесс останавливается                                              |

Известная граница Спринта 1: `reqwest`-запросы Rust-ядра (YTM search/resolve, подписка, health-smoke)
учитывают режим и порт SOCKS; **`media_kit`/libmpv пока не получает настройки SOCKS-прокси при
воспроизведении потоков** — это нужно закрыть в Спринте 2 (см. риски в отчёте).

## 6. База данных, миграции и бэкап

См. ADR 0003. Источник истины — `shared/db_migrations/NNNN_name.sql`; `cargo xtask codegen` копирует
файлы в `app/assets/db_migrations/` и `app_android_native/app/src/main/assets/db_migrations/`
(последний каталог появится вместе с нативным клиентом).

**Таблицы `0001_initial.sql`:** `schema_migrations`, `tracks`, `track_sources`, `playlists`,
`playlist_tracks`, `favorites`, `play_history`, `taste_weights`, `eq_presets`, `radio_stations`,
`settings`, `offline_action_queue`, `tracks_fts` (FTS5 external content: `title`, `artists_text`,
`album`; `tokenize='unicode61 remove_diacritics 2'`).

**Ключевые ограничения:**

- `tracks.local_path` не может начинаться с `http`; `duration_ms >= 0`; `cache_status` ∈
  {none, metadata, cached, downloaded}; `is_explicit`/`has_clean_version` ∈ {0,1}; CUE-поля
  (`cue_path`, `cue_track_number`, `cue_index00_ms`, `cue_index01_ms`, `cue_end_ms`, `cue_file_name`).
- `track_sources.remote_id CHECK (instr(remote_id, '://') = 0)` — запрет URL; PK
  `(track_id, source_id, remote_id)`; FK `ON DELETE CASCADE`.
- `radio_stations.stream_url` — единственное исключение (CHECK `http://`/`https://`), `region_route`
  ∈ {DirectRF, ProxyEU, Auto}.
- FTS5-триггеры `tracks_ai` (insert), `tracks_ad` (delete), `tracks_au` (delete+insert) держат индекс
  `tracks_fts` в актуальном состоянии.
- `offline_action_queue` (статусы pending/running/done/failed), `settings(key, value_json)`,
  `eq_presets`, `taste_weights` заложены под будущие спринты; UI-использование пока минимально.

**Миграции в приложении (`app/lib/core/database/app_database.dart`):**

1. `loadBundledMigrations()` читает `assets/db_migrations/*.sql` через `AssetManifest` и валидирует имена
   `^(\d{4})_[a-z0-9_]+\.sql$` и непрерывность версий (ошибка при пропуске).
2. `backupBeforeOpen` при существующей непустой БД копирует файл и `-wal` в
   `<support>/backups/omnimusic-pre-migration-<utc>.sqlite` (+`-wal`), оставляет 5 последних копий
   (ошибки очистки не блокируют запуск).
3. `NativeDatabase` `setup`: `PRAGMA journal_mode = WAL`, `foreign_keys = ON`, `synchronous = NORMAL`;
   читает `PRAGMA user_version`; для каждой миграции с `version > fromVersion` выполняет SQL и
   `PRAGMA user_version = N` + запись в `schema_migrations` в `BEGIN IMMEDIATE`/`COMMIT` (rollback при
   ошибке).
4. `upsertTracks` дедуплицирует локальные треки по `local_path + title + COALESCE(cue_track_number,-1)`,
   пишет `tracks` и `track_sources` (проверяя, что hint не URL); `searchTracks` использует FTS5/фильтры.

**`cargo xtask db-migration-test`:** проверяет имена/непрерывность версий, запрещает destructive SQL
(`DROP TABLE`, `TRUNCATE`, `DELETE FROM` без `WHERE`, `ALTER TABLE ... DROP COLUMN`), применяет миграции
на чистой БД и на каждом снапшоте `test_snapshots/*.sql` (`v0_empty.sql`), проверяет бэкап-копию,
`integrity_check`, `foreign_key_check`, WAL, `user_version`, наличие всех 13 таблиц (12 обычных + виртуальная `tracks_fts`), отсутствие
`stream_url` в `tracks`, работу FTS-триггеров на insert/update/delete, отказ INSERT URL в
`track_sources.remote_id` и допустимость `radio_stations.stream_url`. Входит в `check-all`.

## 7. UI и аудиопауза

- **Роутинг** (`app/lib/app.dart`, `go_router`): `/` (`AppShell`), `/player`, `/vpn`, `/diagnostics`.
- **Оболочка** (`features/shell/app_shell.dart`): вкладки «Волна», «Поиск», «Медиатека», «Радио»
  (`IndexedStack`); при ширине ≥ 1000 px — `NavigationRail`, иначе `NavigationBar`; в `AppBar` —
  `VpnHeaderToggle` и меню (`/vpn`, `/diagnostics`); внизу — `MiniPlayer`.
- **Тема** (`core/theme.dart`): Material 3, AMOLED `#000000` / панель `#0B0F17`, акценты `#7C5CFF` /
  `#28D7C0`; `surfaceTintColor: transparent`.
- **Экраны Спринта 1:** `HomeWavePage` (карточка «Волны», быстрый скан папки и последние локальные треки;
  генератор волны — Спринт 3), `SearchPage` (YTM поиск/резолв), `LibraryPage` (выбор папки, скан, список
  треков, поиск по БД), `RadioPage` (fallback-каталог, фильтры, воспроизведение), `PlayerPage` (обложка,
  транспорт, очередь), `VpnPage` (статус, режим, порт, узлы, подписка, refresh/fastest), `DiagnosticsPage`
  (версия ядра, статус VPN, список crash-логов и просмотр содержимого).
- **Плеер** (`app/lib/audio/audio_engine.dart`): `media_kit` (`MediaKit.ensureInitialized()`,
  `Player` с `NativePlayer`), `AudioSnapshot` (playing/buffering/completed/position/duration/error +
  определённые формат и sample rate из `PlayerStream`), `audio_service` (`OmniMusicAudioHandler` +
  `AudioService.init` на Android), `smtc_windows` на Windows, `audio_session` для аудиофокуса;
  `PlayerController` управляет очередью и резолвом (`local`/`youtube`/`radio`), `setSkipCallbacks` для
  кнопок гарнитуры/SMTC. DSP/ReplayGain/EQ/crossfade/Audio Ducking/Smart Pause, Android Auto
  Browse Tree/поиск/кастомные кнопки, Sleep fade-out и Shake-to-extend реализованы в Спринтах 2/5
  (см. §11–12); media_kit получает `http-proxy` активного VPN sidecar.
- **Секреты:** `VpnSecretStore` абстрагирует `flutter_secure_storage` (ключи `omnimusic.vpn.*`); локальный
  патч `app/packages/flutter_secure_storage_windows` (4.2.2) заменяет ATL-макросы на Win32-конверсии,
  формат хранения не меняется.

## 8. CrashGuard

- Dart: `CrashGuard.install(dir)` — `FlutterError.onError` (chaining к предыдущему), `PlatformDispatcher.
instance.onError`; `runZonedGuarded` в `main.dart` ловит ошибки bootstrap и зоны; файлы
  `crash-<ms>-<source>.log` с `when_utc`, `source`, `context`, `error`, `stack`.
- Rust: `core_api::init_crash_guard(log_dir)` — глобальный `std::panic::set_hook` (chaining), пишет
  `crash-<ms>-rust.log` с `when_unix_ms`, потоком, локацией, сообщением и backtrace в рамках
  `catch_unwind`, чтобы хук не падал.
- Диагностика: `list_crash_logs` сортирует новые сверху; `read_crash_log` отклоняет `/`, `\`, `..` и
  читает не более 64 КиБ; UI показывает список и содержимое. Санитизация/экспорт отчёта — Спринт 5.

## 9. CI/CD и релизные артефакты

- **`ci.yml`:** `push` (main), `pull_request`, `workflow_dispatch`; `permissions: contents: read`; job
  `check-all` (ubuntu-latest): Linux-зависимости, Rust stable (rustfmt/clippy), Flutter 3.50.3,
  `flutter pub get`, `cargo xtask check-all`, `cargo xtask gms-audit`.
- **`release.yml`:** `push` тегов `v*` и `workflow_dispatch` (`version`, `publish`); `verify` (гейт) →
  `android` (Java 21, Android SDK 36 + NDK 28.2.13676358, cargo-ndk 4.1.2, FRB codegen 2.13.0, guard
  секретов, keystore → `app/android/app/release-keystore.jks`, `app/android/key.properties`,
  `build-release --skip-windows`, `apksigner verify --print-certs`, `apk-size-check --skip-windows`,
  upload) + `windows` (Rust + Flutter, `build-release --skip-android`, `apk-size-check --skip-android`,
  upload) → `release` (скачать оба артефакта, `build-release --pack-only` с base-url/repo, `apk-size-check`,
  `gh release create/upload`). Все шаги без Python.
- **Артефакты `build-release`:** `dist/omnimusic-<ver>-android-arm64-v8a.apk`,
  `dist/omnimusic-<ver>-windows-x64.zip`, `dist/latest.json`, `dist/SHA256SUMS`.
  `latest.json` (schema_version 1) содержит `version`, `tag`, `repo`, `published_at`, `changelog`,
  `assets: { android_arm64: {file,url,sha256,size,abi,min_android_api}, windows_x64: {..., contains_exe}
}` — хэши считаются по финальным файлам.
- `apk-size-check`: лимит 220 MiB на APK и ZIP; APK обязан содержать только ABI `arm64-v8a`, манифест и
  dex, а также `lib/arm64-v8a/{libcore_api.so,libsingbox.so,libflutter.so}`; ZIP обязан содержать
  `omnimusic.exe` и `sing-box.exe`.

## 10. Границы реализации (честно)

| Область                 | Есть в Спринте 0–1                                                                                                                      | Нет (Спринты 2–7)                                                                                                                                                                        |
| ----------------------- | --------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Ядро                    | `core_models`, `plugin_traits`, `network`, `vpn_engine`, `sources` (local/CUE/YTM), `resolver` (примитивы), `core_api`, `uniffi_bridge` | Крейты `meta_aggregator`, `downloader`, `lyrics`, `radio_engine`, `wave_engine`, `sync_engine`, `updater`, `chords_provider`, `sync_server/`; полный каскад и подключение резолвера к UI |
| Музыка                  | локальные файлы/CUE, YTM поиск/резолв, радио fallback                                                                                   | 6-уровневый каталог, Smart Replace в UI, lossless-релеи, video-fallback + SponsorBlock, РФ/underground, bridges, очередь, плейлисты, загрузки, кэш, офлайн-очередь                       |
| Аудио                   | `media_kit` play/pause/seek/volume/queue, Android `audio_service`, Windows SMTC, `audio_session`                                        | ReplayGain/LUFS, EQ, AutoEQ, DRC, Skip Silence, Vocal Remover, crossfade/automix, USB DAC bit-perfect, micro-fade, balance/mono, фоновый сервис записи радио                             |
| VPN                     | sidecar lifecycle, loopback-only config, split-routing, node parse/subscription/probe, secure storage, UI                               | Проксирование `media_kit`/libmpv, QR-перенос конфига, биометрия, реальная проверка на устройствах; на Android требуется device-smoke                                                     |
| Радио                   | fallback JSON (12 станций), UI-фильтры, воспроизведение, `RadioProvider` трейт                                                          | Radio Browser API в рантайме, DNS SRV в рантайме, ICY-метаданные, запись эфира, реконнект/буфер, Sleep Timer, распознавание                                                              |
| «Волна», тексты, импорт | контракты в `core_models`                                                                                                               | Taste Engine, рекомендации, BPM/Camelot, LRCLIB/NetEase/YTM, перевод, импорт плейлистов/deep-links, статистика                                                                           |
| Android Auto / UX       | декларация Android Auto и сервис `audio_service` в манифесте                                                                            | Browse Tree, голосовой поиск, кастомные кнопки, ContentProvider обложек, Car Mode, AVRCP 1.6, виджеты, Windows Mini-HUD                                                                  |
| Синхронизация           | таблицы схемы под будущее                                                                                                               | E2EE-аккаунт, `sync_server`, GitHub/WebDAV, LAN Connect/Handoff/Jam, mDNS/mTLS, backup-архив                                                                                             |
| Нативный клиент         | UniFFI-крейт, сгенерированный Kotlin, каркас `app_android_native/` (Gradle, базовые Kotlin-файлы, манифест, ассеты)                     | Полный Compose/Media3-клиент, его тесты и приёмка, Android Auto MediaLibraryService, общая БД (Спринт 7)                                                                                 |
| Апдейтер                | `latest.json`/`SHA256SUMS` генерируются в релизе                                                                                        | Проверка версий, загрузка, SHA-256-валидация, установка APK/Windows, hot-reload `endpoints_override.json`                                                                                |

## 11. Спринты 2–7 — фактическая архитектура (обновлено 2026-12-29)

- **Rust-ядро (17 крейтов):** к 8 крейтам Спринтов 0–1 добавлены `meta_aggregator`, `dsp`,
  `downloader`, `lyrics`, `wave_engine`, `radio_engine`, `chords_provider`, `sync_engine`, `updater`.
  Бизнес-логика остаётся в Rust; `core_api` (FRB) и `uniffi_bridge` (UniFFI) — тонкие фасады над
  одними и теми же крейтами и `core_models`.
- **Синхронизация:** `sync_server/` — отдельный Rust-крейт (axum + SQLite WAL) с zero-knowledge
  моделью: хранит только username, client-derived auth hash, bearer-токены и один зашифрованный
  snapshot. Клиент (`sync_engine`) выполняет Argon2id + AES-256-GCM шифрование, поддерживает
  `sync_server`, WebDAV, GitHub и LAN (state/ping/Jam).
- **БД:** `shared/db_migrations/0002_sprints_2_7.sql` (append-only) добавляет таблицы для
  lyrics/wave/radar/downloads/radio/sync/chords/alarms/DSP/import/search; оба клиента используют
  единый SQL. Flutter применяет миграции через Drift raw executor, нативный Android —
  `OmniDatabase.kt` (SQLiteOpenHelper + WAL + foreign_keys + бэкап перед апгрейдом).
- **Flutter:** новые контроллеры/экраны (`features/{dsp,downloads,wave,tools,sync,settings}`,
  расширенный `radio/radio_tools_*`) и маршруты `/wave`, `/dsp`, `/downloads`, `/tools`,
  `/radio-tools`, `/sync`, `/settings`. DSP применяется к `media_kit` через `NativePlayer.setProperty`;
  `SecretStore` инкапсулирует `flutter_secure_storage` (в тестах — `FakeSecretStore`).
- **Нативный Android:** `MediaLibraryService` (4 корня Browse Tree с пагинацией, кастомные команды,
  `CoverArtProvider`), Compose-вкладки Волна/Поиск/Радио/Инструменты, `OmniDatabase.kt` на
  shared-миграциях, `SecureSecretStore.kt` (Android Keystore AES-256-GCM) для VPN-узлов/подписки,
  перегенерированные UniFFI-биндинги и `libomnimusic_uniffi.so` для `arm64-v8a`.
- **Апдейтер:** `updater` проверяет `latest.json`/GitHub Releases, сверяет SHA-256, готовит
  Windows atomic-replace скрипт и обновляет `endpoints_override.json` с hot-reload в `core_api`.

## 12. Доработки 2026-12-29 (закрытие остатка Спринтов 2–7)

- **Rust:** `dsp` — FFT/спектр (`fft_magnitudes`, `spectrum_bands`); `wave_engine` — офлайн-анализ
  BPM/тональности/энергии; `downloader` — декодирование WAV/ffmpeg, чтение/запись тегов существующих
  файлов (`lofty`), поиск `ffmpeg`; `radio_engine` — парсеры `fpcalc`/AcoustID; `sync_engine` —
  UDP discovery responder; `core_api`/`uniffi_bridge` — обёртки анализа, FFT, тегов, QR, LAN
  discovery, AcoustID, синхронизации, OpenSubsonic, импорта, ringtone/audit/updater.
- **БД:** `shared/db_migrations/0003_sprint_extensions.sql` (`clips` + индексы), runtime-цикл для
  `track_features`, `track_chapters`, `eq_presets`, `auto_eq_cache`, `track_search_cache`,
  `now_playing_log`, `sync_peers`, `radio_recordings`, `alarms`, `import_jobs`.
- **Flutter:** `core/app_settings.dart` (Eco/Travel/Ducking/Smart Pause/Sleep fade/Visualizer/
  Pocket Lock/Car Mode/Volume keys), `core/platform_services.dart` (MethodChannel/EventChannel
  абстракция), `core/app_intents.dart` (deep links + CLI), `features/player/{lyrics_panel,
audio_visualizer,hud_page,car_mode_page}.dart`, `features/clips/*`, `features/tools/qr_page.dart`;
  Android Auto browse tree + кастомные действия в `audio_engine.dart`/`player_controller.dart`;
  Android-натив `MainActivity.kt` + `AlarmReceiver.kt` + `OmniWidgetProvider.kt` + `ArtworkProvider.kt`
  - `shortcuts.xml`/widget layout/drawables; Windows runner — MethodChannel `dev.thodstein.omnimusic/desktop`
    (`setHud`).
- **Нативный Android:** расширенный `OmniCore.kt`, `OmniDatabase.kt` (канонические таблицы,
  v1–v3), `PlaybackService.kt` (DSP/Equalizer), `NativeScreens.kt`/`NativeParsers.kt`/`AppDiagnostics.kt`;
  JVM-тесты парсеров и миграций.
- **Синхронизация:** `sync_server` — token-bucket rate limiting (per-IP/per-username, 429 +
  `Retry-After`, только неуспешные попытки по username), security-заголовки, 22 теста,
  `docs/SYNC_SERVER_DEPLOY.md`.
- **Ограничения:** LAN без TLS/mTLS (только TCP/UDP discovery, состояние без секретов); внешние
  `ffmpeg`/`fpcalc`/AcoustID key опциональны; ручная приёмка Android/DHU/AVRCP и бенчмарки на
  устройстве — внешние шаги.

## 0.2.0 — трекеры, подкасты, экспорт, темы

- **`trackers` (новый крейт):** `LastFmClient` (MD5 `api_sig`, `auth.getMobileSession`,
  `updateNowPlaying`, `scrobble`, `love`, `track.getSimilar`), `ListenBrainzClient`
  (`validate-token`, `playing_now`, `single`, `import` batch); сеть через `NetworkClient`.
- **`sources::podcasts`:** iTunes Search API + RSS 2.0/Atom (`quick-xml`), без сохранения
  enclosure URL в БД. **Миграция `0004`:** `podcast_subscriptions` + индекс очереди.
- **Офлайн-очередь:** `offline_action_queue` (`scrobble.lastfm`, `scrobble.listenbrainz`) с
  экспоненциальным backoff; Flutter `TrackerController` и native `NativeScrobbleTracker`.
- **Экспорт:** `sources::export_playlist` — M3U8/JSON/CSV, round-trip с импортом.
- **UI:** темы AMOLED/Dark/Light/System + 5 акцентов, страница подкастов `/podcasts`,
  карточки скробблинга/экспорта в Settings/Tools; native `TrackerSettingsSection`,
  `PodcastsSection`.
- **Маршрутизация:** `lastfm`/`listenbrainz` в `config/endpoints_override.json`, суффиксы
  `last.fm`, `audioscrobbler.com`, `listenbrainz.org` в `eu_proxy_suffixes`.
- **Релиз:** `0.2.0` — публичный репозиторий, CI `check-all` + `native-android` и Release
  workflow по тегу `v0.2.0`.

## 0.3.0 — полировка трекеров, подкастов, плейлистов, Wrapped и тем

- **Трекеры:** `clean_scrobble_metadata` (regex-правила, `strip_featuring`, `first_artist`);
  ListenBrainz batch (`import`) в flush-очереди; экспорт/импорт очереди и настроек; подобные
  треки и «Люблю» в UI; фоновый flush при старте.
- **Подкасты:** OPML импорт/экспорт (`export_opml`/`parse_opml`), скачивание эпизодов
  (`download_episode` через `NetworkClient`), миграция `0005` `podcast_episode_state`
  (`position_ms`, `played`, `downloaded_path`; без audio URL), локальное воспроизведение
  скачанного, отметка «прослушано».
- **Плейлисты:** `export_radio_m3u`, `removeTrackFromPlaylist`/`reorderPlaylistTracks`,
  страница `/playlists` (создание, play, reorder, удаление треков, экспорт, сохранение очереди,
  экспорт избранного/радио), диалог «Добавить в плейлист» в плеере.
- **Wrapped 2.0:** `top_albums`, выбор периода 7/30/365/всё, heatmap и daily counts в UI.
- **Оформление:** палитра из обложки (`ArtworkPaletteController` → `seedOverride`), плотность,
  анимации, фон плеера; native `NativeThemeState`/`ThemeSettingsSection`.
- **Релиз:** `0.3.0` (Flutter `0.3.0+5`, native versionCode 5, Rust workspace `0.3.0`),
  миграция `0005`, CI/Release по тегу `v0.3.0`.

## 0.4.0 — рабочий плеер, публичные ключи, fail-closed VPN

- **Маршрут до плеера:** `classifyRoute` (Rust `SplitRouter`) решает `viaProxy` для конкретного
  URL; Flutter передаёт в libmpv `http-proxy=http://127.0.0.1:<port>` (sing-box `mixed`),
  РФ/локальные URL и файлы идут без прокси; при работающем VPN без порта — fail-closed ошибка.
  Native передаёт `PlaybackRoute` в `PlaybackDataSourceFactory` (OkHttp через loopback HTTP-прокси,
  `DefaultDataSource` для `file://`/`content://`, `ResolvingDataSource` для заголовков потока).
- **Кэш резолвов:** `core_models::stream_cache` (10 мин, 128 записей, ранний сброс по `expires_at_ms`);
  ключ `ytm:<videoId>:<bitrate>:<mode>:<port>` общий для `ytm_resolve` и `CachingYtmSource` в каскаде.
- **InnerTube:** `IOS 20.10.4` первым клиентом (прямые `googlevideo` URL), `key=` в `/player`,
  глобальный visitor-кэш на процесс, один ретрай с новым visitor при `LOGIN_REQUIRED`.
- **VPN fail-closed:** без узла `auto` генерирует outbound `block` для EU/unknown, РФ и
  `ip_is_private` — `direct`; `VpnOnly` требует узел; `VpnSettings` берётся из hot-reloadable
  `endpoints_override.json`; `SplitRouter` неизвестные не-локальные хосты отправляет через proxy.
- **Публичные ключи:** `config/public_keys.json` (Last.fm, AcoustID, InnerTube web key) →
  `core_models::public_keys` (fallback при пустых значениях в core_api/uniffi) +
  `app/lib/core/public_keys.dart` + `native/PublicKeys.kt`; пользовательские секреты не меняются.
- **Ошибки и самовосстановление:** Flutter `PlayerController` поднимает `snapshot.error` в
  `PlayerState.error`, не начинает сессию/скробблинг при ошибке, делает один авто-повтор с
  перерезолвом, `retryCurrent()` из MiniPlayer; native всегда резолвит удалённые треки заново и не
  сохраняет URL/заголовки в БД/истории/избранном.
- **Playback-smoke:** `cargo xtask playback-smoke` запускает `core_api` example
  `playback_probe`: YTM search→resolve→первые байты, каталог→каскад→первые байты, радио→первые
  байты; опционально через `--socks-port` (проверка sidecar).

## 0.5.0 — плеер без VPN, единый поиск, волна 2.0, редизайн

- **Каскад с превью-резервом:** `sources::PreviewSource` (Deezer `/track|search`, iTunes
  `/lookup|search`, без ключей) идёт после SoundCloud перед Bandcamp и возвращает 30-сек
  `AudioStreamResult` (`source_id = "preview"`, MP3/AAC, `expires_at_ms` из `hdnea exp`);
  каскад: локальный файл → релеи → YTM → video fallback → SoundCloud → preview → Bandcamp.
- **YTM fast-fail:** `INNERTUBE_TIMEOUT=4s`, `EGRESS_COOLDOWN_MS=180s` (AtomicU64, сброс при
  `vpn_start`), глобальный visitor-кэш; `resolve_video` раунд 0 — tokenless-клиенты без
  visitor-страницы, раунд 1 — только при bot-check с новым visitor; `search_tracks` — сначала
  без visitor, повтор с visitor при пустом ответе. SoundCloud получил такой же cooldown.
- **Мета-каталог:** `tokio::time::timeout` на провайдера (Deezer/iTunes 4 с, MusicBrainz 2.2 с,
  YTM 3.5 с); `catalog_search` фильтрует паразитов (`is_parasite_title` расширен) и сортирует
  по совпадению запроса (core_api и uniffi_bridge).
- **Потоки:** `NetworkClient::streaming_client_for_url` (без общего таймаута, только connect)
  - `get_stream_with_headers` для радио-записи, `downloader::stream_to_file` и
    `PodcastClient::download_episode`.
- **Flutter:** `PlayerState.resolvedSourceId`; `WaveController.startWave()/generate()`
  (параллельный онлайн-подбор, сохранение настроек в `app.settings`);
  `widgets/omni_artwork.dart`, `cover_card.dart` (`CoverCard`,`ShelfHeader`),
  `ambient_background.dart`, `now_playing_panel.dart`; новый shell: desktop-сайдбар + топбар +
  панель «Сейчас играет» (≥1380) + док (≥1180) / мобильный `NavigationBar` + мини-плеер;
  новые экраны Home/Player/Radio/Search/Wave/Library; тема M3 Expressive (базовый TextTheme
  `.white` для тёмной темы).
- **Донорские функции:** `features/backup/backup_controller.dart` (JSON-конверт SQLite+WAL+настройки,
  опц. `backupEncrypt`/`backupDecrypt`, `pending-restore/` + `applyPendingRestore` в `main.dart`),
  `lyrics_panel.dart` 2.0 (двуязычный вид, автоскролл, tap-to-seek, фуллскрин, перевод),
  локальный патч `app/packages/smtc_windows` (codegen-версия FRB 2.13.0).
