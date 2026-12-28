# OmniMusic — отчёт по Спринтам 0 и 1

- **Дата отчёта:** 2026-12-28
- **Статус:** Спринт 0 — done; Спринт 1 (P0) — реализован и проверен локально: `cargo xtask check-all`
  — **16/16 PASS**, Android APK (arm64-v8a) и Windows portable ZIP собраны через `cargo xtask build-release`,
  `apk-size-check` — OK, Windows release EXE прошёл launch-smoke, нативный Android-клиент собирается
  (`assembleDebug` + 5 unit-тестов). GitHub Actions и device-smoke на реальном Android-устройстве/эмуляторе
  не запускались (коммит/пуш не выполнялись, устройство не подключено) — см. §6.3–6.4.
- **Связанные документы:** `PROGRESS.md`, `docs/AUDIT_REPORT.md`, `docs/ARCHITECTURE.md`, `docs/TOOLCHAIN.md`,
  `docs/ADR/0001–0004`.

## 1. Резюме

За Спринты 0–1 создан рабочий каркас OmniMusic: монорепозиторий с Rust-ядром (8 крейтов), Flutter-клиент
для Android и Windows, общая SQLite-схема (WAL + FTS5) с бэкапом перед миграциями, локальный сканер
аудио/CUE, клиент YouTube Music InnerTube (с fixture-тестами), встроенный In-App SOCKS5 VPN на
закреплённом sing-box sidecar (loopback-only, Split-Routing РФ/ЕС, секреты в `flutter_secure_storage`),
локальный CrashGuard (Flutter + Rust panic hook), 8 агентских навыков, Rust CLI `tools/xtask` с полным
гейтом качества, CI/CD workflow, MCP-конфиг и нативные PowerShell adb-помощники.

Всё, что относится к Спринтам 2–7 (6-уровневый каталог, DSP, «Моя волна», тексты, полноценное радио,
Android Auto, E2EE-синхронизация, нативный Android-клиент и апдейтер), **не реализовано** и перечислено
в разделе 7; в production-коде нет заглушек, имитирующих готовые функции.

## 2. Спринт 0 — аудит и инфраструктура (done)

| Блок                       | Что сделано                                                                                                                                                                          | Файлы                                                                                             |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------- |
| Аудит требований и доноров | Синтез 4 ТЗ, аудит `reference/BodyBuildHealth` (Vite+Capacitor+Electron, не Flutter) и 8 доноров; таблица «требование → файл/решение»; список разрешённых противоречий ТЗ            | `docs/AUDIT_REPORT.md`                                                                            |
| Навыки агента              | Ровно 8 навыков с YAML frontmatter и содержательными чек-листами (FFI, доноры, DSP, Android Auto, VPN, релизы, миграции, UI-perf); состав проверяется `audit_skills`                 | `.agents/skills/<name>/SKILL.md`                                                                  |
| Rust CLI автоматизации     | `tools/xtask` (7 команд), алиас `cargo xtask`, аудиты `no-python`, `secrets`, `skills`, `url-policy`, `structure`, `gms-free`; юнит-тесты аудитов и команд; ADR 0004                 | `tools/xtask/`, `Cargo.toml`, `.cargo/config.toml`                                                |
| Каркас монорепозитория     | `rust_core/` (Cargo workspace), `app/` (Flutter), `app_android_native/` (каталог под нативный клиент), `shared/db_migrations/`, `config/`, `assets/`, `third_party/sing-box/`        | `Cargo.toml`, `rust_core/Cargo.toml`, `app/pubspec.yaml`, `shared/db_migrations/0001_initial.sql` |
| Единая схема БД            | `0001_initial.sql`: 12 обычных таблиц + виртуальная `tracks_fts` (FTS5), триггеры, CHECK-ограничения, запрет stream URL в треках; снапшот `test_snapshots/v0_empty.sql`, `README.md` | `shared/db_migrations/`                                                                           |
| Конфиги и ассеты           | `config/endpoints_override.json` (meta/audio/vpn + split-routing), `assets/radio_stations_fallback.json` (12 станций: РФ/мир/FLAC)                                                   | `config/`, `assets/`                                                                              |
| sing-box sidecar           | Закреплённые официальные бинарники 1.14.11 + `manifest.json` с SHA-256/размерами + `LICENSE`; Go не компилируется                                                                    | `third_party/sing-box/`                                                                           |
| Документация               | `AGENTS.md` (≤100 строк), `PROGRESS.md`, `docs/ARCHITECTURE.md`, ADR 0001–0004, `docs/TOOLCHAIN.md`, этот отчёт                                                                      | `AGENTS.md`, `PROGRESS.md`, `docs/`                                                               |
| MCP и adb-раннер           | `opencode.json` (permissions + MCP `filesystem`, `github`, `context7`), PowerShell-скрипты `adb-smoke.ps1` / `adb-logcat.ps1`, `tools/README.md`                                     | `opencode.json`, `tools/README.md`, `tools/android/`                                              |
| CI/CD                      | `ci.yml` (check-all + gms-audit на Ubuntu), `release.yml` (verify → android APK + windows ZIP → pack-only + GitHub Release), без Python/Go-сборки                                    | `.github/workflows/ci.yml`, `.github/workflows/release.yml`                                       |

## 3. Спринт 1 (P0) — скелет, звук, In-App VPN (реализовано, на верификации)

### 3.1. Rust-ядро (`rust_core/`)

| Крейт           | Реализация                                                                                                                                                                                                                                                                                                                                                                                                                                                            | Тесты (что покрыто)                                                                                                                                                                                                                      |
| --------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `core_models`   | `CanonicalTrack`, `AudioStreamResult` (транзиентный), `AudioCodec`, `CacheStatus`, `CueSlice`, `TimeRange`, `QualityProfile`, `SearchFilter`, `VpnMode`, `RouteClass`, `RouteDecision`, `VpnState`, `VpnStatus`, `VpnNodeSummary`, `LocalScanReport`, `ScanIssue`, `RadioStation`, `RegionRoute`, `IcyMetadataEvent`, `StreamRecordingConfig`, `WaveConfig`, `TasteProfile`, `PlaybackHistoryEvent`, `LyricsPayload` и др.; нормализация строк/дедуп-ключ; `now_ms()` | roundtrip без stream URL, нормализация, lossless-флаги, истечение потока, десериализация радио                                                                                                                                           |
| `plugin_traits` | `MusicSource`, `MetadataSource`, `LyricsProvider`, `TrackerProvider`, `RadioProvider`, `VpnProvider`, `SourceError`, `RadioError`, `VpnError` (object-safe)                                                                                                                                                                                                                                                                                                           | compile-time проверка object-safety                                                                                                                                                                                                      |
| `network`       | `EndpointsConfig` (парсинг/валидация), `SplitRouter` (RF/EU/DirectGlobal, режимы), `CircuitBreaker`, `NetworkClient` (reqwest + rustls, SOCKS5-клиент, зеркала, JSON)                                                                                                                                                                                                                                                                                                 | валидность репозиторного конфига, маршруты RF/EU/Direct, границы суффиксов, режимы, отказ невалидных конфигов, circuit breaker, требование прокси для EU в Auto                                                                          |
| `vpn_engine`    | `VpnSettings`, генерация sing-box конфига (mixed inbound на 127.0.0.1, direct + proxy), `validate_loopback_only_config`, `VpnEngine` (start/stop/status, readiness 8 с, temp-каталог с очисткой, CREATE_NO_WINDOW), `parse_nodes` (vless/vmess/trojan/ss/hysteria2 + sing-box JSON + wireguard JSON), `refresh_nodes`, TCP-probe и `select_fastest_node`, `resolve_singbox_binary`                                                                                    | Auto/VpnOnly/DirectOnly конфиги, отказ TUN/0.0.0.0, невалидные узлы, поиск бинарника, парсинг share-ссылок и JSON, реальный запуск закреплённого sing-box и TCP через loopback-прокси без TUN, missing binary, fastest node              |
| `sources`       | `local_fs` (walkdir + lofty, формат/битрейт/теги, ошибки per-file), `cue` (парсер CUE: альбом, FILE, TRACK, INDEX 00/01, расчёт концов), `ytm` (WEB_REMIX поиск, 4 player-клиента, выбор Opus/AAC с bitrate cap, headers, expires, явная ошибка cipher-only)                                                                                                                                                                                                          | CUE-парсер (валидный/невалидный), скан CUE-виртуальных треков, отсутствие образа CUE, битые файлы не прерывают скан, YTM fixtures: поиск, альбом, Opus-выбор, cap, cipher-only, non-OK playability, длительности, пустой запрос без сети |
| `resolver`      | `CascadeResolver` (local → ordered sources, накопление attempts, `ProxyUnavailable`), `resolve_local`, `rank_smart_replace` (ISRC/название/артист/длительность ±5 с/explicit/parasite-фильтр), `deduplicate_tracks`                                                                                                                                                                                                                                                   | дедуп и слияние hints, ранжирование Smart Replace, parasite-фильтр (cover/discover/karaoke), локальный резолв без сети, fallback по источникам                                                                                           |
| `core_api`      | FRB-фасад: `core_version`, crash guard (`init_crash_guard`, `list_crash_logs`, `read_crash_log`), `classify_route`, `scan_local_library`, `ytm_search`, `ytm_resolve`, все `vpn_*`; зеркала типов; встроенный `endpoints_override.json` через `include_str!`; сгенерированный `frb_generated.rs`                                                                                                                                                                      | встроенные эндпоинты/классификация, crash-логи и path traversal guard, `vpn_validate_config` отклоняет TUN, безопасный статус до инициализации                                                                                           |
| `uniffi_bridge` | UniFFI 0.33 фасад `NativeCore` + `Native*` типы, `uniffi-bindgen` bin, `tools/uniffi.toml`; сгенерирован Kotlin `dev.thodstein.omnimusic.core`; runtime-мост к `network`/`sources`/`vpn_engine`                                                                                                                                                                                                                                                                       | маппинг версии/маршрутов, отказ неверного режима/каталога, маппинг сканирования                                                                                                                                                          |

### 3.2. Flutter-клиент (`app/`)

- **Каркас:** `main.dart` (CrashGuard → `RustLib.init` → bundled migrations → `AppDatabase.open` с бэкапом →
  `MediaKit.ensureInitialized` → `MediaKitAudioEngine` → `ProviderScope`), `app.dart` (`go_router`:
  `/`, `/player`, `/vpn`, `/diagnostics`), AMOLED-тема Material 3.
- **UI:** `AppShell` — вкладки «Волна», «Поиск», «Медиатека», «Радио» (NavigationBar / NavigationRail при
  ширине ≥ 1000), VPN-тумблер в шапке (`VpnHeaderToggle`, long-press → `/vpn`), меню → `/vpn` и
  `/diagnostics`, `MiniPlayer`.
  - `HomeWavePage`: обзорный экран с кнопкой выбора папки/скана и последними локальными треками (генератор
    «Волны» — Спринт 3).
  - `SearchPage`: поиск YTM через `CoreBridge.ytmSearch` (режим `auto` + активный SOCKS-порт при running
    VPN, иначе `directOnly`), запуск трека через `PlayerController` → `ytmResolve`.
  - `LibraryPage` + `LocalLibraryController`: выбор папки, `scanLocalLibrary`, `upsertTracks`, список,
    поиск по БД.
  - `RadioPage` + `radio_catalog.dart`: чтение `assets/radio_stations_fallback.json`, фильтры
    «Все / РФ / Мир / Lossless», воспроизведение через `PlayerController` (`PlaybackKind.radio`).
  - `PlayerPage` + `PlayerController`: очередь, текущий трек, обложка, транспорт; резолв local/CUE/YTM/radio.
  - `VpnPage` + `VpnController`: режим (`Auto`/`VpnOnly`/`DirectOnly`), порт, вставка узлов/подписки,
    сохранение в secure storage, запуск/остановка, обновление подписки, замер задержек и выбор быстрого узла,
    перезапуск при необходимости.
  - `DiagnosticsPage`: версия ядра, статус VPN, список crash-логов и просмотр содержимого.
- **Аудио:** `MediaKitAudioEngine` (`media_kit`, `NativePlayer`), `AudioSnapshot` с фактическими форматом и
  sample rate из `PlayerStream`; на Android — `audio_service` (`OmniMusicAudioHandler`), `audio_session`;
  на Windows — `smtc_windows`. Поддержаны play/pause/seek/stop/volume, очередь, кнопки next/previous,
  локальные файлы/CUE (start/end позиции), HTTP-заголовки для YTM-потока.
- **БД:** Drift поверх `NativeDatabase` с `shared/db_migrations/0001_initial.sql` из ассетов
  (`app/assets/db_migrations/`), WAL/foreign_keys/synchronous=NORMAL, бэкап
  `omnimusic-pre-migration-*.sqlite` (+`-wal`, хранение 5 копий), применение миграций в транзакциях,
  `upsertTracks` (дедуп по `local_path + title + cue_track_number`), `recentTracks`, `searchTracks` (FTS5),
  `trackSourceHints`, `enqueueOfflineAction`, `countTracks`.
- **Секреты:** `VpnSecretStore`/`FlutterVpnSecretStore` (`flutter_secure_storage`), локальный патч
  `app/packages/flutter_secure_storage_windows` (без ATL).
- **CrashGuard:** `CrashGuard.install` (`FlutterError.onError`, `PlatformDispatcher.onError`),
  `runZonedGuarded`, запись `crash-<ms>-<source>.log`; Rust panic hook через `initCrashGuard`.
- **Платформенная обвязка:** `MainActivity` (MethodChannel `dev.thodstein.omnimusic/native`:
  `nativeLibraryDir`, `isGmsAvailable`, `applicationInfo`), `AndroidManifest.xml` (permissions для
  foreground media playback, `REQUEST_INSTALL_PACKAGES`, декларация Android Auto, сервис/ресивер
  `audio_service`), `app/android/gradle.properties` (`kotlin.incremental=false`),
  `app/rust_builder/` (cargokit для сборки `core_api` из Flutter-сборки), `jniLibs/arm64-v8a/libsingbox.so`
  (staging из `third_party`).

### 3.3. Тесты Flutter

- `app/test/database_test.dart` — `parseMigrations` (сортировка/имена/разрывы), открытие свежей БД в WAL,
  применение миграции, бэкап и повторное открытие, `upsertTracks` (дедуп, запрет URL-hints).
- `app/test/controllers_test.dart` — парсинг и фильтры fallback-каталога радио, CrashGuard (запись
  отчётов, отсутствие исключений), `VpnController` (инициализация из secure storage, toggle прокси,
  refresh + fastest node, сохранение секретов), `PlayerController` (CUE-границы среза и YTM-резолв через
  активный proxy-порт).
- `app/test/widget_test.dart` — 6 виджет-тестов: оболочка и VPN-тумблер; поиск YTM и воспроизведение;
  скан медиатеки и CUE-срез; радио-фильтры и поток станции; VPN-страница (secure store, подписка,
  fastest-узел); диагностика crash-логов (с фейковыми `CoreBridge`, `AudioEngine`, БД в памяти).
- `app/test/support/` — `fakes.dart`, `harness.dart` для изоляции от сети/платформы.

### 3.4. Закреплённый sing-box

- Версия 1.14.11, revision `dd41fd809165ededc39f55d8017713cc7a223b30`, GPL-3.0-or-later.
- `windows-x64/sing-box.exe`: 73 859 584 байт, SHA-256
  `221a7ecb4e3caa723f77976ed4e085d625f54d776d1425492aeef4a90cb814d6`.
- `android-arm64/sing-box`: 74 286 872 байт, SHA-256
  `960cd51101f59ebce8e6007a28b64a34ab1ab414a6c863b72e5b96b3b34701d6`; в APK упаковывается как
  `lib/arm64-v8a/libsingbox.so` (исполняемый ELF, не линкуется).

## 4. Выбор инструментов, крейтов и плагинов и почему

| Решение                                                                  | Почему выбрано                                                                                                                                                | Альтернативы / отказ                                                                                             |
| ------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| Rust 2021 + 8 крейтов                                                    | Единая логика для Flutter и Kotlin-клиента, безопасность/скорость, FFI-мосты из коробки; требование ТЗ                                                        | Kotlin-only/Dart-only — дублирование логики                                                                      |
| `flutter_rust_bridge` 2.13.0 (`core_api`)                                | Основной мост Flutter↔Rust по ТЗ; async, потоковые вызовы, зеркала типов, cargokit-интеграция                                                                 | Только UniFFI для Flutter — менее зрелый DX; JNI вручную — больше клея                                           |
| UniFFI 0.33 (`uniffi_bridge`)                                            | Официальный путь Kotlin-биндингов для резервного Android-клиента; независимый от FRB генератор из того же Rust                                                | JNI вручную — риск ошибок; отдельная бизнес-логика — запрещено                                                   |
| `media_kit` (libmpv)                                                     | Требование ТЗ; единый аудиотракт Android/Windows, полный контроль формата/декодирования, поддержка потоков                                                    | ExoPlayer-only (нет Windows), just_audio — меньше контроля                                                       |
| Drift + `sqlite3` + FTS5                                                 | Типизированный доступ и реактивность; при этом физическая схема — чистый SQL (`shared/db_migrations/`) для совместимости с нативным клиентом; FTS5 для поиска | Room-only/Drift-only — несовместимость двух клиентов                                                             |
| `flutter_riverpod` 3.5 + `go_router` 18.2                                | Требование ТЗ; тестируемость через override провайдеров, декларативные маршруты                                                                               | Provider/Bloc — менее удобно для тестового harness                                                               |
| `audio_service` + `audio_service_win` + `audio_session` + `smtc_windows` | Фоновое воспроизведение и MediaSession на Android без GMS, SMTC на Windows, аудиофокус                                                                        | Собственные платформенные сервисы — дольше и рискованнее                                                         |
| `flutter_secure_storage` 11.2 + локальный патч Windows                   | Требование ТЗ; Android Keystore / Windows Credential Manager; патч убирает зависимость от ATL (`atlstr.h`)                                                    | `shared_preferences`/SQLite — запрещено для секретов; upstream без патча не собирается на VS Build Tools без ATL |
| `lofty` 0.22                                                             | Чтение тегов локальных файлов (FLAC/MP3/M4A/OGG…) без внешних бинарей                                                                                         | Свой парсер — долго и неполно                                                                                    |
| `reqwest` 0.12 (rustls-tls, socks, gzip) + `tokio`                       | Единый HTTP-клиент с SOCKS5 и без OpenSSL-зависимостей; контроль маршрутов через `SplitRouter`                                                                | hyper вручную — лишняя работа; native-tls — сборка OpenSSL                                                       |
| `hickory-resolver` 0.24 (xtask)                                          | Проверка DNS SRV Radio Browser в `health-smoke` без Python                                                                                                    | Системный `nslookup` — непарсируемо и платформозависимо                                                          |
| `sing-box` 1.14.11 sidecar                                               | Готовое ядро протоколов (VLESS Reality, VMess, Trojan, SS, Hysteria2, WireGuard) в loopback-режиме; запрет сборки Go в Cargo                                  | libbox/cgo, своя реализация — сложно/запрещено                                                                   |
| `rusqlite` (bundled) + `zip` + `sha2` + `chrono` в xtask                 | Миграционные тесты, упаковка APK/ZIP, SHA-256 и `latest.json` целиком на Rust                                                                                 | Python/Node-скрипты — запрещены                                                                                  |
| PowerShell только для adb                                                | Быстрый локальный smoke на Windows без установки Python; не входит в продукт/CI                                                                               | Python-скрипты — запрещены; xtask не должен зависеть от adb-устройства                                           |
| Отдельный патч `flutter_secure_storage_windows`                          | Воспроизводимость сборки на Windows без ATL; формат хранения не меняется                                                                                      | Требовать установку ATL в VS Build Tools — хрупко для пользователей/CI                                           |

## 5. Известные ограничения Спринта 1 (честно)

- **VPN + медиапоток:** SOCKS-прокси используется Rust-клиентами (`YtmSource`, подписка), но `media_kit`/
  libmpv не настроен на прокси — воспроизводимый поток YTM идёт напрямую. Закрыть в Спринте 2 до
  эксплуатации VPN-сценария.
- **YTM:** cipher-only ответы возвращают явную ошибку (без фейкового потока); обход signature/n-param не
  реализован. Каталог ограничен поиском/резолвом YTM, без lossless/видео-fallback.
- **Резолвер** (`CascadeResolver`) реализован как библиотека и покрыт тестами, но в UI Спринта 1
  подключены только локальный трек, YTM и радио-fallback; 6-уровневый каскад — Спринт 2.
- **Радио:** только `radio_stations_fallback.json` (12 станций) и фильтры; Radio Browser API, ICY-метаданные,
  запись и reconnect — Спринт 4. Доступность stream URL не проверяется живым smoke.
- **DSP/аудио:** нет ReplayGain, EQ, AutoEQ, DRC, Skip Silence, crossfade, USB DAC, micro-fade, vocal
  remover, Audio Focus/Sleep Timer — Спринты 2/5.
- **UI:** «Волна» — обзорная заготовка без генератора; нет плейлистов/избранного/истории в UI (таблицы в
  схеме есть), нет Android Auto Browse Tree/голосового поиска/ContentProvider (только декларация в
  манифесте), нет виджетов/Windows HUD.
- **`app_android_native/`:** UniFFI-мост в Rust, сгенерированные Kotlin-биндинги и клиент
  (Compose Material 3 + Media3 `MediaLibraryService` + `CoverArtProvider` + `RadioCatalog` + `OmniCore`)
  собраны и проверены локально: `gradlew :app:assembleDebug :app:testDebugUnitTest` — BUILD SUCCESSFUL,
  5 unit-тестов, debug APK ~66 MiB (arm64-v8a). Browse Tree из 4 корней, голосовой поиск через
  `RequestMetadata.searchQuery`/`onSearch`, кастомные команды и Android Auto декларация реализованы.
  Ограничения: нет персистентного secure storage для узлов VPN (только память Rust), ExoPlayer не
  заворачивает медиапоток в SOCKS-прокси, приёмка на устройстве/DHU — Спринт 7.
- **Codegen UniFFI:** поле ошибки `BridgeError::Failure` названо `detail` (не `message`), иначе
  сгенерированный Kotlin-класс конфликтует с `Throwable.message` в Kotlin 2.4.20; `cargo xtask codegen`
  перегенерирует биндинги без ручных правок.
- **Апдейтер:** `latest.json`/`SHA256SUMS` формируются, но клиент проверки/установки обновлений и
  hot-reload `endpoints_override.json` — Спринт 7.
- **Подпись:** локальная release-сборка без `app/android/key.properties` подписывается debug-ключом;
  релизный APK в CI подписывается только при заданных 4 секретах.

## 6. Проверки и доказательства

> 6.1–6.2 и 6.5 заполнены фактическим локальным прогоном от 2026-12-28 (Windows 10, `D:\OmniMusic`).
> 6.3–6.4 честно фиксируют, что CI-раны и device-smoke не выполнялись; команды для их выполнения готовы.

### 6.1. Локальные гейты (прогон 2026-12-28, Windows 10, `D:\OmniMusic`)

| Проверка          | Команда                                                                             | Дата / окружение    | Результат      | Примечание / доказательство                                                                                                                                                                                                                                                                                                                                                                                                  |
| ----------------- | ----------------------------------------------------------------------------------- | ------------------- | -------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Полный гейт       | `cargo xtask check-all`                                                             | 2026-12-28, Windows | **16/16 PASS** | `check-all: ALL PASSED` (16 steps, 0 failed, ~34 s; exit code 0). Ранний прогон дал 15/16 из-за `audit:url-policy` (тестовый литерал `googlevideo.com/videoplayback` в `rust_core/crates/network/src/lib.rs`); литерал заменён на нейтральный путь и повторный прогон зелёный                                                                                                                                                             |
| GMS-аудит         | `cargo xtask gms-audit`                                                             | 2026-12-28, Windows | OK             | `gms-audit: OK — no unauthorized Google Play Services / Firebase references` (единственное исключение — Android Auto meta-data в манифестах)                                                                                                                                                                                                                                                                                 |
| Миграции          | `cargo xtask db-migration-test`                                                     | 2026-12-28, Windows | OK             | `1 migration(s), 1 snapshot(s), 0 issue(s)`; проверены FTS5-триггеры, CHECK против URL в `track_sources.remote_id`, WAL, бэкап до миграции                                                                                                                                                                                                                                                                                   |
| Ассеты (локально) | `cargo xtask health-smoke --skip-live`                                              | 2026-12-28, Windows | OK             | `local validation: endpoints_override.json + radio_stations_fallback.json OK`                                                                                                                                                                                                                                                                                                                                                |
| Живой smoke       | `cargo xtask health-smoke`                                                          | 2026-12-28, Windows | OK (1 BLOCK)   | Deezer OK 872 мс; iTunes OK 723 мс; LRCLIB OK 738 мс (track: One More Time, syncedLyrics: true); Radio Browser SRV+API OK 26 014 мс (SRV targets: 2, stations: 70 345); YouTube Music InnerTube **BLOCK** 8 016 мс — прямой connect timeout в текущей сети (ожидаемо без VPN; в приложении маршрут идёт через встроенный SOCKS5; exit code 0). Для LRCLIB включён `gzip` в reqwest: без Accept-Encoding сервер отдаёт тело очень медленно |
| Rust тесты        | `cargo test` (root) и `cargo test --manifest-path rust_core/Cargo.toml --workspace` | 2026-12-28, Windows | OK             | в составе `check-all`: xtask 17 passed; rust_core 62 passed (core_models 5, network 8, resolver 5, sources 17, vpn_engine 20 включая реальный запуск sing-box 1.14.11, uniffi_bridge 3, core_api 4), 0 failed                                                                                                                                                                                                                |
| Flutter           | `flutter analyze --no-pub`, `flutter test --no-pub` (в `app/`)                      | 2026-12-28, Windows | OK             | analyze: `No issues found!`; test: `13 passed, 0 failed` (database 3, controllers 4, widgets 6)                                                                                                                                                                                                                                                                                                                              |
| Нативный Android  | `gradlew :app:assembleDebug :app:testDebugUnitTest` (в `app_android_native/`)       | 2026-12-28, Windows | OK             | BUILD SUCCESSFUL; 5 unit-тестов; debug APK 66.2 MiB; в APK вошли `libsingbox.so`, `libomnimusic_uniffi.so`, миграции и радио-каталог; Kotlin-биндинги перегенерированы `cargo xtask codegen` без ручных правок                                                                                                                                                                                                               |
| Windows launch    | `Start-Process omnimusic.exe` (Release bundle)                                      | 2026-12-28, Windows | OK             | процесс жив через 8 с после старта; создана БД `omnimusic.sqlite` (+WAL) и каталог `crashes` в `%APPDATA%\dev.thodstein\omnimusic`; процесс остановлен вручную                                                                                                                                                                                                                                                               |

Другие шаги `check-all` в этом прогоне: `audit:no-python` PASS, `audit:secrets` PASS, `audit:skills` PASS,
`audit:structure` PASS, `audit:gms-free` PASS, `db:migrations` PASS, `validate:health-assets` PASS,
`rust:fmt` (xtask + rust_core) PASS, `rust:clippy` (xtask + rust_core, `-D warnings`) PASS.

### 6.2. Сборочные артефакты и размеры

| Артефакт / проверка  | Команда                                                                                                                                    | Факт                                                                                                                                                                                                                                                                                     |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Windows portable ZIP | `cargo xtask build-release --version 0.1.0` (Windows-часть)                                                                                | `dist/omnimusic-0.1.0-windows-x64.zip`, **59.4 MiB** (62 241 506 байт, лимит 220); внутри 34 файла, включая `omnimusic.exe`, `sing-box.exe`, `core_api.dll`, `libmpv-2.dll`; ZIP проверен `apk-size-check`                                                                               |
| Android APK          | `cargo xtask build-release --version 0.1.0` (Android-часть, `flutter build apk --release --target-platform android-arm64 --split-per-abi`) | `dist/omnimusic-0.1.0-android-arm64-v8a.apk`, **39.7 MiB** (41 662 392 байта, лимит 220); ABI только `arm64-v8a`; `libcore_api.so` 4.45 MiB, `libsingbox.so` 70.85 MiB, `libflutter.so` 10.82 MiB, `libmpv.so` 11.80 MiB, `libapp.so` 6.50 MiB — все три обязательных `.so` присутствуют |
| Контроль размера/ABI | `cargo xtask apk-size-check`                                                                                                               | `apk-size-check: OK`; 0 issues; проверяются только arm64-v8a и наличие `libcore_api.so`, `libsingbox.so`, `libflutter.so`; отсутствие обязательной библиотеки теперь считается ошибкой (проверено тестом)                                                                                |
| Манифест и суммы     | `dist/latest.json`, `dist/SHA256SUMS`                                                                                                      | version/tag: `0.1.0` / `v0.1.0`; SHA-256 APK: `a6358f6ff89e6f25b380a3b9a7cc1f8aa22216d6d2f64daa8356d758d1b5e491`; SHA-256 ZIP: `e49da4a2ee37a0c96220c3e84b3350d6892c603a888c849ce7ed2df671b4fb57`; `SHA256SUMS` сверен с файлами                                                         |
| Подпись APK (CI)     | `apksigner verify --print-certs <apk>`                                                                                                     | не выполнялась локально (нет release-keystore; локальная сборка подписана debug-ключом). Workflow требует 4 секрета и проверяет подпись через `apksigner`; SHA-256 сертификата фиксируется после первого CI-релиза                                                                       |
| `codegen`            | `cargo xtask codegen`                                                                                                                      | FRB 2.13.0 + Drift `build_runner` + UniFFI 0.33 Kotlin перегенерированы, `codegen: OK`; синхронизированы `endpoints_override.json`, `radio_stations_fallback.json`, `shared/db_migrations/0001_initial.sql` и `libsingbox.so` в `app/android/app/src/main/jniLibs/arm64-v8a/`            |
| Нативный Android APK | `gradlew :app:assembleDebug`                                                                                                               | `app_android_native/app/build/outputs/apk/debug/app-debug.apk`, **66.2 MiB** (69 377 939 байт); внутри `libsingbox.so`, `libomnimusic_uniffi.so` (4 555 368 байт, ELF64 AArch64), `libjnidispatch.so`, миграции и радио-каталог                                                          |

### 6.3. GitHub Actions

| Workflow / job            | Ссылка на run | Итог                   | Примечание                                                                                                                                                 |
| ------------------------- | ------------- | ---------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ci.yml` / `check-all`    | не запускался | не выполнялся в сессии | Коммит/пуш не выполнялись; workflow синтаксически проверен; локальный аналог (`cargo xtask check-all`) — 16/16 PASS                                        |
| `release.yml` / `verify`  | не запускался | не выполнялся в сессии | Триггер — тег `v*` или `workflow_dispatch`; YAML проверен Prettier; `cargo xtask check-all` + `gms-audit` локально зелёные                                 |
| `release.yml` / `android` | не запускался | не выполнялся в сессии | Локально APK собран тем же `cargo xtask build-release ... --skip-windows` (debug-подпись); CI-подпись и `apksigner` требуют 4 секрета `ANDROID_KEYSTORE_*` |
| `release.yml` / `windows` | не запускался | не выполнялся в сессии | Локально Windows ZIP собран `--skip-android`; launch-smoke release EXE успешен                                                                             |
| `release.yml` / `release` | не запускался | не выполнялся в сессии | `--pack-only` + `latest.json`/`SHA256SUMS` проверены локально; публикация `gh release` требует GitHub-токена и пуша тега                                   |

### 6.4. Smoke на реальном Android-устройстве / эмуляторе

| Проверка           | Команда                                                          | Факт                                                                                                                                                                           |
| ------------------ | ---------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Установка и запуск | `.\tools\android\adb-smoke.ps1 -ApkPath <apk>`                   | не выполнялось: в сессии не было подключённого Android-устройства/эмулятора, `adb` отсутствует в PATH (лежит в `%LOCALAPPDATA%\Android\sdk\platform-tools\adb.exe`)            |
| Logcat             | `.\tools\android\adb-logcat.ps1 -Lines 400 -OutputPath <file>`   | не выполнялось по той же причине; скрипты проверены парсером PowerShell и используют `adb` из `ANDROID_HOME`/`ANDROID_SDK_ROOT`/PATH                                           |
| Воспроизведение    | ручной сценарий: локальный файл + CUE, поиск YTM, радио          | на устройстве — не выполнялось. Локально покрыто: Rust-тесты CUE/сканер/YTM-парсеры, реальный sing-box SOCKS5-тест, Flutter widget-тесты поиска, CUE-bounds и радио            |
| VPN                | `VpnPage`: сохранение узлов/подписки, toggle, `127.0.0.1:<port>` | на устройстве — не выполнялось. Локально: реальный `sing-box 1.14.11` запущен на Windows, TCP прошёл через `127.0.0.1:<port>` без TUN; UI-поток и secure store покрыты тестами |

### 6.5. Что уже подтверждено при подготовке документации (2026-12-28)

Эти факты получены при чтении репозитория и не заменяют разделы 6.1–6.4:

- `rustc 1.101.0` / `cargo 1.101.0`; `app/pubspec.yaml` — `0.1.0+1`, Flutter-пакеты из списка §1.
- Синхронизированные копии совпадают по SHA-256: `config/endpoints_override.json` ↔
  `app/assets/endpoints_override.json`; `assets/radio_stations_fallback.json` ↔
  `app/assets/radio_stations_fallback.json`; `shared/db_migrations/0001_initial.sql` ↔
  `app/assets/db_migrations/0001_initial.sql`.
- `assets/radio_stations_fallback.json` содержит 12 станций (4 RU `DirectRF`, 7 US/EU `ProxyEU`, включая
  FLAC Radio Paradise, 1 DE).
- `.agents/skills/` содержит ровно 8 каталогов навыков; `.gitignore` исключает `donors/`, `reference/`,
  `app/android/key.properties`, `*.jks`, `.env*`; junction'ы Windows-плагинов присутствуют в
  `app/windows/flutter/ephemeral/.plugin_symlinks` (11 шт.).
- Сгенерированный UniFFI Kotlin существует:
  `app_android_native/app/src/main/java/dev/thodstein/omnimusic/core/omnimusic_uniffi.kt`.
- `app_android_native/` — не только каркас: клиент собирается в debug APK 66.2 MiB, 5 unit-тестов
  (`CatalogAndMediaIdTest`) проходят, APK содержит `libomnimusic_uniffi.so`, `libsingbox.so`, миграции и
  радио-каталог; namespace `dev.thodstein.omnimusic.nativeclient` выбран из-за ключевого слова `native`
  в Kotlin/Java, `applicationId` и пакет остались `dev.thodstein.omnimusic.native`.
- `rust_core/crates/uniffi_bridge`: поле ошибки называется `detail`, поэтому сгенерированный Kotlin
  (`dev.thodstein.omnimusic.core`) компилируется Kotlin 2.4.20 без ручной правки.
- Локальный `target/debug/xtask.exe --help` подтверждает все 7 команд и их флаги, описанные в
  `docs/TOOLCHAIN.md`.

## 7. Честный список: что вынесено в Спринты 2–7

**Спринт 2 (P0) — 6-уровневый каталог, качество, загрузки:**
`meta_aggregator` (Deezer Public API, iTunes Search API, MusicBrainz + Cover Art Archive, YTM),
подключение полного каскада в `CascadeResolver` (локальный кэш → lossless-релеи → YTM InnerTube →
YouTube video-to-audio + SponsorBlock `music_offtopic` → SoundCloud/Bandcamp/PromoDJ/РФ-парсеры →
OpenSubsonic/slskd/Telegram-мосты), Smart Replace в UI, DSP (ReplayGain/LUFS, 10-полосный EQ, AutoEQ
5000+, DRC, Skip Silence, USB DAC Direct/AAudio, micro-fade 150–300 мс, mono/balance, реальные параметры
потока), Smart Pre-cache + LRU-кэш, `downloader` (`lofty`, вшивание обложек, `.lrc`), Storage Manager,
проксирование `media_kit` через локальный SOCKS5, решение YTM signature/n-param, расширенный экран
«Здоровье источников».

**Спринт 3 (P0) — «Моя волна», тексты, импорт:**
`wave_engine` (Local Taste Engine, веса событий, временные кластеры, гибридные кандидаты, BPM/Camelot
Automix, Incognito, Release Radar, Local Wrapped, Smart Playlists, Global Ban List), каскад текстов
LRCLIB → NetEase Cloud Music → YTM, синхронизация/перевод/Lyrics Search, импорт плейлистов и deep-links
(Яндекс, VK, Звук, Spotify, Apple Music, M3U/CSV/JSON), воркер `offline_action_queue`, очередь
Play Next/Play Later.

**Спринт 4 (P0) — полноценное интернет-радио:**
`radio_engine` по ТЗ 04: Radio Browser API с DNS SRV в рантайме и fallback-зеркалами, поиск/теги/страны,
карточка станции с реальным кодеком/битрейтом, ICY-парсинг (`StreamTitle` и очистка рекламного мусора),
запись эфира без перекодирования + автонарезка, экспоненциальный reconnect (1/2/5/10 с), буфер 3–15 с,
бесшовное Wi-Fi↔LTE переключение, Sleep Timer, «В медиатеку»/«Скачать студию», фингерпринтинг
(AcrCloud/Chromaprint), DNS SRV-логика переезжает из xtask-проверки в рантайм-крейт.

**Спринт 5 (P1) — Android Auto, Car Mode, Windows UX, утилиты:**
Android Auto: `automotive_app_desc.xml` уже есть; требуются Browse Tree из 4 корневых узлов (`wave`,
`library`, `radio`, `smart_playlists`) с пагинацией, `onPlayFromSearch`, кастомные кнопки (лайк/дизлайк,
волна по треку, −15 с/+30 с, Smart Replace), локальный `ContentProvider` обложек (authority
`dev.thodstein.omnimusic.artwork`), Car Mode + AVRCP 1.6; виджеты Android, перехват кнопок громкости,
Pocket Lock, App Shortcuts; Windows Mini-HUD, `Ctrl+K`, глобальные медиа-клавиши; Audio Ducking/Smart
Pause, глобальный Sleep Timer + Shake-to-extend, Travel/Eco Mode, Intents/CLI-триггеры, Now Playing Log;
санитизация/экспорт диагностики.

**Спринт 6 (P1) — аккаунт/E2EE, сеть, мультимедиа:**
Личный аккаунт (Argon2id + XChaCha20-Poly1305/AES-256-GCM), `sync_server/` (axum + SQLite, ~15 МБ),
GitHub/WebDAV-режим, LAN P2P (mDNS, mTLS pinning, QR), LAN Connect/Handoff/LAN Jam, резервный архив
AES-256-GCM; клипы (`media_kit` video, PiP, SponsorBlock), аккорды/табы (AmDm/UG парсеры, транспонирование,
автоскролл, `.gp`), HQ-обложки/Live Canvas/редактор тегов (`lofty`), Vocal Remover, умный будильник с
офлайн-откатом, рингтон-каттер с waveform, аудит/очистка медиатеки, FFT-визуализатор, QR-перенос настроек.

**Спринт 7 (P2) — нативный Android-клиент + релиз-контур:**
`app_android_native/` (Kotlin + Compose + Media3 + UniFFI, MediaLibraryService, Android Auto, та же
`shared/db_migrations/`), `app_android_native` Gradle-сборка/тесты; `updater`-крейт и `features/updater/`
(проверка `latest.json`, SemVer, SHA-256, загрузка, установка APK через FileProvider, Windows atomic
replace, hot-reload `config/endpoints_override.json`), финальный self-hosted release flow с подписью и
публикацией.

## 8. Риски и меры

| Риск                                                              | Влияние                                                                              | Мера / статус                                                                                                                                                              |
| ----------------------------------------------------------------- | ------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `media_kit` не ходит через SOCKS-прокси в Спринте 1               | VPN не покрывает воспроизводимый поток YTM                                           | Зафиксировано в §5; задача Спринта 2; до этого VPN-сценарий считается неполным                                                                                             |
| YTM InnerTube нестабилен (cipher-only, смена клиентов)            | Поиск/резолв может ломаться                                                          | Явная ошибка вместо фейка, fixtures-тесты, мультиклиентский перебор; plan — Спринт 2 (signature/n-param, video-fallback); `health-smoke` ловит деградацию                  |
| Размер sing-box (~74 МБ) и libmpv в артефактах                    | Приближение к лимиту 220 MiB                                                         | `apk-size-check` в `check-all`/CI; только arm64-v8a; контроль при добавлении зависимостей                                                                                  |
| GPL-3.0-or-later у sing-box и Rust-крейтов                        | Лицензионные обязательства                                                           | `THIRD_PARTY_NOTICES.md`, `LICENSE` в `third_party`, проект под GPL-3.0-or-later                                                                                           |
| Разные ключи подписи APK между релизами                           | Невозможно обновить APK поверх                                                       | Guard 4 секретов в `release.yml`; `apksigner verify --print-certs`; фиксировать SHA-256 сертификата в §6.2                                                                 |
| Утечка секретов/keystore                                          | Компрометация подписи/VPN                                                            | `opencode.json` запрещает правку `*.jks`/`key.properties`/`.env*`; secure storage; `audit_secrets`; cleanup keystore в CI; секреты не логируются                           |
| Windows без Developer Mode                                        | `flutter build windows` падает на symlink'ах                                         | Junction-трюк в `docs/TOOLCHAIN.md`; в CI windows-latest Developer Mode есть                                                                                               |
| Патч `flutter_secure_storage_windows` устареет                    | Сломается сборка/безопасность                                                        | `OMNIFORGE_PATCH.md` описывает изменения; при обновлении плагина проверить upstream и убрать override                                                                      |
| `app_android_native` ещё не завершён (другой агент)               | Нативный клиент — заготовка; его изменения могут временно влиять на структуру/сборку | Каркас, манифест, Kotlin-файлы и синхронизированные ассеты уже есть; приёмка и тесты — Спринт 7; после изменений нативного контура прогонять `cargo xtask check-all`       |
| Прямой литерал `googlevideo.com/videoplayback` в тестах `network` | `audit:url-policy` может ловить тестовые URL                                         | Литерал в тесте `network` уже заменён другим агентом (повторный `check-all` 16/16 PASS); для новых тестовых URL использовать fixtures или маркер `audit:allow-fixture-url` |
| Расхождение формата `latest.json` (код vs пример в навыке)        | Будущий updater может читать не тот формат                                           | Канон — фактический вывод `build-release` (объект `assets.android_arm64/windows_x64`); привести навык/updater к нему в Спринте 7                                           |
| Радио fallback URL устаревают                                     | Станции могут не играть                                                              | Валидация формата в `health-smoke`; live-проверка станций и полный Radio Browser — Спринт 4                                                                                |
| Живые проверки не входят в `check-all`                            | CI не ловит сетевые деградации                                                       | `ci.yml` офлайн-стабилен; перед релизом обязателен `cargo xtask health-smoke`; workflow можно запускать вручную                                                            |
| Локальный `check-all` требует Flutter/native assets               | Возможны различия Linux/Windows                                                      | CI Ubuntu ставит clang/cmake/ninja/pkg-config/GTK/libsqlite3; `docs/TOOLCHAIN.md` фиксирует зависимости                                                                    |

## 9. Ключевые созданные/изменённые файлы Спринтов 0–1

- **Rust:** `Cargo.toml`, `.cargo/config.toml`, `rust-toolchain.toml`, `rust_core/Cargo.toml`,
  `rust_core/crates/{core_models,plugin_traits,network,vpn_engine,sources,resolver,core_api,uniffi_bridge}/`,
  `tools/xtask/`, `tools/uniffi.toml`.
- **Flutter:** `app/pubspec.yaml`, `app/lib/**`, `app/test/**`, `app/android/**`,
  `app/windows/**`, `app/rust_builder/**`, `app/packages/flutter_secure_storage_windows/**`,
  `app/assets/**`.
- **Данные/бинарники:** `shared/db_migrations/**`, `config/endpoints_override.json`,
  `assets/radio_stations_fallback.json`, `third_party/sing-box/**`, `THIRD_PARTY_NOTICES.md`.
- **Процесс/документы:** `.agents/skills/**`, `AGENTS.md`, `PROGRESS.md`, `docs/**`, `README.md`,
  `opencode.json`, `tools/README.md`, `tools/android/*.ps1`, `.github/workflows/{ci,release}.yml`,
  `.gitignore`, `.editorconfig`, `.gitattributes`.

## 10. Как воспроизвести проверки

```powershell
# из корня D:\OmniMusic
cargo xtask check-all
cargo xtask gms-audit
cargo xtask db-migration-test
cargo xtask health-smoke           # живой; в офлайне: --skip-live

# локальная сборка артефактов (Windows и/или Android)
cargo xtask build-release --version 0.1.0
cargo xtask apk-size-check

# Android-устройство/эмулятор (локально, adb из ANDROID_HOME или PATH)
.\tools\android\adb-smoke.ps1 -ApkPath .\dist\omnimusic-0.1.0-android-arm64-v8a.apk
```

Результаты прогонов вписать в таблицы раздела 6 и обновить статус Спринта 1 в `PROGRESS.md`.
