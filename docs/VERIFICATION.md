# OmniMusic — журнал верификации

Обновлено: 2026-12-30 (0.3.0).

## 1. Локальные гейты

| Проверка         | Команда                                                                                                               | Результат                                                                                 |
| ---------------- | --------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| Полный гейт      | `cargo xtask check-all`                                                                                               | 19/19 PASS (48 Flutter-тестов, все Rust-крейты; 0.3.0)                                    |
| Миграции         | `cargo xtask db-migration-test`                                                                                       | 5 миграций, 2 снапшота, 0 issues                                                          |
| GMS-free         | `cargo xtask gms-audit`                                                                                               | PASS                                                                                      |
| Rust fmt/clippy  | `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings` (rust_core, xtask, sync_server) | PASS                                                                                      |
| Flutter analyze  | `flutter analyze --no-pub`                                                                                            | No issues found                                                                           |
| Flutter tests    | `flutter test --no-pub`                                                                                               | 48 тестов (включая `release_0_2_test.dart` 6, `release_0_3_test.dart` 6, bulk 10k треков) |
| `sync_server`    | `cargo test --manifest-path sync_server/Cargo.toml`                                                                   | 6 unit + 16 integration PASS                                                              |
| Нативный Android | `gradlew :app:testDebugUnitTest :app:assembleDebug`                                                                   | см. раздел 3                                                                              |

Итоговый `cargo xtask check-all` (2026-12-29): **19/19 PASS**; `flutter test`: 36 тестов;
`rust_core` workspace: все крейты/тесты PASS; `sync_server`: 6 unit + 16 integration PASS;
`xtask`: 17 тестов PASS.

## 2. Живой health-smoke (2026-12-29)

Команда: `cargo xtask health-smoke` (без `--skip-live`).

Повторный прогон перед релизом (2026-12-29):

```text
local validation: endpoints_override.json + radio_stations_fallback.json OK

source                       state        ms  detail
--------------------------------------------------------------------------------------
Deezer Public API            OK         1106  data items: 1
iTunes Search API            OK          973  resultCount: 1
LRCLIB                       OK         1079  track: One More Time; syncedLyrics: true
Radio Browser DNS SRV + API  OK        13285  SRV targets: 2; stations: 70497
YouTube Music InnerTube      OK         1459  search renderers present
health-smoke: all live checks OK
```

Ранее в тот же день (первый прогон): Deezer/iTunes/LRCLIB/Radio Browser — OK, YTM — BLOCK
(региональная блокировка, ожидаемо через встроенный VPN; `health-smoke` завершился с
предупреждением, а не ошибкой). Источники подключены в Flutter (`SearchPage` → `ytmSearch` +
`catalogSearch`, `RadioToolsController` → `radioSearch`, `PlayerController`/`ToolsController` →
`lyricsFetch`) и в native Android (`OmniCore.searchCatalog`/`fetchLyrics`, радио-поиск через
UniFFI); заглушек в production-коде нет.

## 3. Нативный Android-клиент

- `cargo ndk -t arm64-v8a -P 26 ... uniffi_bridge --release` пересобирает
  `libomnimusic_uniffi.so` из текущего Rust-ядра (файл в `jniLibs` gitignored, собирается CI/локально).
- `libomnimusic_uniffi.so` пересобран под `arm64-v8a` (API 26) из текущего Rust-ядра
  (8 822 096 байт; содержит новые символы `analyze_track_file_json`, `sync_push_json`,
  `ringtone_cut_wav` и др.).
- `.\gradlew.bat :app:testDebugUnitTest :app:assembleDebug --console=plain` — **BUILD SUCCESSFUL**
  (в том числе после финальной пересборки `.so` из текущего Rust-ядра: network/downloader/
  sync_engine/uniffi_bridge); JVM-тесты: `CatalogAndMediaIdTest` 5/5, `MigrationScriptTest` 3/3,
  `NativeParsersTest` 11/11 — **19 тестов, 0 failures**; debug APK содержит обновлённый
  `libomnimusic_uniffi.so`.
- Реализовано в native: DSP Equalizer/LoudnessEnhancer + экран, downloads/storage scan/prune/audit/
  ringtone/FLAC→Opus, sync/E2EE/backup + LAN discovery, радио-запись/ICY-log/будильники/Sleep Timer,
  плейлисты/импорт/аккорды/синхронные тексты/перевод, каталог/OpenSubsonic-поиск/Smart Replace,
  канонические таблицы favorites/radio/downloads/playlists и updater через FileProvider.
- Инструментальные тесты (`connectedDebugAndroidTest`) и Compose UI на реальном устройстве
  требуют подключённого Android-устройства/эмулятора и здесь не выполнялись.
- Осознанные ограничения native: LAN только discovery (нет UniFFI-экспорта сервера/handoff),
  будильники/Sleep Timer работают в foreground-процессе, Subsonic-поиск без воспроизведения
  найденных треков, DSP применяет только EQ и preamp, нет UI для Chromaprint/QR-скана; storage scan
  смотрит `filesDir/storage`, тогда как загрузки/записи пишутся в app-specific external files.

## 4. Релизные артефакты

Команда: `cargo xtask build-release --version 0.1.0` (+ `cargo xtask apk-size-check`).

- **Опубликованный GitHub Release `v0.1.0`** (`https://github.com/thodstein/OmniMusic/releases/tag/v0.1.0`,
  target commit `e2ae4c2`, workflow run `52450897813` — **success**: verify → android-arm64 +
  windows-x64 → publish-release; assets собраны в CI и анонимно скачиваются):
  - `omnimusic-0.1.0-android-arm64-v8a.apk` — 44 208 464 байт,
    SHA-256 `60ff84c20646988d01813a9d63dc0cd63e2335d917daeb740d7bfda42cee0384`;
  - `omnimusic-0.1.0-windows-x64.zip` — 65 061 487 байт,
    SHA-256 `64c5254bc7832db9bd1aad002cc793db05dfaab65ed10786c1516e9b006d6b94`;
  - `latest.json` (13413 байт), `SHA256SUMS` (202 байта).
  - Скачанный анонимно APK проверен `apksigner verify --print-certs`: CN=OmniMusic,
    SHA-256 сертификата `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5`;
    SHA-256 совпадает с `latest.json`/`SHA256SUMS`.
- **Опубликованный GitHub Release `v0.1.1`** (исправление воспроизведения YouTube Music,
  `https://github.com/thodstein/OmniMusic/releases/tag/v0.1.1`, target commit `8e14500`,
  workflow run `52466853920` — **success**: verify → android-arm64 + windows-x64 →
  publish-release; CI `52466820986` на `8e14500` — **success**):
  - `omnimusic-0.1.1-android-arm64-v8a.apk` — 44 222 592 байт,
    SHA-256 `7d1c1e6eb154a1cec2877172443bab14121d0654b2ebfcae2168aac94041ca7a`;
  - `omnimusic-0.1.1-windows-x64.zip` — 65 080 987 байт,
    SHA-256 `7f76e3582c5ecbd4b5d5f8b62708af565ceebd8fc7eb384682f6a0762522f0dd`;
  - `latest.json` (15355 байт), `SHA256SUMS`; `releases/latest/download/latest.json`
    анонимно отдаёт `tag=v0.1.1`, `version=0.1.1`.
- **Опубликованный GitHub Release `v0.1.2`** (финальное исправление YouTube Music с ретраем
  bot-check, `https://github.com/thodstein/OmniMusic/releases/tag/v0.1.2`, target commit
  `3bfe37a`, workflow run `52470330725` — **success**):
  - `omnimusic-0.1.2-android-arm64-v8a.apk` — 44 223 916 байт,
    SHA-256 `0cba01e9e59ebd5131b62921c8c588559d23780d451a446fac1631daaaa94e5a`;
  - `omnimusic-0.1.2-windows-x64.zip` — 65 082 634 байт,
    SHA-256 `7cbfc42abf32e53a049208996699014bddd0cc824c23cc93a3902667df3e1647`;
  - `latest.json` (16436 байт), `SHA256SUMS`; `releases/latest/download/latest.json`
    анонимно отдаёт `tag=v0.1.2`.
- Локальные артефакты в `dist/` (gitignored, пересобраны после фикса Windows CMake):
  `omnimusic-0.1.0-android-arm64-v8a.apk` — 42 349 828 байт (`456f81c6…4afc6`),
  `omnimusic-0.1.0-windows-x64.zip` — 65 067 206 байт (`5c769dca…9319e3`), `latest.json`,
  `SHA256SUMS`; APK подписан тем же ключом CN=OmniMusic.
- `cargo xtask apk-size-check` — OK (APK 40.4 MiB, arm64-v8a, обязательные `.so` на месте;
  Windows ZIP 62.1 MiB).
- Windows EXE startup-smoke: локальный ZIP распакован во временную папку, `omnimusic.exe`
  запущен и оставался живым через 8 секунд (PID 15484), затем остановлен; crash-логи не
  появились. Интерактивная проверка UI на Windows 10/11 остаётся ручным шагом.

## 5. Публикация, CI и подпись (2026-12-29)

- **Репозиторий:** `thodstein/OmniMusic` переведён в **public** (`gh repo view --json
visibility` → `PUBLIC`); keystore/`key.properties` в репозиторий не попали (gitignored, аудит
  секретов проходит).
- **GitHub Actions (после public):** раннеры заработали. CI прогон `52447218759` на коммите
  `b388390` — **success** (job `check-all` и job `native-android`: JDK 21, Android SDK/NDK 28.2,
  `cargo ndk`, `gradlew :app:testDebugUnitTest :app:assembleDebug`); CI `52450890999` на
  `e2ae4c2` — **success**; Release `52450897813` на теге `v0.1.0` — **success**;
  CI `52466820986` на `8e14500` — **success**; Release `52466853920` на теге `v0.1.1` —
  **success**.
  Исправления: `native-android` падал на `android-actions/setup-android@v3` (искал несуществующий
  пакет `tools` в sdkmanager) — заменено на предустановленный Android SDK раннера
  (`ci.yml`/`release.yml`); Windows-сборка падала на MSVC 14.52 (VS 18) из-за
  `<experimental/coroutine>` в `audio_service_win` — добавлен define
  `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS` в `app/windows/CMakeLists.txt`.
- **Git-подпись:** сгенерирован локальный ED25519 SSH-ключ подписи
  `~/.ssh/omnimusic_signing_ed25519` (публичная часть и `allowed_signers` — в
  `~/.config/omnimusic/allowed_signers`), git настроен на SSH-подпись
  (`gpg.format=ssh`, `commit.gpgsign=true`, `tag.gpgsign=true`). Коммиты `b388390`, `e2ae4c2`
  и тег `v0.1.0` имеют валидную локальную подпись (`git log --show-signature`,
  `git tag -v v0.1.0` → `Good "git" signature ... ED25519
SHA256:MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`).
  Добавить ключ в GitHub-аккаунт автоматически нельзя: токен `gh` не имеет scope
  `admin:ssh_signing_key`, поэтому на GitHub подпись отображается как unverified.
- **Подпись APK:** релизный APK подписан ключом CN=OmniMusic (SHA-256 сертификата
  `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5`); GitHub Actions
  (`release.yml`) получает keystore из секретов `ANDROID_KEYSTORE_*`.

## 6. Внешние ограничения

- **Android-устройство / DHU / AVRCP 1.6:** не проверялись (нет устройства/DHU).
- **Windows EXE smoke:** startup-smoke пройден (процесс жив 8 с); визуальная приёмка UI и
  файловых диалогов на Windows 10/11 не выполнялась.

## 7. Исправление воспроизведения YouTube Music (0.1.1)

- **Причина:** прежний `YtmSource` не получал `visitorData` и использовал устаревшие клиенты
  (`IOS 19.45.4`, `ANDROID_VR 1.60.19`, `WEB_REMIX` на плеере); YouTube отвечал
  `LOGIN_REQUIRED` (bot check) либо отдавал форматы без прямого `url` (PO token для web).
- **Исправление:** `rust_core/crates/sources/src/ytm.rs` теперь получает/кэширует `visitorData`
  из публичной страницы YouTube Music/YouTube, шлёт player-запросы на
  `www.youtube.com/youtubei/v1/player` с актуальными клиентами `IOS` (21.26.4),
  `IOS_PRODUCER`, `VISIONOS`, `TVHTML5` (Samsung Tizen), `ANDROID_VR` (1.65.10), полным
  набором `X-YouTube-Client-*`/`X-Goog-Visitor-Id`/`Origin`/`Referer`/consent-cookie и
  понятной подсказкой про VPN при bot-check. `config/endpoints_override.json`:
  `innertube_clients = ["WEB_REMIX", "IOS", "VISIONOS", "TVHTML5", "ANDROID_VR"]`.
- **Живая проверка (2026-12-29):** `YtmSource::search_tracks("Daft Punk Get Lucky", 5)` — OK,
  вернулись 5 треков с `youtube` video id; `cargo xtask health-smoke` — поиск YTM OK.
  `resolve_video("4D7u5KF7SP8")` из текущей сети (ротация выходных IP) успешно вернул прямой
  `googlevideo` URL (AAC 137 kbps, mp4, `expire`/`ip`-параметры) после повтора; часть запросов
  YouTube отклоняет `LOGIN_REQUIRED: Sign in to confirm you're not a bot` — это IP/bot-check,
  поэтому добавлены до 3 раундов повтора со свежим `visitorData` и паузой 350 мс.
- **Тесты:** `cargo test -p sources` — 36 тестов PASS, включая контракт клиентов/заголовков,
  извлечение `visitorData`, мок-сервер «GET страницы → visitorData → POST player →
  AudioStreamResult» и ретрай «раунд LOGIN_REQUIRED → свежий visitor → успех»;
  `cargo clippy -p sources --all-targets -- -D warnings` — чисто.

## 8. Релиз 0.2.0 (/max): трекеры, подкасты, экспорт, темы

- **Rust:** новый крейт `trackers` (Last.fm + ListenBrainz, 7 тестов с локальным мок-сервером),
  `sources::podcasts` (iTunes Search + RSS 2.0/Atom, 6 тестов), `export_playlist`
  (M3U8/JSON/CSV, 4 теста); `sources` всего 46 тестов PASS. `core_api` + `uniffi_bridge`
  расширены 16 функциями; `cargo xtask codegen` обновил FRB, UniFFI Kotlin и Drift.
- **Миграция 0004:** `podcast_subscriptions` (feed-метаданные без audio URL) и индекс
  `idx_offline_queue_action`; `db-migration-test` — 4 миграции, 0 issues; native
  `MigrationScriptTest` проверяет синхронность ассетов и отсутствие stream/audio URL.
- **Flutter:** `TrackerController` (авторизация Last.fm, ListenBrainz validate, now-playing,
  scrobble, офлайн-очередь + flush, similar tracks, love), `PodcastsController`/`PodcastsPage`
  (поиск, подписки, лента, play), экспорт плейлистов в Tools, темы AMOLED/Dark/Light/System и
  5 акцентов; интеграция в `PlayerController` (`PlaybackKind.podcast`, хуки скробблинга).
  `flutter analyze --no-pub` — No issues; `flutter test --no-pub` — 42 теста PASS
  (новый `release_0_2_test.dart` — 6 тестов: правила скробблинга, темы/настройки, миграция
  0004, трекеры + очередь, подкасты + play, сохранение настроек).
- **Native Android:** `OmniCore` обёртки всех новых UniFFI-методов; `TrackerRuntime.kt`
  (`ScrobblePolicy`, `TrackerPrefs`, `NativeScrobbleTracker` с офлайн-очередью);
  `PlaybackService` шлёт now-playing/scrobble; `TrackerSettingsSection` и `PodcastsSection`
  в Tools; `OmniDatabase` получил podcast/offline-queue методы. `cargo ndk ... uniffi_bridge
--release` + `gradlew :app:testDebugUnitTest :app:assembleDebug` — BUILD SUCCESSFUL;
  JVM-тестов 24 (5+3+11+5), 0 failures.
- **Конфиг/маршрутизация:** `lastfm`/`listenbrainz` meta и суффиксы в `eu_proxy_suffixes`;
  `app/assets/endpoints_override.json` синхронизирован.
- **Релиз:** версия `0.2.0` (Flutter `0.2.0+4`, native versionCode 4, Rust workspace `0.2.0`);
  коммит `11f62b3`, подписанный тег `v0.2.0`, GitHub Release
  https://github.com/thodstein/OmniMusic/releases/tag/v0.2.0 (workflow `52563967307` —
  **success**: verify → android-arm64 + windows-x64 → publish-release; CI `52563932957` на
  `11f62b3` — **success**: `check-all` + `native-android`):
  - `omnimusic-0.2.0-android-arm64-v8a.apk` — 44 411 015 байт,
    SHA-256 `c012a2fe68b2316e75de88b994e80590c50f57d85366893922f604fc61ce5ea0`;
  - `omnimusic-0.2.0-windows-x64.zip` — 65 424 941 байт,
    SHA-256 `46e5fd72cb46df7f1537cc7a7b1a4fad19ea402a7b916b858839e205753d9cba`;
  - `latest.json` (19888 байт), `SHA256SUMS`; `releases/latest/download/latest.json`
    анонимно отдаёт `tag=v0.2.0`. Скачанный APK проверен `apksigner verify --print-certs`:
    CN=OmniMusic, SHA-256 сертификата
    `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5`;
    SHA-256 совпадает с `latest.json`.
- **Health-smoke (живой, 2026-12-30):** Deezer, iTunes Search, LRCLIB, Radio Browser SRV/API и
  YouTube Music InnerTube — все **OK**; iTunes podcast search (`media=podcast`) возвращает
  `feedUrl` (проверено вручную, `anchor.fm`).

## 9. Релиз 0.3.0 (/max, продолжение)

- **Last.fm/ListenBrainz:** `trackers::clean_scrobble_metadata` (regex-правила, `strip_featuring`,
  `first_artist`, 3 новых теста; всего 10 тестов `trackers`), batch-импорт очереди LB
  (`listenbrainz_submit_batch` / `listenbrainz_submit_batch_json`), экспорт/импорт очереди и
  настроек в `TrackerController`, «Люблю»/похожие треки в Tools/Player, фоновый flush при старте.
- **Подкасты:** `export_opml`/`parse_opml` (Rust round-trip + дубли), `download_episode`
  (атомарная загрузка, mock-сервер), миграция `0005` `podcast_episode_state` (без audio URL),
  OPML/скачивание/«прослушано» в Flutter, native `podcastDownloadEpisode` + эпизод-состояние.
  `sources` — 50 тестов PASS.
- **Плейлисты:** `export_radio_m3u`, страница `/playlists` (создание/reorder/удаление/экспорт
  M3U8/JSON/CSV, сохранение очереди, экспорт избранного/радио), «Добавить в плейлист» в плеере.
- **Wrapped 2.0:** `WrappedStats.top_albums`, периоды 7/30/365/всё, heatmap и daily counts в UI.
- **Оформление:** палитра из обложки (`ArtworkPaletteController`), плотность/анимации/фон плеера
  в Settings, native `NativeThemeState` + `ThemeSettingsSection` (AMOLED/Dark/Light/System,
  5 акцентов).
- **Гейты (2026-12-30):** `cargo xtask check-all` — **19/19 PASS**; `flutter analyze --no-pub` —
  No issues; `flutter test --no-pub` — **48 тестов PASS** (`release_0_3_test.dart` 6);
  `db-migration-test` — 5 миграций, 0 issues; `gms-audit` — OK; `health-smoke` — все источники OK;
  native `cargo ndk ... uniffi_bridge --release` + `gradlew :app:testDebugUnitTest
:app:assembleDebug` — BUILD SUCCESSFUL, JVM-тестов 24 (5+3+11+5), 0 failures.
- **Релиз:** версия `0.3.0` (Flutter `0.3.0+5`, native versionCode 5, Rust workspace `0.3.0`);
  коммит `b05c98d`, подписанный тег `v0.3.0`, GitHub Release
  https://github.com/thodstein/OmniMusic/releases/tag/v0.3.0 (workflow `52608449712` —
  **success**: verify → android-arm64 + windows-x64 → publish-release; CI `52608422773` на
  `b05c98d` — **success**: `check-all` + `native-android`):
  - `omnimusic-0.3.0-android-arm64-v8a.apk` — 44 948 366 байт,
    SHA-256 `519f8a3e54cbf59f7e7e232c31008e458ce4a58ff82fa6b756b9a6246827a95a`;
  - `omnimusic-0.3.0-windows-x64.zip` — 66 034 279 байт,
    SHA-256 `3a5bdb8a59e731ea6a86cbcc30482c5e19af90d13b035e5e5b0f4d8664ab3659`;
  - `latest.json` (23640 байт), `SHA256SUMS`; `releases/latest/download/latest.json`
    анонимно отдаёт `tag=v0.3.0`. Скачанный APK проверен `apksigner verify --print-certs`:
    CN=OmniMusic, SHA-256 сертификата
    `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5`;
    SHA-256 совпадает с `latest.json`.

## 10. Релиз 0.4.0 (рабочий плеер, публичные ключи, fail-closed VPN, паритет native)

### 10.1. Диагностика и исправления (2026-12-31)

- **Живые пробы до исправлений:** `ytm_resolve` для `IOS 21.26.4` всё чаще возвращал
  `LOGIN_REQUIRED`/cipher-only; каскад повторял резолв и Smart Replace перебирал до 12 кандидатов
  × 5 источников; повторные player-запросы за минуту вызывали бот-чек YouTube по IP.
- **YTM:** первым клиентом `IOS 20.10.4` (проверено curl: `status=OK`, 5 direct audio formats,
  206 `audio/mp4`); `key=` в `/player`; глобальный visitor-кэш; 1 ретрай с новым visitor;
  `core_models::stream_cache` (TTL 10 мин, 128 записей, ранний сброс по `expires_at_ms`), ключ
  `ytm:<video>:<bitrate>:<mode>:<port>` общий для `ytm_resolve` и `CachingYtmSource` каскада;
  Smart Replace — не более 3 кандидатов, провайдеры с bot-check отключаются.
- **Flutter:** `resolvePlaybackProxy` (`classifyRoute` → `http://127.0.0.1:<port>` для `viaProxy`,
  иначе без прокси; VPN без порта → ошибка fail-closed); ошибки снимка → `PlayerState.error`,
  сессия/трекер только после старта, один авто-повтор, `retryCurrent()`, MiniPlayer с кнопкой
  «Повторить»; обложки через `HttpClient.findProxy`; радио-плейлисты через `radioResolvePlaylist`;
  SnackBar ошибок в поиске; VPN-заголовок «нет узла» и переход на `/vpn` без узлов.
- **Native Android:** `PlaybackRouting.kt` (route/headers/expiry/playlist/local-uri helpers,
  `StreamHeaderRegistry`), `PlaybackDataSourceFactory.kt` (`DefaultDataSource` + OkHttp прокси
  `127.0.0.1:<port>` + `ResolvingDataSource`), `LibraryItemCodec.kt` (без http URL в персистенции,
  `localPath` только `file://`), `PlaybackService` ре-резолвит удалённые треки через
  `resolveCatalogTrack`/`resolveYtm`, разрешает `.m3u/.m3u8/.pls`, `onSearch` только результаты,
  `onPlayFromSearch` играет первый результат; `PublicKeys.kt`/`VpnPreferences.kt`; OPML UI и
  «Добавить в плейлист»; UniFFI `NativeStreamResult.headers`/`sponsorblockSkipRanges`.
- **VPN/маршрутизация:** `generate_singbox_config(Auto, no node)` → outbound `block`,
  EU-правило → `block`, РФ → `direct`, `ip_is_private` → `direct`, final `block`;
  `validate_loopback_only_config` проходит; `SplitRouter` unknown не-локальный → proxy,
  LAN/loopback → direct, хосты `meta.*` по `route`; `VpnSettings` из hot-reloadable конфига.
  Живой прогон sidecar (`sing-box.exe run -c cfg`, порт 18080): listener только
  `127.0.0.1:18080`; `radiorecord.hostingradio.ru` через `-x http://127.0.0.1:18080` → HTTP 200
  `audio/aac`; `music.youtube.com` через прокси → обрыв TLS (block), утечки direct нет.
- **Публичные ключи:** `config/public_keys.json` (Last.fm key/secret — Metrolist F-Droid,
  AcoustID key — Harmony F-Droid, InnerTube web key); `core_models::public_keys` + fallback в
  `core_api`/`uniffi_bridge`; `public_api_keys_json` (FRB/UniFFI); Flutter `PublicKeys` с тестом
  соответствия JSON; native `PublicKeys.kt`; пользовательские токены/пароли — только secure storage.
  `audit:secrets` допускает публичный Google-ключ при маркере `audit:allow-public-key` в файле
  (JSON-каталог нельзя комментировать построчно) — добавлен тест аудита.

### 10.2. Гейты (2026-12-31, до релиза)

- **`cargo xtask check-all`:** **19/19 PASS** (`check-all: ALL PASSED`), в т.ч. `audit:secrets`,
  `audit:url-policy`, `audit:structure`, `audit:gms-free`, `db:migrations`; Rust — **218 тестов**
  (42 бинарника): `core_models` 10, `network` 10, `vpn_engine` 20, `resolver` 6, `sources` 51,
  `core_api` 8, `uniffi_bridge` 5, `trackers` 10, остальные крейты без регрессий; `sync_server`
  без регрессий.
- **Flutter:** `flutter analyze --no-pub` — `No issues found!`; `flutter test --no-pub` —
  **57 тестов PASS** (`playback_recovery_test.dart` 7, `public_keys_consistency_test.dart`,
  обновлённые `followup_test.dart`/`widget_test.dart`).
- **Native Android:** `cargo ndk -t arm64-v8a -P 26 -o app_android_native/app/src/main/jniLibs
build --manifest-path rust_core/Cargo.toml -p uniffi_bridge --release` — `Finished 'release'`
  (4m 41s); `gradlew.bat :app:testDebugUnitTest :app:assembleDebug --console=plain` —
  **BUILD SUCCESSFUL**; JVM-тестов **38** (5+6+3+11+8+5), 0 failures, 0 errors; `app-debug.apk`
  собран.
- **`cargo xtask db-migration-test`:** `5 migration(s), 2 snapshot(s), 0 issue(s)`.
- **`cargo xtask gms-audit`:** `gms-audit: OK — no unauthorized Google Play Services / Firebase references`.
- **`cargo xtask health-smoke` (живой):** Deezer OK, iTunes OK, LRCLIB OK, Radio Browser SRV+API
  OK (70 969 станций), YouTube Music InnerTube OK — `health-smoke: all live checks OK`.
- **`cargo xtask playback-smoke --query "Daft Punk Instant Crush"` (живой):**
  - YTM search→resolve→audio: `codec=Opus 165kbps; HTTP 206 content-type=audio/webm bytes=65536 magic=webm/ebml`;
  - Catalog→cascade→audio: `via youtube (Opus, 165kbps); HTTP 206 content-type=audio/webm bytes=65536 magic=webm/ebml`;
  - Radio stream→audio: `Radio Record: HTTP 200 content-type=audio/aac bytes=18672 magic=mp3/aac-adts`;
  - итог: `playback-smoke: search -> resolve -> audio bytes OK on every stage`.
- **`cargo xtask apk-size-check` (скачанные релизные ассеты):** APK 44 973 950 байт (≤ 220 MiB,
  только `arm64-v8a`, обязательные `.so` на месте), Windows ZIP 66 062 668 байт (63.0 MiB,
  37 записей, `omnimusic.exe=true sing-box.exe=true`) — `apk-size-check: OK`.

### 10.3. Релиз 0.4.0

- **Версия:** Flutter `0.4.0+6`, native Android versionCode 6 / versionName 0.4.0, Rust workspace
  `0.4.0`; новых миграций нет (schema v5).
- **Git:** коммит `c118c45b7b1d1905b06fe5c4e1db1ce9395dee15` в `main`, подписанный тег `v0.4.0`
  (`Good "git" signature ... ED25519 SHA256:MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`).
- **CI:** run `52797895294` на `c118c45` — **success**: job `check-all` success,
  job `native-android` success.
- **Release workflow:** run `52797904995` по тегу `v0.4.0` — **success**:
  verify → android-arm64 + windows-x64 → publish-release.
  GitHub Release https://github.com/thodstein/OmniMusic/releases/tag/v0.4.0
  (`latest.json` 29 920 байт, анонимно отдаёт `tag=v0.4.0`, `version=0.4.0`):
  - `omnimusic-0.4.0-android-arm64-v8a.apk` — 44 973 950 байт,
    SHA-256 `af35c7b055ff0d762829e5ea696b947667f7aab1141d95d17bb7198c02af4aa8`;
  - `omnimusic-0.4.0-windows-x64.zip` — 66 062 668 байт,
    SHA-256 `a3c632aac90e03f274e0193a36968268ad9af084240d89516421f7783b3ccc63`;
  - `SHA256SUMS` совпадает с `latest.json` и фактическими хешами анонимно скачанных файлов;
  - APK проверен `apksigner verify --print-certs`: `CN=OmniMusic, OU=Personal, O=OmniMusic,
L=Local, ST=Local, C=RU`, SHA-256 сертификата
    `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5` (тот же релизный ключ).

## 11. Релиз 0.5.0 (плеер без VPN, единый поиск, волна 2.0, редизайн; 2026-12-31)

### 11.1. Живая диагностика (до исправлений)

- На рабочей машине (РФ, без VPN-узла) `https://music.youtube.com` — таймаут (12 с, HTTP 000),
  `https://soundcloud.com` — таймаут (8 с), `https://musicbrainz.org` — таймаут (8 с);
  `api.deezer.com`, `itunes.apple.com`, `cdnt-preview.dzcdn.net`, Radio Record — HTTP 200.
- `cargo xtask playback-smoke` до исправлений: `YTM search->resolve->audio` FAIL (timeout),
  `Catalog->cascade->audio` FAIL за **104,8 с** (перебор клиентов YTM + SoundCloud + каталога с
  таймаутами 15 с и без рабочего резерва), только радио OK. В приложении: поиск YTM падал,
  каталог не играл; «Моя волна» собирала «Popular Music» (мусорные одноимённые треки) и настройки
  не сохранялись; в UI не было обложек, волна/плеер выглядели сырыми.
- Дополнительно найдено: `radio recording`/`downloads`/`podcast download` использовали
  `NetworkClient::get_with_headers` с общим таймаутом 15 с (обрыв длинных потоков);
  `smtc_windows` не инициализировался из-за несовпадения codegen-версии FRB (2.11.1 vs 2.13.0);
  базовый `TextTheme` тёмной темы был взят из `.black` (тёмный текст на тёмном фоне).

### 11.2. Исправления и живая проверка

- **Каскад:** добавлен `sources::preview::PreviewSource` (Deezer/iTunes 30-сек превью) после
  SoundCloud; `ytm.rs`: таймаут 4 с, 3-минутный egress-cooldown (сброс при `vpn_start`),
  tokenless-раунд без visitor-страницы, ретрай с visitor только при bot-check, заголовки
  Origin/Referer к `googlevideo`; `soundcloud.rs`: cooldown; `meta_aggregator`: таймауты
  провайдеров (Deezer/iTunes 4 с, MusicBrainz 2.2 с, YTM 3.5 с); `resolver`: `StreamValidator` —
  каскад проверяет URL Range-запросом и при 403/410 переходит к следующему источнику
  (`resolve_with_smart_replace_validated`, используется в `resolve_track`/`download_track`/UniFFI).
- **Потоки:** `NetworkClient::streaming_client_for_url` + `get_stream_with_headers` (без общего
  таймаута) подключены к записи радио, `downloader::stream_to_file`, `PodcastClient::download_episode`.
- **Живой `cargo xtask playback-smoke --query "Daft Punk Around The World"` (2026-12-31):**
  - `[OK] Catalog->cascade->audio (7535 ms) — Daft Punk - Around the World via youtube_video
(Opus, 211kbps); HTTP 206 content-type=audio/webm bytes=65536 magic=webm/ebml`;
  - предыдущий прогон в той же сети (когда YTM-URL отдавал 403): `via preview (Mp3, 128kbps);
HTTP 206 content-type=audio/mpeg bytes=65536 magic=mp3/aac-adts` — валидатор каскада
    отбрасывает мёртвые ссылки и переходит на превью;
  - `[BLOCK] YTM direct (optional)` — прямой YTM URL в этой сети отдал 403/бот-чек (не ошибка,
    при включённом VPN работает полный трек);
  - `[OK] Radio stream->audio — Radio Record: HTTP 200 content-type=audio/aac bytes=24209
magic=mp3/aac-adts`.
- **E2E `app/integration_test/playback_live_test.dart` на Windows (реальные Rust + mpv + SQLite):**
  - `E2E CATALOG PLAYBACK OK: source=preview ... playing position=2210ms duration=29988ms
format=floatp rate=44100`;
  - `E2E RADIO PLAYBACK OK: Radio Record playing position=2111ms duration=19272ms`;
  - `E2E WAVE PLAN OK: tracks=33 candidates=33 reason=mood=Energetic, discovery=0.50 ...`;
  - `E2E WAVE PLAYBACK OK: playing position=4811ms`;
  - `E2E YTM DIRECT BLOCKED (expected without VPN): ...` — ожидаемо для РФ без узла.
- **Визуальная приёмка на Windows (1400×900, скриншоты):** десктопный shell с сайдбаром,
  панелью «Сейчас играет» и нижним доком; запуск «Слушать волну» с главной реально играет
  треки с обложками (Daft Punk — «Face to Face» и др.), плеер с ambient-фоном из обложки и
  вкладками, радио-сетка с логотипами/монограммами, библиотека/поиск/волна обновлены.
  Скриншоты: home, playing, radio, wave, player (хранятся вне репозитория).

### 11.3. Гейты (2026-12-31, до релиза)

- **`cargo xtask check-all`:** **19/19 PASS** (`check-all: ALL PASSED`); Rust — **222 теста**
  (42 бинарника): `sources` 55 (preview 4, YTM-тесты обновлены), `core_models` 10, `network` 10,
  `vpn_engine` 20, `resolver` 6, `core_api` 8, `uniffi_bridge` 5, `trackers` 10, `meta_aggregator` 5,
  `downloader` 8, `dsp` 8, `radio_engine` 9, `sync_engine` 6, `wave_engine` 8, `updater` 6,
  `lyrics` 5, `chords_provider` 4, `sync_server` 22; clippy/fmt — чисто.
- **Flutter:** `flutter analyze --no-pub` — `No issues found!`; `flutter test --no-pub` —
  **82 теста PASS** (`desktop_shell_test` 2, `ui_redesign_test` 6, `backup_lyrics_test` 10,
  `audio_engine_sanitize_test` — редакция подписанных URL в ошибках плеера, обновлённые
  `followup_ui_test`/`widget_test`/`followup_test`).
- **Native Android:** `cargo ndk -t arm64-v8a -P 26 -o app_android_native/app/src/main/jniLibs
build --manifest-path rust_core/Cargo.toml -p uniffi_bridge --release` — успешно;
  `gradlew.bat :app:testDebugUnitTest :app:assembleDebug --console=plain` — BUILD SUCCESSFUL,
  JVM-тестов 38, 0 failures (см. ниже).
- `cargo xtask db-migration-test` — 5 миграций/0 issues; `gms-audit` — OK; `health-smoke` (живой)
  — все источники OK.
- Новый app-икон (градиент violet→teal + белая волна) в Android mipmap (48…192 px) и
  Windows `app_icon.ico` (16…256 px).
- Патч `app/packages/smtc_windows`: codegen-версия FRB выровнена 2.11.1 → 2.13.0; лог запуска
  больше не содержит `Windows SMTC unavailable`.

### 11.4. Релиз 0.5.0

- **Версия:** Flutter `0.5.0+7`, native Android versionCode 7 / versionName 0.5.0, Rust workspace
  `0.5.0`; новых миграций нет (schema v5).
- **Git:** коммит `fb831267d6f294063da27b681a2504b745cbcec4` в `main`, подписанный тег `v0.5.0`
  (`Good "git" signature ... ED25519 SHA256:MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`).
- **CI:** run `52903892079` на `fb83126` — **success**: job `check-all` success,
  job `native-android` success.
- **Release workflow:** run `52903897705` по тегу `v0.5.0` — **success**:
  verify → android-arm64 + windows-x64 → publish-release.
  GitHub Release https://github.com/thodstein/OmniMusic/releases/tag/v0.5.0
  (`latest.json` 39 939 байт, анонимно отдаёт `tag=v0.5.0`, `version=0.5.0`):
  - `omnimusic-0.5.0-android-arm64-v8a.apk` — 45 158 978 байт (43.1 MiB),
    SHA-256 `bdec137815f12944760b9a86ddd0aa9c6c6b933990b9b06a029923573bb3d967`;
  - `omnimusic-0.5.0-windows-x64.zip` — 66 254 622 байт (63.2 MiB),
    SHA-256 `2f6926447443870631d297a8e98cdd9e5f5e49fc382f6bad83c0940078700ac3`;
  - `SHA256SUMS` совпадает с `latest.json` (`assets.android_arm64`/`assets.windows_x64`: file, size,
    sha256) и фактическими хешами анонимно скачанных файлов;
  - APK проверен `apksigner verify --print-certs`: `CN=OmniMusic, OU=Personal, O=OmniMusic,
L=Local, ST=Local, C=RU`, SHA-256 сертификата
    `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5` (тот же релизный ключ);
  - `cargo xtask apk-size-check --apk … --windows-zip …` по скачанным ассетам: APK 43.1 MiB
    (88 записей, ABIs: `arm64-v8a`, обязательные libs OK), Windows ZIP 63.2 MiB (37 записей,
    `omnimusic.exe=true sing-box.exe=true`) — `apk-size-check: OK`.

## 12. Хотфикс 0.5.1 — подпись APK V1+V2+V3 для Huawei/HarmonyOS (2026-12-31)

### 12.1. Диагностика

- Сообщение пользователя: на Huawei P70 Pro APK 0.5.0 не устанавливается, установщик пишет
  «В ходе анализа в установочном пакете не обнаружены сертификаты».
- `apksigner verify --verbose --print-certs omnimusic-0.5.0-android-arm64-v8a.apk`:
  - `Verified using v1 scheme (JAR signing): false`
  - `Verified using v2 scheme (APK Signature Scheme v2): true`
  - `Verified using v3 scheme (APK Signature Scheme v3): false`
  - `Signer #1 certificate DN: CN=OmniMusic, ...`, SHA-256 `b7591ce3…35d5`, RSA 2048.
    Сертификат и ключ в порядке — APK подписан только схемой V2.
- Причина: при `minSdk 26` Android Gradle Plugin по умолчанию отключает JAR-подпись (V1),
  оставляя V2; анализатор пакетов Huawei/HarmonyOS берёт сертификат из V1 (`META-INF/*.SF` +
  `*.RSA`), поэтому сообщает «сертификаты не обнаружены». Проверка воспроизведена новым гейтом:
  `cargo xtask apk-size-check --apk …0.5.0….apk` → `FAIL … missing required signature scheme(s):
v1 (JAR), v3 (found v1=false v2=true v3=false)`.
- Замечание по устройству: на HarmonyOS 5 (NEXT) установка APK не поддерживается в принципе
  (только HAP) — исправление решает проблему на EMUI 14 / HarmonyOS 4.x (P70 Pro с Android-совместимостью).
  Если телефон уже обновлён до HarmonyOS 5, нужен нативный HAP-клиент — вне 0.5.1.

### 12.2. Исправления

- `app/android/app/build.gradle.kts` и `app_android_native/app/build.gradle.kts`: в `release`
  signingConfig добавлены `enableV1Signing = true`, `enableV2Signing = true`,
  `enableV3Signing = true` — APK/сборка подписываются V1 (JAR) + V2 + V3.
- `tools/xtask/src/commands/apk_size_check.rs`: добавлены `ApkSignatures` (V1 по `META-INF`
  `*.SF` + `*.RSA/*.EC/*.DSA`, V2/V3/V3.1 по ID в APK Signing Block), разбор EOCD и APK
  Signing Block, обязательность V1+V2+V3 в `check_apk` (используется `build-release`),
  вывод `signature schemes: v1(JAR)=… v2=… v3=…`; 6 юнит-тестов, включая отказ для V2-only и
  отсутствия V3, и корректный разбор синтетического signing block.
- `.github/workflows/release.yml`: шаг `Verify APK signature` вызывает
  `apksigner verify --verbose --print-certs` и требует `true` для v1 (JAR), v2 и v3.
- Версии: Flutter `0.5.1+8`, native Android versionCode 8 / versionName 0.5.1, Rust workspace
  `0.5.1`, `kBackupAppVersion = 0.5.1`; миграций нет (schema v5).

### 12.3. Проверки (до релиза)

- **`cargo xtask check-all`:** **19/19 PASS** (`check-all: ALL PASSED`); Rust — **225 тестов**
  (включая 20 тестов `xtask`, из них 6 `apk_size_check`), Flutter — **82 теста PASS**
  (`00:35 +82: All tests passed!`), `flutter analyze` — `No issues found!`.
- **Гейт подписи на старом APK 0.5.0:** `cargo xtask apk-size-check --apk …0.5.0….apk` →
  `FAIL … missing required signature scheme(s): v1 (JAR), v3 (found v1=false v2=true v3=false)`
  — проблема воспроизведена и заблокирована.
- **Локальная релизная сборка 0.5.1** (`flutter build apk --release --target-platform
android-arm64 --split-per-abi`, релизный keystore): 43.1 MiB;
  `apksigner verify --verbose --print-certs --min-sdk-version 23`:
  - `Verified using v1 scheme (JAR signing): true`
  - `Verified using v2 scheme (APK Signature Scheme v2): true`
  - `Verified using v3 scheme (APK Signature Scheme v3): true`
  - `Signer #1 certificate DN: CN=OmniMusic, ...`, SHA-256 `b7591ce3…35d5` (прежний ключ).
    Важно: без `--min-sdk-version 23` apksigner при `minSdk 26` пропускает проверку V1 и печатает
    `v1 ... false`, поэтому в `release.yml` добавлен именно этот флаг.
- **`cargo xtask apk-size-check` на локальном APK 0.5.1:**
  `signature schemes: v1(JAR)=true v2=true v3=true v3.1=false`, `required arm64 libs: OK`,
  `apk-size-check: OK`.

### 12.4. Релиз 0.5.1

- **Git:** коммит `6f01c41899c26600fd06c23d917ee1e5ea7609ed` в `main`, подписанный тег `v0.5.1`
  (`Good "git" signature ... ED25519 SHA256:MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`).
- **CI:** run `52913843693` на `6f01c41` — **success**: job `check-all` success,
  job `native-android` success.
- **Release workflow:** run `52913850341` по тегу `v0.5.1` — **success**:
  verify → android-arm64 + windows-x64 → publish-release.
  GitHub Release https://github.com/thodstein/OmniMusic/releases/tag/v0.5.1
  (`latest.json` 41 963 байт, анонимно отдаёт `tag=v0.5.1`, `version=0.5.1`):
  - `omnimusic-0.5.1-android-arm64-v8a.apk` — 45 168 961 байт (43.1 MiB),
    SHA-256 `b7f65617f7be2197f973cc13989462e47ac2fbae4ac4eaaf23ed61bd8b196f7b`;
  - `omnimusic-0.5.1-windows-x64.zip` — 66 254 461 байт (63.2 MiB),
    SHA-256 `941d49c80572b3f1eaf4b239e76402a5e27cc13337db04ab3d04fbd2c75e95ce`;
  - `SHA256SUMS` совпадает с `latest.json` и фактическими хешами анонимно скачанных файлов;
  - `apksigner verify --verbose --print-certs --min-sdk-version 23` на скачанном APK:
    `Verified using v1 scheme (JAR signing): true`, `v2 ...: true`, `v3 ...: true`,
    `Signer #1 certificate DN: CN=OmniMusic, ...`, SHA-256
    `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5` (тот же ключ);
    `aapt dump badging`: `versionCode='2008' versionName='0.5.1'`, `sdkVersion:'26'`;
  - `cargo xtask apk-size-check` по скачанным ассетам: APK 43.1 MiB (91 запись, ABIs:
    `arm64-v8a`, `signature schemes: v1(JAR)=true v2=true v3=true`, libs OK), Windows ZIP
    63.2 MiB (37 записей, `omnimusic.exe=true sing-box.exe=true`) — `apk-size-check: OK`.

## 13. Релиз 0.6.0 — полный редизайн, полные треки, настройки волны (2026-12-31)

### 13.1. Диагностика на реальном устройстве (Huawei Pura 70 Pro, HBN-L29, EMUI 14.2, Android 12)

- Устройство подключено по adb; установлен APK 0.5.1 (`versionName 0.5.1`, `versionCode 2008`).
- Живая проверка показала: поиск возвращает 30 треков с обложками; тап по треку запускает
  воспроизведение (через 30-сек превью), MediaSession и foreground-уведомление работают
  (`PlaybackState state=2`, `AudioService` foreground, `AudioTrack` активен), радио играет.
- Найдено и исправлено:
  - музыка обрывалась на 30 с: YTM-URL отдавал HTML/403 (старый валидатор принимал 200 HTML),
    а SoundCloud/превью перекрывали Bandcamp; исправлено (см. 13.2);
  - `MainActivity : FlutterActivity` заставлял `audio_service` поднимать второй FlutterEngine и
    запускать `main()` дважды (гонка миграций SQLite); теперь `AudioServiceActivity`;
  - R8-шринкер вырезал drawable `audio_service_*`/`ic_omni_*` (падение `setState`); добавлен
    `res/raw/keep.xml` и монохромный `drawable/ic_stat_omni`;
  - `_cacheCover` на Android блокировал старт `_engine.play` на загрузке обложки; кэш вынесен в
    фон (`updateArtwork` обновляет artwork после старта);
  - VPN на Android не мог создать временную папку (`std::env::temp_dir()`); добавлен
    `vpn_set_temp_dir` → `getTemporaryDirectory()`; `saveNodes`/`refreshAndSelectFastest`
    гарантируют `initialize()`;
  - не запрашивался `POST_NOTIFICATIONS` на Android 13+ — добавлен запрос при инициализации
    аудио-сервиса.
- Переключение треков не работало, потому что все списки (поиск, медиатека, главная) вызывали
  `playItem` с одним треком; теперь очередь строится из всего списка с выбранного индекса
  (поиск, медиатека, недавние/волна/избранное/радио на главной, радио, плейлисты) — next/prev и
  автопереход работают.

### 13.2. Полные треки и источники

- `rust_core/crates/sources/src/ytm.rs`:
  - клиенты в порядке `VISIONOS 0.1` → `IOS_PRODUCER` → `ANDROID_VR` → `IOS` → `VISIONOS 1.02`
    → `TVHTML5` (протокол Metrolist `docs/innertube.md` и YumaPlayer `YouTubeClient.kt`);
  - visitor из `https://music.youtube.com/sw.js_data` (фолбэк — HTML), передаётся в round 0;
  - заголовки: `X-YouTube-Client-Name/Version`, `X-Goog-Api-Format-Version: 1`, `X-Goog-Visitor-Id`,
    `Origin`/`Referer`/`X-Origin` только для web-клиентов (TV), native-клиенты без Origin;
  - `cver` в googlevideo URL патчится под клиент; muxed `video/mp4` itag 18 принимается как
    полный AAC-фолбэк;
  - отсечение preview-форматов (`approxDurationMs` ≤ min(90 c, 90 % `lengthSeconds`));
  - HTTP 403 с HTML «automated queries» → пауза 30 с (вместо 3 мин) и понятная ошибка; бот-чек
    (`LOGIN_REQUIRED`/unusual traffic) → обновление visitor и повторный раунд;
  - таймаут InnerTube 8 с.
- `rust_core/crates/sources/src/soundcloud.rs`: браузерные `User-Agent`/`Accept`/`Referer` на API
  и транскодингах и в заголовках потока, `client_id` с TTL 30 мин и переоткрытием при 401/403,
  выбор лучшего progressive-транскодинга с битрейтом из API, `expires_at_ms`.
- `rust_core/crates/core_api/src/api.rs`: `PreviewSource` перенесён в конец каскада (после
  `BandcampSource`); `HttpStreamValidator` отклоняет HTML/JSON content-type и HTML/JSON префикс
  тела (запрос `Range: bytes=0-1023`), пропуская m3u8/бинарные потоки.
- Тесты: `sources` — **57 тестов** (включая порядок клиентов, `sw.js_data`, `cver`, preview-guard,
  bot-check раунд); `core_api` — 9; `vpn_engine` — 8.

### 13.3. Дизайн и функциональность

- Шрифт **Poppins** (OFL, `app/assets/fonts/Poppins-*.ttf`, `OFL.txt`) подключён в `theme.dart`
  для всей темы; динамическая палитра из обложки включена по умолчанию
  (`AppSettings.paletteFromArtwork = true`), извлечение палитры работает на всех платформах;
  добавлен `AuroraBackdrop` (радиальный aurora-градиент от цвета обложки) в shell; хелперы
  `OmniPalette` (vivid/shift/aurora/heroGradient/glow) в `omni_tokens.dart`.
- Переработаны все экраны (Poppins-типографика, glass-карточки 24–28, градиенты, крупные
  обложки, скелетоны): главная, волна, поиск (+ жанровые плитки, рецентные запросы), медиатека
  (+ вкладка «Избранное» и сердца через `favorites` БД), радио (+ sheet станции, playQueue),
  плейлисты, плеер (ambient-градиент из обложки, крупный арт со свечением, свайп для смены трека,
  избранное из БД, вкладки Плеер/Текст/Очередь, 76-px кнопка), мини-плеер и NowPlayingPanel
  (стеклянные капсулы с градиентом), настройки, DSP, VPN, синхронизация, диагностика (лог в
  bottom sheet + копирование), загрузки, подкасты, инструменты, QR, клипы, HUD, инструменты
  радио, car mode.
- «Моя волна»: все `WaveMood` (`any/energetic/invigorating/calm/focus`), все `VocalMode`
  (`any/instrumental/russian/foreign`), `discoveryRatio` 0–0.8, окно истории 24/72/168 ч,
  исключённые исполнители (диалог + чипы + исключение из очереди, персист в `wave.exclude_artists`),
  6 пресетов, анимированный эквалайзер, очередь с «Показать все», сохранённые расширенные
  разделы (Wrapped/BPM/радар/плейлисты).
- Новые интеграционные проверки: `app/integration_test/header_probe_test.dart` подтверждает, что
  media_kit передаёт `http-headers` (`X-Omni-Test: 1`, `User-Agent: OmniMusic/probe` доходят до
  сервера).

### 13.4. Проверки и релиз

- **`cargo xtask check-all`:** **19/19 PASS** (`check-all: ALL PASSED`); Rust — **229 тестов**
  (включая 20 `xtask`, из них 6 `apk_size_check`): `sources` 57 (YTM-клиенты, `sw.js_data`,
  `cver`, preview-guard, bot-check), `core_api` 21, `vpn_engine` 8 (включая
  `creates_temp_dir_under_writable_base`), остальные крейты без регрессий; Flutter —
  **82 теста PASS** (`All tests passed!`), `flutter analyze --no-pub` — `No issues found!`.
- **Android release APK (локальная сборка с релизным keystore):**
  `aapt2 dump badging`: `versionCode='2009' versionName='0.6.0'`, `sdkVersion:'26'`;
  `aapt2 dump resources` содержит `drawable/audio_service_fast_forward|...|stop`,
  `drawable/ic_omni_*` и `ic_stat_omni` (keep-правила работают под R8);
  `cargo xtask apk-size-check --apk … --skip-windows`:
  `signature schemes: v1(JAR)=true v2=true v3=true`, `required arm64 libs: OK`,
  43.7 MiB, 138 записей, только `arm64-v8a`.
- **Windows:** `flutter build windows --release` — успешно; визуальная проверка на 1280×720
  (Poppins, динамический градиентный hero, стеклянные пилюли, сайдбар, панель «Сейчас играет»,
  VPN-страница в новом стиле); `integration_test/header_probe_test.dart` на Windows подтвердил
  передачу `http-headers` в libmpv (`user-agent: OmniMusic/probe`, `x-omni-test: 1`).
- **Релиз:** см. 13.5.

### 13.5. Релиз 0.6.0

- **Git:** коммит `6f6f2850714ad30c6f16a62cbc3dfa5e540bfda7` в `main`, подписанный тег `v0.6.0`
  (`Good "git" signature ... ED25519 SHA256:MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`).
- **CI:** run `52939580564` на `6f6f285` — **success**: job `check-all` success,
  job `native-android` success.
- **Release workflow:** run `52939585739` по тегу `v0.6.0` — **success**:
  verify → android-arm64 + windows-x64 → publish-release.
  GitHub Release https://github.com/thodstein/OmniMusic/releases/tag/v0.6.0
  (`latest.json` 46 720 байт, анонимно отдаёт `tag=v0.6.0`, `version=0.6.0`):
  - `omnimusic-0.6.0-android-arm64-v8a.apk` — 45 832 888 байт (43.7 MiB),
    SHA-256 `08410275819d7d5225c7a5540606c57700e8dee71eed013b6fb2ee18c60be7e7`;
  - `omnimusic-0.6.0-windows-x64.zip` — 66 918 647 байт (63.8 MiB),
    SHA-256 `a9225237e90b031703c93b0a1756749aab5c12ae1708a9c022834bd43b35adf8`;
  - `SHA256SUMS` совпадает с `latest.json` и фактическими хешами анонимно скачанных файлов;
  - `apksigner verify --verbose --print-certs --min-sdk-version 23` на скачанном APK:
    `Verified using v1 scheme (JAR signing): true`, `v2 ...: true`, `v3 ...: true`,
    `Signer #1 certificate DN: CN=OmniMusic, ...`, SHA-256
    `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5` (тот же ключ);
    `aapt2 dump badging`: `versionCode='2009' versionName='0.6.0'`, `sdkVersion:'26'`;
    в ресурсах APK присутствуют `drawable/audio_service_stop`, `drawable/ic_omni_wave`,
    `drawable/ic_stat_omni` (keep-правила работают в релизной сборке);
  - `cargo xtask apk-size-check` по скачанным ассетам: APK 43.7 MiB (138 записей, ABIs:
    `arm64-v8a`, `signature schemes: v1(JAR)=true v2=true v3=true`, libs OK), Windows ZIP
    63.8 MiB (42 записи, `omnimusic.exe=true sing-box.exe=true`) — `apk-size-check: OK`.

## 14. Хотфикс 0.6.1 — автоматическая установка обновлений (2026-12-31)

### 14.1. Диагностика

- Сообщение пользователя: «Обновления не устанавливаются автоматически».
- В `settings_page.dart` поле `latest.json` было пустым: `updaterCheck` шёл через GitHub API
  (`check_github_release`), где `platform_sha256 = None`; кнопка «Скачать обновление» требовала
  SHA-256 и оставалась неактивной.
- После скачивания показывался только путь к файлу: не было шага установки. На Android
  отсутствовали `FileProvider` и intent установки APK; на Windows методы
  `updaterPrepareWindows`/`updaterLaunchWindowsScript` не вызывались из UI; автопроверки при
  запуске не было.

### 14.2. Исправления

- `app/lib/features/updater/update_controller.dart`: `UpdateController`/`updateControllerProvider`
  — проверка по каноническому `latest.json`
  (`.../releases/latest/download/latest.json`), скачивание с проверкой SHA-256, установка:
  Android — `PlatformServices.installAndroidUpdate` (статусы `started`/`permission_required`),
  Windows — `updaterPrepareWindows` + `updaterLaunchWindowsScript` и автоперезапуск через
  PowerShell-скрипт; `retryPendingInstall()` для возврата после выдачи разрешения.
- `app/lib/features/updater/update_prompt.dart`: bottom sheet «Доступно обновление» с changelog,
  статусом, прогрессом и кнопками «Установить»/«Позже»; вызывается из `AppShell` при запуске
  (вне `FLUTTER_TEST`).
- `app/lib/features/shell/app_shell.dart`: `WidgetsBindingObserver` — при `resumed` вызывается
  `retryPendingInstall()`; автопроверка после стартовой инициализации.
- `app/lib/core/platform_services.dart`: `installAndroidUpdate`, `openInstallPermissionSettings`
  (MethodChannel `dev.thodstein.omnimusic/native`); фейки в `app/test/support/fakes.dart`.
- `app/android/app/src/main/kotlin/.../MainActivity.kt`: методы `installUpdate` (FileProvider
  `content://dev.thodstein.omnimusic.updates/...`, ACTION_VIEW,
  `application/vnd.android.package-archive`, проверка `canRequestPackageInstalls()`) и
  `openInstallPermissionSettings` (`ACTION_MANAGE_UNKNOWN_APP_SOURCES`).
- `app/android/app/src/main/AndroidManifest.xml`: provider `androidx.core.content.FileProvider`,
  authority `${applicationId}.updates`, `res/xml/update_paths.xml`.
- `app/lib/features/settings/settings_page.dart`: `_manifest` по умолчанию = канонический URL;
  после скачивания автоматически запускается установка; кнопка `settings-update-install`.
- Версии: Flutter `0.6.1+10`, native 10/0.6.1, Rust `0.6.1`, `kBackupAppVersion = 0.6.1`.

### 14.3. Проверки

- `flutter analyze --no-pub` — `No issues found!`; `flutter test --no-pub` — **84 теста PASS**
  (включая `updater_install_test.dart`: манифест latest.json + SHA-256 + подготовка установщика;
  ошибки проверки не роняют приложение и подавляются в silent-режиме).
- `cargo xtask check-all` — **19/19 PASS** (`check-all: ALL PASSED`); Rust — **229 тестов**,
  Flutter — 84.
- Локальная сборка release APK 0.6.1: `versionCode='2010' versionName='0.6.1'`;
  `aapt2 dump xmltree AndroidManifest.xml` содержит `REQUEST_INSTALL_PACKAGES`,
  `androidx.core.content.FileProvider` с authority `dev.thodstein.omnimusic.updates`;
  `aapt2 dump resources` содержит `xml/update_paths`; `apk-size-check`:
  `signature schemes: v1(JAR)=true v2=true v3=true`, 43.7 MiB, 139 записей, только `arm64-v8a`.

### 14.4. Релиз 0.6.1

- **Git:** коммит `31bb29d0b7f52bf53c629a64084e78b75df44df7` в `main`, подписанный тег `v0.6.1`
  (`Good "git" signature ... ED25519 SHA256:MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`).
- **CI:** run `52952142924` на `31bb29d` — **success** (`check-all`, `native-android`).
- **Release workflow:** run `52952148311` по тегу `v0.6.1` — **success**
  (verify → android-arm64 + windows-x64 → publish-release).
  GitHub Release https://github.com/thodstein/OmniMusic/releases/tag/v0.6.1
  (`latest.json` 49 824 байт, анонимно отдаёт `tag=v0.6.1`, `version=0.6.1`):
  - `omnimusic-0.6.1-android-arm64-v8a.apk` — 45 846 271 байт (43.7 MiB),
    SHA-256 `49716e5cbc90348bdc77f847ea6c9b0eeb233ae969168d50b11184ce107c772d`;
  - `omnimusic-0.6.1-windows-x64.zip` — 66 933 989 байт (63.8 MiB),
    SHA-256 `1ca60e290ede07d0153ef1b7f60dc63b2513a73ae5202a8f302d4f4d837ab5fe`;
  - `SHA256SUMS` = `latest.json` = фактические хеши анонимно скачанных файлов;
  - скачанный APK: `versionCode='2010' versionName='0.6.1'`; в `AndroidManifest` присутствуют
    `REQUEST_INSTALL_PACKAGES`, `androidx.core.content.FileProvider` с authority
    `dev.thodstein.omnimusic.updates`, ресурс `xml/update_paths`;
  - `apksigner verify --verbose --print-certs --min-sdk-version 23`: `v1=true`, `v2=true`,
    `v3=true`; сертификат `CN=OmniMusic` SHA-256 `b7591ce3…35d5`;
  - `cargo xtask apk-size-check`: APK 43.7 MiB (139 записей, `arm64-v8a`, libs OK), Windows ZIP
    63.8 MiB (42 записи, `omnimusic.exe=true sing-box.exe=true`) — `apk-size-check: OK`.

## 15. Релиз 0.7.0 — экосистема и закрытие ограничений (2026-12-31)

### 15.1. Что сделано

- **YTM (WS2):** `rust_core/crates/sources/src/ytm.rs` + новый `ytm_mirrors.rs`: `YtmSettings`
  (`innertube_clients`, `timeout_ms`, `mirrors{piped,invidious,piped_timeout_ms,invidious_timeout_ms,budget_ms}`)
  читается из `config/endpoints_override.json` (`YtmSettings::from_endpoints_config`, проводка в
  `core_api` через `YtmSource::with_settings`); резерв Piped/Invidious с per-mirror cooldown,
  общим бюджетом и `resolve_via_mirrors`; `YtmDiagnostics` (`clients`, `mirrors`, счётчики,
  `last_error`) + `ytm_diagnostics()`/`reset_ytm_diagnostics()`; фикстуры
  `tests/fixtures/ytm_piped_streams.json` и `ytm_invidious_video.json` (URL заменены на
  `example.invalid`, чтобы не нарушать `audit:url-policy`); в `endpoints_override.json` —
  `meta.piped` (3 зеркала), `meta.invidious` (3), `meta.ytm.{innertube_clients,timeout_ms}`;
  Flutter: `ytmDiagnosticsJson`/`resetYtmDiagnostics` в `CoreBridge`, карточка счётчиков и сброса
  в «Диагностике».
- **Трекеры (WS3):** `trackers/src/lib.rs`: Last.fm `auth_token`, `auth_session`,
  `lastfm_auth_url`, `lastfm_mobile_session`, коды ошибок 4/9/14/29/33, `listenbrainz::validate_token_info`,
  `AcoustIdClient` с user key и ошибкой 21; `core_api`: `lastfm_auth_token`, `lastfm_auth_url`,
  `lastfm_auth_session`, `lastfm_mobile_session`, `listenbrainz_validate_token_info`,
  `acoustid_lookup_json_with_user_key` (FRB codegen); Flutter: `TrackerWizard` (3 вкладки),
  `TrackerController.startLastFmWebAuth/completeLastFmWebAuth/connectListenBrainz/validateListenBrainzToken/
load+saveAcoustidUserKey/acoustidLookup`, кнопка `settings-tracker-wizard`; `radio_tools_controller`
  читает `acoustid.user_key` из secure storage; тест `app/test/tracker_auth_test.dart` (8).
- **Transcode/fingerprint (WS4):** новые крейты `rust_core/crates/transcode` (symphonia, rubato,
  `opus-pure`: Ogg/Opus RFC 7845, R128 LUFS/true-peak/BPM, `compress_flac_to_opus`,
  `decode_to_pcm_48k`, `analyze_track`) и `fingerprint` (`chromaprint-next`, `fingerprint_file`,
  `fingerprint_pcm_i16`, `match_fingerprints`, golden-вектор); `downloader::compress_flac_to_opus`
  и `decode_audio_mono` — без ffmpeg; `radio_engine` — `fingerprint_file_json`,
  `fingerprint_pcm_i16`, `fingerprint_similarity`; `core_api::radio_fpcalc_json` перенаправлен
  на встроенный `radio_engine::fingerprint_file_json`, `binary_in_path` удалён.
- **TLS/LAN (WS1):** `sync_server` — `axum-server` (rustls-ring), `rcgen`, `x509-parser`,
  `OMNIMUSIC_SYNC_TLS=off|pem|self-signed|acme` (acme — явная ошибка, не вкомпилирован),
  `--tls-cert/--tls-key/--self-signed`, HSTS при TLS, SPKI fingerprint; тесты `tests/tls.rs`.
  `sync_engine` — `tls_pin.rs` (`SyncTlsConfig{system,pinned,self_signed}`, rustls verifier:
  pin + hostname + срок, `probe_tls_pinned`, `generate_self_signed_identity`),
  `SyncClient::with_tls`/`verify_tls`/`probe_server_tls`; `lan.rs` — `LanPairing`
  (`peerId`, 32-байтовый `lanToken`, `certFingerprint`), HMAC-SHA256 подпись
  (`cmd\nbody\nnonce\nts`), nonce-кэш (TTL 120 c, cap 4096), окно ±60 c, лимит строки 256 KiB,
  idle timeout 10 c, TLS через rustls, реальный `jamMode`, LWW с tie-break; `core_api`/FRB:
  `sync_*_tls`, `sync_probe_tls`, `lan_pairing_generate/parse`, `lan_server_start_authenticated`,
  `lan_server_pairing`, `lan_client_*_auth`; Flutter `CoreBridge` (аддитивные методы с fallback),
  `SyncController` (TLS mode/pin в secure storage, «Проверить TLS», `loadPersistedSecuritySettings`,
  LAN pairing/TLS, `_pairingForPeer`), `SyncPage` (SegmentedButton TLS, поле SPKI, кнопка проверки,
  TLS-фильтр LAN, показ/копирование пейринга, поле пейринга хоста), QR `omnimusic://pair?...&pairing=`
  (base64url) и разбор в `app_intents.dart`/`app_shell.dart`; тест `sync_security_test.dart` (3).
- **Плеер/библиотека (WS5):** `CrossfadeEnvelope` + `CrossfadeCapable.fadeOutForSwitch`,
  micro-fade 5–30 мс, fade-out перед переключением; Smart Pre-cache следующих 3 треков
  (`planPrecache`+`downloadTrack`, VPN-маршрут, skip в incognito/eco); Incognito (без
  трекеров/истории/taste/radio-лога/resume); Smart Autoplay (`autoplayContinuation`, ≤20,
  стоп после 3 пустых); `AppSettings.incognito/smartAutoplay`; UI в `wave_page.dart` и
  `player_page.dart`; `dsp_page.dart` — слайдеры 0–12 с и 5–30 мс; `track_search_cache`:
  запись/чтение с TTL/prune/join в `AppDatabase`, чтение в `search_page.dart` и
  `player_controller.dart`; тест `player_features_test.dart` (9).
- **Бенчмарки (WS6):** `benches/` (10 метрик, бюджеты), `tools/xtask/src/commands/bench.rs`
  (`cargo xtask bench --out`), `app/integration_test/benchmark_test.dart`, `docs/PERFORMANCE.md`,
  CI job `bench` в `.github/workflows/ci.yml` (ubuntu, артефакт `bench-report`).
- **Гигиена:** `tools/xtask/src/audits.rs::audit_empty_catch` + шаг `audit:empty-catch` в
  `check-all`; 6 пустых `catch` в `vpn_controller.dart`, `sync_controller.dart`,
  `tools_controller.dart` заменены на комментарий + `debugPrint`; `cargo fmt --all` чист.
- **Версии:** Flutter `0.7.0+11`, native Android 11/`0.7.0`, Rust workspace `0.7.0`,
  `kBackupAppVersion = '0.7.0'`; `cargo xtask codegen` — OK (FRB/UniFFI/Drift + синк
  `app/assets/endpoints_override.json`).

### 15.2. Проверки

- `cargo xtask check-all` — **20/20 PASS** (`check-all: ALL PASSED`), включая новый
  `audit:empty-catch` и `audit:url-policy` (после замены `googlevideo`-литералов в тестовых
  фикстурах на `example.invalid`); Rust — **295 тестов** (47 test-бинарников, 0 failed),
  Flutter — **104 теста PASS** (`All tests passed!`), `flutter analyze --no-pub` —
  `No issues found!`; `sync_server` — 10 lib + 1 main + 16 api + 5 tls; `sync_engine` — 18;
  `sources` — 77; `transcode` — 7; `fingerprint` — 3; `downloader` — 10; `radio_engine` — 10.
- `cargo xtask bench --out target/bench-report.json` — **10/10 метрик в бюджете**:
  wave generate 417 ms (бюджет 5000), rank_smart_replace 315 ms (3000), SplitRouter 1624 ns/op
  (20000), stream_cache 165 ms (10000), SQLite upsert 10k 1659 ms (30000), recent page
  0.84 ms (500), FTS5 0.43 ms (500), wave candidates 3.9 ms (1000), вкус 1.49 ms (500).
- `flutter test --no-pub --concurrency=1` — `All tests passed!` (104).
- `cargo check --workspace` — EXIT=0; `cargo xtask codegen` — EXIT=0.

### 15.3. Честные ограничения 0.7.0

- ACME не вкомпилирован: `OMNIMUSIC_SYNC_TLS=acme` завершается понятной ошибкой; для публичного
  TLS — `pem`/самоподписанный + пиннинг или reverse-proxy (Caddy/nginx/Traefik, см.
  `docs/SYNC_SERVER_DEPLOY.md`).
- mDNS-анонс `_omnimusic._tcp.local` и отзыв устройств (§4.6) не добавлены — сохранён UDP
  discovery; `Pinned`-клиент sync использует собственный reqwest-клиент (не через in-app SOCKS).
- P2-пункты плана (WASM/QuickJS-плагины, lossless-релеи/Qobuz, MPD/TV/Car App/DeviceConnect,
  Clash API, Discord RPC, полный native-паритет DSP/TLS/QR, i18n ru/en, Windows tray/3-колонка)
  не входили в выполненный объём 0.7.0 и остаются следующими шагами.
- Внешние ограничения без изменений: нет физического Android-устройства/DHU/AVRCP; живой
  YouTube/SoundCloud из РФ недоступен с PC (проверка только фикстурами/mock-серверами); локальная
  сборка native `assembleDebug` не запускалась из-за нехватки места на C: (CI job `native-android`
  проверяет её).

### 15.4. Релиз 0.7.0

- **Git:** коммит `e8857e6cebc5a947b64b12da0af423f2563cd389` в `main`, подписанный тег `v0.7.0`
  (`Good "git" signature for thodstein@omnimusic with ED25519 key
SHA256:MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`), запушен в `origin`.
- **CI:** run `52976935661` на `e8857e6` — **success**: `check-all`, `native-android`, `bench`.
- **Release workflow:** run `52977146348` по тегу `v0.7.0` — **success**
  (verify → android-arm64 + windows-x64 → publish-release).
  GitHub Release https://github.com/thodstein/OmniMusic/releases/tag/v0.7.0
  (`latest.json` 53 460 байт, анонимно отдаёт `tag=v0.7.0`, `version=0.7.0`):
  - `omnimusic-0.7.0-android-arm64-v8a.apk` — 47 670 831 байт (45.5 MiB),
    SHA-256 `bacae3e0784ea403dc2e83ae7596768f894dd0039005eb600e8f0682781eae42`;
  - `omnimusic-0.7.0-windows-x64.zip` — 69 030 673 байт (65.8 MiB),
    SHA-256 `edb233bc7c0bfe530b666ce86579b334cca32e6c61aaa7327bfa399cf1ce4020`;
  - `SHA256SUMS` = `latest.json` = фактические хеши анонимно скачанных файлов;
  - скачанный APK: `versionCode='2011' versionName='0.7.0'`, `minSdkVersion:'26'`,
    `targetSdkVersion:'36'`; в `AndroidManifest` присутствуют `REQUEST_INSTALL_PACKAGES`,
    `androidx.core.content.FileProvider` с authority `dev.thodstein.omnimusic.updates`,
    ресурс `xml/update_paths`;
  - `apksigner verify --verbose --print-certs --min-sdk-version 23`: `v1=true`, `v2=true`,
    `v3=true`; сертификат `CN=OmniMusic` SHA-256
    `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5` (тот же ключ);
  - `cargo xtask apk-size-check`: APK 45.5 MiB (139 записей, `arm64-v8a`, libs OK), Windows ZIP
    65.8 MiB (42 записи, `omnimusic.exe=true sing-box.exe=true`) — `apk-size-check: OK`.

## 16. Релиз 0.8.0 — полное закрытие экосистемы и заглушек (2027-01-01)

### 16.1. Что сделано

- **Плагины:** `rust_core/crates/plugins` (Boa JS, свежий контекст на вызов, лимиты итераций/стека/
  таймаута, `omni.fetch` через `NetworkClient` с allowlist и https-only/loopback-исключением,
  ed25519-подпись канонического манифеста+entry, установка из папки и репозитория с SHA-256,
  capability-проверки), `core_api`/FRB (`plugins_configure/list/install_dir/install_repository/
set_enabled/remove/call`), `ExtensionsPage` («Расширения»): плагины, доверенные ключи,
  Cast/DLNA, Discord RPC, MPD.
- **Cast/DLNA:** `rust_core/crates/cast` — SSDP M-SEARCH (MediaRenderer/DIAL), разбор UPnP
  description, AVTransport SOAP, `LocalMediaServer` (токен, Range 206/416, локальные файлы и
  прокси-стримы); `core_api`/FRB (`cast_*`), UI-секция поиска/подключения/управления.
- **Discord RPC:** `rust_core/crates/discord_rpc` — локальный IPC (named pipe/Unix), handshake/op1/
  ping-pong, reconnect/backoff, валидация activity; opt-in синхронизация с плеером
  (`DiscordPresenceSync`), сохранение id в secure storage.
- **MPD:** `rust_core/crates/mpd` — MPD 0.23.5 (`status`, `currentsong`, `playlistinfo`, транспорт,
  `seek/setvol/volume/flags/shuffle/delete/move/swap/add/clear/idle/noidle/commands`), `core_api`
  backend с мостом команд в Flutter (`mpd_update_state`/`mpd_poll_commands`), UI-управление и
  трансляция очереди плеера.
- **Clash API:** `vpn_engine` поднимает `experimental.clash_api` только на loopback со случайным
  16-байтовым секретом (валидатор запрещает внешний controller/external_ui), read-only снимок
  `/version`/`/connections`/`/proxies` и delay-тест `/proxies/<name>/delay`, карточка в
  «Диагностике»; `generate_singbox_config_with_clash` + тесты.
- **LAN/TLS:** mDNS-анонс `_omnimusic._tcp.local.` (`mdns-sd`, best-effort) + discovery, проверка
  `certFingerprint` пира при Handoff/Jam (отказ при подмене), отзыв устройства (`revokePeer`),
  ротация пейринга сервера, pinned TLS-клиент синхронизации проходит через in-app SOCKS5
  (`NetworkClient::proxy_port_for_url` + `build_pinned_reqwest_client`).
- **Лирика 2.0:** `lyrics::rich` (TTML/YRC/LRC/plain → `LyricsRich`, слова, offset, active line,
  романизация ru/ja/zh через `pinyin`), `lyrics_parse_rich/apply_offset/active_line/romanize/
translate_ai/load_sidecar` в core_api/FRB; `lyrics_rich.dart`, karaoke-рендер по словам и
  пропорциональный LRC-fill, сайдкары `.ttml/.yrc/.lrc`, романизация, сдвиг ±0.5 c, AI-перевод
  (OpenAI-совместимый endpoint, ключ в secure storage), quick-mute, sleep fade.
- **Загрузки 2.0:** очередь `downloads` (репозиторий + `DownloadsController`): альбом/плейлист/
  избранное, дедуп, параллельность 1–3 (Eco/Travel → 1), пауза/возобновление/отмена/повтор/
  очистка, персистентность paused/concurrency, UI-карточка очереди.
- **Волна/библиотека/радио/плеер:** полки «В этот день», «На репите», «Забытые»; UI бан-листа с
  перефильтрацией волны; маркеры глав на прогрессе с seek; чипы Избранное/История; импорт M3U/PLS
  (парсер + диалог); fade-in будильника; живые ICY-титры в `now_playing_log`; фоновый autofill
  `track_features` (после сканирования/воспроизведения, с прогрессом в «Диагностике»);
  `spectrum_frame` LRU-кэш PCM на 3 трека без блокировки во время декодирования; DSP spatial
  width/reverb; удалён stub `start_stream_recording` из `RadioProvider`.
- **UX/Windows:** Canvas-арт, Share Card PNG, онбординг-тур, плотный desktop, темы (импорт/экспорт),
  Windows runner: трей с меню, close-to-tray, глобальные медиа-клавиши, click-through HUD,
  MethodChannel-команды/события; `InkRipple` вместо несовместимого с SkSL `InkSparkle`.
- **Native Android:** `AlarmScheduler`/`AlarmReceiver`/`BootReceiver`/`NativeNotifications`,
  `OmniTileService`, Android TV (leanback/banner), полный `values-en` перевод, JVM-тесты
  `AlarmSchedulerTest` (12) и `LocalizationParityTest` (3) + существующие (всего 53 теста, зелёные
  локально `gradlew :app:testDebugUnitTest`).
- **Версии:** Flutter `0.8.0+12`, native 12/`0.8.0`, Rust workspace `0.8.0`, `kBackupAppVersion=0.8.0`.

### 16.2. Проверки

- Rust: `cargo test --manifest-path rust_core/Cargo.toml --workspace` — **416 тестов** в 54
  test-бинарниках, 0 failed (включая `plugins` 37, `cast` 49, `discord_rpc` 31, `mpd` 50,
  `lyrics` 10, `vpn_engine` 23, `dsp` 9, `sync_engine` 18); `cargo xtask codegen` — OK
  (с `RUSTC_BOOTSTRAP=1` для cargo-expand на stable).
- Native Android: `gradlew :app:testDebugUnitTest` — `BUILD SUCCESSFUL`, 53 JVM-теста, 0 падений.
- `cargo xtask check-all` — **20/20 PASS** (`check-all: ALL PASSED`), Rust — **470 тестов**
  (60 test-бинарников/сьютов, 0 failed), Flutter — **186 тестов PASS** (`All tests passed!`),
  `flutter analyze --no-pub` — `No issues found!`; `audit:empty-catch` зелёный.
- `cargo xtask bench --out target/bench-report.json` — **10/10 метрик в бюджете** (wave generate
  417 ms, rank_smart_replace 273 ms, SplitRouter 1694 ns/op, upsert 10k 2092 ms, FTS5 0.47 ms).
- `dart format --output=none --set-exit-if-changed app/lib app/test` — 114 файлов, 0 изменений.
- Новые Flutter-тесты: `lyrics_rich_test` 15, `downloads_queue_test` 9, `extensions_test` 5,
  `radio_wave_extras_test` 18, `ux_pack_test` 19, `windows_integration_test` 10,
  `sync_security_test` 5, `icy_title_test` 2, `track_features_autofill_test` 2.

### 16.3. Честные ограничения 0.8.0

- Flutter-интерфейс остаётся на русском (ARB ru/en и выбор языка не завершены; native-строки ru/en
  готовы). Авто-синхронизация по расписанию/изменению и офлайн-дельта-очередь не реализованы.
- Native TLS/LAN auth UI не подключён (UniFFI-обёртки TLS/LAN не добавлены в этом объёме).
- MPD `consume` не поддерживается плеером (явно отражается как `consume: false`); отмена активной
  загрузки Rust помечает запись и игнорирует результат (без реального abort); Cast — DLNA-рендереры
  без DIAL/Chromecast; микрофонное распознавание, native-виджеты, визуальный редактор
  Smart-playlists не сделаны.
- Windows-сборка `flutter build windows --release --no-pub` успешно собрана локально (включая
  новый C++ раннер: трей/хуки/click-through), но визуально/вживую трей, хоткеи и HUD не проверялись
  без интерактивного запуска. Живой device/DHU/AVRCP и YouTube из РФ недоступны в среде.

### 16.4. Релиз 0.8.0

- **Git:** коммит `800b273a36c7dbfaec189d5caf8f87051971266a` в `main`, подписанный тег `v0.8.0`
  (`Good "git" signature ... ED25519 SHA256:MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`).
- **CI:** run `53046045044` на `800b273` — **success** (`check-all`, `native-android`, `bench`).
- **Release workflow:** run `53046085919` по тегу `v0.8.0` — **success**
  (verify → android-arm64 + windows-x64 → publish-release).
  GitHub Release https://github.com/thodstein/OmniMusic/releases/tag/v0.8.0
  (`latest.json` 58 601 байт, отдаёт `tag=v0.8.0`, `version=0.8.0`):
  - `omnimusic-0.8.0-android-arm64-v8a.apk` — 51 632 409 байт (49.2 MiB),
    SHA-256 `7d43d49775326d2af549757395bbe7383543383a98304feece0c78f630d97077`;
  - `omnimusic-0.8.0-windows-x64.zip` — 73 449 737 байт (70.0 MiB),
    SHA-256 `644d893e458730e6740e171bc39f8f6e281b0962347d8899963db7b7edaa5ee5`;
  - `SHA256SUMS` и `latest.json` совпадают с фактическими хешами скачанных файлов;
  - скачанный APK: `versionCode='2012' versionName='0.8.0'`, `minSdkVersion:'26'`,
    `REQUEST_INSTALL_PACKAGES`, `FileProvider` authority `dev.thodstein.omnimusic.updates`;
  - `apksigner verify --verbose --print-certs --min-sdk-version 23`: `v1=true`, `v2=true`,
    `v3=true`; `CN=OmniMusic` SHA-256
    `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5`;
  - `cargo xtask apk-size-check`: APK 49.2 MiB (139 записей, `arm64-v8a`, libs OK), Windows ZIP
    70.0 MiB (42 записи, `omnimusic.exe=true sing-box.exe=true`) — `apk-size-check: OK`.

## 17. Релиз 0.8.1 — закрытие оставшихся хвостов 0.8.0 и фиксы ревью (2027-01-01)

### 17.1. Что сделано

- **MPD `consume`:** `PlayerState.consume`/`PlayerController.setConsume`; `_onCompleted` фиксирует
  `_playGeneration`, завершившийся элемент и индекс до `await _finalizeSession` и выходит при
  гонке (`next()`/`playQueue()`); удаление завершённого трека с обработкой `repeat all` (переход
  на индекс 0), `repeat one` (удаление и следующий трек), опустения очереди (полный сброс как
  `stop()` через `_haltPlaybackAfterQueueEnd`, без Smart Autoplay); MPD `flags consume` →
  `setConsume`. Тесты: `app/test/mpd_consume_test.dart` (вкл. детерминированную гонку через
  `_GatedExecutor`).
- **Авто-синхронизация и офлайн-очередь:** `AppSettings.autoSyncEnabled` (default false) и
  `autoSyncIntervalMinutes` (5–1440); `SyncController`: единый владелец таймера (`ref.listen` +
  re-arm после meta), `Future<bool>? _inFlight` для параллельных `syncNow`, тихий режим без
  busy/info/error и без UI-шума `login`, `_ensureSession`; `collectLocalSyncDocuments` в
  репозитории (playlists с упорядоченными треками, favorites, settings/theme, реальные
  `updated_at_ms`/`created_at_ms`), LWW-слияние с `sync_documents`, детерминированный FNV-1a
  дайджест (`sync.lastPushDigest`), применение remote-документов в таблицы
  (`applySyncedPlaylist`/`deleteSyncedPlaylist`/`applySyncedFavorite`/`deleteSyncedFavorite`),
  статусы «Требуется вход в синхронизацию» / «Ошибка синхронизации · повторим позже»,
  сохранение pending/ошибок в settings; карточка «Автосинхронизация» на экране синхронизации
  (switch, интервалы 15/30/60/240, «Синхронизировать сейчас», статус/pending/ошибка);
  `SyncAutoSyncHost` в `app_shell.dart` с `mounted`-проверками и `WidgetsBindingObserver`.
  Тесты: `app/test/auto_sync_smart_playlist_test.dart` (20 тестов).
- **Smart-плейлисты:** `app/lib/features/playlists/smart_rules.dart` (поля title/artist/album/
  year/bpm/camelot/energy/explicit/duration_ms/favorite/played_recently, операторы contains/
  not_contains/equals/greater_than/less_than/between, match all/any, JSON `schema_version:1`,
  валидация ≤20 правил, оценка по трекам/фичам/избранному/истории); визуальный редактор в
  `playlists_page.dart` (строки правил, match all/any, живой предпросмотр, ошибки, ключи
  `playlist-smart-*`/`smart-*`), кэш контекста и `state.smartPreviews` в `PlaylistsController`;
  совместимость legacy Wave (`LegacySmartRules`, `classifySmartRulesJson`,
  `evaluateLegacySmartRules`, баннер `smart-legacy-banner` и заметки `smart-legacy-notes`,
  перезапись JSON только по явному сохранению), Dart-оценка v1 в Wave `runSmartPlaylist`
  (legacy по-прежнему через `smartPlaylistFilter`), явные ошибки правил
  (`smart-rules-error`/`smart-errors`) и проверка `false` от `updatePlaylistSmartRules`.
  Тесты: `app/test/smart_playlist_compat_test.dart` (8 тестов).
- **Отмена загрузок:** `Downloader::download_cancellable` + публичный `wait_until_cancelled`
  (`tokio::select!` на resolve и заголовках, чанковое локальное копирование с проверкой между
  64 KiB чанками, очистка `.part` при отмене/ошибке); `core_api`: реестр по уникальному
  `cancel_key` (`download_track_cancellable(request, mode, socks_port, cancel_key)`,
  `download_cancel(cancel_key)`, `download_is_active(cancel_key)`), `download_track` остаётся
  нерегистрируемым/неотменяемым (прекэш); `downloads_controller.dart`: уникальные ключи попыток
  `row:<id>:<seq>`/`single:<id>:<seq>`, точная классификация `download cancelled`, поздняя
  отмена/пауза после успешного коммита файла сохраняет `done`, pause → abort → `paused` →
  resume с новым ключом; `downloads_queue_test.dart` обновлён под новую семантику. Тесты:
  `app/test/download_cancel_cast_dial_test.dart`, Rust-тесты `downloader`/`core_api`.
- **Cast DIAL:** `rust_core/crates/cast/src/dial.rs` (`DialApp`, `fetch_dial_apps`,
  `dial_launch`, `DIAL_MAX_BODY_BYTES=64 KiB`, валидация имени 1..=64 ASCII-safe),
  `core_api` (`cast_dial_apps`, `cast_dial_launch`, валидация http/https URL,
  `cast_http_client().no_proxy()`), UI «DIAL-приложения» (`extensions-dial-refresh`,
  `extensions-dial-payload`, `extensions-dial-app-<n>`), сброс `busy` при смене/очистке
  устройства и ошибке; тесты `cast/tests/dial.rs`, `cast_dial_busy_test.dart` (4).
- **Native Android TLS/LAN/виджет:** UniFFI-методы (`sync_*_tls`, `sync_probe_tls`,
  `sync_spki_fingerprint_pem`, `lan_pairing_generate/parse`, `lan_server_start_authenticated`,
  `lan_server_stop/pairing/set_state_json`, `lan_client_get_state_json/set_state_json/ping_json`);
  `lan_server_start_authenticated` возвращает LAN-IP (UDP-детект без отправки пакетов, fallback
  127.0.0.1) и сериализует stop-old/start-new/store под одним мьютексом с ретраем освобождения
  порта; Kotlin `OmniCore`/`NativeSyncCodec`/`NativeScreens` (TLS-режим/SPKI-пин, «Проверить TLS»,
  LAN-сервер HMAC+TLS, новый пейринг с перезапуском и каноническим сохранением, клиент Ping/
  получить/отправить состояние), виджет `OmniWidgetProvider` + `widget_omni.xml` +
  `omni_widget_info.xml` (`exported=false`, только `APPWIDGET_UPDATE` в фильтре, проверка
  `isTrustedWidgetAction`, явные PendingIntent с `FLAG_IMMUTABLE`, prev/toggle/next,
  `STOP_FOREGROUND_REMOVE` + отмена уведомления). Тесты JVM: `NativeSyncCodecTest` (10),
  `OmniWidgetStateTest` (6), `LocalizationParityTest` (3) и существующие (всего 69).
- **Версии:** Flutter `0.8.1+13`, native `13`/`0.8.1`, Rust workspace `0.8.1`,
  `kBackupAppVersion='0.8.1'`.

### 17.2. Проверки

- `RUSTC_BOOTSTRAP=1 cargo xtask codegen` — `codegen: OK` (FRB `api.dart`/`frb_generated.dart`/
  `core_api/frb_generated.rs`, UniFFI `omnimusic_uniffi.kt`).
- `dart format app/lib app/test` — `Formatted 120 files (0 changed)`.
- `flutter analyze --no-pub` (в `app/`) — `No issues found!`.
- `flutter test --no-pub --concurrency=1` — `+232: All tests passed!` (3:23; новые:
  `smart_playlist_compat_test` 8, `cast_dial_busy_test` 4, `auto_sync_smart_playlist_test` 20,
  `mpd_consume_test`, `download_cancel_cast_dial_test`).
- `cargo xtask check-all` — **20/20 PASS** (`check-all: ALL PASSED`), Rust — **494 теста** в 61
  сьюте/бинаре, 0 failed; Flutter — 232 теста PASS; `flutter:analyze` PASS; `audit:empty-catch`,
  `audit:gms-free`, `audit:no-python`, `audit:secrets`, `audit:skills`, `audit:structure`,
  `audit:url-policy`, `db:migrations` — PASS.
- Native Android: `gradlew :app:testDebugUnitTest --offline` — `BUILD SUCCESSFUL in 31s`,
  10 сьютов, **69 JVM-тестов**, 0 failures/errors.
- `cargo xtask bench --out target/bench-report.json` — `Overall: PASS (10/10 metrics within
budget)`: wave generate 248.9 ms, rank_smart_replace 184.4 ms, SplitRouter 935.7 ns/op,
  upsert 10k 926.0 ms, FTS5 0.265 ms.
- `cargo xtask gms-audit` — `gms-audit: OK — no unauthorized Google Play Services / Firebase
references`.

### 17.3. Честные ограничения 0.8.1

- **Flutter-локализация ru/en через ARB не внедрена**: интерфейс Flutter остаётся на русском,
  native-строки ru/en готовы. **Распознавание с микрофона** не реализовано (радио-распознавание
  через `fpcalc`/AcoustID работает как раньше).
- **Smart-плейлисты legacy:** legacy-only поля Wave (`only_lossless`, `added_within_days`,
  `not_played_within_days`, `isrc_present`, `limit`) не переносятся в v1 при сохранении — это
  явно показывается баннером/заметками; до сохранения legacy JSON не меняется. Границы BPM при
  конвертации в v1 используют `greater_than`/`less_than`/`between` (строгость на точном BPM
  может отличаться от инклюзивной Rust-семантики); legacy-история читается с лимитом 100000.
- **Синхронизация:** в живые таблицы применяются `playlists` (с треками), `favorites` и
  `settings/theme`; прочие коллекции в `sync_documents` сохраняются и передаются как документы,
  но не материализуются в специализированные таблицы.
- **MPD `consume`:** при `consume+repeat one` завершённый трек удаляется и играет следующий (без
  зацикливания одного трека); конец очереди при `consume` без `repeat all` останавливает
  воспроизведение без Smart Autoplay.
- **Native APK:** `.so` UniFFI пересобирается в release-пайплайне (cargo-ndk), локальные
  JVM-тесты новые символы не загружают; виджет и LAN/TLS UI требуют приёмки на устройстве.
- **Внешние ограничения:** нет устройства/DHU/AVRCP для живой приёмки; живой YouTube из РФ
  недоступен; ручная визуальная проверка Windows-трея/хоткеев/HUD не выполнялась.

### 17.4. Релиз 0.8.1

- **Git:** коммит `26690b12fc4d37894a38e82479385281f8b0a33f` в `main` (подписан: `Good "git"
signature ... ED25519 SHA256:MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`), подписанный тег
  `v0.8.1` на том же коммите.
- **CI:** run `53071716344` на `26690b12` — **success** (`check-all`, `native-android`, `bench`).
- **Release workflow:** run `53071722193` по тегу `v0.8.1` — **success**
  (verify → android-arm64 + windows-x64 → publish-release).
  GitHub Release https://github.com/thodstein/OmniMusic/releases/tag/v0.8.1
  (`latest.json` 63 963 байт, отдаёт `tag=v0.8.1`, `version=0.8.1`):
  - `omnimusic-0.8.1-android-arm64-v8a.apk` — 51 725 718 байт (49.3 MiB),
    SHA-256 `057c7ce1832822d987a35ede35b9fbfef6f4ea69a7be9ed73527eb4de7f9cf2a`;
  - `omnimusic-0.8.1-windows-x64.zip` — 73 561 810 байт (70.2 MiB, 42 записи,
    `omnimusic.exe` и `sing-box.exe` присутствуют),
    SHA-256 `8c3d4571b8061fff0374d40547cc97490dce2ae1e13e0ca0d0f75b8b04f7f916`;
  - `SHA256SUMS` и `latest.json` совпадают с фактическими SHA-256 скачанных файлов;
  - скачанный APK (`aapt dump badging`): `package='dev.thodstein.omnimusic'`,
    `versionCode='2013' versionName='0.8.1'`, `sdkVersion:'26'`, `targetSdkVersion:'36'`,
    `native-code: 'arm64-v8a'`;
  - `apksigner verify --verbose --print-certs --min-sdk-version 23`: v1=true, v2=true, v3=true;
    `CN=OmniMusic, OU=Personal, O=OmniMusic, L=Local, ST=Local, C=RU`, SHA-256
    `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5`;
  - GitHub asset digest совпадает: APK `sha256:057c7ce1…f2cf2a`, ZIP `sha256:8c3d4571…4f7f916`.
- **Флейк-фикс после релиза:** CI docs-коммита `e9a87fa` (run `53075115227`) упал на
  `rust:test (rust_core)` в новом тесте `api::tests::cancellable_downloads_are_isolated_by_cancel_key_not_track_id`:
  `wait_for_active` не успевал увидеть задачи активными: крошечный WAV-фикстур мог полностью
  скачаться между опросами (а промежуточный `sleep`-вариант, run `53076858614`, на быстром
  раннере гарантированно пропускал регистрацию). Исправлено: фикстура 3 с (несколько 64 KiB
  чанков), `yield_now`-цикл с дедлайном 15 c; локально `cargo test -p core_api --lib` — 13
  passed ×8 прогонов, `clippy -D warnings` — чисто. Финальный коммит `9d5568eb0cc1a5167b4a6b0f00ae658e200ef9c5`,
  CI run `53078378835` — **success** (check-all, native-android, bench); рабочее дерево чистое.

## 18. Релиз 0.9.0 — источники полных треков и заимствования из OpenDeezer/ReFreezer/Spotui/Muzify/NouTube/Metrolist (2027-01-01)

### 18.1. Что сделано

- **JioSaavn** (`rust_core/crates/sources/src/jiosaavn.rs`): keyless поиск `search.getResults`,
  детали `song.getDetails`, DES-ECB/PKCS7 (ключ `38346591`) расшифровка `encrypted_media_url`,
  полные 320/160/96 kbps AAC с учётом `max_bitrate_kbps` (матрица cap 320/128/96/64, запрет
  320 при `kbps_320=false`, ошибка при cap<96), HTML-decode без NUL, clamp лимита 1..100,
  защита от неоднозначных/ошибочных ответов деталей; фикстуры и mock-сервер.
- **Deezer full** (`rust_core/crates/deezer_full`): ARL-вход (`deezer.getUserData`, ручной
  разбор `Set-Cookie: sid`), полные MP3_128 (Free)/MP3_320/FLAC (Premium/HiFi) через
  `media.deezer.com/v1/get_url` с цепочкой FALLBACK-замен, Blowfish `BF_CBC_STRIPE` (2048-байтные
  чанки, IV 0..7, каждый 3-й чанк), loopback-прокси `127.0.0.1:0` с Range/HEAD/206/416 и
  корректной обработкой upstream 200 (206 с Content-Range при известной длине, иначе полный
  ресурс), TTL маршрутов 30 мин + лимит 256 + `clear_decrypt_routes()`, `prepare_stream_with_cap`
  (лимит битрейта), перелогин при auth-ротации токена, сохранение root cause ошибок, redacted
  Debug, Flow-радио (`radio.getUserRadio`).
- **Qobuz** (`rust_core/crates/sources/src/qobuz.rs`): ключи веб-приложения `open.qobuz.com`,
  вход по email/паролю (MD5) и токену, защита `user/get` от error-конвертов, MD5-подпись
  `track/getFileUrl` (проверена donor-векторами QbdlxSignerTest), форматы FLAC/Hi-Res 27/7/6 и
  MP3 320 с учётом `max_bitrate_kbps`, redacted Debug.
- **Monochrome** (`rust_core/crates/sources/src/monochrome.rs`): поиск
  `tracks.monochrome.st/search/tracks`, FLAC-поток `/track/{id}` с сессией `?s=`, relay-серверы
  `/search` + `/s/{id}` (`X-Relay-Stream`, Range 0–41, проверка префикса base-path), разбор
  STREAMINFO, валидация сессии (`^\d{10}\.[\w-]{8,}\.[\w-]{8,}$`) и серверов, таймауты 8 с на
  сервер, ранний выход/пропуск streamer без сессии, redacted Debug.
- **Каскад/поиск/чарты** (`core_api/src/api.rs`, `sources_state.rs`, `config/endpoints_override.json`):
  `relays → deezer → qobuz → monochrome → ytm → yt_video → soundcloud → bandcamp → jiosaavn →
preview`; `sources_configure/status/json`, `deezer_login/logout`, `qobuz_login/login_token/logout`,
  `deezer_flow_tracks`, `catalog_charts`; инвалидация `stream_cache` и очистка proxy-маршрутов
  при смене источников; параллельный `catalog_search` с per-source timeout 4 с, cooldown 60 с и
  чистой `merge_catalog_tracks` (дедуп/слияние hints/паразитный фильтр/лимит); конфиг
  `meta.{jiosaavn,monochrome,qobuz,deezer_media}`, `audio.{deezer,qobuz,monochrome,jiosaavn}`,
  split-routing суффиксы; health-smoke валидирует новые группы и live-проверяет JioSaavn и
  Monochrome.
- **Flutter:** Settings → «Источники» (`sources_controller.dart`, `sources_settings_section.dart`)
  — Deezer ARL, Qobuz email/пароль (без trim)/токен, Monochrome сессия/relay-серверы, статусы,
  порядок каскада; санитизация повреждённых секретов по источникам (один битый не блокирует
  остальные); автоконфигурация при старте, повтор Deezer-логина при появлении VPN, перезагрузка
  чартов при смене статуса; секреты только в `flutter_secure_storage`; «Flow Deezer» в «Моей
  волне»; полка «Чарты Deezer» на главной; детерминированные подписи источников
  (`core/source_labels.dart`, поиск и бейдж плеера); убраны пустые `catch`.
- **Native Android + UniFFI:** `sources_configure/status`, `deezer_login/logout`,
  `qobuz_login/login_token/logout`, `deezer_flow_tracks_json`, `catalog_charts_json`;
  `NativeTrack.source_hints` и `resolveCatalogTrack/downloadCatalogTrack` с подсказками,
  делегирование в общий `core_api`-каскад (search/resolve/download); `NativeSourcesCodec`
  (парсинг статуса/треков, санитизация, 60-с cooldown restore Deezer); секции Flow/Чарты в
  Wave, «Источники» в Tools, сохранение hints в MediaItems/очереди/плейлистах/БД, тесты кодеков.
- **Документы:** `THIRD_PARTY_NOTICES.md` (provenance доноров и reference-репозиториев с
  коммитами и лицензиями), `docs/PLAN_0_5.md` §9.3/§10 (план 0.9.0+, backlog из
  OpenDeezer/ReFreezer/Spotui/Muzify/NouTube/Metrolist), `README.md`, `PROGRESS.md`,
  `docs/RELEASE_NOTES.md`.
- **Версии:** Flutter `0.9.0+14`, native `14`/`0.9.0`, Rust workspace `0.9.0`,
  `kBackupAppVersion='0.9.0'`.

### 18.2. Проверки

- `RUSTC_BOOTSTRAP=1 cargo xtask codegen` — `codegen: OK` (FRB `api.dart`/`frb_generated.*`,
  UniFFI `omnimusic_uniffi.kt` с `sourceHints`, `sourcesConfigure`, Flow/charts).
- `cargo fmt` (`rust_core`) — чисто; `dart format app/lib app/test` — `Formatted 127 files
(0 changed)`.
- `flutter analyze --no-pub` — `No issues found!`.
- `flutter test --no-pub --concurrency=1` — `+262: All tests passed!` (включая новые
  `sources_settings_test` 24+, `deezer_flow_charts_test` 4, `source_labels_test` 2).
- `cargo xtask check-all` — **20/20 PASS** (`check-all: ALL PASSED`), Rust — **626 тестов** в 68
  сьютах/бинарниках, 0 failed (`sources` 107+23, `deezer_full` 63, `core_api` 22, `network` 11,
  `uniffi_bridge` 21, `xtask` 23 и существующие); `audit:empty-catch`, `audit:secrets`,
  `audit:gms-free`, `audit:no-python`, `audit:url-policy`, `audit:structure`, `db:migrations` —
  PASS.
- Native Android: `gradlew :app:testDebugUnitTest --offline` — `BUILD SUCCESSFUL`, 11 сьютов,
  **81 JVM-тест**, 0 failures/errors (`NativeSourcesCodecTest` 11, `LibraryStoreCodecTest` 7).
- `cargo xtask health-smoke` (live): `JioSaavn Search API OK`, `Monochrome Search API OK`,
  `YTM BLOCK` (ожидаемо без VPN), итог `live checks passed; 1 source(s) unreachable directly`;
  `--skip-live` — `local validation: endpoints_override.json + radio_stations_fallback.json OK`.
- Ревью-фиксы подтверждены тестами: cap-матрицы JioSaavn/Qobuz/Deezer, proxy Range/upstream 200,
  TTL/лимит/очистка маршрутов, cooldown/merge поиска, инвалидация кэша, санитизация секретов,
  VPN-retry, donor-векторы подписи Qobuz.

### 18.3. Честные ограничения 0.9.0

- **Deezer full** требует ARL пользователя (ручное копирование cookie `arl`); Free-аккаунт
  получает полные MP3 128 kbps, Premium/HiFi — 320/FLAC; встроенный WebView-логин не сделан.
- **Qobuz** требует подписку (Studio/Sublime) и вход email/пароль или токен; ключи веб-приложения
  извлекаются из `open.qobuz.com` (может измениться при обновлении сайта).
- **Monochrome** по умолчанию требует сессию браузера (Turnstile) или свой relay-сервер.
- **JioSaavn** — неофициальный публичный web API; возможны изменения/ограничения по регионам.
- Из репозиториев не вошли (зафиксировано в `docs/PLAN_0_5.md` §10): WebView-логин Deezer/Qobuz,
  серверные Flow-тюнеры (discovery tuner), Spotify/YouTube-аккаунты, Apple Music RSS-чарты,
  автосдвиг лирики при пропуске интро, RSS YouTube-каналов, импорт Spotify/Apple/Deezer/Tidal,
  Flutter-локализация ARB ru/en, микрофонное распознавание; внешние ограничения — устройство/
  DHU/AVRCP и живой YouTube из РФ.

### 18.4. Релиз 0.9.0

- **Git:** коммит `977e5741ba679ed2c6a7b7404bfaae70206d9db4` в `main` (подписан: `Good "git"
signature ... ED25519 SHA256:MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`), подписанный тег
  `v0.9.0` на том же коммите.
- **CI:** run `53096323817` на `977e5741` — **success** (`check-all`, `native-android`, `bench`).
- **Release workflow:** run `53096328449` по тегу `v0.9.0` — **success**
  (verify → android-arm64 + windows-x64 → publish-release).
  GitHub Release https://github.com/thodstein/OmniMusic/releases/tag/v0.9.0
  (`latest.json` 68 560 байт, отдаёт `tag=v0.9.0`, `version=0.9.0`):
  - `omnimusic-0.9.0-android-arm64-v8a.apk` — 52 097 470 байт (49.7 MiB),
    SHA-256 `cb1183429b6da6728de032fe15ec381683356851e5f845e91e1412983cc62ce6`;
  - `omnimusic-0.9.0-windows-x64.zip` — 73 980 053 байт (70.6 MiB, 42 записи,
    `omnimusic.exe` и `sing-box.exe` присутствуют),
    SHA-256 `b17e3f29c3e2322c689646f9d58aa589b01cff42aac082276344069850c34c3f`;
  - `SHA256SUMS` и `latest.json` совпадают с фактическими SHA-256 скачанных файлов;
  - скачанный APK (`aapt dump badging`): `package='dev.thodstein.omnimusic'`,
    `versionCode='2014' versionName='0.9.0'`, `sdkVersion:'26'`, `targetSdkVersion:'36'`,
    `native-code: 'arm64-v8a'`;
  - `apksigner verify --verbose --print-certs --min-sdk-version 23`: v1=true, v2=true, v3=true;
    `CN=OmniMusic, OU=Personal, O=OmniMusic, L=Local, ST=Local, C=RU`, SHA-256
    `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5`.

## 19. Релиз 1.0.0 — закрытие backlog §10: аккаунты сервисов, WebView-логины, Flow-тюнеры, чарты Apple, импорт плейлистов, RSS, локаль ru/en, микрофон (2027-01-01)

### 19.1. Что сделано

- **Rust `accounts` (новый крейт 0.10.0→1.0.0):** Spotify web-token (`sp_dc`/`sp_key`,
  TOTP/base32/HMAC-SHA1), профиль, лайки, плейлисты, рекомендации, Canvas URL, color-lyrics,
  `spotify_set_saved`; YouTube (валидация cookie c `SAPISID`, `SAPISIDHASH`, профиль, лайки,
  плейлисты, история, `youtube_set_liked`); process-wide кэш Spotify-авторизации (nuance+token)
  с ключом по хешу кредов и очисткой при смене кредов/logout.
- **Rust `deezer_full`:** GraphQL pipe (`auth.deezer.com/login/arl`, `pipe.deezer.com`),
  Flow-тюнеры, библиотека (избранное/плейлисты/треки), запись (`set_favorite`, create/add/remove
  playlist), `deezer.log.listen`.
- **Rust `sources`:** `charts.rs` (Deezer + Apple Music RSS, страна ISO-2 в любом регистре),
  `youtube_rss.rs` (`@handle`/URL/`UC…`, Atom), `service_import.rs` + `playlist_import.rs`
  (Spotify/Apple/Deezer/Tidal/Amazon, ручная валидация редиректов с лимитом 3 перехода без SSRF).
- **Rust `core_api`/`uniffi_bridge`:** новые FRB-функции (аккаунты, Deezer, чарты/RSS/импорт,
  `mic_fingerprint_pcm_json`), приватный `accounts_state.rs`, 35 новых UniFFI-обёрток.
- **Flutter:** центр аккаунтов (Spotify/YouTube/Deezer-библиотека) с WebView-логинами
  (Deezer/Qobuz/Spotify/YouTube, https-allowlist, очистка cookie после входа/logout, ручной ввод
  на Windows), Flow-тюнеры в «Моей волне», провайдер/страна чартов на главной, импорт сервисных
  плейлистов и YouTube RSS в «Инструментах», Canvas-видео Spotify в Now Playing, Spotify-лирика
  как fallback, дедупликация импорта по `track_sources`, listen-log Deezer, автосдвиг лирики
  при пропуске интро + переключатель, плавающий мини-плеер/ленточные полки/объяснение волны,
  микрофонное распознавание (`record` + Chromaprint + AcoustID, остановка при уходе с экрана),
  локализация ru/en (`app_ru.arb`/`app_en.arb` 1602 сообщения, `context.tr`/`trArgs`,
  переключатель языка System/Русский/English).
- **Native Android:** паритет всех фич (UniFFI-секции аккаунтов/Deezer Flow/библиотеки/импорта/
  RSS/чарты/микрофон, Canvas-фон, WebView-логины с https-allowlist, защита от повтора отклонённого
  секрета, дедупликация импорта, IO-поток, очистка cookie при logout, секреты вне
  `rememberSaveable`, 145 новых строк ru/en с паритетом).
- **Инструменты:** `cargo xtask l10n` (валидация ARB: паритет ключей, ru=identity, плейсхолдеры
  `{n}`, запрет кириллицы в en и `@`-ключей; встраивание `l10n_catalog.g.dart`), шаг
  `l10n:catalogs` в `check-all`, `cargo xtask codegen` обновлён (FRB + UniFFI).

### 19.2. Проверки

- `cargo xtask l10n` → `l10n: wrote app/lib/l10n/l10n_catalog.g.dart (1602 messages)`;
  `cargo xtask l10n --check` → `l10n: 1602 message(s) valid; embedded English catalog in sync`.
- `dart format --output=none --set-exit-if-changed lib test` → `Formatted 151 files (0 changed)`.
- `flutter analyze --no-pub` → `No issues found!`.
- `flutter test --no-pub --concurrency=1` → `03:21 +424: All tests passed!` (включая новые:
  `accounts_settings_test` 59, `flow_tuners_charts_test` 18, `deezer_flow_charts_test` 5,
  `service_import_test` 7, `spotify_canvas_test` 13, `mic_recognize_test` 19,
  `lyrics_auto_offset_test` 9, `deezer_listen_log_test` 4, `l10n_test` 11, `l10n_switch_test` 1,
  `web_login_allowlist_test`, `spotify_lyrics_test` 5, `ui_polish_test` 7).
- `cargo xtask check-all` → **21/21 PASS**, `check-all: ALL PASSED`: `audit:*` (7), `db:migrations`,
  `l10n:catalogs`, `validate:health-assets`, rust fmt/clippy xtask+rust_core+sync_server,
  `rust:test (xtask)` 30, `rust:test (rust_core)` **694 теста в 69 бинарниках/сьютах, 0 failed**
  (`accounts` 55: 29 unit + 17 spotify_mock + 9 youtube_mock; `deezer_full` 76+; `sources`
  150 + 3 `import_public_api` + 23 mock; `network` 12; `core_api` 30; остальные как в 0.9.0),
  `rust:test (sync_server)` 32, `flutter:analyze`, `flutter:test` (424).
- Native: `.\gradlew.bat :app:testDebugUnitTest --offline` → `BUILD SUCCESSFUL`, 12 сьютов,
  **115 JVM-тестов**, 0 failures/errors (`NativeAccountsCodecTest` 34, `LocalizationParityTest` 3).
- `cargo xtask health-smoke` (live) → `health-smoke: all live checks OK`: Deezer Public API OK,
  iTunes Search API OK, LRCLIB OK, Radio Browser DNS SRV + API OK (99517 станций), YouTube Music
  InnerTube OK, JioSaavn OK, Monochrome OK.

### 19.3. Ревью 1.0.0 и исправления

Независимое ревью диффа 1.0.0 (read-only агент) дало 18 находок (3×P1, 7×P2, 8×P3); все
исправлены в этом же цикле и покрыты тестами:

- **P1:** allowlist https-хостов в Flutter-WebView + запрет `http/file/javascript/content` и
  очистка cookie после входа/logout (`web_login_page.dart`, `accounts_controller.dart`,
  `sources_controller.dart`, тесты `web_login_allowlist_test.dart`); убраны секреты из
  `rememberSaveable` в native; нормализация регистра ISO-страны Apple Charts (`RU`→`ru`,
  `charts.rs` + тесты).
- **P2:** безопасные UTF-8 срезы cookie YouTube (без паники, тест с кириллицей); общий кэш
  Spotify-авторизации (переиспользование nuance+token, сброс при смене кредов/logout, тесты
  `spotify_mock`); guard против повторной отправки отклонённого секрета в native WebView;
  дедупликация импорта аккаунтов по `track_sources` + переиспользование плейлиста (Flutter и
  native) с тестами повторного импорта; native-импорт в `Dispatchers.IO`; остановка записи
  микрофона при уходе с экрана (`abortOnDispose`, тест `leaving the screen...`); очистка cookie
  WebView при logout всех 4 сервисов (Flutter и native).
- **P3:** native Canvas не поглощает касания (`false` + `isClickable/isFocusable=false`);
  ARB-ключи с ведущим `@` переименованы, валидатор `l10n.rs` их запрещает (`parse_arb`), тест в
  `l10n_test.dart`; native `shouldOverrideUrlLoading` требует `https`; `autoLyricsOffset` получил
  переключатель `settings-auto-lyrics-offset`; `spotify_lyrics_json` подключён как fallback в
  пайплайн лирики (синхронные/несинхронные строки, кэш, тесты `spotify_lyrics_test.dart`) + фикс
  приоритета `lyricsError`; native `applyDeezerArl/applyQobuzToken` пробрасывают ошибку
  `configureStoredSources`; ручная валидация редиректов импорта (SSRF) в `network`/`service_import`.

После исправлений все проверки §19.2 перезапущены и зелёные.

### 19.4. Релиз 1.0.0

- **Git:** релизный коммит `086fdeda530a10ef17aa72fe0b878a4efee045eb` в `main` (подписан:
  `Good "git" signature for thodstein@omnimusic with ED25519 key
SHA256:MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`), подписанный тег `v1.0.0` указывает на
  `086fded`. В ходе релиза CI/Release выявили и исправили: `1535ce3` — импорт
  `android.webkit.CookieManager` в `app/android/.../MainActivity.kt` (падение
  `:app:compileReleaseKotlin` в `app/android`-сборке) и детерминизация тестов отменяемых загрузок
  (multi-thread tokio runtime, WAV ~10.6 МБ, опрос 1 мс/дедлайн 30 с); `086fded` — сериализация
  тестов общего кэша Spotify (`shared_auth_cache_*`) мьютексом (гонка `clear_spotify_auth_cache()`).
  Тег `v1.0.0` переставлен на `086fded` до публикации релиза (первые прогоны CI `53121079148` /
  Release `53121085214` на `09f69b3` и CI `53135958433` / Release `53135962948` на `1535ce3` —
  failure, заменены финальными зелёными).
- **CI:** run `53136768967` на `086fded` — **success** (`check-all`, `native-android`, `bench`).
- **Release workflow:** run `53136773700` на теге `v1.0.0` — **success**
  (`verify` → `android-arm64` + `windows-x64` → `publish-release`).
  GitHub Release https://github.com/thodstein/OmniMusic/releases/tag/v1.0.0
  (`latest.json` 76 358 байт, `tag=v1.0.0`, `version=1.0.0`, published 2027-01-01T12:35:42Z):
  - `omnimusic-1.0.0-android-arm64-v8a.apk` — 53 032 059 байт (50.6 MiB),
    SHA-256 `2e653bd5f52932823352d02c24a055451bbee928f9651b3c61b33a392f3abe98`;
  - `omnimusic-1.0.0-windows-x64.zip` — 75 111 917 байт (71.6 MiB, 44 записи,
    `omnimusic.exe` и `sing-box.exe` присутствуют),
    SHA-256 `7142214c866995f53fc46c597acda686d5fb564a2b7318cd5b431a19ca664076`;
  - `SHA256SUMS` (202 байта, SHA-256 `eb5c81f236a4e566f1a28ba7780edfc54764ea75cbc2e5e254457b8edf9ca754`)
    и `latest.json` (SHA-256 `f57c66c1527d3780f458f8358d7480c53310a26ac9dff84d44ab4152de7ade11`)
    совпадают с фактическими SHA-256 скачанных файлов (проверено локально);
  - локальная проверка APK (`aapt2 dump badging`, build-tools 36.0.0):
    `package='dev.thodstein.omnimusic'`, `versionCode='2015' versionName='1.0.0'`,
    `minSdkVersion:'26'`, `targetSdkVersion:'36'`, `native-code: 'arm64-v8a'`;
  - `apksigner verify --verbose --print-certs --min-sdk-version 23`: v1=true, v2=true, v3=true;
    `CN=OmniMusic, OU=Personal, O=OmniMusic, L=Local, ST=Local, C=RU`, SHA-256
    `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5`.

## 20. Полевая проверка 1.0.0 на Android-устройстве и keyless полные треки (2027-01-02)

Цель: «установил и слушай полный контент» на реальном телефоне без ввода ключей и без VPN —
никаких 30-секундных превью, полные треки RU и EU исполнителей, рабочая «Моя волна» с пресетами,
заполненные метаданные и честные интеграции.

### 20.1. Что сделано

- **Keyless-источник полных треков Muzofond** (`rust_core/crates/sources/src/muzofond.rs`):
  публичный HTML-поиск `GET {base}/music/{query}` (fallback-запросы: первые 2 слова и первое
  слово для ответов 451/пустой выдачи), разбор карточек `li.item[data-id,data-duration,data-img]`
  - `li.play[data-url]` + `span.artist`/`span.track` с раскодированием HTML-сущностей. В
    `source_hints["muzofond"]` пишется только числовой id (URL потока никогда не попадает в hints и
    БД), URL-кэш ограничен 512 записями в памяти. Разрешены только `https://*.muzofond.fm`,
    длительность < 35 c отбрасывается, отдача — `AudioCodec::Mp3`, 320 kbps, заголовки UA/Referer.
    `resolve_stream` работает как по hint (кэш → страница `/track/{id}` → повторный поиск), так и
    **по метаданным** (Deezer/iTunes-карточки без hint): поиск + нормализованное сравнение
    title/artist и допуск по длительности ±12 c; при несовпадении — `SourceError::NotFound` (чужой
    трек не подставляется). Тесты: 4 (парсинг карточек/сущностей, валидация хостов и страницы трека,
    поиск+кэш+resolve, resolve по метаданным с отказом при несовпадении длительности/названия).
- **Каскад и статус источников** (`rust_core/crates/core_api/src/api.rs`,
  `config/endpoints_override.json` + `app/assets/endpoints_override.json`): `CASCADE_ORDER` — 11
  уровней, `muzofond` добавлен перед `preview`; `meta.muzofond` (`https://muzofond.fm`,
  `route: direct_rf`, `timeout_ms: 8000`), `audio.muzofond.enabled=true`, суффикс `muzofond.fm` в
  `direct_rf_suffixes`; `sources_status_json` отдаёт `muzofond: {enabled, base_url}`; тесты каскада
  и статуса обновлены.
- **Дополнительный keyless-источник Audius** (`rust_core/crates/sources/src/audius.rs`):
  `GET /v1/tracks/search` (artist-uploaded треки, `is_streamable`), `GET /v1/tracks/{id}/stream`
  → 302 на подписанный MP3 creator-node (`creatornode.audius.co`; проверка https + запрет
  loopback/private), строгий матчинг для метаданных (нормализованные artist+title, длительность
  ±8 с, отбрасывание remix/cover/karaoke/type beat). В каскаде после `muzofond` (перед
  `preview`), статус JSON, настройки Flutter/native («Audius: полные треки без ключа»), тесты 4. Анализ остальных кандидатов (MP3Party — CDN отдаёт 29-байтную ошибку, Zaycev — закрытый
  API/404, Hotplayer — каверы, Internet Archive — бутлеги, Jamendo/FMA — нужен ключ) —
  `docs/SOURCES_ANALYSIS.md`.
- **30-секундные превью отключены по умолчанию:** `audio.preview_fallback.enabled=false` в
  конфиге; `preview` остаётся последним уровнем только для ручной отладки. `run_download`
  отклоняет поток `source_id == "preview"` (не сохранять обрезанный файл). Тесты статуса в
  `uniffi_bridge` обновлены (`preview.enabled == false`).
- **Параллельный (hedged) каскад** (`rust_core/crates/resolver/src/lib.rs`): все источники
  стартуют одновременно; первая удача открывает окно 1.5 c для источников с более высоким
  приоритетом, после чего принимается лучший по порядку каскада; жёсткий таймаут одного источника
  12 c; отклонённый валидатором поток не блокирует остальные. Smart Replace по-прежнему ищет
  параллельно (таймаут 7 c) и разрешает кандидатов параллельно (8 c, до 3 лучших). Новые тесты:
  «зависший приоритетный источник не задерживает быстрый» (10 мс + окно против 30 c),
  «быстрый приоритетный выигрывает в окне», «отказ валидатора → следующий источник». Всего в
  `resolver` 9 тестов.
- **SoundCloud:** HLS-транскодинги (`/stream/hls` → `playlist.m3u8`), mobile `client_id` из
  `m.soundcloud.com`, глобальный кэш client_id по `api_base`, отбрасывание `snipped`/`/preview/`
  и < 35 c. На данном РФ-egress сегменты CloudFront HLS не скачиваются (см. ограничения) —
  источник остаётся для VPN/других сетей.
- **YouTube Music (YTM) — улучшения по мотивам BloodyTube (MIT, `harshabuddala/bloodytube`):**
  - прямой **IPv6-фолбэк** для InnerTube POST (`post_json_via_ipv6`, `is_global_ipv6` — только
    `2000::/3`, `resolve_global_ipv6` через AAAA, TLS SNI сохраняется за URL-хостом): при
    транспортной ошибке обычного маршрута или bot-check (`LOGIN_REQUIRED` / «not a bot»)
    запрос повторяется один раз по IPv6; при неудаче — 60-секундный cooldown, чтобы на
    IPv4-only сетях не платить DNS-запросом на каждый трек. Это путь для сетей, где IPv4
    YouTube заблокирован/ограничен, а IPv6 работает;
  - **visitor_id endpoint** (`POST {origin}/youtubei/v1/visitor_id`, WEB_REMIX-контекст) как
    запасной способ получить анонимный visitor id после `sw.js_data` и до HTML-сканирования;
  - актуальные версии клиентов WEB_REMIX `1.20261213.16.00` / WEB `2.20261201.01.00`;
  - `visitorData` читается и из `responseContext`, и из `context.client` ответа.
    Тесты: 39 (`ytm`), включая классификацию IPv6/bot-check и фолбэк через visitor_id.
- **Проверка полноты потока (whole-stream validation):** `HttpStreamValidator` по-прежнему
  проверяет первые 1 КБ (HTML/JSON bot-check отбрасываются), а если в URL есть `clen=<байт>`
  (googlevideo), параллельно запрашивает последние 2 байта (`Range: bytes=clen-2..clen-1`) и
  требует `206 Partial Content` — обрезанный/подменённый поток не попадёт в mpv. Тест
  `stream_expected_bytes_reads_clen_only_from_query`.
- **Чарты Apple:** базовый URL исправлен на `https://rss.marketingtools.apple.com`; трек Apple
  получает дублирующий hint `itunes`; `merge_itunes_lookup` + `catalog_charts_provider`
  обогащают Apple-чарты из публичного iTunes lookup (album, duration, year, ISRC, обложка 600×600)
  best-effort; тест `itunes_lookup_enriches_apple_chart_tracks`.
- **Ранжирование каталога** (`catalog_relevance_score`, `has_unrequested_variant_marker`):
  точное совпадение artist+title (110), artist-имя как запрос (95) и title как запрос (80) выше
  каверов/сборников; live/remix/karaoke/slowed и т.п. штрафуются (−25), если не запрошены; тесты
  в `core_api` (включая «Daft Punk» → песни Daft Punk выше кавера Pentatonix, «Кино» → Кино выше
  одноимённого трека). `core_api --lib`: 31 тест.
- **Flutter-клиент:**
  - авто-скип недоступных карточек каталога в `PlayerController` (счётчик `_autoSkipCount`,
    сброс в новой сессии/`retryCurrent`), сокращённое сообщение об ошибке; тест
    `catalog cascade failure skips to the next playable track and all-failed queue shows concise error`;
  - «Моя волна»: пресеты «Русская волна»/«Европейская волна», смешанные RU/EU сиды по
    настроениям; для «Европейской волны» — отдельные EU-сиды по каждому настроению; исключённые
    исполнители не попадают в сиды; исправлен баг `_onlineSeeds` (веса вкуса `artist:…`/
    `track:<uuid>` больше не уходят в каталог сырыми ключами — только имена артистов, до 2, +
    профильные сиды); **двухволновое расширение каталога** (если первый батч из 5 сидов дал
    < 12 новых кандидатов, параллельно запускается второй из оставшихся и курируемых запасных
    артистов, до 10 запросов); новые сообщения о подборе из онлайн-каталога (Muzofond,
    SoundCloud, JioSaavn); **разнообразие исполнителей** в `wave_engine::generate_wave` (при
    пуле ≥ 4 артистов — не более 2 треков одного исполнителя, порядок по score); тесты
    `app/test/wave_seeds_test.dart` (2) и `wave_engine` (9);
  - настройки источников: `muzofond` в порядке каскада по умолчанию и в чипах, статус-пилюля
    «Muzofond: полные треки без ключа», «Audius: полные треки без ключа»; ARB-ключи ru/en,
    `cargo xtask l10n` — 1608 сообщений.
- **Нативный Android-клиент:** `NativeSourcesCodec` (порядок каскада + `muzofond`,
  `muzofondEnabled`/`muzofondBaseUrl`, `audiusEnabled`/`audiusBaseUrl` в `SourcesStatus` и
  парсере, метки `Muzofond`/`Audius`),
  `NativeScreens` — строка статуса Muzofond; тест `NativeSourcesCodecTest` обновлён.
- **Сборка:** Cargokit (`app/rust_builder/cargokit/build_tool/lib/src/android_environment.dart`)
  транслирует NDK r28 `-mfix-cortex-a53-843419` в `-Wl,--fix-cortex-a53-843419` (включая
  `@response-file`), иначе `.so` не собирался и Gradle упаковывал устаревший `libcore_api.so`
  (FRB hash mismatch); `app/android/gradle.properties`: heap Gradle daemon снижен с 8G до 3G
  (+`kotlin.daemon.jvmargs=-Xmx1G`) — JVM-краш `insufficient memory` на машинах с 8 GB RAM.

### 20.2. Проверки

- Rust-таргетно: `cargo test -p sources --quiet muzofond` → `4 passed`; `audius` → `4 passed`;
  `cargo test -p resolver` → `9 passed`; `cargo test -p core_api --lib` → `32 passed; 0 failed`;
  `cargo test -p wave_engine` → `9 passed`.
- Flutter: `flutter analyze --no-pub` → `No issues found!`; `flutter test --no-pub
--concurrency=1` → `427: All tests passed!` (включая `wave_seeds_test.dart` — 2 теста: русская
  волна с двухволновым расширением и иностранная волна с EU-сидами/исключениями — и авто-скип в
  `playback_recovery_test.dart`).
- `cargo xtask check-all` → **21/21 PASS**, `check-all: ALL PASSED`: `audit:*` (7), `db:migrations`,
  `l10n:catalogs` (1608 сообщений), `validate:health-assets`, rust fmt/clippy xtask+rust_core+
  sync_server, `rust:test (xtask)` 30, `rust:test (rust_core)` **712 тестов в 69 блоках, 0 failed**
  (`sources` 160: `muzofond` 4, `audius` 4, `ytm` 39; `resolver` 9; `core_api` 32; `wave_engine`
  9), `rust:test (sync_server)` 32, `flutter:analyze`, `flutter:test` (427).
- Native: `.\gradlew.bat :app:testDebugUnitTest --tests
"dev.thodstein.omnimusic.native.NativeSourcesCodecTest"` → `BUILD SUCCESSFUL`,
  `:app:compileDebugKotlin` без ошибок.
- Сборка APK (Windows, arm64-v8a, Cargokit): `flutter build apk --release
--target-platform android-arm64` → `Built build\app\outputs\flutter-apk\app-release.apk
(64.0MB)`, свежий `libcore_api.so` 35 136 176 байт внутри APK (67 122 180 байт).
- **Устройство:** OPPO CPH2725 (`adb -s ed5d93d4`), Android 16 (API 36), arm64-v8a, USB,
  РФ-egress без VPN. Установлен локальный release-APK (`adb install -r` → `Success`), запуск без
  FRB-ошибок (после `am force-stop` холодный старт).
  - Поиск «Daft Punk» → «Лучший результат: Deezer · Aerodynamic — Daft Punk» (исправленное
    ранжирование); воспроизведение: `media_session state=PLAYING(3) position=51301` (> 30 c) —
    полный трек через Muzofond.
  - Поиск «Кино» → «Лучший результат: Deezer · Апрель — Кино»; воспроизведение:
    `state=PLAYING(3) position=176251` (2:56, полный трек через Muzofond).
  - «Моя волна» с пресетом «Русская волна» (настройки: Вокал и язык, Окно истории, Исключённые
    исполнители, Быстрые пресеты — «Русская волна», «Европейская волна», «Для работы», «Спорт»,
    «Утро», «Вечер», «Открытия», «Неделя», «Сон», «Комфорт» — видны на устройстве):
    `Слушать волну` → очередь «27 треков», исполнители Макс Корж и др.; воспроизведение
    «Шантаж — Макс Корж»: `state=PLAYING(3) position=66051` и `position=86050` (> 30 c, полный
    трек); далее очередь автоматически переходит к следующим трекам («Кукушка — Кино» доиграла
    до конца). До исправления `_onlineSeeds` волна сжималась до 1 трека («Тонуть — BIGVIZA»),
    который не находился ни в одном источнике — баг воспроизведён и закрыт.
  - Настройки → «Источники полных треков»: чипы каскада включают «Muzofond» и «Audius» перед
    «Превью 30 с»; пилюли «JioSaavn: полные треки без ключа», «Muzofond: полные треки без
    ключа», «Audius: полные треки без ключа», «SoundCloud: включён», «Bandcamp: включён»,
    «Превью 30 с: выключено».
  - «Европейская волна» (пресет применён на устройстве): `Слушать волну` → сразу играет
    «Digital Love — Daft Punk», `state=PLAYING(3) position=59250` (> 30 c, полный трек).
  - Радио: станция «Radio Record» → `state=PLAYING(3) metadata=Radio Record, Интернет-радио, RU`.
  - Авто-скип и сокращённая ошибка недоступного трека покрыты unit-тестом
    `playback_recovery_test.dart`.

### 20.3. Честные ограничения

- **YouTube Music / YouTube** с РФ-egress без VPN недоступны (InnerTube/`googlevideo` таймаут);
  с VPN работают, но в этой проверке VPN не включался.
- **SoundCloud HLS** на данном egress: сегменты `playback.media-streaming.soundcloud.cloud`
  (CloudFront) не отдаются (`ffmpeg: tcp: ffurl_read returned 0xffffff92` / `hls: Failed to open
segment 0`); источник оставлен для VPN/других сетей, полные треки в РФ-сети закрывает Muzofond.
- **Bandcamp** — Cloudflare-челлендж, **JioSaavn CDN** медленный/недоступный с этого egress;
  **MusicBrainz** отвечает 503/таймаутом (не влияет на выдачу: Deezer/iTunes/Apple работают).
- **Muzofond** — публичный каталог без официального API: парсер HTML и разрешение URL по
  hint/метаданным могут потребовать поддержки при смене разметки; для редких/неизвестных треков
  возвращается честная ошибка «Полная версия трека не найдена…» с авто-скипом.
- Живые аккаунты (Deezer ARL, Qobuz, Spotify, YT) и микрофон в этой проверке не задействованы;
  локальная сборка APK подписана локальным ключом (релизный артефакт собирает CI с `ANDROID_*`
  секретами), версия/код не менялись (1.0.0).
- **BloodyTube (`harshabuddala/bloodytube`, MIT):** изучен протокол (WEB_REMIX/VISIONOS 0.1 +
  visitor, `visitor_id` endpoint, `clen` tail-range проверка, IPv6-фолбэк SixLine). Перенесены
  именно протокольные идеи (без копирования кода): IPv6-фолбэк InnerTube, `visitor_id`,
  whole-stream проверка по `clen`, актуальные версии клиентов. На проверочном телефоне глобального
  IPv6 нет (wlan0 только link-local `fe80::/64`, `ip -6 route` пуст), поэтому IPv6-фолбэк на
  устройстве не срабатывает. Сам BloodyTube на телефоне не устанавливался; на устройстве
  присутствует сторонний `tun0` (VPN-интерфейс), через который сейчас доступны
  `youtubei.googleapis.com:443`/`music.youtube.com:443` (`nc` OK), и каталог OmniMusic отдаёт
  треки «YouTube Music». Наш YTM-путь при доступном YouTube проверен live-probe на ПК (Земфира,
  The Weeknd, Adele, Инстасамка, Макс Корж, Coldplay разрешались через `youtube`/`youtube_video`).
