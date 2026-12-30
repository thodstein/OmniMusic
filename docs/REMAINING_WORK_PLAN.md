# OmniMusic — что осталось сделать (полный план)

- **Дата аудита:** 2026-12-29
- **База:** коммит `af2f7a7` (`main`, `origin/main`); на 2026-12-29 репозиторий
  `thodstein/OmniMusic` переведён в **public**, `cargo xtask check-all` (19/19 PASS), CI
  `check-all` + `native-android` зелёные, тег `v0.1.0` и GitHub Release опубликованы.
- **Цель документа:** честно зафиксировать недоделанное/частичное относительно ТЗ 01–04
  и превратить это в исполнимый план с приоритетами, критериями приёмки и командами.
- **Важно:** этот файл не меняет статусы в `PROGRESS.md`/отчётах; после выполнения пунктов
  ниже отчёты нужно синхронизировать (см. Phase 0).

## 0. Статус выполнения (обновлено 2026-12-29 после доработки)

> 0.2.0 (2026-12-30): сверх плана R-01…R-33 реализованы скробблинг Last.fm/ListenBrainz,
> подкасты/RSS, экспорт плейлистов и темы — см. `docs/MAX_PLAN.md`, `docs/VERIFICATION.md` §8,
> `docs/RELEASE_NOTES.md` (0.2.0).
>
> 0.3.0 (2026-12-30): закрыты остатки §4 `docs/MAX_PLAN.md` — batch-скробблинг, regex-правила,
> OPML/скачивание подкастов и миграция 0005, страница плейлистов и экспорт избранного/радио,
> Wrapped 2.0, палитра из обложки/оформление, native-темы — см. `docs/VERIFICATION.md` §9.
>
> 0.4.0 (2026-12-31): рабочий плеер Windows/Android (HTTP-прокси для mpv, proxy/headers в ExoPlayer,
> авто-повтор и ошибки в UI, кэш резолвов, YTM IOS 20.10.4, каскад без «шторма» Smart Replace),
> fail-closed VPN без узла, встроенные публичные ключи Last.fm/AcoustID/InnerTube, native OPML и
> «Добавить в плейлист», живой `cargo xtask playback-smoke` — см. `docs/MAX_PLAN.md` §5,
> `docs/VERIFICATION.md` §10.

План выполнен по коду и локальным проверкам; ниже — фактический статус каждого R-пункта.
Доказательства: `docs/VERIFICATION.md`, `docs/RELEASE_NOTES.md`, `PROGRESS.md`.

| ID   | Итог                                    | Что сделано / внешнее ограничение                                                                                                                                                                                                |
| ---- | --------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| R-01 | done (live)                             | `cargo xtask health-smoke`: Deezer/iTunes/LRCLIB/Radio Browser OK; YTM при повторном прогоне тоже OK (в первом — BLOCK напрямую, ожидаемо VPN)                                                                                   |
| R-02 | done (local)                            | `build-release` пересобран; Windows EXE startup-smoke выполнен локально (см. `VERIFICATION.md`)                                                                                                                                  |
| R-03 | external                                | код/юнит-тесты готовы; реальное устройство/DHU/AVRCP требуют оборудования                                                                                                                                                        |
| R-04 | done                                    | CI `52447218759` (`check-all` + `native-android`) — success; тег `v0.1.0` и GitHub Release с APK/ZIP/`latest.json`/`SHA256SUMS` опубликованы; `release.yml` исправлен (предустановленный Android SDK)                            |
| R-05 | done                                    | релизный APK подписан ключом CN=OmniMusic (SHA-256 `b7591ce3…35d5`), секреты `ANDROID_KEYSTORE_*` в GitHub Secrets; keystore вне репозитория                                                                                     |
| R-06 | done                                    | репозиторий переведён в **public**; URL из `latest.json` доступны анонимно                                                                                                                                                       |
| R-07 | done                                    | job `native-android` в `.github/workflows/ci.yml`: JDK 21, SDK/NDK 28.2, `cargo ndk`, `gradlew test/assembleDebug`                                                                                                               |
| R-08 | done (JVM) / external (instrumentation) | новые JVM-тесты нативного клиента; `connectedDebugAndroidTest` требует устройства                                                                                                                                                |
| R-09 | done (code) / external (device)         | AppWidgetProvider, static/dynamic shortcuts, volume-key receiver, Pocket Lock (proximity EventChannel), manifest/ресурсы                                                                                                         |
| R-10 | done                                    | Windows Mini-HUD (`flutter_window.cpp` MethodChannel + `/hud`), `Ctrl+K` палитра команд, `Ctrl+H`, `Ctrl+L`                                                                                                                      |
| R-11 | done                                    | `audio_session` interruptions → ducking/smart pause/resume, настройки в Settings, тесты с FakeAudioEngine                                                                                                                        |
| R-12 | done                                    | Sleep Timer fade-out (настраиваемый), Shake-to-extend (акселерометр EventChannel + fake), extend/cancel                                                                                                                          |
| R-13 | done                                    | Travel/Eco режимы (настройки + eco-лимиты Wave), Intents/CLI (`app_intents.dart`, deep links, `--play/--next/--search/--hud`), now_playing_log из ICY/AcoustID                                                                   |
| R-14 | done (Flutter)                          | Android Auto browse tree 4 узла + пагинация ≤50, `onPlayFromSearch`, кастомные кнопки, `ArtworkProvider` content:// обложки; native-клиент также имеет полный Browse Tree                                                        |
| R-15 | done                                    | миграция `0003` (`clips`), `ClipsController`/`ClipsPage` + `media_kit_video` предпросмотр + PiP-кнопка                                                                                                                           |
| R-16 | done                                    | `tags_read_json`/`tags_write_json` (lofty) + UI редактора тегов/обложек в Tools; тесты                                                                                                                                           |
| R-17 | done                                    | радикс-2 FFT + `spectrum_bands` в Rust, `spectrum_frame` с кэшем PCM, `AudioVisualizer` в Player/HUD (off/economy/full)                                                                                                          |
| R-18 | done (encode/decode)                    | QR encode (`qrcode`) + локальный decode изображения (`rqrr`) в Rust, `QrPage`, пресеты LAN/VPN; камера-сканер заменена выбором изображения (без GMS/MLKit)                                                                       |
| R-19 | done (external tool)                    | `radio_fpcalc_json` (Chromaprint `fpcalc`) + `acoustid_lookup_json` (AcoustID API), UI «Распознать», запись в `now_playing_log`; без `fpcalc`/ключа — явная ошибка                                                               |
| R-20 | done                                    | «В медиатеку»/«Скачать версию» по ICY через каталог/загрузчик; Radio Browser/ICY/запись/reconnect-хелперы                                                                                                                        |
| R-21 | done                                    | Android `AlarmManager` + notification channel + `AlarmReceiver` + reschedule + deep link, fallback in-app таймер                                                                                                                 |
| R-22 | done                                    | `ToolsController.matchImport` создаёт `tracks` + `playlists` + `playlist_tracks` + `import_jobs`; тест полного цикла                                                                                                             |
| R-23 | done (без TLS)                          | LAN UDP discovery responder, `lan_discover_hosts`, Handoff/Jam (очередь/позиция/громкость, 2с Jam-синхронизация), QR-пейринг, `sync_peers`; TLS/mTLS не настроен (в состоянии нет секретов) — зафиксировано в `RELEASE_NOTES.md` |
| R-24 | done                                    | `sync_server` rate limiting (per-IP/per-username, 429+Retry-After), security-заголовки, 21 тест, `docs/SYNC_SERVER_DEPLOY.md`                                                                                                    |
| R-25 | done                                    | `track_features` заполняется анализом (`analyze_track_file` + `WaveController.analyzeLocalTracks`); `track_chapters`, `eq_presets`, `auto_eq_cache`, `track_search_cache` используются в runtime/UI                              |
| R-26 | done                                    | `PlayerLyricsPanel` — синхронные строки с подсветкой и переводом в `PlayerPage` + кэш; тесты                                                                                                                                     |
| R-27 | done (осознанные границы)               | каскад: local → lossless relays → YTM → video fallback+SponsorBlock → SoundCloud → Bandcamp; OpenSubsonic отдельным режимом; PromoDJ отключён осознанно; slskd/Telegram только флаги                                             |
| R-28 | done (external tool)                    | `ffmpeg` статус в Settings/Downloads, явная ошибка, тесты/док                                                                                                                                                                    |
| R-29 | done (native parity)                    | нативный клиент: DSP Equalizer, загрузки/хранилище, синхронизация/E2EE/backup, радио/запись/будильники, плейлисты/импорт/аккорды/синхронные тексты, Subsonic/каталог, updater — см. `VERIFICATION.md`                            |
| R-30 | done                                    | `OmniDatabase.kt` применяет shared-миграции v1–v3, канонические таблицы favorites/playlists/tracks/radio_stations/now_playing_log, бэкап/WAL/FTS5-fallback, JVM-тесты                                                            |
| R-31 | done                                    | `PROGRESS.md`, `README.md`, `AUDIT_REPORT.md`, `SPRINT_2_7_REPORT.md`, `RELEASE_NOTES.md`, `VERIFICATION.md` синхронизированы с фактами                                                                                          |
| R-32 | partial (external)                      | миграции/бэкапы/тесты проходят; бенчмарки 10k треков/RAM/60-120fps на реальном устройстве не выполнялись                                                                                                                         |
| R-33 | done (fixtures)                         | реальные WAV-фикстуры: анализ BPM/Camelot/энергия, FFT-спектр, теги/обложка, рингтон; DSP-фильтры покрыты unit-тестами; аудио-качество на FLAC/Opus/MP3 требует `ffmpeg`-фикстур                                                 |

## 1. Что подтверждено локально (не переделывать)

- Rust workspace 17 крейтов + отдельный `sync_server` (13 тестов), `cargo test --workspace`,
  `clippy -D warnings`, `fmt --check` — проходят.
- Flutter: `flutter analyze --no-pub` чисто, 22 теста (`sprint_2_7_test.dart` 8,
  `navigation_test.dart`, `widget_test.dart`, `controllers_test.dart`, `database_test.dart`).
- Нативный Android: `:app:testDebugUnitTest` 8 JVM-тестов, `:app:assembleDebug` OK;
  UniFFI-биндинги и `libomnimusic_uniffi.so` (arm64-v8a) пересобраны; `OmniDatabase.kt`
  применяет shared-миграции v1/v2; `SecureSecretStore.kt` (Android Keystore AES-GCM) хранит
  VPN-узлы/подписку; есть вкладка «Инструменты» (тексты, storage scan, updater check, история).
- Артефакты `cargo xtask build-release --version 0.1.0`: APK 40.0 MiB
  (`7e9aba02…`), Windows ZIP 61.4 MiB (`f062f8d2…`), `apk-size-check` OK.
- `db-migration-test`, `audit:no-python/secrets/skills/url-policy/structure/gms-free` — PASS.

## 2. Что не доделано или выполнено не полностью

Статусы: **MISSING** — в коде/UI отсутствует; **PARTIAL** — есть ядро/часть UI, но объём ТЗ
закрыт не полностью; **VERIFY** — реализовано локально, но нет обязательной проверки/выпуска.

| ID   | Область / требование ТЗ                                                                                                        | Статус              | Факт / где смотреть                                                                                                                                                                                                                                                                                                                                                                      |
| ---- | ------------------------------------------------------------------------------------------------------------------------------ | ------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| R-01 | Live-проверка источников (`cargo xtask health-smoke` без `--skip-live`)                                                        | VERIFY              | В `check-all` входит только `--skip-live`; реальные Deezer/iTunes/LRCLIB/Radio Browser SRV/YTM не проверялись                                                                                                                                                                                                                                                                            |
| R-02 | Windows release EXE launch-smoke после Спринтов 2–7                                                                            | VERIFY              | ZIP собран, запуск нового EXE не перепроверялся (был только в Спринте 0–1)                                                                                                                                                                                                                                                                                                               |
| R-03 | Android device smoke + Android Auto DHU + Car Mode/AVRCP 1.6                                                                   | VERIFY              | Нет подключённого устройства/эмулятора/DHU; приёмка UI и Auto на железе не выполнялась                                                                                                                                                                                                                                                                                                   |
| R-04 | GitHub Actions `ci.yml`/`release.yml` и реальный GitHub Release `v0.1.0`                                                       | MISSING             | Workflows ни разу не запускались; тег `v0.1.0` и Release не созданы; `dist/latest.json` содержит еще не существующие URL `releases/download/v0.1.0/...`; `docs/RELEASE_NOTES.md` отсутствует                                                                                                                                                                                             |
| R-05 | Подпись релизного APK ключом из секретов                                                                                       | VERIFY              | Локальный APK подписан debug-ключом (нет `app/android/key.properties`); секреты `ANDROID_KEYSTORE_*` не проверены                                                                                                                                                                                                                                                                        |
| R-06 | Видимость репозитория и публичные self-hosted ссылки                                                                           | VERIFY              | Репозиторий создан **private**; анонимные ссылки `latest.json`/Release работать не будут, пока репозиторий не станет public или updater не получит авторизацию                                                                                                                                                                                                                           |
| R-07 | CI для нативного Android-клиента                                                                                               | MISSING             | `ci.yml` не запускает `cargo ndk ... uniffi_bridge`, `gradlew :app:testDebugUnitTest :app:assembleDebug`; `app/src/main/jniLibs/.../libomnimusic_uniffi.so` игнорируется git (`app_android_native/.gitignore`) и в CI не пересобирается                                                                                                                                                  |
| R-08 | Инструментальные/Compose-тесты нативного клиента                                                                               | MISSING             | Только 8 JVM-тестов (`CatalogAndMediaIdTest` 5 + `MigrationScriptTest` 3); `OmniDatabase` (реальный SQLite, бэкап, миграция v1→v2, FTS5-fallback) и `SecureSecretStore` (AndroidKeyStore) не проверены instrumentation-тестами                                                                                                                                                           |
| R-09 | Android widgets, App Shortcuts, кнопки громкости, Pocket Lock                                                                  | MISSING             | В `app/android/app/src/main/AndroidManifest.xml` только `AudioService` и `MediaButtonReceiver`; нет `AppWidgetProvider`, `shortcuts.xml`, обработки volume/Pocket Lock. В `app_android_native` этого тоже нет                                                                                                                                                                            |
| R-10 | Windows Mini-HUD и горячая клавиша `Ctrl+K`                                                                                    | MISSING             | В `app/lib` нет `Shortcuts`/`SingleActivator`/Mini-HUD; поиск/окно HUD не реализованы                                                                                                                                                                                                                                                                                                    |
| R-11 | Audio Ducking и Smart Pause (уведомления/звонки/другие приложения)                                                             | PARTIAL             | `app/lib/audio/audio_engine.dart` только `AudioSession.configure(music())`; нет ducking-колбэков, smart pause и fade-out при прерывании                                                                                                                                                                                                                                                  |
| R-12 | Глобальный Sleep Timer: fade-out, Shake-to-extend                                                                              | PARTIAL             | Таймер и «до конца трека» есть в `player_controller.dart`/`radio_tools_page.dart`; fade-out и Shake-to-extend отсутствуют                                                                                                                                                                                                                                                                |
| R-13 | Travel / Eco mode; Intents/CLI-управление; «Now Playing Log»                                                                   | MISSING / PARTIAL   | Нет UI/логики Travel/Eco; нет обработки `omnimusic://`/CLI-аргументов; таблица `now_playing_log` и repo-методы `addNowPlaying`/`nowPlayingLog` есть, но в Flutter не вызываются                                                                                                                                                                                                          |
| R-14 | Android Auto в Flutter-клиенте: Browse Tree 4 узла с пагинацией, `onPlayFromSearch`, кастомные кнопки, ContentProvider обложек | PARTIAL             | Декларация `com.google.android.gms.car.application` + `automotive_app_desc.xml` в манифесте есть; используется стандартный `audio_service` без 4-корневого Browse Tree/пагинации/кастомного ContentProvider. Полный Browse Tree/поиск/кнопки/`CoverArtProvider` есть только в `app_android_native`                                                                                       |
| R-15 | Клипы (video clip), PiP                                                                                                        | MISSING             | В `app/lib` и Rust нет video/PiP/clip-редактора; `media_kit_video` подключён, но клипов/PiP нет                                                                                                                                                                                                                                                                                          |
| R-16 | HQ-обложки и редактор тегов (`lofty`)                                                                                          | PARTIAL             | `downloader::write_track_tags` и запись тегов/обложки только при скачивании (`embedCover/saveLrc`); редактора тегов/обложек для существующих треков нет                                                                                                                                                                                                                                  |
| R-17 | FFT-визуализатор                                                                                                               | MISSING             | Есть только `ringtone_waveform` (пики WAV) в `downloader`; FFT/спектрального визуализатора в UI нет                                                                                                                                                                                                                                                                                      |
| R-18 | QR-перенос (VPN/конфиг/синхронизация)                                                                                          | MISSING             | В `app/lib` нет генерации/сканирования QR; `sync_peers.fingerprint` — только колонка БД                                                                                                                                                                                                                                                                                                  |
| R-19 | Фингерпринтинг радио (AcoustID/Chromaprint) и распознавание эфира                                                              | MISSING             | В `radio_engine` только ICY-парсинг; AcoustID/Chromaprint/распознавания нет; `now_playing_log` в Flutter не пишется                                                                                                                                                                                                                                                                      |
| R-20 | Радио: «В медиатеку» / «Скачать версию» станции, полноценный reconnect/буфер в UI                                              | PARTIAL             | Есть Radio Browser, плейлисты, favorites, ICY, запись эфира, Sleep Timer, будильники; кнопок «В медиатеку»/«Скачать версию» и фингерпринта нет; reconnect-логика ядра не покрыта интеграционным тестом с реальным потоком                                                                                                                                                                |
| R-21 | Будильник как системный (фоновый)                                                                                              | PARTIAL             | `radio_tools_page.dart` честно указывает: таймер работает только пока приложение запущено (проверка каждые 20 с), системный AlarmManager/notification-канал не используется                                                                                                                                                                                                              |
| R-22 | Импорт плейлистов: фактическое создание треков/плейлиста в БД                                                                  | PARTIAL             | `ToolsController.matchImport` парсит, матчит и сохраняет `import_jobs`, но не создаёт записи `playlists/playlist_tracks` из результата матчинга                                                                                                                                                                                                                                          |
| R-23 | Синхронизация: mDNS-обнаружение, mTLS/pinning, QR-пейринг, полный LAN Jam/Handoff                                              | PARTIAL             | `sync_engine::lan_discover` есть в Rust, но не проброшен в `core_api`/UI; `SyncController` использует ручной адрес, HTTP без mTLS; `jamMode` всегда `false` в UI; Handoff/Jam-сценарий не доведён до пользовательского workflow                                                                                                                                                          |
| R-24 | Синхронизация: production-защита `sync_server` (TLS/проксирование, rate limit, аудит)                                          | VERIFY              | Сервер хранит zero-knowledge snapshots; проверка только локальными тестами, без reverse-proxy/TLS и нагрузочных тестов                                                                                                                                                                                                                                                                   |
| R-25 | Persistence/движки: не все таблицы 0002 имеют runtime-цикл                                                                     | PARTIAL             | `track_features` никто не заполняет (читается в `wave_controller.dart`, но `saveTrackFeatures` не вызывается); `track_chapters`, `track_search_cache`, `eq_presets`, `auto_eq_cache` не используются UI/движками; BPM/Camelot/energy анализ треков отсутствует                                                                                                                           |
| R-26 | Тексты: синхронизированное отображение в плеере/караоке                                                                        | PARTIAL             | Каскад/поиск/перевод/кэш/LRC-парсер и экран «Инструменты» есть; синхронного показа строк в `PlayerPage` нет                                                                                                                                                                                                                                                                              |
| R-27 | Каскад источников: полнота 6 уровней и внешние адаптеры                                                                        | PARTIAL             | В каскаде lossless-релеи, YTM, YouTube video fallback, SoundCloud, Bandcamp; PromoDJ осознанно отключён; OpenSubsonic — отдельный режим, не в общем каскаде; slskd/Telegram и др. адаптеры из ТЗ не реализованы; YTM cipher-only/n-param обход не решён                                                                                                                                  |
| R-28 | FLAC→Opus                                                                                                                      | PARTIAL (осознанно) | Требует внешний `ffmpeg`; без него явная ошибка. Нет авто-обнаружения/подсказки в UI и альтернативы (встроенного декодера/кодера)                                                                                                                                                                                                                                                        |
| R-29 | Нативный Android: паритет с Flutter                                                                                            | PARTIAL             | Нет DSP-применения к Media3 ExoPlayer (DSP-фильтры libmpv работают только во Flutter), нет очереди загрузок/хранилища, синхронизации/E2EE/backup/LAN, записи радио/будильников, импорта/плейлистов/аккордов/перевода текстов, Smart Replace/каталога/Subsonic. Есть: локальный скан, поиск YTM, Radio Browser, волна, скачивание из поиска, тексты, storage scan, updater check, история |
| R-30 | Нативный Android: БД использует только часть shared-схемы                                                                      | PARTIAL             | `OmniDatabase.kt` применяет все таблицы, но реально пишет `settings` (legacy JSON), `tracks` (минимальные строки), `play_history`, `radio_history`; `favorites/radio_stations/playlists` и остальные таблицы не используются; при отсутствии FTS5 таблица/триггеры `tracks_fts` пропускаются                                                                                             |
| R-31 | Документация и отчёты соответствуют фактам                                                                                     | PARTIAL             | `PROGRESS.md` и `docs/AUDIT_REPORT.md` помечают Спринты 5–6 как `done (локальная верификация)`, хотя R-09…R-23 частично/полностью отсутствуют; `README.md` всё ещё говорит про «в работе» Спринты 2–7; `docs/RELEASE_NOTES.md` отсутствует; `latest.json` changelog описывает только Спринт 0–1                                                                                          |
| R-32 | Производительность/надёжность на больших данных                                                                                | VERIFY              | Нет бенчмарков 10 000+ треков, 60/120 fps, памяти Android ≤120 МБ, тестов восстановления после crash/повреждённой БД (кроме unit-теста `backupBeforeOpen`)                                                                                                                                                                                                                               |
| R-33 | Медиа-файлы: реальные аудио-тесты DSP (Skip Silence/DRC/Vocal Remover/кроссфейд) и записи радио                                | PARTIAL             | Unit-тесты проверяют сборку фильтра/парсеры, но не качество/поведение на реальных FLAC/Opus/MP3/радиопотоках                                                                                                                                                                                                                                                                             |

## 3. Полный план выполнения

Приоритеты: **P0** — без этого нельзя считать релиз/ТЗ закрытым; **P1** — ключевая
функциональность ТЗ; **P2** — полировка/расширения. Оценка в идеале — в человеко-днях
одного агента/разработчика, ориентировочно.

### Phase 0. Синхронизировать отчётность с фактами (P0, ~0.5 дня)

- [ ] **0.1** В `PROGRESS.md` и `docs/AUDIT_REPORT.md` понизить Спринты 5–6 до фактического
      состояния (`partial`): перечислить отсутствующие пункты R-09…R-23, не называть их `done`.
- [ ] **0.2** В `README.md` обновить статус (Спринты 0–7 реализованы частично: ядро и
      основные сценарии готовы, список остатка — ссылка на этот файл).
- [ ] **0.3** Создать `docs/RELEASE_NOTES.md` с фактическим составом 0.1.0 (Спринты 0–7,
      известные ограничения).
- [ ] **0.4** В `docs/SPRINT_2_7_REPORT.md` явно вынести раздел «Не реализовано/частично»
      со ссылками на R-коды этого плана.
- **Приёмка:** `cargo xtask check-all` зелёный; в `PROGRESS.md` нет `done` у отсутствующих
  функций; ссылки на R-коды консистентны.

### Phase 1. Релиз, CI и проверка на реальных средах (P0, ~2–4 дня)

- [ ] **1.1** Запустить `cargo xtask health-smoke` (live) и сохранить отчёт; при недоступности
      источника зафиксировать это как внешний факт, не подменяя Zero-Mock.
- [ ] **1.2** Пересобрать `cargo xtask build-release --version 0.1.0` (при необходимости —
      после правок), проверить Windows EXE запуск (`Start-Process` smoke / лог), проверить
      `cargo xtask apk-size-check`, `dist/SHA256SUMS`, `dist/latest.json`.
- [ ] **1.3** Настроить GitHub Secrets (`ANDROID_KEYSTORE_BASE64`,
      `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`), запустить
      `release.yml` (workflow_dispatch с `publish=true` или тег `v0.1.0`), убедиться, что
      `apksigner verify --print-certs` проходит и Release содержит APK/ZIP/latest.json/SHA256SUMS.
- [ ] **1.4** Запустить `ci.yml` на push/PR; добавить в CI job нативного Android:
      `cargo xtask codegen --skip-frb --skip-drift`, сборку `libomnimusic_uniffi.so`
      (`cargo ndk -t arm64-v8a -P 26 ...`), `gradlew :app:testDebugUnitTest :app:assembleDebug`.
      Решить вопрос хранения/кэширования `.so` (артефакт CI или сборка в job).
- [ ] **1.5** Решить видимость репозитория (public/private) и способ доступа updater к
      `latest.json`; проверить, что URL из `latest.json` реально скачиваются.
- [ ] **1.6** Прогнать `tools/android/adb-smoke.ps1` на реальном устройстве/эмуляторе
      (API 26+ и API 36), проверить Android Auto через Desktop Head Unit (если доступен),
      зафиксировать результаты в `docs/VERIFICATION.md`.
- **Приёмка:** зелёные CI-раны `ci.yml`/`release.yml`; опубликованный GitHub Release с
  проверенной подписью и ассетами; live health-smoke и Windows/Android smoke с логами.

### Phase 2. Спринт 5: Android Auto, системные интеграции, Windows UX (P0/P1, ~6–10 дней)

- [ ] **2.1 Android Auto (Flutter):** реализовать MediaBrowserService с 4 корневыми узлами
      (`wave`, `library`, `radio`, `smart_playlists`) и пагинацией ≤50, `onPlayFromSearch`,
      кастомные кнопки (лайк/дизлайк, wave-from-track, −15с/+30с, Smart Replace), локальный
      ContentProvider обложек (authority `dev.thodstein.omnimusic.artwork` или аналог,
      совместимый с `audio_service`), проверить на DHU.
- [ ] **2.2 Car Mode / AVRCP 1.6:** явный Car Mode (упрощённый UI/крупные кнопки по
      Bluetooth/состоянию), проверить метаданные и play/pause/next/prev через AVRCP на устройстве.
- [ ] **2.3 Android widgets/Shortcuts/громкость/Pocket Lock:** AppWidgetProvider (Now Playing /
      Wave), статические/динамические App Shortcuts, обработка `KEYCODE_VOLUME_*` при выключенном
      экране (через MediaSession/audio_service + native receiver), Pocket Lock (блокировка
      случайных нажатий по датчику приближения), manifest-регистрация и тесты.
- [ ] **2.4 Windows Mini-HUD и `Ctrl+K`:** компактное always-on-top окно/HUD с текущим треком
      и управлением; глобальная/внутриприложенческая горячая клавиша `Ctrl+K` (поиск/палитра
      команд); окно/трей-меню.
- [ ] **2.5 Audio Ducking / Smart Pause:** `audio_session` interruption-колбэки (звонок,
      уведомление, другое приложение) → плавное снижение громкости/пауза и восстановление;
      настройка в Settings; тесты с `FakeAudioEngine`.
- [ ] **2.6 Sleep Timer:** fade-out перед сном, Shake-to-extend (акселерометр на Android),
      глобальный таймер для Flutter и native, отмена/продление; тесты.
- [ ] **2.7 Travel/Eco mode:** переключатель режима (энергосбережение: реже обновления,
      отключение фоновых prefetch/scan, лимит кэша) + сохранение в настройках.
- [ ] **2.8 Intents/CLI и Now Playing Log:** deep-link/intent `omnimusic://play?...`,
      CLI-аргументы Windows (`--play`, `--next`, `--search`), запись `now_playing_log` из ICY
      и отображение «Что играло» в `RadioToolsPage`/настройках.
- **Приёмка:** Android Auto DHU-сценарии и AVRCP проверены; виджет/шорткаты/громкость/Pocket
  Lock работают на устройстве; `Ctrl+K`/Mini-HUD проверены на Windows; тесты на ducking,
  sleep fade, intents/CLI, now-playing log; `check-all` зелёный.

### Phase 3. Спринт 6: мультимедиа-утилиты, радио, синхронизация (P1, ~8–12 дней)

- [ ] **3.1 Клипы и PiP:** выбрать/обрезать видео-клип к треку (через `media_kit_video` или
      отдельный экран), PiP-окно на Android/Windows, сохранение метаданных клипа (миграция
      `0003_clips.sql` при необходимости), тесты.
- [ ] **3.2 Редактор тегов и HQ-обложек:** экран редактирования тегов/обложки существующего
      файла через `downloader::write_track_tags`/`lofty`, выбор HQ-обложки (Cover Art Archive/
      локальный файл), запись и обновление БД, backup/audit.
- [ ] **3.3 FFT-визуализатор:** поток FFT-данных из `media_kit`/Rust (или PCM-анализатор),
      визуализация в `PlayerPage`/Mini-HUD, throttling и настройка «выкл/эконом/полный».
- [ ] **3.4 QR-перенос:** QR для VPN-конфига/узлов (экспорт/импорт через secure storage),
      QR для LAN-пейринга (адрес+токен/отпечаток), сканирование камерой на Android, генерация
      QR в Windows; без секретов в логах/БД.
- [ ] **3.5 Фингерпринтинг радио:** интеграция AcoustID/Chromaprint (или локальный
      fingerprint-провайдер с явной деградацией, если внешний сервис недоступен), запись в
      `now_playing_log`, кнопка «Распознать», тесты на fixtures.
- [ ] **3.6 Радио «В медиатеку»/«Скачать версию»:** сохранить станцию/трек в библиотеку,
      скачать доступную версию (через существующий каскад/загрузчик) с явной ошибкой при
      отсутствии источника; интеграция с `radio_page`/`radio_tools_page`.
- [ ] **3.7 LAN mDNS + mTLS + Jam/Handoff:** пробросить `lan_discover` в `core_api`/UniFFI,
      mDNS-обнаружение, mTLS/pinning (сертификаты/отпечатки в secure storage), QR-пейринг,
      реальный Jam/Handoff (передача очереди/позиции/состояния), UI в `SyncPage`, тесты.
- [ ] **3.8 Фоновый будильник:** Android `AlarmManager`/notification (GMS-free) или
      WorkManager-подход с явным разрешением; fallback на in-app таймер; тесты.
- [ ] **3.9 Импорт в БД:** после `importMatchEntries` создавать плейлист/треки в
      `playlists`/`tracks`/`playlist_tracks` (или явный отчёт «не найдено»), не только
      `import_jobs`; тест полного цикла.
- [ ] **3.10 Синхронизированные тексты в плеере:** отображение LRC-строк по позиции в
      `PlayerPage`/MiniPlayer, перевод строк, кэш уже есть; тесты.
- [ ] **3.11 `sync_server` hardening:** reverse-proxy/TLS документация, rate limiting на
      register/login, проверка лимитов/таймаутов нагрузочным тестом, инструкция деплоя.
- **Приёмка:** каждая функция имеет UI-путь, тест (unit/widget/integration) и запись в
  `SPRINT_2_7_REPORT.md`; `check-all` зелёный; новые миграции проходят `db-migration-test`.

### Phase 4. Ядро: анализ треков, каскад и устойчивость источников (P1, ~4–7 дней)

- [ ] **4.1 Анализ `track_features`:** реализовать/подключить расчёт BPM/Key/energy
      (offsets/локальный анализ или явный провайдер) и запись в `track_features`; иначе
      Smart Playlists/Camelot Automix работают только по переданным вручную данным.
      Задействовать `track_chapters`, `track_search_cache`, `eq_presets`, `auto_eq_cache` или
      задокументировать их как зарезервированные.
- [ ] **4.2 Каскад источников:** привести к согласованному списку уровней (lossless-релеи,
      YTM, video fallback + SponsorBlock, SoundCloud, Bandcamp, OpenSubsonic/Subsonic, PromoDJ
      как opt-in при наличии разрешения); добавить недостающие адаптеры/фичефлаги, явные
      ошибки и fixture-тесты; решить/задокументировать slskd/Telegram.
- [ ] **4.3 YTM cipher-only/n-param:** реализовать обход или явно зафиксировать предел
      с fallback; расширить fixtures и тесты.
- [ ] **4.4 FLAC→Opus:** обнаружение `ffmpeg` в UI, понятная инструкция установки,
      настройка пути; тест с реальным ffmpeg (или skip с явным сообщением).
- [ ] **4.5 Реальные аудио-тесты:** фикстуры WAV/FLAC/Opus/MP3, проверка Skip Silence/DRC/
      Vocal Remover/микрофейда/кроссфейда/рингона/записи радио на уровне спектра/длительности.
- **Приёмка:** `track_features` заполняется и используется; каскад и источники покрыты
  fixture-тестами; `cargo test --workspace` + `health-smoke` (live) зелёные/объяснённые.

### Phase 5. Нативный Android-клиент до паритета и надёжности (P1/P2, ~7–10 дней)

- [ ] **5.1 DSP в Media3:** реализовать кастомную цепочку `AudioProcessor`/эквалайзер
      (или подключить Rust DSP через PCM/нативный мост) и применять настройки из
      `dsp_default_config_json`/`dsp_build_filter_json`, экран DSP в Compose.
- [ ] **5.2 Загрузки/хранилище:** очередь загрузок, статусы в SQLite, storage scan/prune,
      FLAC→Opus, рингтон-каттер, аудит медиатеки в native UI.
- [ ] **5.3 Синхронизация/E2EE/LAN:** регистрация/логин, push/pull, backup encrypt/decrypt,
      WebDAV/GitHub, LAN/clock sync — через новые UniFFI-методы и Android Keystore.
- [ ] **5.4 Радио/будильники/запись:** Radio Browser (есть), запись эфира, Sleep Timer,
      будильники, ICY-лог в `now_playing_log`.
- [ ] **5.5 Плейлисты/импорт/аккорды/перевод:** Smart Playlists, импорт, chords fetch/
      transpose, перевод текстов, синхронный текст в плеере.
- [ ] **5.6 Каталог/Smart Replace/Subsonic:** режимы поиска каталога и OpenSubsonic,
      Smart Replace, плейлисты.
- [ ] **5.7 БД:** перевести `LibraryStore` favorites/recent/radio на канонические таблицы
      (`tracks`, `favorites`, `radio_stations`), миграция legacy-данных, instrumentation-тесты
      SQLiteOpenHelper (v1→v2, бэкап, FTS5-fallback).
- [ ] **5.8 Splash/CRASH/updater:** проверка обновлений + скачивание/установка APK через
      FileProvider, диагностика, отображение версии; проверка `SecureSecretStore` на устройстве.
- [ ] **5.9 Тесты/сборка:** Compose UI smoke-тесты (или Robolectric), instrumentation-
      тесты, release-сборка нативного APK в CI (или явное решение не поставлять native APK в
      релизе; тогда убрать претензию «готовый клиент» из отчётов).
- **Приёмка:** native-клиент покрывает согласованный паритет-чеклист; `gradlew
:app:testDebugUnitTest :app:connectedDebugAndroidTest :app:assembleRelease` (где есть
  устройство) + CI-джоба зелёные; `.so` воспроизводимо собирается из исходников.

### Phase 6. Тестирование, производительность, приёмка (P1/P2, ~4–6 дней)

- [ ] **6.1 E2E-сценарии:** локальный скан → БД → волна → плеер; поиск YTM → resolve →
      play; каталог → Smart Replace → download; радио → запись → медиатека; sync push/pull →
      второй клиент; backup/restore; миграция v1→v2 на копии старой БД.
- [ ] **6.2 Производительность:** 10 000+ треков (Sliver-списки, отсутствие rebuild),
      RAM Android ≤120 МБ в фоне, 60/120 fps, размер кэша обложек, отсутствие фризов при смене
      Material You темы; замеры и пороги в отчёте.
- [ ] **6.3 Надёжность:** crash/restore БД (WAL+бэкап), повреждённые файлы, отсутствие сети,
      некорректные ответы источников, restart VPN, смена аудиоустройства.
- [ ] **6.4 Ручная матрица устройств:** Android 8 (API 26), Android 11/14/16, Windows 10/11;
      Android Auto DHU; AVRCP; Windows файловые диалоги/горячие клавиши.
- [ ] **6.5 Финальный аудит:** `cargo xtask check-all`, `gms-audit`, `db-migration-test`,
      `health-smoke` (live), `build-release`, `apk-size-check`; обновить все отчёты реальными
      результатами и хешами.
- **Приёмка:** подписанный чеклист приёмки в `docs/` с логами/скриншотами; все P0 закрыты,
  P1 либо закрыты, либо явно перенесены с обоснованием.

## 4. Порядок и зависимости

1. **Phase 0** → сразу приводит отчёты в соответствие (не требует кода).
2. **Phase 1.1–1.2** (локальные проверки) можно делать параллельно с Phase 0.
3. **Phase 1.3–1.5** зависят от решения по видимости репозитория и секретам.
4. **Phase 2** и **Phase 3** независимы по большей части; Phase 2.1/2.2 зависит от
   устройства/DHU для приёмки.
5. **Phase 4.1** нужен для полноценных Smart Playlists/Camelot (Phase 3/5 частично зависят).
6. **Phase 5** зависит от новых UniFFI-методов (Rust) — сначала обновлять `uniffi_bridge`
   и regenerate `omnimusic_uniffi.kt` + `libomnimusic_uniffi.so`.
7. **Phase 6** — после закрытия P0/P1; повторять `check-all` после каждой фазы.

## 5. Definition of Done для закрытия Спринтов 2–7

- [ ] Все пункты R-01…R-33 имеют статус `done`/`verified` либо явно оформлены как
      осознанное ограничение с обоснованием (как PromoDJ/ffmpeg).
- [ ] `cargo xtask check-all`, `gms-audit`, `db-migration-test`, `health-smoke` (live),
      `build-release`, `apk-size-check` зелёные; CI `ci.yml`/`release.yml` зелёные.
- [ ] Опубликован подписанный GitHub Release `v0.1.0` с APK/ZIP/latest.json/SHA256SUMS;
      URL из `latest.json` доступны (с учётом видимости репозитория).
- [ ] Android Auto DHU, реальное Android-устройство, Windows 10/11 и native Android-клиент
      прошли ручную приёмку; результаты приложены в `docs/`.
- [ ] `PROGRESS.md`, `docs/AUDIT_REPORT.md`, `docs/SPRINT_2_7_REPORT.md`, `README.md`,
      `docs/RELEASE_NOTES.md` отражают фактическое состояние без завышенных статусов.
