# OmniMusic — отчёт по Спринтам 2–7

- **Дата:** 2026-12-29
- **Область:** Спринты 2–7 (P0/P1/P2): каталог и DSP, «Моя волна»/тексты/импорт,
  радио, Android Auto/UX, E2EE-синхронизация и утилиты, нативный Android-клиент,
  апдейтер и релизный конвейер.
- **Связанные документы:** `PROGRESS.md`, `docs/ARCHITECTURE.md`, `docs/AUDIT_REPORT.md`,
  `docs/TOOLCHAIN.md`, `docs/SPRINT_0_1_REPORT.md`, `docs/ADR/0001–0004`.

## 1. Итог

Все запланированные модули Спринтов 2–7 реализованы в Rust-ядре и подключены к обоим
клиентам (Flutter — основной, `app_android_native/` — резервный Kotlin/Compose/Media3).
Ключевые инварианты сохранены: без Python, GMS-free, In-App VPN только loopback sidecar,
секреты только в secure storage, stream URL треков не хранятся в БД (исключение — только
`radio_stations.stream_url`), Zero-Mock для неподдерживаемых сценариев (PromoDJ отключён
явно; FLAC→Opus требует установленного `ffmpeg` и возвращает явную ошибку при его отсутствии).

| Направление      | Реализация                                                                                                                                                                                                                    |
| ---------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Rust-ядро        | 17 крейтов в `rust_core/crates/` (8 из Спринтов 0–1 + `meta_aggregator`, `dsp`, `downloader`, `lyrics`, `wave_engine`, `radio_engine`, `chords_provider`, `sync_engine`, `updater`), единый `core_models`, зеркала FRB/UniFFI |
| Синхронизация    | отдельный сервер `sync_server/` (Rust, axum + SQLite, zero-knowledge encrypted snapshots)                                                                                                                                     |
| БД               | `shared/db_migrations/0002_sprints_2_7.sql` + тестовый снапшот `v1_initial.sql`; `kLatestSchemaVersion = 2`                                                                                                                   |
| Flutter          | `app/lib/features/{dsp,downloads,wave,tools,sync,settings,radio}` + расширенные `player`, `search`, `audio`, `core`                                                                                                           |
| Нативный Android | `app_android_native/`: обновлён UniFFI-мост и `.so`, SQLite из shared-миграций, Android Keystore для VPN-секретов, новые экраны/функции                                                                                       |
| Апдейтер         | `updater` + `features/settings` (проверка `latest.json`/GitHub Release, SHA-256, Windows atomic replace, hot-reload эндпоинтов)                                                                                               |

## 2. Rust-ядро (Спринты 2–7)

| Крейт                         | Что реализовано                                                                                                                                                                                                                                                                                                                                                                   | Покрытие тестами                        |
| ----------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------- |
| `meta_aggregator`             | Агрегация Deezer Public API, iTunes Search API, MusicBrainz + Cover Art Archive, YTM; дедупликация, релизы артиста                                                                                                                                                                                                                                                                | unit/fixture-тесты крейта               |
| `dsp`                         | ReplayGain/LUFS-нормализация, 10-полосный EQ, AutoEQ-индекс + парсер ParametricEQ, DRC, Skip Silence, Vocal Remover (center), stereo balance/mono, micro-fade, USB DAC props, сборка `af`-фильтра и mpv-свойств                                                                                                                                                                   | unit-тесты фильтра/расчётов             |
| `downloader`                  | Загрузка потока с тегами `lofty`, `.lrc`, plan pre-cache, scan/quota/LRU prune, FLAC→Opus через `ffmpeg`, library audit, waveform peaks и ringtone WAV cut                                                                                                                                                                                                                        | unit-тесты сканирования/аудита/рингтона |
| `lyrics`                      | Каскад LRCLIB → NetEase → YTM, LRC-парсер, перевод, lyrics search                                                                                                                                                                                                                                                                                                                 | unit/fixture-тесты                      |
| `wave_engine`                 | Taste profile, генерация волны с mood/vocal/discovery/ban-листом, time-bucket веса, Release Radar, Local Wrapped, Smart Playlists, Camelot/harmonic automix, Incognito                                                                                                                                                                                                            | unit-тесты                              |
| `radio_engine`                | Radio Browser API + DNS SRV/зеркала, fallback-каталог, парсеры `.m3u/.m3u8/.pls/.xspf`, ICY-метаданные, reconnect/буфер/Sleep Timer, запись сырого эфира без перекодирования                                                                                                                                                                                                      | unit/fixture-тесты                      |
| `chords_provider`             | Поиск/загрузка AmDm, парсинг аккордов, транспонирование, диаграммы                                                                                                                                                                                                                                                                                                                | unit-тесты                              |
| `sync_engine`                 | Argon2id + AES-256-GCM снимки, клиент `sync_server` (register/login/push/pull/logout), WebDAV/GitHub, backup encrypt/decrypt, LAN server/client, clock sync, Jam/Handoff state                                                                                                                                                                                                    | unit-тесты                              |
| `updater`                     | `latest.json`/GitHub Release проверка SemVer, SHA-256-верифицированная загрузка, Windows atomic replace скрипт, hot-reload `endpoints_override.json`                                                                                                                                                                                                                              | unit-тесты                              |
| `core_api` (FRB)              | Полный фасад Спринтов 2–7: каталог/Smart Replace, DSP/AutoEQ, тексты, wave/wrapped/playlists, радио/запись, загрузки/хранилище/аудит/рингтоны, аккорды/импорт/deep-links, sync/backup/LAN, updater/health/endpoints, OpenSubsonic                                                                                                                                                 | тесты крейта + `cargo test --workspace` |
| `uniffi_bridge` (UniFFI 0.33) | Добавлены методы Спринтов 2–7 для нативного клиента: DSP-конфиг/свойства/AutoEQ, lyrics fetch/search/LRC, `wave_generate_local`, Radio Browser/playlist/ICY/запись, загрузка по каталогу, storage scan/prune, аккорды, импорт/deep-link, backup encrypt/decrypt, updater check; Kotlin-биндинги перегенерированы, `libomnimusic_uniffi.so` пересобран `cargo ndk` для `arm64-v8a` | `cargo clippy -D warnings` + сборка     |

## 3. База данных

- `shared/db_migrations/0002_sprints_2_7.sql` — append-only миграция (без destructive DDL):
  `lyrics_cache`, `lyrics_translations`, `taste_time_weights`, `ban_list`, `tracked_artists`,
  `release_radar`, `playback_positions`, `track_chapters`, `downloads`, `radio_history`,
  `radio_recordings`, `now_playing_log`, `sync_documents`, `sync_peers`, `chords_cache`,
  `alarms`, `output_dsp_profiles`, `auto_eq_cache`, `import_jobs`, `track_features`,
  `track_search_cache`.
- CHECK-ограничения сохранены: `downloads.status IN ('pending','running','done','failed')`,
  `import_jobs.status` из того же набора; stream URL запрещены вне `radio_stations`.
- `cargo xtask db-migration-test`: миграции применяются на чистой БД и снапшоте `v1_initial.sql`
  (обновление v1 → v2 с бэкапом), парсер миграций и URL-policy проходят.

## 4. Flutter-клиент

- **Каталог и Smart Replace:** `SearchPage` — три режима (`search-provider-youtube` по умолчанию,
  `search-provider-catalog` с `meta_aggregator` и Smart Replace, `search-provider-subsonic` с
  OpenSubsonic-кредами в `secretStoreProvider`). YTM-результаты и существующие ключи сохранены.
- **DSP:** `DspController`/`DspPage` — полный конфиг `DspConfig` (ReplayGain/LUFS, 10-полосный EQ,
  AutoEQ поиск/профили, DRC, Skip Silence, Vocal Remover, mono/balance, micro-fade, USB DAC, A-B loop),
  применение к `media_kit` через `NativePlayer.setProperty`, пресеты и JSON-экспорт/импорт,
  сохранение профилей в БД. Автозагрузка при старте в `AppShell.initState`.
- **Загрузки/хранилище:** `DownloadsController`/`DownloadsPage` — очередь, статусы БД (`done`),
  scan/quota/LRU prune, FLAC→Opus, library audit, waveform и ringtone cut; `storageRootProvider`
  для тестируемого каталога.
- **«Моя волна»/инструменты:** `WaveController`/`WavePage` — генерация плана, online-расширение,
  harmonic automix, Wrapped, баны, taste weights, отслеживаемые артисты и релизы, smart playlists;
  `ToolsController`/`ToolsPage` — каскад текстов, кэш/LRC, аккорды AmDm/транспонирование,
  импорт плейлистов и deep-links, `import_jobs`.
- **Радио:** `RadioToolsController`/`RadioToolsPage` — Radio Browser поиск, resolve/parse плейлистов,
  кастомные станции, избранное, ICY, запись эфира в БД, Sleep Timer и будильники; `RadioPage`
  сохраняет fallback-каталог и существующие ключи.
- **Синхронизация:** `SyncController`/`SyncPage` — аккаунт `sync_server`, push/pull, WebDAV,
  GitHub, Argon2id+AES-GCM backup, LAN server/client/ping; секреты только в secure storage.
- **Настройки:** `SettingsPage` — проверка/загрузка обновлений с SHA-256, health-check сервисов,
  hot-reload эндпоинтов, заметка о хранении секретов.
- **Плеер:** `PlayerController`/`AudioEngine` — очередь (local/CUE/YTM/catalog/radio/Subsonic),
  resume для треков >20 мин, периодическое сохранение позиции, история и taste-события, Sleep Timer
  (включая «после трека»), A-B loop, SponsorBlock-диапазоны, crossfade fade-in, громкость/устройство.
- **Маршруты:** `/wave`, `/dsp`, `/downloads`, `/tools`, `/radio-tools`, `/sync`, `/settings`
  добавлены в `createOmniRouter()` и меню `AppShell`.

## 5. Нативный Android-клиент (`app_android_native/`)

- **UniFFI:** `omnimusic_uniffi.kt` перегенерирован (`cargo xtask codegen --skip-frb --skip-drift`),
  `libomnimusic_uniffi.so` пересобран под `arm64-v8a` (API 26) через `cargo ndk`.
- **SQLite v2:** `OmniDatabase.kt` применяет `assets/db_migrations/0001_initial.sql` и
  `0002_sprints_2_7.sql` из shared-источника, включает WAL и foreign_keys, делает бэкап БД
  (`filesDir/db_backups/omnimusic-pre-migration-*.sqlite`) перед апгрейдом. Legacy-настройки
  `LibraryStore` мигрируются в таблицу `settings`; прослушивания пишутся в `play_history`
  (треки) и `radio_history` (радио). На API, где системный SQLite без FTS5, пропускаются только
  FTS5-таблица/триггеры `tracks_fts`, остальные таблицы создаются.
- **Секреты VPN:** `SecureSecretStore.kt` — AES-256-GCM с неизвлекаемым ключом Android Keystore;
  узлы (`vpn.nodes`) и URL подписки (`vpn.subscription`) сохраняются после `vpnSetNodes` /
  `vpnRefreshNodes` и восстанавливаются при старте приложения (GMS-free).
- **Функции Спринтов 2–7 в UI:** генерация офлайн-волны по локальной медиатеке и избранному
  (`waveGenerateLocal`), кнопка скачивания результата поиска (`downloadCatalogTrack`),
  поиск Radio Browser в вкладке «Радио», вкладка «Инструменты»: тексты песен (`fetchLyrics`),
  скан хранилища (`storageScanJson`), проверка обновлений (`updaterCheckJson`), история
  прослушивания из SQLite v2.
- **Сохранено из Спринта 1/7:** `MediaLibraryService` с 4 корневыми узлами Browse Tree и
  пагинацией, `playFromSearch`, кастомные команды (лайк/дизлайк, wave-from-track, −15с/+30с,
  Smart Replace), `CoverArtProvider`, VPN-переключатель и экран узлов, Android Auto-декларация.
- **Сборка/тесты:** `.\gradlew.bat :app:testDebugUnitTest :app:assembleDebug` — BUILD SUCCESSFUL;
  8 JVM unit-тестов (5 `CatalogAndMediaIdTest` + 3 `MigrationScriptTest`: сплиттер SQL с триггерами,
  полнота миграций v1/v2, побайтовое совпадение native-ассетов с `shared/db_migrations/`).

## 6. `sync_server/`

Отдельный Rust-крейт (вне workspace `rust_core`): axum + SQLite (WAL, foreign_keys,
busy_timeout), zero-knowledge модель — сервер хранит только usernames, client-derived auth
hashes, случайные bearer-токены с TTL и один непрозрачный зашифрованный snapshot на пользователя;
лимиты тела/шифротекста, таймауты запросов, `GET /health`. Тесты: 3 unit + 10 integration
(`cargo test --manifest-path sync_server/Cargo.toml`).

## 7. Верификация (локальные доказательства)

- `cargo xtask check-all` — **19/19 PASS**:
  `audit:no-python`, `audit:secrets`, `audit:skills`, `audit:url-policy`, `audit:structure`,
  `audit:gms-free`, `db:migrations`, `validate:health-assets`, `rust:fmt` (xtask + rust_core +
  sync_server), `rust:clippy -D warnings` (xtask + rust_core + sync_server), `rust:test` (xtask 17,
  rust_core workspace, sync_server 13), `flutter:analyze` (no issues), `flutter:test` (22 tests).
- Rust-ядро: 17 workspace-крейтов, все unit/fixture-тесты проходят; `sync_server`: 13 тестов.
- Flutter: 22 теста, включая `sprint_2_7_test.dart` (8 тестов: миграция v1→v2 и репозиторий,
  DSP, downloads/рингоны, wave/taste, sync/backup/LAN, player history/resume/sleep, radio ICY/
  запись/будильники) и `navigation_test.dart` (рендер всех новых маршрутов + меню).
- Нативный Android: `:app:testDebugUnitTest` — 8 тестов, 0 failures; `:app:assembleDebug` — OK;
  debug APK содержит `libomnimusic_uniffi.so` (пересобран) и `libsingbox.so`.
- Релиз: см. раздел 8 и `dist/` (артефакты не коммитятся, `.gitignore`).

## 8. Релизные артефакты (фактические, 2026-12-29)

- `cargo xtask build-release --version 0.1.0` — **OK**:
  - `dist/omnimusic-0.1.0-android-arm64-v8a.apk` — 40.0 MiB (41 919 961 байт),
    SHA-256 `7e9aba02b36d56077fa0626a3b94f6bc5bfd35436a23839582aa44d7bdfcbd74`; ABIs: `arm64-v8a`.
  - `dist/omnimusic-0.1.0-windows-x64.zip` — 61.4 MiB (64 411 849 байт), 35 файлов,
    `omnimusic.exe` + `sing-box.exe`; SHA-256 `f062f8d2f9fdfcadb10e1ef78d567ecdaefb1e250154891d40461d6baae4311b`.
  - `dist/latest.json`, `dist/SHA256SUMS`.
- `cargo xtask apk-size-check` — **OK**: APK 40.0 MiB (лимит 220 MiB), 81 запись,
  обязательные `lib/arm64-v8a/{libcore_api.so,libsingbox.so,libflutter.so}` на месте;
  Windows ZIP 61.4 MiB (лимит 220 MiB).
- `dist/` не коммитится (`.gitignore`); локальная сборка Android без `key.properties`
  подписана debug-ключом (для релиза CI требуется keystore из GitHub Secrets).

## 8.1. Доработка после аудита остатка (R-коды `docs/REMAINING_WORK_PLAN.md`)

После первичного отчёта выполнены доработки, закрывающие выявленные пробелы (подробности и
доказательства — `docs/VERIFICATION.md`):

- **R-25:** `wave_engine::analyze_samples` (BPM/энергия/Camelot), `analyze_track_file` +
  `WaveController.analyzeLocalTracks` заполняют `track_features`; `track_chapters`, `eq_presets`,
  `auto_eq_cache`, `track_search_cache` получили runtime-цикл (репозиторий, UI, тесты).
- **R-15..R-19:** клипы/PiP (`clips` в миграции `0003`, `ClipsPage`), редактор тегов/обложек через
  `lofty` (`tags_read_json`/`tags_write_json` + UI), FFT-визуализатор (`dsp::fft_magnitudes`/
  `spectrum_bands` + `AudioVisualizer`), QR encode/decode (`qrcode`/`rqrr` + `QrPage`),
  радио-фингерпринтинг (`fpcalc` + AcoustID API + UI «Распознать»).
- **R-09..R-14:** Android-виджет, App Shortcuts, Pocket Lock, кнопки громкости, системные
  будильники (`AlarmManager`/notification), PiP; Windows Mini-HUD и `Ctrl+K`; Audio Ducking/
  Smart Pause; Sleep fade-out + Shake-to-extend; Travel/Eco; Intents/CLI; Android Auto Browse Tree
  4 узла с пагинацией, поиском, кастомными кнопками и `ArtworkProvider` в Flutter-клиенте.
- **R-20..R-23, R-26, R-29, R-30:** радио «В медиатеку»/«Скачать версию», now-playing log,
  импорт с созданием плейлиста/треков, синхронные тексты в плеере, LAN discovery/Handoff/Jam/QR,
  rate limiting и security-заголовки `sync_server`, паритет нативного Android-клиента (см. §5).
- **R-01..R-08, R-31..R-33:** live `health-smoke` выполнен 2026-12-29 дважды (повторный перед
  релизом — все источники, включая YTM InnerTube, OK); CI `check-all` + `native-android` —
  success; репозиторий public, тег `v0.1.0` и GitHub Release опубликованы; отчётность
  синхронизирована; реальные аудио-фикстуры WAV покрывают анализ/спектр/теги/рингтон.

Внешние ограничения (не закрываются в коде без оборудования/секретов/инфраструктуры):
Android-устройство/DHU/AVRCP, отсутствие `ffmpeg`/`fpcalc`/AcoustID key на машине, YTM
cipher-only и намеренно отключённый PromoDJ, LAN без TLS/mTLS; SSH-ключ git-подписи не добавлен
в GitHub-аккаунт (у токена нет scope `admin:ssh_signing_key`), поэтому подпись на GitHub
unverified.

## 9. Осознанные границы и что не проверено

- **Android-устройство / Android Auto DHU:** не запускались (нет подключённого устройства/эмулятора);
  приёмка UI и Car Mode на реальном устройстве остаётся ручным шагом.
- **Живые внешние сервисы:** `health-smoke` в live-режиме не входит в `check-all`; проверки
  сетевых источников в тестах используют fixtures/локальные моки. Перед релизом рекомендуется
  `cargo xtask health-smoke`.
- **PromoDJ:** намеренно отключён в `config/endpoints_override.json` (поиск/скачивание закрыты
  JS/cookie и требуют разрешения автора); фейковый источник не добавлялся.
- **FLAC→Opus:** требует внешний `ffmpeg` в PATH; без него возвращается явная ошибка.
- **GitHub Actions / подпись релиза:** после перевода репозитория в public CI
  (`check-all` + `native-android`) зелёный; секреты `ANDROID_KEYSTORE_BASE64`,
  `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` настроены;
  `release.yml` запускается по тегу `v0.1.0` и публикует подписанный APK, Windows ZIP,
  `latest.json` и `SHA256SUMS` (см. `docs/VERIFICATION.md`).
- **FTS5 на старых Android:** нативный клиент использует системный SQLite; если FTS5 недоступен
  (часть API 26–29), FTS5-таблица/триггеры пропускаются, остальные таблицы создаются.
