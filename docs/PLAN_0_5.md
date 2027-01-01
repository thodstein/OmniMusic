# OmniMusic — полный план 0.5.0 → 0.7.0: доноры, аудит, редизайн, закрытие внешних ограничений

> Статус на 2026-12-31: этап 0.5.0 выполнен в объёме «плеер без VPN (превью-резерв), единый
> поиск, «Моя волна» 2.0, редизайн Aurora/Broadcast, бэкап/восстановление, лирика 2.0, патч
> SMTC» — см. `docs/RELEASE_NOTES.md` 0.5.0 и `docs/VERIFICATION.md` §11. Пункты ниже, не
> вошедшие в 0.5.0 (Piped/Invidious-зеркала, WebView PO-token, чистый Rust transcode без
> ffmpeg, Chromaprint без fpcalc, TLS sync_server, LAN-auth/TLS, бенчмарки 10k, импорт
> стриминговых плейлистов, word-level караоке, cast/DLNA, плагины и др.), остаются планом
> 0.6.0/0.7.0.

Дата: 2026-12-31. База: `main` `04056d1` (OmniMusic 0.4.0, тег `v0.4.0`).
Документ — результат повторного аудита: 8 доноров (`donors/`), ТЗ 01–04, код `rust_core/`,
`app/`, `app_android_native/`, `sync_server/`, открытые источники/аналоги (декабрь 2026).
Ничего не скрывается: каждый пункт либо закрывается кодом, либо имеет явную пометку «внешнее
ограничение» с условием снятия.

## 0. Резюме

1. **Нет, из доноров взято не всё — примерно 60% значимых фич.** Полный разбор — §1. Крупные
   непортированные блоки: резервные копии приложения (Metrolist/Yuma/Bloomee), импорт плейлистов
   стриминговых сервисов (Metrolist/Yuma), лирика 2.0 с караоке/переводом (Metrolist/Yuma),
   плагины/аддоны (Bloomee/Yuma/Echo), cast/DLNA (MusicPod/Metrolist/Yuma), DSP-цепочка для
   native Media3 (Metrolist/Yuma), распознавание с микрофона/системы (Metrolist/Yuma),
   продвинутые DSP (Yuma), фоновый сервис записи/буфер радио (MusicPod/RadioDroid), Windows
   tray/onboarding (Bloomee), MPD/статистика Radio Browser (RadioDroid), наблюдаемость sing-box
   (Clash API), lossless-клиенты и relay (Yuma).
2. **Фальшивых потоков и `TODO`-заглушек в production-коде нет**, но есть 15+ «частичных» мест:
   пустой `lossless_relays`, `start_stream_recording`-заглушка трейта, `jamMode:false`, прекэш не
   вызывается из плеера, `track_search_cache` без читателя, LAN без аутентификации и т.д. — §2.
3. **Семь пунктов из сообщения пользователя** (YTM-бот-чек/PO-token/cipher; Last.fm/ListenBrainz
   «без ручной возни»; `ffmpeg`; `fpcalc`; TLS `sync_server`; бенчмарки 10k; VPN-узел) закрываются
   в 0.5.0 как P0 — §4.
4. **Редизайн.** Сейчас UI функциональный, но не «топ»: в Flutter **нигде, кроме подкастов, не
   рисуется обложка** (`MediaTile` — градиент+иконка, `PlayerPage` — `Icons.album_rounded`), нет
   анимаций/жестов, Windows-каркас двухколоночный без трея, i18n нет, Semantics почти нет. Три
   направления с open-source референсами и рекомендуемый гибрид — §5.
5. **Дорожная карта:** 0.5.0 «Фундамент» (P0 + редизайн-каркас + паритет-минимум), 0.6.0
   «Богатство функций» (донорские/TZ P1), 0.7.0 «Экосистема» (плагины, cast, ТВ, Desktop). §7.

## 1. Что взято из доноров, а что нет

| Донор                           | Взято                                                                                                               | Не взято / частично (кандидаты к порту)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **BloomeeTunes** (Flutter+Rust) | Smart Replace, офлайн-очередь скробблинга, EQ-подход, `media_kit`+FRB, ambient-идея                                 | WASM-плагины (источники/чарты/лирика) — нет; Discord Rich Presence — нет; полный backup/restore — нет; desktop tray/окно-настройки — нет; onboarding-оверлей — нет; индикатор горячих клавиш — нет; ambient artwork-фон — partial (только палитра/градиент)                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| **YumaPlayer** (Compose/Media3) | InnerTube-клиенты, SponsorBlock, AutoEQ, USB-DAC-флаг mpv, AudioSessionId, бит-перфект-настройки, browse tree       | JS-аддоны (QuickJS) — нет; Monochrome/Qobuz lossless — partial (релеи пустые); 7 провайдеров лирики, TTML/word-karaoke, романизация, offset, share-image, редактор — partial (LRCLIB/NetEase/YTM+MyMemory); AI-перевод/фильтр — нет; Discord OAuth+gateway — нет; Cast — нет; Canvas animated artwork — нет; PCM crossfade/crossmix, spatial/8D/reverb, dual-deck — partial; recovery/prefetcher — partial; Spotify-интеграция — нет; Listen Together — partial; Shazam-подобное распознавание — partial (только fpcalc); video mode (YTM видео+лирика) — нет; backup/restore — нет; TileService/AOD — нет                                                                                              |
| **Echo** (Kotlin/Media3)        | Контракты `MusicSource/LyricsProvider/TrackerProvider/RadioProvider/VpnProvider` → `plugin_traits`, идеи загрузчика | DEX-плагины (WebView-логин, репозитории) — нет; цепочка задач загрузки (loading→merging→tagging→save) — partial; AudioFX bottom sheet (system AudioEffect/bass/speed/pitch) — partial; очередь/resume — partial; выбор качества потока — нет; несколько форм виджетов — partial; long-tail Android Auto — сделано                                                                                                                                                                                                                                                                                                                                                                                       |
| **Metrolist** (KMP)             | ListenBrainz, M3 Expressive-идеи, InnerTube fixture, идеи импорта/бэкапов, Wrapped                                  | Backup/restore (авто-воркер, валидация, экран) — нет; ForeignLibraryImport — нет; импорт плейлистов Spotify/Apple/Deezer/Tidal/Amazon — нет; распознавание через внутренний звук/микрофон — partial; Cast/Sendspin/DLNA/Sonos/mDNS — нет; DeviceConnect (аудио LAN) — partial; Listen Together (протокол) — partial; Discord RPC — нет; лирика: мультипровайдер/романизация/редактор/ретаймер/word-level — partial; Canvas/music-video — нет; PCM AudioProcessor: crossfade/automix/EQ/normalization/silence-skip/A2DP monitor — partial (Flutter mpv есть, native нет); виджеты/QS Tile — partial; AutoPlaylist/SpeedDial/History/Stats — partial; Car App Library/CarLights — нет; TV-раскладка — нет |
| **MusicPod** (Flutter)          | RSS/подкасты, Radio Browser, Drift/Riverpod, ICY-парсеры, fallback-радио                                            | Подкасты: чарты/обновления/менеджер скачиваний — partial; радио: discovery по тегам/странам, избранные теги, блокировка ICY-названий, иконки станций — partial; локальные жанры/пиннинг/обложки — partial; DLNA cast + локальный медиасервер + ICY-трансформер — нет; backup/custom content — partial; безопасные внешние пути — нет                                                                                                                                                                                                                                                                                                                                                                    |
| **RadioDroid** (Java)           | Запись эфира с разбиением по ICY, AlarmManager-будильники, M3U, ICY                                                 | MPD-output — нет; Cast — нет; управление серверами Radio Browser, голоса/клики/статистика, флаги стран, кастомные фильтры — partial; история и Last.fm-поиск метаданных потока — partial; M3U-импорт/экспорт — сделано; HTTP-прокси — сделано (sidecar)                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| **Transistor** (Kotlin)         | Запись потока, Radio Browser search, импорт m3u/pls, буфер-политика, ярлыки, sleep timer                            | Backup/restore коллекции радио в JSON — partial (только M3U/общий sync)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| **sing-box** (sidecar)          | Loopback mixed inbound, split routing, 7 протоколов outbound, подписка, fastest-узел, fail-closed                   | Clash API / live traffic/statistics — нет; V2Ray stats API, network-quality/STUN — нет; пользовательские DNS/rule-sets — partial (генерация только domain_suffix)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |

**Приоритет портирования:** 1) backup/restore приложения; 2) импорт плейлистов стримингов +
сопоставление; 3) лирика 2.0 (мультипровайдеры, word-level, двуязычный вид, полноэкранное
караоке, tap-to-seek, редактор сдвига); 4) native DSP AudioProcessor (crossfade, automix, EQ,
loudness, skip-silence, A2DP/offload); 5) распознавание с микрофона/системного звука поверх
встроенного Chromaprint; 6) cast/DLNA/Sendspin; 7) Discord RPC (opt-in); 8) плагины/аддоны
(Bloomee WASM, Yuma QuickJS; Echo DEX — не берём); 9) Canvas/video mode, 8D/spatial/reverb,
dual-deck; 10) RadioDroid stats/MPD, sing-box Clash API.

## 2. Где заглушки и неполные места (аудит кода)

**[F]** — заглушка вместо логики, **[P]** — частично, **[S]** — дефект безопасности,
**[T]** — нет тестов/проверки.

### P0

1. **[P][S] LAN без аутентификации.** `rust_core/crates/sync_engine/src/lib.rs:474,560-600` —
   `LanServer` слушает `0.0.0.0` и принимает `get`/`set` от любого в сети;
   `sync_peers.fingerprint` пишется, но не проверяется (`sync_controller.dart:625-629`).
2. **[P] L2 lossless-релеи пустые.** `config/endpoints_override.json` → `lossless_relays: []`;
   парсер `sources/relay.rs` есть, но уровень 2 каскада фактически не работает.
3. **[P] YTM: нет cipher/n-sig и PO-token.** `sources/ytm.rs:5-8,242` — только direct URL
   клиента `IOS 20.10.4`; `signatureCipher` → ошибка; PO-token не генерируется; бот-чек по IP.
4. **[P] Прекэш не подключён.** `downloader::plan_precache`/`prune_lru` вызываются только из
   экрана загрузок; `rg precache app/lib` пуст → Smart Pre-cache 3–5 треков не работает.
5. **[P] Инкогнито и авто-очередь.** `wave_engine::incognito_should_record` есть, в UI/состоянии
   нет; Smart Autoplay/бесконечная очередь отсутствуют.
6. **[P] `track_features` только вручную.** BPM/Camelot Automix и Smart-playlists зависят от
   таблицы, заполняемой кнопкой `WaveController.analyzeLocalTracks`; не-WAV анализ требует ffmpeg.
7. **[P] Кроссфейд/микрофейд.** `crossfadeMs` — только fade-in на старте
   (`audio_engine.dart:664`), UI ограничен 3 с вместо 0–12 с; `microFadeMs` не используется.
8. **[P] Last.fm `similar_tracks`** при ошибке/Pro-лимите молча возвращает `[]`
   (`trackers/src/lib.rs:442-448`), коды 33/Pro не обрабатываются.
9. **[P] Радио: буфер/reconnect/FGS/ICY.** `reconnect_delay`/`clamp_buffer_seconds` не
   подключены к Flutter-плееру; запись без `ForegroundService`; живой ICY при воспроизведении
   не читается — `now_playing_log` только вручную/AcoustID (`radio_tools_page.dart:293-316`).
10. **[F] `RadioEngine::start_stream_recording` (dyn RadioProvider)** всегда возвращает ошибку
    (`radio_engine/src/lib.rs:978-984`).
11. **[P] Native Android:** DSP только system EQ+LoudnessEnhancer; будильники — CRUD без
    AlarmManager; LAN только discovery; нет QR/Chromaprint; `OmniDatabase.kt` применяет
    миграции только до v3 (v4/v5 подкастов нет); `LIBRARY_PLAYLISTS` пуст; `spectrum_frame` без
    UI; нет виджетов/Pocket Lock/Shortcuts; Wi-Fi-only настройки не применяются.
12. **[P] `sync_server` без TLS**; нет авто-синка/устройств/отзыва; только ручной push/pull.

### P1

- **ТЗ:** нет «Умного дома» (Быстрый старт/На репите/Забытые/Радар/жанры); нет On This Day,
  Share Card, Clean Discography; загрузки — только одиночные треки (нет альбомов/плейлистов,
  паузы/резюме/параллельности); нет выбора качества под сеть; нет USB DAC/AAudio во Flutter;
  `wg://` не парсится (только JSON); нет биометрии для секретов; нет установки APK-обновления
  через FileProvider; нет трея Windows/3-колонки/global media keys/click-through HUD; клипы не
  в плеере (нет «Песня/Клип», YTM-видео, video SB); аккорды только в Tools; обложки не
  показываются/не редактируются; визуализатор локальный; Now Playing Log без экрана; Travel/Eco
  не применяет Opus/буфер; будильник без fade-in/offline; рингтон только WAV; QR без шифрования
  payload; аудит без batch-автозаполнения; диагностика без ping по сервисам/экспорта.
- **Доноры:** §1.
- **Гигиена:** `track_search_cache` пишется, но не читается; `spectrum_frame` держит до 16 МБ
  PCM в глобальном `Mutex` и декодирует заново на трек; 53 `catch (_)` в Dart (10 пустых `{}`:
  `audio_engine.dart:637,756`, `search_page.dart:147`, `settings_page.dart:79`,
  `sync_controller.dart:629`, `tools_controller.dart:459`, `vpn_controller.dart:144,219,306,336`);
  `docs/REMAINING_WORK_PLAN.md` §0 и §2 противоречат друг другу (статусы `done` vs MISSING).

### P2

- Flutter: i18n отсутствует (нет `flutter_localizations`/ARB); Semantics только в мини-плеере и
  плеере (3+8), остальные экраны — 0; нет состояний ошибок в `radio_page`/`car_mode_page`/
  `hud_page`; нет тестов страниц `Search/Settings/Radio/Playlists/Podcasts/HomeWave`; нет golden/
  a11y-тестов; нет swipe-жестов мини-плеера; `PlayerPage` — один scroll без вкладок.
- Native: 0 `contentDescription`, строки захардкожены (один `strings.xml`), нет Compose/
  инструментальных тестов, `OmniDatabase`/`SecureSecretStore` без JVM-тестов.
- Бенчмарков нет (нет criterion/divan/`benches/`, fps/RAM/старт не измеряются); «10k» — только
  функциональный тест `followup_test.dart:644-666`.

## 3. Покрытие ТЗ 01–04: что осталось (MISS/PARTIAL)

- **Ядро/источники:** L2-релеи пустые; PromoDJ/RF-парсеры, slskd, Telegram — нет; Subsonic вне
  каскада; автовыбор качества по сети; паразит-фильтр только в Smart Replace; Hi-Res 24/192 —
  passthrough без индикации битности.
- **DSP/плеер:** true-peak/R128 по треку (сейчас `loudnorm`-фильтр), привязка AutoEQ/EQ к
  устройству, кроссфейд 0–12 с + micro-fade, USB DAC/AAudio/AudioSessionId во Flutter, native
  AudioProcessor, Quick-Mute, ducking по уведомлениям, Smart Pre-cache.
- **Волна/библиотека:** Smart home collections, Incognito, Smart Autoplay, Ban List UI (только
  артисты), weekday-кластеры, YTM UpNext/Last.fm кандидаты, mood-фильтры, On This Day, дискография,
  маркеры глав, визуальный редактор Smart-playlists.
- **Импорт/загрузки/хранилище:** импорт Spotify/Apple/Deezer/Tidal/VK/Яндекс (только файлы/
  deep-links), очередь загрузок, pause/resume/параллельность, папка назначения, квоты по
  категориям, перенос на SD, FLAC→Opus без ffmpeg, батч-теги/обложки.
- **Тексты/аккорды/обложки:** word-level/караоке/полный экран/tap-to-seek/двуязычный вид, поиск
  текстов из глобального поиска, аккорды в плеере + UG/Songsterr/.gp/.txt, автопрокрутка,
  диаграммы, 3000px-обложки/полный экран/редактор, Live Canvas.
- **Радио:** FGS-запись, буфер/reconnect, чипы Избранное/История, favicon/пинг/маршрут, массовый
  M3U-импорт, fingerprint из памяти, now-playing-log UI, fade-in будильника, LAN-репликация,
  HLS-ID3, Radio Browser votes/stats.
- **Синхронизация/безопасность:** TLS `sync_server`, LAN TLS/pairing/mDNS, авто-синк/офлайн-
  очередь/устройства/отзыв, шифрованный архив приложения, синк аудио, биометрия секретов, QR с
  шифрованием.
- **Клиенты:** Windows 3-колонка/tray/global media keys/click-through HUD; Android Auto
  поддеревья/offline-бейджи, виджеты/QS Tile, установка APK, Travel/Eco (Opus/буфер), клипы в
  плеере, видео-режим, нативные паритеты §2.11.
- **Верификация:** 10k-бенчмарки/fps/RAM/старт; device/DHU/AVRCP — внешнее (нет железа);
  инструментальные тесты, тесты UI-страниц, golden/a11y, i18n.

## 4. Закрытие ограничений 0.4.0 (обязательные P0 0.5.0)

### 4.1. YouTube Music: tokenless-клиенты + n-sig + PO-token + резерв

**Установлено (декабрь 2026):** web-клиенты требуют PO-token/SABR; tokenless — `VISIONOS 0.1`
и `IOS_PRODUCER`. Metrolist (`donors/Metrolist/docs/innertube.md`) подтверждает: media-серверы
принимают только page-bound WebView-токены (bgutil-helper отклоняются), VISIONOS не принимает
локально сгенерированный visitorData — нужен visitor из InnerTube-сессии. yt-dlp 2026.12.12
(`tv_samsung,visionos` + внешний JS-рантайм) — эталон логики, но Python запрещён. NewPipe
(`PoTokenWebView.kt`, Rhino) и SimpMusic (`quickjs-kt`) — референсы. `bgutil`/Node/Deno и
Python-yt-dlp не берём.

1. **Клиенты:** `VISIONOS 0.1` первым с visitorData из сессии InnerTube (не локальным), затем
   `IOS_PRODUCER`, `IOS 20.10.4`, `ANDROID_VR`, `TVHTML5`, `WEB_EMBEDDED_PLAYER`; порядок и
   состав — из `config/endpoints_override.json` (`meta.ytm.innertube_clients`, сейчас не
   читается — подключить).
2. **n-sig/cipher:** `rquickjs` 0.15 (QuickJS, MIT; C-сборка через `cc`, без Python) — песочница
   с таймаутом/лимитом памяти/запретом сети; загрузка и кэш `player.js` по player-id; извлечение
   функций `n` и signature decipher (порт дисциплины NewPipe `YoutubeThrottlingParameterUtils`
   / QuackJS / YumaPlayer `morideobfuscator+quickjs`); `decipher_signature`/`apply_n_transform`
   для `signatureCipher`/`n`; `boa_engine` 0.22 — fallback, если C-сборка QuickJS проблемна.
3. **PO-token (только для web/SABR):** Android — скрытый `WebView` (AOSP, не GMS) по образцу
   NewPipe `PoTokenWebView.kt` (`loadDataWithBaseURL` youtube.com, BotGuard Create/GenerateIT,
   `addJavascriptInterface`, `blockNetworkLoads=true`) → visitor-bound streaming + video-bound
   player token, мост FRB/UniFFI; Windows — скрытый WebView2 (спайк; при отсутствии runtime —
   tokenless). Токены только в памяти; WebView уничтожается после генерации.
4. **Резерв Piped/Invidious:** `meta.piped.mirrors`/`meta.invidious.mirrors` (публичные +
   пользовательские), API `streams/{id}` → audio; включать, если InnerTube не дал поток; маршрут
   `eu_proxy`; короткий таймаут/кэш/понятная ошибка; mock-тесты. Публичные инстансы нестабильны.
5. **Bot-check поведение:** backoff по видео и IP-профилю, счётчики отказов по клиентам в
   Diagnostics (краткие, без раздутых сообщений), хорошая visitor-сессия, в UI — понятная ошибка
   - кнопка «Проверить воспроизведение» + переход в VPN-визард.
6. **VPN-визард/диагностика:** онбординг «подписка/ссылка/QR → Проверить узлы → Проверить
   YouTube»; кнопки «Проверить YouTube/VPN/узлы» в Diagnostics (search→resolve→первые байты);
   статус «VPN без узла» уже есть.
7. **Тесты:** фикстуры `player.js` + cipher/n, mock Piped, матрица клиентов; живые
   `playback-smoke` серии ≥10 треков (ночной/ручной, с ограничением частоты).

### 4.2. Last.fm / ListenBrainz / AcoustID: онбординг «без ручной возни»

- **Last.fm (веб-авторизация, как Navidrome):** `auth.getToken` (api_sig, встроенный публичный
  key/secret) → открыть `https://www.last.fm/api/auth/?api_key=<key>&token=<token>` в
  браузере/Custom Tab → опрос `auth.getSession` (раз в 2–3 с, до 5 мин) или кнопка «Я
  подтвердил» → `session.key` в secure storage. Оставить `auth.getMobileSession` как второй
  путь (без сохранения пароля). При возврате в приложение (lifecycle resume) — добить сессию.
- **ListenBrainz:** OAuth для скробблинга нет (только user token; OAuth — лишь импорт истории у
  коммерческих подписчиков). Кнопка «Открыть настройки ListenBrainz» + поле с автовставкой из
  буфера + «Вставить и проверить» (`validate-token`, лимит 1 rps) + secure storage; QR-перенос
  токена телефон↔ПК (зашифрованный QR); пояснение в одну строку.
- **AcoustID (с 2027-01-01 обязателен user key):** lookup требует и app key (встроен), и
  **user key** (ошибка 21 `user_key_required`). Онбординг: ссылка на страницу ключа / link-flow
  `acoustid.org/link`, вставка, проверка, secure storage; обработка ошибки 21 понятным текстом;
  лимит ~3 rps.
- **Общее:** мастер «Скробблинг» в Settings (статусы, «Проверить», авто-правила очистки),
  понятные ошибки; `lastfm_similar_tracks` обрабатывает Pro/limit (код 33 и др.) с явным
  сообщением и fallback.

### 4.3. Без `ffmpeg`: чистый Rust-транскодинг и анализ

- Новый крейт `rust_core/crates/transcode`:
  - декод `symphonia` 0.6 (FLAC/MP3/AAC/ALAC/Vorbis/Opus/WAV) → PCM f32; ресемплинг `rubato`
    до 48 кГц (Opus: 8/12/16/24/48 кГц);
  - энкод/мукс: `opus` 0.4 (`opusic-sys`, libopus 1.6.1; CMake+C, без Python; Windows статически,
    Android CMake-тулчейн NDK) + `ogg` 0.9 (`OpusHead`/`OpusTags`), кадры 20 мс, 64–256 кбит/с;
  - опционально pure-Rust `opus-pure` 0.2.7 / `rusty-opus` 1.2.4 за feature-флагом — включать
    по умолчанию только после golden-тестов декодирования;
  - FLAC→Opus `compress_flac_to_opus` без внешнего процесса (прогресс/отмена), тесты на коротких
    FLAC-фикстурах;
  - анализ BPM/тональность/энергия/громкость — `symphonia` вместо `ffmpeg -f f32le`; integrated
    LUFS/true-peak по EBU R128 считать по PCM, писать RG-теги;
  - рингтон: экспорт Opus/FLAC через тот же энкодер (WAV уже native).
- `ffmpeg` остаётся опциональным ускорением/для видео (mpv играет видео сам); UI: «Встроенный
  транскодер (Rust)» / «Быстрый (ffmpeg, если установлен)». `tools/xtask` ffmpeg не требует.
- Тесты: валидный `OggS`/`OpusHead`, длительность ±, битрейт около целевого; CI-сборка крейта
  Windows + Android; `opusinfo/opusdec` — только dev-oracle.
- Если всё же понадобится бандл ffmpeg для видео: Windows — BtbN/gyan static с pinned SHA-256;
  Android — ffmpeg-kit архивирован (ffmpeg-kit-next — только исходники), поэтому Android-путь —
  только Rust/mpv, без бандла ffmpeg (лицензия GPL-3.0 допускает GPL-сборки, но вес/риск не
  оправданы).

### 4.4. Без `fpcalc`: встроенный Chromaprint

- Декод через `symphonia` → interleaved i16 PCM → `chromaprint-next` 0.1 (MIT AND
  LGPL-2.1-or-later; побитово совместим с C Chromaprint 1.6.2, Test2, встроенный ресемплер) →
  `encode()` → base64; `rusty-chromaprint` 0.3 — только fallback/`match_fingerprints` (Test3–5 и
  ресемплер расходятся с C). `THIRD_PARTY_NOTICES.md` дополнить (LGPL-2.1-or-later).
- Для радио — напрямую из in-memory буфера (120 с), для файлов — из файла; `fpcalc` убрать из
  требований/UI/docs; `radio_fpcalc_json` — deprecated-алиас/удалить.
- Golden-векторы отпечатков, сгенерированные реальным `fpcalc` (dev-time, в `tests/fixtures`);
  mock AcoustID; распознавание станции из записи + `now_playing_log`; UI «Распознать» работает
  из коробки (с учётом user key §4.2).
- P1 (0.6.0): захват микрофона/внутреннего звука на Android (Metrolist `InternalAudioCapture`,
  Yuma `shazamkit`) поверх этого же пайплайна.

### 4.5. TLS для `sync_server` + пиннинг клиентов

- `sync_server`: `axum-server` **0.9.2** (`tls-rustls-ring`; 0.9.1 yanked), `rcgen` 0.14
  (`ring`+`pem`, без aws-lc toolchain), env `OMNIMUSIC_SYNC_TLS=off|pem|acme`:
  - `pem`: `--tls-cert/--tls-key`, `RustlsConfig::from_pem_file` + `bind_rustls`, горячая
    перезагрузка `reload_from_pem_file`;
  - `acme`: `rustls-acme` 0.16 (TLS-ALPN-01 на 443 / HTTP-01 на 80; публичный DNS; для LAN не
    подходит);
  - `--self-signed <host[,ip]>`: `rcgen::generate_simple_self_signed` c SAN (hostname, localhost,
    LAN IP), файлы в `data/tls/` права 600, печать SHA-256 SPKI fingerprint;
  - `off` — текущий plain HTTP (reverse-proxy режим остаётся документированным).
  - HSTS/security-заголовки при TLS; тесты handshake/неверный хост/неверный pin/ротация;
    существующие 22 теста зелёные.
- Клиенты (Flutter + native, общий Rust `network`/`sync_engine`):
  - `SyncConfig`: `https://…` + `tls_mode: system | pinned | self_signed`, fingerprint SHA-256
    SPKI в secure storage; `pinned` — `reqwest::ClientBuilder::add_root_certificate` (проверка
    hostname сохраняется) или rustls custom verifier через `use_preconfigured_tls`;
    `danger_accept_invalid_certs` запрещён; pin проверяется до отправки логина/пароля;
  - UI: «Отпечаток сертификата», «Проверить TLS» (срок/цепочка/SPKI), QR с fingerprint для
    пейринга (практика Syncthing: device ID = fingerprint ключа).
- `docs/SYNC_SERVER_DEPLOY.md`: встроенный TLS + nginx/Caddy/Traefik как альтернатива.

### 4.6. LAN: аутентификация, шифрование, mDNS, Jam

- **Пейринг:** QR/код содержит `{peerId, lanToken(32B), certFingerprint}`; токен — в secure
  storage; все `get/set/ping` подписываются HMAC-SHA256(лан-токен, body+nonce+ts), nonce-кэш
  против replay; без токена — 401 без раскрытия состояния; bind только при включённом «LAN-
  приём», свободный порт, лимиты body/timeout.
- **Шифрование:** TLS (rustls) с сертификатом из пейринга + pinning (или TLS-PSK); mDNS-анонс
  `_omnimusic._tcp.local` (hickory/mdns-sd) + fallback UDP broadcast; отзыв устройств.
- **Jam/Handoff:** `jamMode` реально передаётся; общая очередь-документ (LWW/CRDT) с версиями,
  транспорт HTTP long-poll/WebSocket в LAN, джиттер по `ClockSync`; тесты на две инстанции
  (auth, replay, TLS, конфликт версий).

### 4.7. Бенчмарки 10k / fps / RAM / старт

- `cargo xtask bench` + `benches/` (criterion или свой замер): `wave_engine` (taste/Wave на 10k,
  1000 событий), `stream_cache`, `resolver::rank_smart_replace`, `network::SplitRouter::decide`
  (1M вызовов), SQLite-миграции; 10k синтетическая библиотека: upsert / `recentTracks` / search /
  FTS5 / `wavePlan` с бюджетами в `docs/PERFORMANCE.md`.
- Flutter: `integration_test/benchmark_test.dart` (Windows) — DB 10k, прокрутка SliverList 10k,
  `FrameTiming` (p50/p95 build+raster), холодный старт до первого кадра, размер кэша обложек;
  экран «Диагностика → Бенчмарк» на Android (DB 10k в temp, запросы, `FrameTiming` скролла 10k,
  `Debug.getMemoryInfo`/PSS, холодный старт; экспорт JSON/CSV) + `tools/android/bench.ps1` для
  `adb` (запуск, сбор, порог фоновой памяти ≤120 МБ).
- CI job `bench` (Windows) с артефактом отчёта; Android-замер — ночной/ручной на устройстве
  (внешнее ограничение — нет устройства; экран/скрипт готовы).
- `docs/VERIFICATION.md`: фактические числа Windows-хоста и методология.

### 4.8. Прочие исправления (P0/P1, 0.5.0)

- `start_stream_recording`: реализовать через `start_recording` или удалить из трейта и
  обновить реализации (Zero-Mock).
- `track_search_cache`: подключить чтение/инвалидацию; `spectrum_frame`: LRU-кэш PCM по
  `track_id` (2–3 записи) вместо глобального Mutex на 180 с, потоковое декодирование.
- Автозаполнение `track_features` после сканирования/постановки в очередь (фон, прогресс в
  Diagnostics), чтобы Automix/Smart-playlists работали сразу.
- Пустые `catch (_) {}` — комментарий+лог/`debugPrint` (10 мест), добавить аудит в xtask на
  пустые catch.
- `docs/REMAINING_WORK_PLAN.md` синхронизировать (единый статус).
- `sync_peers.fingerprint` проверяется на каждом Handoff/Jam; `jamMode` реальный.
- Живой ICY при воспроизведении (mpv `metadata`/`icy-title` или `IcyDemuxer` на прокси-потоке)
  → `now_playing_log`.
- Native-минимум: миграции v4/v5 в `OmniDatabase`, AlarmManager, DSP AudioProcessor (EQ,
  Loudness, SkipSilence, Crossfade), LAN/TLS, QR, обложки (Coil/Compose без GMS), виджеты/Pocket
  Lock/Shortcuts, i18n-строки.

## 5. Редизайн: критика и три направления

### 5.1. Что не так сейчас (факты)

- **Нет обложек.** `widgets/media_tile.dart:43-56` — всегда градиент+иконка;
  `player_page.dart:120-143` — градиентный прямоугольник с `Icons.album_rounded`; `mini_player`
  — без обложки; обложки только в `podcasts_page.dart:183`. Нет «лица» альбома, палитра из
  обложки не видна, уведомления/локскрин бедные.
- **Пустой Windows-каркас.** `app_shell.dart:465` — NavigationRail+контент; нет 3-колоночной
  раскладки из ТЗ §5, нет трея, нет правой панели очереди/лирики.
- **Декор вместо иерархии.** `home_wave_page.dart:35-173` — герой-градиент с бейджем «Taste
  Engine» + 3 stat-карточки + список; выглядит как демо-панель, а не музыкальный дом.
- **Плеер — один scroll.** Нет вкладок/свайпов Cover/Текст/Очередь/Похожие, маркеров глав/
  SponsorBlock, видео-режима; ошибки — красный блок.
- **Нет движения/тактильности.** Нет Hero-переходов обложка→плеер, drag/swipe мини-плеера,
  анимаций смены трека.
- **Хардкод цветов** (`Colors.white.withValues`, `Color(0xFF0B0F17)`) вместо `colorScheme` —
  светлая тема местами ломается.
- **Доступность/локализация.** Semantics почти нет, tooltip не у всех иконок, только ru, нет
  проверки масштабирования шрифтов/контраста.
- **Native** ещё беднее: нет обложек, один `strings.xml`, нет анимаций.

### 5.2. Три направления (open-source референсы)

**A. «Aurora» — artwork-first expressive player** (Metrolist, SimpMusic, YesPlayMusic).
AMOLED-база, градиент/блюр из обложки, крупная редакционная типографика, M3 Expressive-формы;
shared-axis морф мини-плеера в полный, spring-шиты, подъём строки лирики, опциональное
beat-реактивное свечение (выкл. в eco/low-end). Телефон: 4 таба + плавающий pill-мини-плеер;
Windows: NavigationRail + правая панель Now Playing/очереди; плеер — модальный шит с вкладками
Текст/Очередь/Инфо. Плюсы: узнаваемость, эмоция, переиспользует палитру. Минусы: GPU/батарея на
blur/glow, больше работы на Windows, риск «декора вместо плотности».

**B. «Broadcast» — adaptive studio console** (Harmony Music, MusicPod, Echo).
Тёмный сланец + «сигнальный» акцент, мотив волны/спектра, монопространственные метаданные,
статус-чипы (VPN, sync, scrobble, downloads, качество, источник); переходы 150–200 мс без
декоративного blur. `NavigationRail` ≥840 dp/Windows с постоянной очередью и DSP-инспектором;
телефон — 4 таба + компактная now-playing-полоса; «Волна» — дашборд карточек (Продолжить, умные
миксы, радио, подкасты, синхронизация, загрузки). Плюсы: показывает широту OmniMusic (радио,
DSP, VPN, sync, загрузки, YTM+локально), дешёвая анимация, сильная эргономика десктопа, ложится
на AMOLED-тему. Минусы: риск утилитарности, нужна дисциплина иконок/статусов и иерархии.

**C. «Liner Notes» — editorial library/archive** (Auxio, Gramophone, OuterTune, Namida).
Тёплая бумажная светлая + true-black тёмная; serif display + grotesk UI; один акцент из обложки;
обложка в рамке-конверте; медленные кроссфейды/параллакс, без glow; haptics. Library-first запуск
(не лента); телефон — 3 таба Library/Search/Discover + тонкий мини-плеер; Windows — 3 панели
nav/list/detail + `Ctrl+K`; плотность comfortable/compact. «Альбом» — liner notes (кредиты,
canvas, текст); Now Playing с waveform-seekbar и DSP-шторкой. Плюсы: лучшая читаемость/скорость
для 10k+, отличие от типовых M3-плееров, мало GPU. Минусы: слабее зрелищность открытий;
шрифты/лицензии; менее «M3 Expressive».

**Рекомендация: гибрид.** Каркас **B (Broadcast)** как адаптивный shell (nav rail + постоянная
очередь + дашборд «Волны»), **A (Aurora)** — стили Now Playing (Standard / Expressive / Lyrics;
по умолчанию Expressive с обложкой/палитрой), **C (Liner Notes)** — токены плотности/типографики
библиотеки и плотный Desktop-режим. Open-source референсы: Metrolist, SimpMusic, OuterTune/
InnerTune, Harmony Music, MusicPod, Gramophone, Auxio, RiMusic, Musify, YesPlayMusic, Spotube
(AGPL — только идеи), Namida (EULA — только паттерны), Echo (UPL — только паттерны), BlackHole
(архив — только идеи).

### 5.3. Спецификация редизайна 0.5.0 (гибрид)

- **Токены:** `OmniColors`/`OmniTypography`/`OmniMotion` в `core/theme.dart`; убрать хардкод
  `Colors.white`/`0xFF0B0F17` в 10+ файлах; светлая/тёмная темы проверяются golden-тестами.
- **Artwork pipeline:** `core/artwork_cache.dart`: `OmniArtworkProvider` с дисковым LRU-кэшем
  (≤150 МБ, ключ = url hash), памятью LRU (≤24 МБ), fetch через `HttpClient.findProxy` при
  VPN, decode `instantiateImageCodec(targetWidth)`, placeholder из палитры; интеграция с
  `ArtworkPaletteController`; тесты mock HTTP/кэш/proxy/placeholder.
- **MediaTile 2.0:** обложка 48–56 px, 2 строки, hover/selected, swipe-actions (Play Next,
  очередь, плейлист, лайк), `Semantics`, поддержка плотности.
- **MiniPlayer 2.0:** обложка 40 px, title/artist, прогресс-линия, play/pause morph, свайп
  вверх/вниз, «Повторить» при ошибке, Hero в Now Playing, плавающий pill на телефоне.
- **Now Playing:** Hero-обложка (≤360 px), blur/gradient из палитры, слайдер с buffered/
  secondary-маркерами (главы/SponsorBlock), действия: лайк, плейлист, текст, скорость, таймер,
  видео/клип; вкладки/свайпы Текст/Очередь/Похожие; свайп вниз закрывает; в ландшафте/Windows —
  обложка слева, текст справа.
- **Дом (дашборд Broadcast):** «Продолжить» (обложка+прогресс), полки/карточки (Быстрый старт,
  На репите, Для вас, Новинки релизов, Забытые, Радио, Подкасты, Синхронизация), без
  stat-карточек; пустое состояние — онбординг «Сканировать папку / Подключить YTM / Включить
  радио».
- **Медиатека:** сегменты Треки/Альбомы/Артисты/Плейлисты/Папки, плотные Sliver-списки с
  обложками 48 px, буквенный скроллбар, поиск-фильтр; плотный табличный режим — 0.6.0.
- **Радио:** карточки с favicon/цветом/битрейтом и DIRECT/PROXY-чипом, чипы РФ/ЕС/Hi-Res/
  Избранное/История.
- **Компоненты:** `OmniArtwork`, `OmniPalette`, `OmniSheet`, `OmniSliverList`, `OmniMiniPlayer`,
  `OmniPlayButton` (morph), `OmniChip`, `OmniStatusChip`, `OmniEmptyState`.
- **Движение:** Hero-обложка 280 мс easeOutCubic, fade/slide смены трека 200 мс, прогресс-линия,
  пауза при `animationsEnabled=false` и `MediaQuery.disableAnimations`.
- **Windows:** 0.5.0 — rail+контент+правый шит очереди/лирики; 0.6.0 — 3 колонки + tray +
  глобальные медиа-клавиши + click-through HUD.
- **Доступность/i18n:** Semantics на всех интерактивных элементах, focus-rings на Windows,
  тач-таргеты ≥48 dp, контраст AA, `textScaler` до 1.3 без переполнения, Tooltip на всех
  иконках; `flutter_localizations` + ARB ru/en (`app/lib/l10n/`), выбор языка (System/Русский/
  English), native `strings.xml` ru/en.
- **Тесты:** golden 6 экранов (тёмная/светлая), widget-тесты MiniPlayer/Player/Home/Search/Radio,
  тесты `OmniArtwork`-кэша, Semantics-тесты ключевых кнопок.

## 6. Новые фичи и что исправить

### P0 (0.5.0)

1. §4.1–4.8 (YTM, ключи/онбординг, transcode, Chromaprint, TLS, LAN, бенчмарки, гигиена).
2. Редизайн-каркас §5.3: artwork pipeline, Now Playing 2.0, Дом-дашборд, MediaTile/MiniPlayer
   2.0, токены, i18n, Semantics.
3. Native-минимум: обложки (Coil/Compose без GMS), DSP AudioProcessor (EQ, Loudness, SkipSilence,
   Crossfade), миграции v4/v5, AlarmManager, TLS-клиент, QR, виджеты/Pocket Lock/Shortcuts,
   i18n-строки.
4. Диагностика: «Проверить воспроизведение», «Проверить VPN/узлы/TLS», экспорт санитизированного
   отчёта, счётчики YTM-клиентов.

### P1 (0.6.0)

- **Данные:** шифрованный архив приложения (SQLite+настройки+избранное+плейлисты+подкасты+радио)
  экспорт/импорт с валидацией и авто-бэкапом (Metrolist/Yuma/Bloomee); ForeignLibraryImport.
- **Импорт:** Spotify/Deezer/Apple/Tidal/Amazon/VK/Яндекс — WebView-логин (Metrolist) или
  публичные ссылки/API; движок сопоставления (ISRC/название/длительность) + отчёт; мастер.
- **Лирика 2.0:** мультипровайдеры, word-level (TTML/YRC), двуязычный вид (оригинал+перевод),
  полноэкранное караоке, tap-to-seek, редактор offset/текста, романизация, share-image; поиск
  текстов из глобального поиска.
- **Плеер/DSP:** настоящий кроссфейд 0–12 с (log/linear, gapless-auto-off), audio crossmix/
  dual-deck (Yuma), micro-fade на play/pause/seek/switch, spatial/8D/reverb, per-track LUFS/
  true-peak, привязка EQ/AutoEQ к устройству, Quick-Mute, wake-ducking; native AudioProcessor-
  паритет.
- **Волна/библиотека:** Smart home коллекции, Incognito, Smart Autoplay, Global Ban List UI,
  weekday/time кластеры, YTM UpNext + Last.fm/LB кандидаты, mood-фильтры, On This Day, Clean
  Discography, главы с маркерами, визуальный редактор Smart-playlists.
- **Загрузки/хранилище:** очередь альбом/плейлист/всё избранное, пауза/резюме/параллельность,
  прекэш 3–5 треков, квоты по категориям, выбор папки/SD, перенос, батч-теги/обложки.
- **Радио:** FGS-запись, буфер/reconnect в плеере, чипы Избранное/История, favicon-кэш, пинг/
  маршрут, массовый M3U-импорт, in-memory fingerprint при воспроизведении, now-playing-log UI
  - «собрать плейлист», будильник fade-in/offline, LAN-репликация, Radio Browser votes/stats;
    захват микрофона/системного звука + распознавание.
- **Клипы/аккорды/обложки:** «Песня/Клип» в плеере, YTM-видео 1080p/4K, PiP, video-SB; аккорды
  в плеере + UG/Songsterr/.gp/.txt, автопрокрутка, диаграммы; 3000px-обложки/полный экран/
  редактор; Canvas-арт (Yuma) как опция.
- **Windows/Android:** 3-колонка, tray, глобальные медиа-клавиши, click-through HUD, onboarding;
  виджеты всех форм, QS Tile, установка APK через FileProvider, Travel/Eco (Opus 96–128, буфер
  15 с), биометрия секретов, USB DAC/AAudio во Flutter.
- **Синхронизация:** авто-синк (фон/по расписанию/изменению), офлайн-дельта-очередь, устройства/
  отзыв, шифрованный архив, синк аудиофайлов (опция), mDNS; полноценные Jam/Handoff.
- **Cast/DLNA:** discovery (mDNS/SSDP), локальный HTTP-сервер раздачи потока/файла,
  DLNA-renderer, Sendspin/Sonos — по возможности (MusicPod/Metrolist).
- **Discord RPC** (opt-in, OAuth2 PKCE/локальный IPC; Bloomee/Metrolist/Yuma).
- **sing-box диагностика:** Clash API на loopback (только чтение) — трафик/задержки/активный
  outbound в Diagnostics.

### P2 (0.7.0)

- Плагины/аддоны (WASM/QuickJS): источники, лирика, чарты, импортёры; песочница, подпись,
  репозиторий (Bloomee WASM, Yuma QuickJS; Echo DEX — не берём).
- Lossless-клиенты/релеи (Monochrome/Qobuz из Yuma) и пользовательские relay-эндпоинты — L2
  реально наполняется.
- MPD-output, Android TV-раскладка, Car App Library, DeviceConnect (аудио LAN), Listen Together,
  Canvas-арт, AI-перевод лирики (локальная модель/облако opt-in).
- Плотный Desktop-режим (направление C), Share Card, onboarding-тур, плагины тем.

## 7. Дорожная карта и рабочие потоки

### 0.5.0 «Фундамент» (2–3 итерации /max)

**Потоки (файлы не пересекаются):**

- **WS-A (YTM):** `sources/ytm.rs`, новый `ytm_cipher` (rquickjs) + `ytm_potoken`-мост,
  `core_api`/`uniffi_bridge`, `endpoints_override.json` (`innertube_clients`, `piped`), тесты
  fixtures/player.js/mock Piped.
- **WS-B (transcode+fingerprint):** новый `crates/transcode`, `downloader`, `radio_engine`/
  `fingerprint` (`chromaprint-next`), `core_api`/`uniffi_bridge`, фикстуры.
- **WS-C (TLS/LAN):** `sync_server` (axum-server/rcgen/rustls-acme), `network` (pinning),
  `sync_engine` (auth/TLS/mDNS/Jam), FFI, тесты.
- **WS-D (Flutter UI/редизайн):** `core/theme.dart`, `core/artwork_cache.dart`, `widgets/*`,
  `features/{shell,home_wave,player,library,search,radio}`, `l10n/`, golden/widget-тесты.
- **WS-E (Flutter ключи/VPN/диагностика):** `features/vpn`, `trackers`, `settings`,
  `diagnostics`, `pubspec.yaml`.
- **WS-F (Native):** `OmniDatabase` v4/v5, `PlaybackService` AudioProcessor, AlarmManager,
  Chat обложки, i18n-строки, виджеты/Pocket Lock, TLS-клиент, `OmniCore`, JVM-тесты.
- **WS-G (Perf/CI/доки):** `tools/xtask` (`bench`), `benches/`, `docs/PERFORMANCE.md`, CI job
  `bench`, обновление `docs/*`, `PROGRESS.md`, `REMAINING_WORK_PLAN.md`.

**Порядок:** разведка/спайки (rquickjs+player.js, WebView PO-token, symphonia+opus на Android/
Windows, chromaprint-next на WAV, axum-server+rcgen, Coil/Compose, golden Flutter) → параллельные
WS → сборка → `cargo xtask check-all` (19/19 + новые аудиты), `health-smoke`, `playback-smoke`
(серия), TLS/LAN/Xtreme-тесты, Flutter analyze/test/golden, native ndk/gradle, Windows smoke+
бенчмарки → релиз 0.5.0 → CI/Release → хеши/подпись → отчёт.

### 0.6.0 «Богатство» (P1 §6)

Потоки: бэкап/импорт; лирика 2.0; плеер/DSP/кроссфейд + native DSP-паритет; волна/коллекции;
загрузки/хранилище; радио 2.0; клипы/аккорды/обложки; Windows/Android UX; синхронизация 2.0;
распознавание; cast/DLNA; Discord; sing-box stats; производительность.

### 0.7.0 «Экосистема» (P2 §6)

Плагины, lossless-релеи, MPD/TV/Car App/DeviceConnect/Listen Together, Desktop-режим, Canvas/
AI-лирика, Share Card.

### Матрица приёмки 0.5.0 (R1…R16)

| R#  | Критерий                                                                                        | Доказательство                                                     |
| --- | ----------------------------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| R1  | YTM: tokenless `VISIONOS 0.1`, n-sig/cipher, PO-token/резерв; бот-чек понятен и редок           | Rust-тесты fixtures, mock Piped; `playback-smoke` серия ≥10 треков |
| R2  | VPN-визард + «Проверить YouTube/VPN/узлы» в UI                                                  | widget-тесты, живой прогон Windows                                 |
| R3  | Last.fm web-auth + mobile fallback; LB в 2 клика; AcoustID user key                             | Flutter-тесты, mock Last.fm/AcoustID                               |
| R4  | Без ffmpeg: FLAC→Opus, декод анализа, рингтон                                                   | тесты transcode на фикстурах, Windows/Android сборка               |
| R5  | Без fpcalc: fingerprint + AcoustID (user key, ошибка 21)                                        | golden-векторы Chromaprint, mock AcoustID                          |
| R6  | TLS sync_server (`pem`/`self-signed`/`acme`), pinning клиентов                                  | тесты handshake/pin, docs                                          |
| R7  | LAN: HMAC-токен, TLS/pin, mDNS, Jam/Handoff, replay-защита                                      | тесты двух инстанций, негативные                                   |
| R8  | Бенчмарки: xtask bench, Flutter integration/Diag benchmark, `docs/PERFORMANCE.md`, CI           | вывод команд + числа                                               |
| R9  | Native: v4/v5, AlarmManager, DSP-база, обложки, i18n, TLS, QR                                   | JVM-тесты, assembleDebug                                           |
| R10 | Редизайн: обложки/палитра везде, Now Playing 2.0, Дом-дашборд, MiniPlayer 2.0, токены           | golden тёмная/светлая, widget-тесты, визуальный просмотр           |
| R11 | i18n ru/en + Semantics/focus/контраст                                                           | тесты локализации, a11y-аудит                                      |
| R12 | §4.8 исправления (trait-заглушка, кэши, автозаполнение фич, empty catch, docs)                  | grep-аудиты, тесты                                                 |
| R13 | Тесты: новые Rust/Flutter/JVM + существующие зелёные                                            | `check-all` 19/19+                                                 |
| R14 | Документация: MAX_PLAN §6, VERIFICATION §11, RELEASE_NOTES 0.5.0, PROGRESS, AUDIT, ARCHITECTURE | diff-проверка                                                      |
| R15 | Релиз 0.5.0: версии, подписанные коммит/тег, CI/Release green, хеши/подпись                     | `gh run`, apksigner, latest.json                                   |
| R16 | Честные внешние ограничения: только device/DHU/AVRCP и реальный VPN-узел                        | финальный отчёт                                                    |

### Что остаётся внешним

Только требующее физического оборудования/чужих сервисов: приёмка на реальном Android-
устройстве/DHU/AVRCP; реальный VPN-узел пользователя (ключи в secure storage); Android-замер
RAM/fps на устройстве (экран/скрипт готовы); доступность публичных Piped/Invidious-инстансов
(кэш/настраиваемость); поведение YouTube меняется — матрица клиентов и smoke-тесты должны
обновляться.

## 8. Порядок запуска

1. `git status` чист, база `04056d1`. Загрузить навыки: `max-delivery`,
   `vpn-split-routing-guard`, `audio-dsp-pipeline-specialist`, `rust-ffi-bridge-architect`,
   `drift-sqlite-migration-guardian`, `ui-performance-sliver-guard`, `self-hosted-release-ops`,
   `android-auto-media-compliance`, `donor-porting-extractor`.
2. Спайки (короткие, с фиксацией в `docs/`): (а) `rquickjs` + реальный `player.js` → n-sig;
   (б) WebView/WebView2 BotGuard → po_token; (в) `symphonia`+`rubato`+`opus`+`ogg` на Windows и
   Android (cargo-ndk); (г) `chromaprint-next` + golden `fpcalc`; (д) `axum-server`+`rcgen`+
   `rustls-acme`; (е) Coil/Compose без GMS; (ж) golden-тесты Flutter.
3. Реализация WS-A…WS-G параллельно; общие контракты (`core_models`, `core_api`,
   `uniffi_bridge`, `config/public_keys.json`, миграции) и `cargo xtask codegen` — ведущий.
4. Гейты до зелёного: `check-all`, `health-smoke`, `playback-smoke` (серия), `bench`, TLS/LAN-
   тесты, Flutter analyze/test+golden, native ndk/gradle, Windows smoke.
5. Документация → релиз 0.5.0 → CI/Release → хеши/подпись → финальный отчёт R1…R16.

## 9.3. Статус выполнения 0.9.0 (2027-01-01)

Цель: встроенные полнотрековые источники (не 30-сек превью), максимум функций/настроек из
OpenDeezer, ReFreezer, Spotui, Free-Music-Player (Muzify), NouTube, свежего Metrolist и каталога
Open-Source-Music-Streaming-Apps.

Реализовано:

- **JioSaavn** (`sources/jiosaavn.rs`): keyless поиск/детали, DES-ECB расшифровка
  `encrypted_media_url`, полные 320/160/96 kbps AAC, DES-ключ и фикстуры в тестах.
- **Deezer full** (`crates/deezer_full`): ARL-вход (`deezer.getUserData`), полные треки
  MP3_128 (Free), MP3_320/FLAC (Premium/HiFi), `media.deezer.com/v1/get_url`, fallback-цепочка
  замен, Blowfish `BF_CBC_STRIPE` дешифрование, локальный loopback-прокси с HTTP Range,
  `radio.getUserRadio` Flow-радио.
- **Qobuz (QBDLX)** (`sources/qobuz.rs`): ключи веб-приложения `open.qobuz.com`, вход по
  email/паролю и токену, MD5-подпись `track/getFileUrl`, FLAC/Hi-Res (format_id 6/7/27) и
  MP3-ветка, проверка подписки/региона.
- **Monochrome** (`sources/monochrome.rs`): поиск на `tracks.monochrome.st`, потоковый резолв
  FLAC с сессией `?s=`, пользовательские relay-серверы (`/search`, `/s/{id}`, `X-Relay-Stream`,
  Range 0–41), разбор FLAC STREAMINFO, валидация сессии/серверов.
- **Каскад и поиск:** `relays → deezer → qobuz → monochrome → ytm → yt_video → soundcloud →
bandcamp → jiosaavn → preview`; превью 30 с осталось только последним fallback; единый
  `catalog_search` объединяет новые источники с дедупликацией подсказок; `catalog_charts`
  (Deezer top-30).
- **Настройки источников:** Flutter Settings → «Источники» (Deezer ARL, Qobuz email/пароль/токен,
  Monochrome сессия/relay-серверы, статусы и порядок каскада) и native Android Tools → «Источники»;
  секреты только в secure storage; автоконфигурация при старте; UniFFI-обёртки.
- **Волна/главная/поиск:** кнопка «Flow Deezer» в «Моей волне» (ARL → `radio.getUserRadio`),
  полка «Чарты Deezer» на главной, подписи источников JioSaavn/Monochrome/Qobuz/Deezer в поиске.
- **Заимствованные идеи/код:** см. `THIRD_PARTY_NOTICES.md` (YumaPlayer 690f932, OpenDeezer
  0e89f86, ReFreezer 2bb8009, Spotui 1ce548d, Free-Music-Player 91ba0c2, NouTube 3922b38,
  Metrolist 5df6158, Open-Source-Music-Streaming-Apps 833d25d).
- **Проверки:** `cargo xtask check-all` — 20/20 PASS (Rust 626 тестов в 68 сьютах/бинарниках,
  Flutter 262 теста, analyze чисто); native `gradlew :app:testDebugUnitTest` — 81 JVM-тест
  (11 сьютов); `cargo xtask health-smoke` (live) — JioSaavn OK, Monochrome OK, YTM BLOCK
  (ожидаемо без VPN); детали — `docs/VERIFICATION.md` §18.

Остаётся из изученных репозиториев (честный backlog, не скрыто): встроенный WebView-логин Deezer
вместо ручного ARL, серверные Flow-тюнеры (discovery tuner) и Deezer-плейлисты/лайки через ARL,
Spotify-аккаунт (метаданные/рекомендации/плейлисты/Canvas), синхронизация лайков/плейлистов
YouTube-аккаунта, Apple Music RSS-чарты, автосдвиг лирики при пропуске интро, RSS YouTube-каналов,
расширенный импорт плейлистов Spotify/Apple/Deezer/Tidal, полный i18n ru/en (ARB), микрофонное
распознавание.

## 9.2. Статус выполнения 0.8.1 (2027-01-01)

Закрыто дополнительно к 0.8.0: реальная отмена активных загрузок в Rust с уникальным ключом
попытки (не конфликтует с прекэшем), MPD `consume` в плеере, авто-синхронизация по
расписанию/возобновлению с реальным снимком живых таблиц, офлайн-очередью и LWW-применением
remote-изменений, визуальный редактор Smart-плейлистов (schema v1) с совместимостью legacy Wave,
Cast DIAL (список приложений и запуск), native Android TLS/LAN auth UI через UniFFI и
LAN-адрес в Handoff (не loopback), виджет главного экрана (prev/toggle/next, безопасный
receiver), ревью-фиксы (гонка consume, DIAL busy, висячие уведомления, дедупликация таймера).

Остаются невыполненными (честно): Flutter-локализация ru/en через ARB (UI на русском, native
строки ru/en готовы), распознавание с микрофона; внешние ограничения — живое устройство/DHU/
AVRCP, живой YouTube из РФ, ручная визуальная проверка Windows-трея/HUD.

## 9.1. Статус выполнения 0.8.0 (2027-01-01)

Закрыто дополнительно к 0.7.0: плагины (Boa/ed25519/репозиторий, экран «Расширения»),
Cast/DLNA + локальный медиа-сервер, Discord RPC (opt-in), MPD-сервер, read-only Clash API,
mDNS-анонс LAN, проверка fingerprint/отзыв устройства/ротация пейринга, pinned TLS через
SOCKS5, лирика 2.0 (TTML/YRC word-level, караоке, романизация, сдвиг, AI-перевод), очередь
загрузок 2.0 (альбом/плейлист/избранное, параллельность, пауза/повтор), полки «В этот день»/
«На репите»/«Забытые», бан-лист UI, маркеры глав, чипы История/Избранное и M3U/PLS-импорт радио,
fade-in будильника, живые ICY-титры, autofill `track_features`, LRU-кэш спектра, quick-mute,
sleep fade, spatial/reverb DSP, Canvas-арт, Share Card, онбординг, плотный desktop, темы,
Windows трей/close-to-tray/глобальные медиа-клавиши/click-through HUD, native AlarmManager/QS
Tile/Android TV/en-локализация.

Остаются невыполненными (честно): Flutter-локализация ru/en (ARB), авто-синхронизация/офлайн-
дельта, native TLS/LAN auth UI, MPD `consume`, отмена активной загрузки на уровне Rust,
Cast DIAL, распознавание с микрофона, native-виджеты, визуальный редактор Smart-playlists;
внешние ограничения — устройство/DHU/AVRCP, живой YouTube из РФ, Windows C++ сборка в CI.

## 9. Статус выполнения 0.7.0 (2026-12-31)

Релизы 0.5.0, 0.5.1, 0.6.0, 0.6.1 и 0.7.0 выполнены (теги `v0.5.0`…`v0.7.0`, доказательства — в
`docs/VERIFICATION.md` §11–§15). В 0.7.0 закрыто:

- §4.1 YTM: клиенты/зеркала Piped/Invidious, `YtmSettings` из `config/endpoints_override.json`,
  диагностика клиентов/зеркал в UI, фикстуры и mock-серверы (полный `rquickjs`/WebView PO-token
  остаётся не реализован — используется проверенный набор tokenless-клиентов как в 0.6.0).
- §4.2 трекеры: мастер Last.fm web-auth + fallback, ListenBrainz, AcoustID user key.
- §4.3/§4.4: без ffmpeg (`transcode`) и без fpcalc (`fingerprint`).
- §4.5/§4.6: TLS `sync_server` (`pem`/`self-signed`; ACME явно не вкомпилирован), SPKI-пиннинг,
  LAN HMAC-пейринг + TLS + QR, реальный `jamMode`, LWW; mDNS-анонс и отзыв устройств — нет.
- §4.7: `cargo xtask bench`, `benches/`, Flutter benchmark, `docs/PERFORMANCE.md`, CI job `bench`.
- §4.8: `start_stream_recording` делегирован явной ошибкой (устаревший метод трейта),
  `track_search_cache` читается в поиске/офлайн-fallback, пустые `catch` закрыты и добавлен
  `audit:empty-catch`; автозаполнение `track_features`/`spectrum_frame` LRU и живой ICY — частично
  (остаются следующими шагами).
- P1-хвосты: кроссфейд/микрофейд, pre-cache, Incognito, Smart Autoplay, TTL-кэш поиска.
- P2-пункты (плагины WASM/QuickJS, lossless-релеи, MPD/TV/Car App/DeviceConnect, Clash API,
  Discord RPC, плотный Desktop-режим, Share Card, i18n ru/en, полный native-паритет) не выполнены —
  честно перечислены в `PROGRESS.md` и `docs/VERIFICATION.md` §15.3.
- Внешние ограничения: нет Android-устройства/DHU/AVRCP; живой YouTube/SoundCloud из РФ недоступен
  (проверка фикстурами/mock); локальный native `assembleDebug` не запускался (CI job).

## 10. План 0.9.0+ — заимствования из OpenDeezer/ReFreezer/Spotui/Muzify/NouTube/Metrolist

Источники изучения (локально, read-only в `reference/`, не в Git): OpenDeezer `0e89f86`,
ReFreezer `2bb8009`, Spotui `1ce548d`, Free-Music-Player (Muzify) `91ba0c2`, NouTube `3922b38`,
Metrolist `5df6158`, каталог Open-Source-Music-Streaming-Apps `833d25d`; доноры YumaPlayer
`690f932`, BloomeeTunes `f341a03`, Metrolist `6304377`.

**Взято в 0.9.0 (реализовано):** Deezer ARL + полные MP3/FLAC + Blowfish-дешифрование +
loopback-прокси + Flow-радио (OpenDeezer), ARL-настройки/качество/Flow-идеи (ReFreezer),
Deezer-чарты и Home-полка (Free-Music-Player), настройки источников и каталог ориентиров
(Open-Source-Music-Streaming-Apps), Monochrome/Qobuz lossless (YumaPlayer), JioSaavn полные треки
(публичный web API, ориентир BloomeeTunes), идеи метаданных/рекомендаций (Metrolist/Spotui),
бан-лист/SponsorBlock/таймер сна уже были (NouTube).

**Следующие шаги (backlog, приоритет по убыванию):**

1. WebView-логин Deezer (получение ARL без ручного копирования) и сохранение аккаунта; Qobuz
   браузерный OAuth; серверные Flow-тюнеры и Deezer-плейлисты/лайки/история через ARL.
2. Spotify-аккаунт (web-token): рекомендации, плейлисты, лайки, Canvas-обложки; синхронизация
   YouTube-аккаунта (лайки/плейлисты/история) по явной кнопке; Apple Music RSS-чарты.
3. Автосдвиг таймингов лирики при пропуске интро (SponsorBlock), выбор строки тапом, караоке-
   улучшения; расширенный импорт плейлистов Spotify/Apple/Deezer/Tidal/Amazon.
4. UI/UX-полировка по Muzify/Metrolist: Apple Music-подобные адаптивные раскладки, плавающий
   мини-плеер, ленточные полки, настройки волны (порог новизны/жанры/настроение/история) с
   объяснением алгоритма; RSS YouTube-каналов.
5. Flutter-локализация ru/en (ARB) и микрофонное распознавание (ранее отложены).

**Матрица приёмки 0.9.0:**

| R#  | Критерий                                                        | Статус  | Доказательство                                                  |
| --- | --------------------------------------------------------------- | ------- | --------------------------------------------------------------- |
| R1  | JioSaavn: keyless поиск и полные 320/160 AAC                    | сделано | `sources` тесты (102 + 17 mock), health-smoke JioSaavn OK       |
| R2  | Deezer full: ARL, MP3/FLAC, Blowfish-прокси, Flow               | сделано | `deezer_full` 50 тестов, Flutter Flow-тест                      |
| R3  | Qobuz: вход email/пароль/токен, подпись, FLAC/Hi-Res            | сделано | `sources` тесты, валидации `core_api`                           |
| R4  | Monochrome: сессия/relay, FLAC, поиск                           | сделано | `sources` тесты, health-smoke Monochrome OK                     |
| R5  | Каскад с превью последним, единый поиск, чарты                  | сделано | `core_api` тесты (19), `catalog_charts`                         |
| R6  | Настройки источников Flutter + native, секреты в secure storage | сделано | 24+ Flutter-теста, 81 JVM-тест                                  |
| R7  | Flow Deezer в «Моей волне», чарты на главной, подписи поиска    | сделано | `deezer_flow_charts_test.dart`, analyze                         |
| R8  | Обновлённый план и provenance, релиз 0.9.0                      | сделано | этот файл, `THIRD_PARTY_NOTICES.md`, `docs/VERIFICATION.md` §18 |

## 11. Релиз 1.0.0 — закрытие backlog §10 (2027-01-01)

Все пункты backlog §10 (1–5) реализованы в 1.0.0 (тег `v1.0.0`); матрица приёмки — ниже,
доказательства — `docs/VERIFICATION.md` §19, релизные заметки — `docs/RELEASE_NOTES.md`.

| R#  | Критерий (backlog §10)                                                                                                                                       | Статус  | Доказательство                                                                                                                                                                                                                                                                                    |
| --- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| R1  | WebView-логин Deezer (ARL) + сохранение аккаунта; Qobuz браузерный вход (WebView-токен) Flutter и native; ручной ввод на Windows                             | сделано | `web_login_page.dart`, `sources_settings_section.dart`, `NativeWebLogin.kt`, cookie-канал `MainActivity.kt`; `accounts_settings_test.dart`, `sources_settings_test.dart`, `NativeAccountsCodecTest`                                                                                               |
| R2  | Серверные Flow-тюнеры Deezer и Deezer-библиотека/лайки/плейлисты/история (`deezer.log.listen`) через ARL                                                     | сделано | `deezer_full/{pipe.rs,library.rs}`, `deezer_flow_tuners_json`, `deezer_flow_tracks_with_tuner`, write-операции; `flow_tuners_charts_test.dart`, `deezer_listen_log_test.dart`, `library_writes_mock.rs`, `flow_tuners_mock.rs`                                                                    |
| R3  | Spotify-аккаунт (web-token): рекомендации, плейлисты, лайки, Canvas-обложки; YouTube-аккаунт: лайки/плейлисты/история по явной кнопке                        | сделано | `rust_core/crates/accounts` (52 unit/mock), `accounts_state.rs`, `accounts_settings_section.dart`, `spotify_canvas_overlay.dart`, native `NativeAccountsSections.kt`/`NativeCanvasPlayer.kt`; `spotify_canvas_test.dart`, `accounts_settings_test.dart`                                           |
| R4  | Apple Music RSS-чарты (провайдер/страна); RSS YouTube-каналов                                                                                                | сделано | `sources/{charts.rs,youtube_rss.rs}`, `catalog_charts_provider`, `youtube_rss_fetch`; `home_charts_controller.dart`, `service_import_controller.dart`, native `NativeImportSections.kt`; `flow_tuners_charts_test.dart`, `service_import_test.dart`, `import_public_api.rs`, mock-тесты `sources` |
| R5  | Расширенный импорт плейлистов Spotify/Apple/Deezer/Tidal/Amazon Music                                                                                        | сделано | `sources/service_import.rs` (+ фикстуры `tests/fixtures/import/`), `import_service_playlist`, `detect_service_link_json`; `tools_page.dart`, `service_import_controller.dart`, native `ServicePlaylistImportSection`; `service_import_test.dart`                                                  |
| R6  | Автосдвиг таймингов лирики при пропуске интро (SponsorBlock), выбор строки тапом, караоке-улучшения                                                          | сделано | `lyrics_panel.dart` (`computeLyricsAutoOffsetMs`, эффективный offset), `app_settings.autoLyricsOffset`; `lyrics_auto_offset_test.dart`, `lyrics_rich_test.dart`                                                                                                                                   |
| R7  | UI/UX-полировка по Muzify/Metrolist: плавающий мини-плеер, ленточные полки, настройки волны (порог новизны/жанры/настроение/история) с объяснением алгоритма | сделано | `floating_mini_player.dart`, `section_shelf.dart`, `wave_page.dart` (пресеты, «Как работает волна», текущие настройки); `ui_polish_test.dart`                                                                                                                                                     |
| R8  | Flutter-локализация ru/en (ARB) с выбором языка System/Русский/English                                                                                       | сделано | `app/lib/l10n/{app_ru.arb,app_en.arb}` (1598 сообщений), `core/l10n.dart`, `cargo xtask l10n` + шаг `l10n:catalogs` в `check-all`; `l10n_test.dart`, `l10n_switch_test.dart`                                                                                                                      |
| R9  | Микрофонное распознавание (Chromaprint + AcoustID без внешнего `fpcalc`) Flutter и native                                                                    | сделано | `core_api::mic_fingerprint_pcm_json`, `mic_recognize_{controller,recorder,card}.dart`, native `NativeMicRecognition.kt` (+`RECORD_AUDIO`); `mic_recognize_test.dart`, `core_api` тест PCM                                                                                                         |
| R10 | Native Android паритет новых фич (UniFFI-обёртки, секции аккаунтов/Deezer/импорт/RSS/чарты, Canvas, строки ru/en)                                            | сделано | `uniffi_bridge` (+35 методов), `OmniCore.kt`, `NativeAccountsCodec.kt` и др.; 108 JVM-тестов (12 сьютов), `LocalizationParityTest`                                                                                                                                                                |
| R11 | Обновлённые план/PROGRESS/README/RELEASE_NOTES/VERIFICATION/THIRD_PARTY_NOTICES и релиз 1.0.0 (версии, codegen, check-all, CI/Release)                       | сделано | этот файл, `docs/VERIFICATION.md` §19, `docs/RELEASE_NOTES.md`, `PROGRESS.md`, `README.md`, `THIRD_PARTY_NOTICES.md`                                                                                                                                                                              |

**Честные ограничения 1.0.0:** живые аккаунты сервисов и реальный микрофон в среде сборки недоступны
(проверено mock/fixture-тестами); WebView-рендер на устройстве не прогонялся; серверное Deezer
History API отсутствует в донорах; на Windows нет встроенного WebView-логина (ручной ввод); на
английской локали динамические сообщения об ошибках с подстановками и ошибки Rust-ядра остаются на
русском; Qobuz-токен из WebView зависит от структуры localStorage веб-плеера (fallback — ручной
ввод); Canvas в native выводится в карточке «Сейчас играет» (отдельного полноэкранного Now Playing в
native-клиенте нет).
