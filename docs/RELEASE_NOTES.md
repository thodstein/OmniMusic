# OmniMusic 1.0.0 — релизные заметки

Дата подготовки: 2027-01-01. Версия: `1.0.0` (schema SQLite v5).

## 1.0.0 — полевая проверка Android: keyless полные треки (Muzofond), «Моя волна», YTM IPv6-фолбэк (2027-01-02)

- **Без 30-секундных превью:** `audio.preview_fallback.enabled=false` по умолчанию; загрузка
  потока `preview` отклоняется. Полные треки RU/EU исполнителей без ключей и VPN отдаёт новый
  keyless-источник **Muzofond** (`sources/muzofond.rs`): публичный HTML-поиск с fallback-запросами,
  числовой id в `source_hints["muzofond"]` (URL потока не хранится), CDN `https://*.muzofond.fm`,
  MP3 320 kbps, разрешение по hint и по метаданным (title/artist/длительность ±12 c), фильтр
  < 35 c. Добавлен в каскад перед `preview` (11 уровней), `sources_status_json`, настройки
  источников Flutter и native («Muzofond: полные треки без ключа»).
- **Параллельный (hedged) каскад:** все источники стартуют одновременно, первая удача открывает
  окно 1.5 c для более приоритетных, таймаут источника 12 c — зависший YouTube на РФ-egress больше
  не задерживает воспроизведение на десятки секунд.
- **«Моя волна»:** пресеты «Русская волна»/«Европейская волна», смешанные RU/EU сиды,
  EU-сиды по настроениям для «Европейской волны», исключённые исполнители больше не идут в
  сиды, исправлен `_onlineSeeds` (ключи вкуса `artist:`/`track:` больше не уходят в каталог
  сырыми — волна перестала сжиматься до 1 трека), двухволновое расширение каталога с запасными
  артистами, ограничение ≤ 2 треков одного исполнителя при разнообразном пуле, новое сообщение
  о подборе из онлайн-каталога; авто-скип недоступных карточек каталога с сокращённой ошибкой.
- **Дополнительный keyless-источник Audius** (`sources/audius.rs`): публичный поиск
  `api.audius.co`, 302 на подписанный MP3 creator-node, строгий матчинг artist+title±длительность
  без ремиксов; в каскаде после Muzofond; настройки Flutter/native. Анализ других кандидатов
  (MP3Party, Zaycev, Hotplayer, Archive.org, Jamendo) — `docs/SOURCES_ANALYSIS.md`.
- **YouTube Music по мотивам BloodyTube:** прямой **IPv6-фолбэк** для InnerTube POST при
  транспортной ошибке/bot-check (работает в сетях, где IPv4 YouTube закрыт, а IPv6 доступен),
  запасной endpoint `visitor_id`, актуальные версии клиентов WEB_REMIX/WEB.
- **Проверка полноты потока:** при наличии `clen` в URL (googlevideo) валидатор дополнительно
  требует `206 Partial Content` на последние 2 байта файла — обрезанные/подменённые потоки
  отбрасываются.
- **Прочее:** Apple-чарты на `rss.marketingtools.apple.com` + обогащение iTunes lookup
  (album/duration/year/ISRC/обложка); ранжирование каталога (artist/title-запрос выше каверов,
  штраф live/remix); SoundCloud HLS + mobile `client_id` (для VPN/других сетей); Cargokit-фикс
  NDK r28 (`-Wl,--fix-cortex-a53-843419`); Gradle heap 8G→3G на 8 GB машинах.
- **Проверено на устройстве** (OPPO CPH2725, Android 16, РФ-egress, без VPN): полные треки
  «Апрель/Кукушка — Кино», «Шантаж — Макс Корж», «Aerodynamic — Daft Punk» играют > 30 c
  (`media_session PLAYING`, позиции 51–176 c), «Моя волна» с «Русской волной» — 27 треков,
  радио Radio Record, настройки источников показывают Muzofond/«Превью 30 с: выключено».
  Подробности — `docs/VERIFICATION.md` §20.

## 1.0.0 — аккаунты сервисов, WebView-логины, Flow-тюнеры, чарты Apple, импорт плейлистов, RSS, локализация ru/en (закрытие backlog §10)

- **WebView-логины (Flutter и native Android):** вход Deezer через `deezer.com/login` с перехватом
  cookie `arl` (android.webkit.CookieManager через MethodChannel `dev.thodstein.omnimusic/cookies` в
  Flutter-клиенте и напрямую в native), вход Qobuz через `play.qobuz.com/login` (опрос
  `localStorage`/`sessionStorage`/`document.cookie` на `user_auth_token`), вход Spotify через
  `accounts.spotify.com` (`sp_dc`/`sp_key`), вход YouTube Music через Google ServiceLogin (cookie
  с `SAPISID`). На Windows/desktop и в нативной ручной ветке — ввод ARL/токена/куки вручную и
  «Открыть в браузере» (`url_launcher`). Валидация — только через Rust-ядро, секреты — только в
  `flutter_secure_storage` / `SecureSecretStore`.
- **Deezer full (ARL) — расширение:** серверные Flow-тюнеры (`auth.deezer.com` GraphQL pipe,
  `deezer_flow_tuners_json`, `deezer_flow_tracks_with_tuner`), библиотека (избранное, плейлисты,
  треки плейлиста), запись (`deezer_set_favorite`, `deezer_create_playlist`,
  `deezer_add_to_playlist`, `deezer_remove_from_playlist`), журнал прослушиваний
  `deezer.log.listen` (тумблер «Журнал прослушиваний Deezer», вызов из плеера Flutter и
  `onMediaItemTransition` native). В «Моей волне» — выбор тюнера (сохраняется в настройках),
  fallback на обычный Flow при ошибке списка.
- **Spotify-аккаунт:** web-token (`sp_dc`/`sp_key`, TOTP), профиль, «Мне нравится» (импорт в
  локальный плейлист, лайк/анлайк `spotify_set_saved`), плейлисты (список + импорт), рекомендации по
  seed-трекам из локальной библиотеки, Canvas-обложки (`spotify_canvas_url`: зацикленное беззвучное
  видео в Now Playing Flutter через `media_kit` и в карточке «Сейчас играет» native через Media3
  `ExoPlayer`), color-lyrics (`spotify_lyrics_json`).
- **YouTube-аккаунт:** профиль, лайки (импорт + `youtube_set_liked`), плейлисты (список + импорт),
  история — по явным кнопкам в секциях аккаунтов Flutter и native.
- **Чарты:** `catalog_charts_provider` — Deezer (`/chart/0/tracks`) и Apple Music RSS
  (`rss.applemarketingtools.com`, выбор страны ISO-2); на главной Flutter и в native (WaveTab) —
  переключатель провайдера и страны с сохранением в настройках.
- **Импорт плейлистов Spotify / Apple Music / Deezer / Tidal / Amazon Music:** `detect_service_link`
  (распознавание ссылки без сети) и `import_service_playlist` (публичные плейлисты/альбомы/треки,
  фикстуры в `sources/tests/fixtures/import/`); экран «Инструменты» (Flutter) и секция Tools
  (native) импортируют треки в локальную БД плейлистом без дублей.
- **RSS YouTube-каналов:** `youtube_rss_fetch` (`@handle`, ссылка на канал, `UC…`), парсинг Atom,
  список последних видео с «Играть»/«В очередь»/«Сохранить как плейлист» в Flutter и native.
- **Автосдвиг лирики** при пропуске интро SponsorBlock (настройка `autoLyricsOffset`, бейдж
  «Авто … (интро)», tap-to-seek и караоке учитывают суммарный сдвиг) — Muzify-паритет.
- **UI/UX-полировка:** плавающий перетаскиваемый мини-плеер (`floatingMiniPlayer`), ленточные
  акценты полок (`ribbonShelves`), объяснение алгоритма волны + пресеты
  «Фокус/Открытия/Комфорт» + текущие настройки волны.
- **Микрофонное распознавание:** запись PCM 16-bit/44.1 кГц (`record` в Flutter, `AudioRecord` в
  native) → встроенный Chromaprint (`mic_fingerprint_pcm_json`, без внешнего `fpcalc`) → AcoustID-
  поиск → «Найти и включить». Авто-стоп 10 с, разрешение `RECORD_AUDIO`, состояние ошибок.
- **Локализация ru/en (ARB):** `app/lib/l10n/app_ru.arb` + `app_en.arb` (1600+ ключей, русский —
  язык-источник и ключ, fallback на исходную строку), `context.tr` / `context.trArgs`;
  `cargo xtask l10n` валидирует паритет каталогов/плейсхолдеры/кириллицу и встраивает английский
  каталог в Dart (`l10n_catalog.g.dart`), шаг `l10n:catalogs` в `check-all`; переключатель
  «Системный / Русский / English» в настройках; native новые строки — `strings_1_0.xml` в
  `values/` и `values-en/` с паритетом. Форматные строки контроллеров с подстановкой значений и
  сообщения Rust-ядра при английской локали остаются на русском (честный fallback).
- **Native Android паритет:** UniFFI-обёртки всех новых методов (35), секции аккаунтов Spotify/
  YouTube, Deezer Flow/библиотека, импорт сервисных плейлистов, RSS, микрофон, Canvas-фон, выбор
  провайдера чартов/страны, `RECORD_AUDIO` в манифесте, 27 новых JVM-тестов (всего 108 в 12 сьютах),
  `LocalizationParityTest` зелёный.
- **Честные ограничения 1.0.0:** живые аккаунты Deezer/Spotify/YouTube/Qobuz/Monochrome и реальный
  микрофон недоступны в среде разработки — проверены mock/fixture-тестами и парсерами; WebView-рендер
  на устройстве не проверялся; серверное Deezer History API отсутствует в донорах (история —
  `deezer.log.listen` + локальная); на Windows нет встроенного WebView-логина (ручной ввод ARL/
  токена/куки); динамические сообщения об ошибках с подстановками и тексты ошибок Rust-ядра в
  английской локали не переводятся; Qobuz-токен из WebView зависит от актуальной структуры
  localStorage веб-плеера, при неудаче остаётся ручной ввод; полный native-плеер без отдельного
  полноэкранного Now Playing — Canvas выводится в карточке «Сейчас играет».

## 0.9.0 — релизные заметки

Дата подготовки: 2027-01-01. Версия: `0.9.0` (schema SQLite v5).

## 0.9.0 — источники полных треков и максимум функций из OpenDeezer/ReFreezer/Spotui/Muzify/NouTube/Metrolist

- **JioSaavn (keyless):** поиск `search.getResults`, детали `song.getDetails`, DES-ECB
  расшифровка `encrypted_media_url`, полные 320/160/96 kbps AAC, учёт лимита битрейта; без
  аккаунта и ключей.
- **Deezer full (ARL):** вход по cookie `arl` (`gw-light deezer.getUserData`), полные треки
  MP3_128 (Free), MP3_320 и FLAC (Premium/HiFi), `media.deezer.com/v1/get_url`, цепочка
  fallback-замен, Blowfish `BF_CBC_STRIPE` дешифрование и локальный loopback-прокси с
  корректным HTTP Range/HEAD/Content-Range, переиспользование сессии, Flow-радио
  (`radio.getUserRadio`), авто-обновление сессии при ротации токена.
- **Qobuz (QBDLX):** получение ключей веб-приложения `open.qobuz.com`, вход по email/паролю и
  токену, MD5-подпись `track/getFileUrl`, FLAC/Hi-Res (format_id 27/7/6) и MP3-ветка, проверка
  подписки/региона, учёт лимита битрейта.
- **Monochrome:** поиск `tracks.monochrome.st`, FLAC-поток с сессией `?s=`, пользовательские
  relay-серверы (`/search`, `/s/{id}`, `X-Relay-Stream`, Range 0–41), разбор FLAC STREAMINFO,
  валидация сессии/серверов, таймауты и ранний выход без сессии/relay.
- **Каскад и поиск:** `relays → deezer → qobuz → monochrome → ytm → yt_video → soundcloud →
bandcamp → jiosaavn → preview`; 30-сек превью осталось только последним fallback. Единый
  `catalog_search` объединяет новые источники (параллельно, с cooldown и дедупликацией
  подсказок), `catalog_charts` — топ-30 Deezer. Инвалидация кэша резолва при смене
  настроек/входе/выходе источников.
- **Настройки «Источники»:** Flutter Settings и native Android Tools — Deezer ARL, Qobuz
  email/пароль/токен, Monochrome сессия/relay-серверы, статусы, порядок каскада; секреты только
  в `flutter_secure_storage` / `SecureSecretStore`; автоконфигурация при старте и повтор при
  появлении VPN-маршрута; устойчивость к повреждённым сохранённым секретам (один битый
  источник не блокирует остальные).
- **Волна/главная/поиск (Flutter и native):** кнопка «Flow Deezer» в «Моей волне» по ARL,
  полка «Чарты Deezer» на главной (native — секции в Wave), детерминированные подписи
  источников в поиске; на native поиск/воспроизведение/загрузка теперь использует общий
  `core_api`-каскад и сохраняет `source_hints`.
- **Из репозиториев:** OpenDeezer (ARL, Blowfish-дешифрование, прокси, Flow, чарты), ReFreezer
  (идеи ARL/Flow/Mood), Spotui (идеи метаданных/рекомендаций), Free-Music-Player/Muzify
  (Deezer-чарты, Home-полка), NouTube (идеи бан-листа/SponsorBlock/таймера уже были), Metrolist
  (InnerTube, идеи UI/синхронизации), Open-Source-Music-Streaming-Apps (каталог ориентиров);
  provenance — `THIRD_PARTY_NOTICES.md`.
- **Честные ограничения 0.9.0:** для Deezer full нужен ARL пользователя (Free — 128 kbps,
  Premium/HiFi — 320/FLAC), для Qobuz — подписка, для Monochrome — сессия или свой relay;
  встроенный WebView-логин Deezer/Qobuz, серверные Flow-тюнеры, Spotify/YouTube-аккаунты,
  Apple Music RSS-чарты, ARB-локализация Flutter и микрофонное распознавание — в плане
  `docs/PLAN_0_5.md` §10 (не в этом релизе).

## 0.8.1 — закрытие оставшихся хвостов 0.8.0

Дата подготовки: 2027-01-01. Версия: `0.8.1` (schema SQLite v5).

- **MPD `consume`:** плеер реально удаляет завершённый трек из очереди (`PlayerState.consume`),
  корректно обрабатывает `repeat all` (переход на начало), `repeat one` (удаление и следующий),
  конец очереди (полный сброс состояния как `stop()`, без Smart Autoplay); защита от гонки
  `next()`/`playQueue()` во время `_finalizeSession`; команда MPD `flags consume` включает режим.
- **Авто-синхронизация и офлайн-очередь:** настройки `autoSyncEnabled`/`autoSyncIntervalMinutes`
  (5–1440 мин), фоновый таймер и повтор при возобновлении приложения, тихий режим без
  busy/info/error, сериализация параллельных `syncNow`; снимок строится из живых таблиц
  (плейлисты с треками, избранное, тема) + `sync_documents` с LWW-слиянием, сравнение по
  детерминированному дайджесту, сохранение pending/ошибок, применение remote-документов обратно
  в таблицы (плейлисты/треки/избранное, tombstone-удаления), статусы «Требуется вход» и
  «Ошибка синхронизации · повторим позже», карточка автосинка на экране синхронизации.
- **Smart-плейлисты:** визуальный редактор правил (поля title/artist/album/year/bpm/camelot/
  energy/explicit/duration_ms/favorite/played_recently, операторы contains/not_contains/equals/
  greater_than/less_than/between, match all/any, ≤20 правил), строгая валидация JSON
  `schema_version:1`, живой предпросмотр, оценка в Dart с кэшем контекста и превью; полная
  совместимость с legacy-правилами Wave (`SmartPlaylistRules`): оценка legacy в Dart, баннер и
  заметки о непереносимых полях, преобразование в v1 только по кнопке «Сохранить»; Wave
  «Подобрать» корректно оценивает v1-правила; ошибки правил и `updatePlaylistSmartRules == false`
  показываются явно.
- **Отмена загрузок:** реальный abort в Rust (`AtomicBool`, `tokio::select!` на resolve и
  заголовках, чанковое локальное копирование, очистка `.part`), реестр отмены по уникальному
  ключу попытки (прекэш и очередь одного трека больше не отменяют друг друга), точная
  классификация `download cancelled` (сетевые «canceled» ошибки остаются failed), поздняя
  отмена/пауза после успешного коммита файла не скрывает готовую загрузку.
- **Cast DIAL:** `fetch_dial_apps`/`dial_launch` (XML `<app>`, `POST /apps/<app>`, лимит тела
  64 КБ, валидация URL/app, `no_proxy` для LAN), UI «DIAL-приложения» в «Расширениях»
  (загрузка списка, payload, запуск, сброс busy при смене устройства/ошибке).
- **Native Android:** UniFFI-методы TLS-синхронизации (`sync_*_tls`, `sync_probe_tls`,
  `sync_spki_fingerprint_pem`) и LAN-auth (`lan_pairing_*`, `lan_server_start_authenticated` с
  реальным LAN-IP вместо loopback и сериализацией start/stop, `lan_server_set_state_json`,
  `lan_client_*`), Sync UI с выбором TLS-режима/SPKI-пином и LAN-сервером/клиентом (HMAC-пейринг,
  TLS, Ping, получить/отправить состояние, персист в `SecureSecretStore`), виджет на главном
  экране (`OmniWidgetProvider`, prev/toggle/next, обновление из `PlaybackService`, receiver
  `exported=false` и фильтрация transport-действий, `STOP_FOREGROUND_REMOVE`).
- **Ревью-фиксы:** гонка consume и сброс состояния, DIAL busy, LAN-адрес Handoff, безопасность
  виджета, отсутствие висячих уведомлений, дедупликация таймера автосинка.
- **Честные ограничения 0.8.1:** Flutter-локализация ru/en через ARB не внедрена (UI на русском,
  native-строки ru/en); распознавание с микрофона не реализовано; живое устройство/DHU/AVRCP и
  YouTube из РФ недоступны в среде; полный `flutter build windows`/`assembleRelease` проверяются
  CI/Release.

## 0.8.0 — экосистема: плагины, Cast/DLNA, Discord/MPD, экраны расширений и полный плеер

Дата подготовки: 2027-01-01. Версия: `0.8.0` (schema SQLite v5).

- **Плагины:** новый крейт `plugins` (Boa JS-движок, песочница с лимитами итераций/стека/таймаута,
  `omni.fetch` только через разрешённые хосты и сетевой маршрут, подпись ed25519, установка из
  папки и подписанного репозитория, capability-проверки) + экран «Расширения» (управление
  плагинами, доверенные ключи, Cast, Discord, MPD).
- **Cast/DLNA:** новый крейт `cast` — SSDP-поиск MediaRenderer/DIAL, разбор UPnP-описаний,
  AVTransport (SetURI/Play/Pause/Stop/Seek/Volume/TransportInfo), локальный LAN HTTP-сервер с
  Range 206 и токеном; управление из «Расширений».
- **Discord RPC (opt-in):** локальный IPC-клиент (named pipe/Unix socket, handshake, SET_ACTIVITY,
  reconnect), синхронизация статуса с плеером в фоне, кнопка включения в «Расширениях».
- **MPD-сервер:** крейт `mpd` — TCP-протокол MPD 0.23.5 (`status`, `playlistinfo`, `play/pause/next`,
  `seek`, `volume`, `flags`, `shuffle`, `idle` и др.), трансляция очереди плеера и применение команд.
- **Clash API (только чтение):** sing-box слушает loopback-контроллер со случайным секретом;
  «Диагностика» показывает трафик, соединения и группы прокси, умеет delay-тест группы.
- **TLS/LAN:** mDNS-анонс `_omnimusic._tcp.local.`, проверка fingerprint устройства при Handoff/Jam,
  отзыв устройства и ротация пейринга, pinned-клиент синхронизации ходит через in-app SOCKS5.
- **Лирика 2.0:** разбор TTML/YRC (word-level) и LRC/plain, сайдкары `.ttml/.yrc/.lrc` рядом с
  локальным треком, караоке-подсветка по словам/символам, романизация (кириллица, кана, пиньинь),
  сдвиг текста ±, AI-перевод через opt-in OpenAI-совместимый endpoint (ключ в secure storage).
- **Загрузки 2.0:** персистентная очередь (`downloads`), массовая постановка альбома/плейлиста/
  избранного, параллельность 1–3, пауза/возобновление/отмена/повтор, очистка завершённых.
- **Радио/волна/плеер:** полки «В этот день», «На репите», «Забытые»; UI глобального бан-листа;
  маркеры глав в плеере; фильтры «Избранное»/«История» и импорт M3U/PLS в радио; fade-in
  будильника; живые ICY-титры в `now_playing_log`; фоновое автозаполнение `track_features`;
  спектральный кэш PCM (LRU 3 трека), quick-mute, sleep fade, spatial width/reverb в DSP.
- **UX:** Canvas-арт (генеративный фон по палитре), Share Card (PNG 900×1200), онбординг-тур,
  плотный desktop-режим, импорт/экспорт тем; настройки Windows: трей, сворачивание в трей,
  глобальные медиа-клавиши, click-through HUD.
- **Native Android:** AlarmManager + boot-перепланирование + уведомления/запуск будильника,
  Quick Settings Tile, Android TV (leanback/banner), полная английская локализация строк,
  JVM-тесты расписания будильников и паритета локализаций.
- **Честные ограничения 0.8.0:** Flutter-интерфейс остаётся на русском (ARB-локализация ru/en не
  завершена — инфраструктура и native ru/en готовы); авто-синхронизация по расписанию/офлайн-дельта
  очередь и native TLS/LAN UI не реализованы; MPD `consume` не поддерживается плеером; отмена
  активной загрузки в Rust-загрузчике помечает запись и игнорирует результат; Cast работает с
  DLNA-рендерерами (DIAL-кастинг не реализован); умный визуальный редактор Smart-playlists,
  распознавание с микрофона и виджеты native не добавлены; C++ Windows-раннера и полный native
  APK проверяются в CI.

## 0.7.0 — экосистема и закрытие ограничений

- **YouTube Music:** настройки InnerTube-клиентов и зеркал вынесены в `config/endpoints_override.json`;
  при отказе клиентов трек разрешается через Piped/Invidious (таймауты, cooldown, общий бюджет);
  счётчики попыток/успехов/ошибок по клиентам и зеркалам доступны в «Диагностике» (сброс).
- **Скробблинг без ручной возни:** мастер в настройках — Last.fm web-auth (`auth.getToken` →
  браузер → `auth.getSession`) с парольным fallback, ListenBrainz (`validate-token`), AcoustID
  user key; понятные сообщения по кодам ошибок Last.fm/AcoustID; распознавание радио использует
  сохранённый user key.
- **Без ffmpeg:** FLAC→Opus (RFC 7845 Ogg/Opus, R128 LUFS/true-peak/BPM) и декодирование для
  анализа — на чистом Rust (`transcode`); **без fpcalc:** Chromaprint считается в процессе
  (`fingerprint`), `radio_fpcalc_json` оставлен как совместимое имя команды.
- **TLS синхронизации:** `sync_server` умеет `pem` и `self-signed` сертификаты (HSTS, SPKI
  fingerprint, SAN для LAN IP), клиент — режимы `system`/`pinned`/`self_signed` с проверкой pin,
  hostname и срока до отправки пароля; кнопка «Проверить TLS» показывает отпечаток и subject.
  ACME не вкомпилирован (используйте обратный прокси — описано в `docs/SYNC_SERVER_DEPLOY.md`).
- **LAN/Jam:** сервер запускается с HMAC-пейрингом (peerId + 32-байтовый токен + fingerprint),
  опциональным TLS и пейрингом в QR (`omnimusic://pair?...&pairing=...`); запросы подписаны
  HMAC-SHA256 с nonce и timestamp, защита от replay/stale, `jamMode` передаётся реально.
- **Плеер:** кроссфейд 0–12 с и micro-fade 5–30 мс; Smart Pre-cache следующих 3 треков; режим
  «Инкогнито» (без истории, вкусов, скробблов и радио-лога); Smart Autoplay (продолжение волны
  до 20 треков, остановка после 3 пустых попыток); TTL-кэш поисковых запросов.
- **Производительность:** `cargo xtask bench --out target/bench-report.json` (10 метрик, бюджеты
  в `docs/PERFORMANCE.md`), Flutter benchmark-тест 10k, CI job `bench` с артефактом.
- **Качество:** новый аудит `audit:empty-catch` в `check-all` (20 шагов), исправлены все пустые
  `catch` в `app/lib`; версии Flutter `0.7.0+11`, native 11/0.7.0, Rust `0.7.0`.

## 0.6.1 — автообновления: загрузка → проверка SHA-256 → установка

Повод: «Обновления не устанавливаются автоматически». Разбор показал три причины:

1. поле «URL latest.json» в настройках было пустым → проверка шла через GitHub API, где
   нет SHA-256 → кнопка «Скачать обновление» оставалась неактивной;
2. после скачивания приложение только показывало путь к файлу — шага установки не существовало
   ни на Android (не было FileProvider/Intent установщика), ни на Windows (методы
   `updaterPrepareWindows`/`updaterLaunchWindowsScript` не вызывались);
3. не было автоматической проверки обновлений при запуске.

- **Автопроверка при запуске:** shell сам запрашивает `latest.json` последнего релиза, показывает
  bottom sheet «Доступно обновление X» с описанием и кнопками «Установить»/«Позже».
- **Установка Android:** добавлен `FileProvider` (`${applicationId}.updates`,
  `res/xml/update_paths.xml`) и методы MethodChannel `installUpdate` /
  `openInstallPermissionSettings`; после скачивания и проверки SHA-256 сразу открывается системный
  установщик. Если не выдано разрешение «Установка неизвестных приложений» — открывается экран
  настроек, а при возврате в приложение установка продолжается автоматически
  (`WidgetsBindingObserver` → `retryPendingInstall`).
- **Установка Windows:** после скачивания и проверки SHA-256 вызываются
  `updaterPrepareWindows` + `updaterLaunchWindowsScript`; PowerShell-скрипт ждёт выхода процесса,
  подменяет файлы и перезапускает `omnimusic.exe`, приложение завершается автоматически.
- **Настройки:** поле latest.json по умолчанию заполнено каноническим URL
  `https://github.com/thodstein/OmniMusic/releases/latest/download/latest.json`; после скачивания
  доступна кнопка «Установить обновление» (`settings-update-install`).
- **Тесты:** `app/test/updater_install_test.dart` — проверка URL манифеста/SHA-256 и запуска
  установщика; обработка ошибок без падения.
- **Версии:** Flutter `0.6.1+10`, native Android versionCode 10 / 0.6.1, Rust workspace `0.6.1`;
  миграций нет (schema v5).
- **Важно:** в уже установленной 0.6.0 шага установки нет — обновитесь до 0.6.1 один раз вручную
  из GitHub Release; дальше обновления проверяются и устанавливаются из приложения автоматически
  (на Android система один раз попросит разрешить установку из этого источника).

## 0.6.0 — полный редизайн (Яндекс Музыка/Spotify-уровень), полные треки, настройки волны

Повод: «дизайн лет 10 назад», «музыка 30 секунд», «переключение треков не работает», «нужны
настройки моей волны и функции».

- **Полные треки (не 30 с):** протокол YouTube Music переписан по референсам Metrolist/YumaPlayer:
  первым клиентом идёт `VISIONOS 0.1` (полные треки без PO-токена), затем `IOS_PRODUCER`
  (полный muxed MP4 itag 18), `ANDROID_VR`, `IOS`, `VISIONOS 1.02`, `TVHTML5`; visitor берётся из
  `sw.js_data`; заголовки Origin/Referer/`X-Origin`/`X-Goog-Api-Format-Version` и `cver`
  выставляются по клиенту; preview-форматы (≈30 с при длительности ≥ 90 с) отбрасываются;
  HTML-блок «automated queries» распознаётся и даёт короткую паузу 30 с вместо 3 минут.
  SoundCloud: браузерные заголовки на API/транскодингах и в потоке, TTL и ротация `client_id` при
  401/403, выбор лучшего progressive-транскодинга, срок действия URL. В каскаде превью
  Deezer/iTunes перенесено в самый конец — после Bandcamp. Валидатор потока отсекает HTML/JSON-
  заглушки и мусорный префикс (200 HTML больше не отдаётся в mpv).
- **Переключение треков:** поиск, медиатека, главная (недавние/волна/избранное/радио), радио и
  плейлисты ставят в очередь весь список с выбранного трека — next/prev и автопереход работают.
- **Дизайн:** подключён шрифт **Poppins** (5 начертаний, OFL) для всей типографики; динамическая
  палитра из обложки включена по умолчанию (фон/акценты меняются под трек); общий aurora-фон
  `AuroraBackdrop`; переработаны **все** экраны: главная, волна, поиск (с плитками жанров),
  медиатека (вкладка «Избранное» и сердца из БД), радио (с playQueue и sheet станции), плейлисты,
  плеер (полноэкранный динамический градиент, крупная обложка со свечением, 76-px кнопка
  воспроизведения, свайп обложки для смены трека, избранное из БД, вкладки Плеер/Текст/Очередь),
  мини-плеер и панель «Сейчас играет» (стеклянные капсулы с динамическим градиентом), настройки,
  DSP, VPN, синхронизация, диагностика (лог открывается в bottom sheet с копированием), загрузки,
  подкасты, инструменты, QR, клипы, HUD, инструменты радио, car mode.
- **«Моя волна»:** полные настройки — все настроения, режим вокала/языка, доля открытий 0–80 %,
  окно истории 24/72/168 ч, управление исключёнными исполнителями (диалог + чипы + исключение из
  очереди), 6 пресетов, всё сохраняется в настройках и БД; анимированный эквалайзер и очередь.
- **Android-плеер:** `MainActivity` теперь наследует `AudioServiceActivity` (единый FlutterEngine,
  без второго движка и гонки миграций БД), media-уведомление/MediaSession работают; keep-правила
  `res/raw/keep.xml` сохраняют drawable `audio_service_*`, `ic_omni_*`, новый монохромный
  `ic_stat_omni`; загрузка обложки больше не блокирует старт воспроизведения; запрос
  POST_NOTIFICATIONS на Android 13+; VPN получает записываемый temp-dir (`vpn_set_temp_dir`).
- **Версии:** Flutter `0.6.0+9`, native Android versionCode 9 / 0.6.0, Rust workspace `0.6.0`;
  миграций нет (schema v5).

## 0.5.1 — установка APK на Huawei/HarmonyOS: подпись V1 + V2 + V3

Повод: на Huawei P70 Pro установка APK 0.5.0 завершалась ошибкой «В ходе анализа в установочном
пакете не обнаружены сертификаты». Причина: `apksigner verify` показывал, что релизный APK
подписан только схемой V2 (`v1=false, v2=true, v3=false`) — при `minSdk 26` Android Gradle
Plugin по умолчанию отключает JAR-подпись (V1), а анализатор пакетов Huawei/HarmonyOS читает
сертификат именно из V1-подписи.

- **Подпись:** в `app/android/app/build.gradle.kts` и `app_android_native/app/build.gradle.kts`
  для release-конфигурации включены `enableV1Signing`, `enableV2Signing`, `enableV3Signing`.
- **Гейт качества:** `cargo xtask apk-size-check` теперь разбирает APK Signing Block и
  `META-INF` и требует наличие V1 (JAR) + V2 + V3 (падает с понятной ошибкой при V2-only);
  `build-release` вызывает эту проверку автоматически, а шаг `Verify APK signature` в
  `release.yml` проверяет `apksigner verify --verbose --print-certs` на все три схемы.
- **Версии:** Flutter `0.5.1+8`, native Android versionCode 8 / versionName 0.5.1, Rust workspace
  `0.5.1`; новых миграций нет (schema v5).
- **Проверки:** `check-all` 19/19 PASS, Rust 225 тестов (включая 6 тестов `apk-size-check`,
  в т.ч. отказ для V2-only APK), Flutter 82 теста; локальная релизная сборка APK (43.1 MiB,
  91 запись, `apk-size-check: OK`) подтвердила `v1(JAR)=true v2=true v3=true` тем же
  сертификатом (`CN=OmniMusic`, SHA-256 `b7591ce3…35d5`).

## 0.5.0 — плеер работает в любой сети, единый поиск, «Моя волна» 2.0, премиальный редизайн

Повод: пользователь сообщил, что плеер реально не играет, «Моя волна» не работает и не
настраивается, источники разрознены, а интерфейс выглядит сырым. Проведена живая диагностика на
Windows (реальные HTTP-пробы, mpv, интеграционный тест) и сделаны сквозные исправления.

- **Плеер работает даже там, где YouTube заблокирован (РФ без VPN):**
  - новый резервный уровень каскада `sources::preview::PreviewSource` — легальные 30-секундные
    превью из Deezer Public API и iTunes Search API (без ключей и аккаунтов). Порядок каскада:
    локальный файл → lossless-релеи → YTM → YouTube video fallback → SoundCloud → **preview** →
    Bandcamp. В плеере, панели «Сейчас играет» и очереди показывается метка «Превью 30 с»
    (`PlayerState.resolvedSourceId`);
  - YTM: жёсткий таймаут 4 с, 3-минутный cooldown при сетевой недоступности (сбрасывается при
    включении VPN), первый раунд без запроса visitor-страницы (сразу tokenless-клиент
    `IOS 20.10.4`), повтор с visitor только при bot-check; SoundCloud получил такой же cooldown;
  - мета-каталог: индивидуальные таймауты провайдеров (Deezer/iTunes 4 с, MusicBrainz 2.2 с,
    YTM 3.5 с) — заблокированный сервис больше не тормозит поиск и волну на 8–15 секунд;
  - исправлен обрыв длинных потоков: `NetworkClient::streaming_client_for_url` без общего
    таймаута используется записью радио, загрузчиком треков и скачиванием подкастов (раньше
    поток обрывался на 15-й секунде);
  - живой `cargo xtask playback-smoke` в сети без YouTube: `Catalog->cascade->audio OK via preview
(HTTP 206, audio/mpeg)`, `Radio stream->audio OK (audio/aac)`, `YTM direct BLOCK` (понятная
    пометка, не ошибка); E2E-тест на Windows (`app/integration_test/playback_live_test.dart`)
    подтвердил реальное воспроизведение mpv: каталог → превью, радио, волна из 33 треков
    (позиция растёт, ошибок нет).
- **«Моя волна» действительно работает и настраивается:**
  - настройки (настроение, вокал/язык, доля открытий, окно истории) сохраняются в `app.settings` и
    восстанавливаются после рестарта;
  - онлайн-расширение пула: до 3 параллельных запросов по курируемым артистам-сидам (по
    настроению/вокалу/вкусовому профилю), дедупликация и фильтр паразитов (parody, tribute,
    lullaby, karaoke, instrumental, slowed…); при пустой медиатеке собирается 30+ реальных треков
    и играет через превью; в Eco/Travel сеть не используется (пустой план без ошибки);
  - кнопка «Слушать волну» на главной и на странице (генерация + воспроизведение), «Продолжить»
    на главной, очередь из 4 треков с «Показать все N», настройки подняты сразу под очередь,
    расширенные разделы (Wrapped, вкусы, радар, плейлисты, анализ BPM) свёрнуты.
- **Единый поиск источников:** один запрос — Deezer + iTunes + MusicBrainz + YTM + SoundCloud
  (+ OpenSubsonic, если сохранены креды), дедупликация, сортировка по релевантности, фильтр
  паразитов; убраны чипы выбора провайдера и технические абзацы; подсказки-чипы, скелетоны
  загрузки, обложки в результатах, понятные пустые/ошибочные состояния.
- **Редизайн (направление Aurora/Broadcast):**
  - премиальная тема Material 3 Expressive: AMOLED `#000000`, поверхности `#0B1018/#101724`,
    pill-кнопки и чипы, типографика w800, исправлен цвет базового `TextTheme` для тёмной темы
    (`.black` → `.white`) — все нестилизованные тексты снова читаемы;
  - десктопный shell (≥1000 px): сайдбар 248 px (Волна/Поиск/Медиатека/Радио, Библиотека,
    Система, VPN-карточка), верхняя панель, постоянная правая панель «Сейчас играет» (обложка,
    транспорт, лайк, «Добавить в плейлист», «Далее», очередь, ≥1380 px), нижний док-плеер
    (обложка, транспорт, прогресс, громкость, текст); мобильный путь — bottom navigation и
    улучшенный мини-плеер (обложка, прогресс, свайпы, ошибка + «Повторить»);
  - главная: приветствие, hero «Моя волна», «Продолжить», онбординг-плитки, полки «Недавние
    треки»/«Плейлисты»/«Радио» с обложками; плеер: размытый ambient-фон из обложки,
    2-колоночный десктоп, вкладки Плеер/Текст/Очередь, крупная обложка, таймер сна, визуализатор;
    радио: 2-колоночная сетка карточек с favicon/монограммой, флагами, кодеком/битрейтом и
    маршрутом; библиотека: статистика, поиск, «Слушать все»/«Перемешать», обложки, онбординг;
    поиск: hero с подсказками и скелетонами; волна: новый hero и карточки;
  - новый виджет `OmniArtwork` (сеть/файл/placeholder, fade-in, cacheWidth), `CoverCard`,
    `ShelfHeader`, `AmbientArtworkBackground`, `NowPlayingPanel`.
- **Донорские функции и исправления:**
  - полный бэкап/восстановление приложения: SQLite (+WAL/SHM) + `app.settings` в JSON-конверте,
    опциональное шифрование паролем (Argon2id + AES-GCM через Rust), staging в `pending-restore/`
    и атомарное применение при следующем старте с резервной копией текущей БД; UI в
    «Настройки → Данные и резервная копия»;
  - лирика 2.0: двуязычный вид (оригинал + перевод), автоскролл активной строки, tap-to-seek,
    полноэкранный режим, меню перевода (ru/en/de/es/fr), пустое состояние с «Найти текст»;
  - локальный патч `smtc_windows` (выравнена проверка codegen-версии FRB 2.11.1 → 2.13.0):
    Windows SMTC и медиа-клавиши снова инициализируются;
  - загрузка обложек с реальными favicon-ами станций, `Intl`-подобные флаги стран в радио.
- **Версия:** Flutter `0.5.0+7`, native Android versionCode 7 / versionName 0.5.0, Rust workspace
  `0.5.0`; новых миграций нет (schema v5).
- **Тесты:** Rust — **222 теста** в 42 бинарниках (`sources` 55, включая preview 4 и обновлённые
  YTM-тесты; `core_api` 8; `uniffi_bridge` 5; `vpn_engine` 20; `network` 10; `resolver` 6;
  остальные без регрессий); Flutter — **82 теста** (`desktop_shell_test` 2, `ui_redesign_test` 6,
  `backup_lyrics_test` 10, `audio_engine_sanitize_test`, обновлённые
  `followup_ui_test`/`widget_test`), `flutter analyze` —
  No issues; `cargo xtask check-all` — 19/19 PASS; живой интеграционный `playback_live_test` на
  Windows — PASS.
- **Честные ограничения:** приёмочные проверки на реальном Android-устройстве/DHU/AVRCP не
  выполнялись (нет оборудования); полные треки YouTube Music в РФ по-прежнему требуют VPN-узел
  (без него звучат 30-секундные превью Deezer/iTunes, радио и локальная музыка); импорт
  плейлистов стриминговых сервисов, word-level караоке, cast/DLNA, полный DSP-паритет native и
  остальные пункты дорожной карты — в `docs/PLAN_0_5.md` (0.6.0/0.7.0).

## 0.4.0 — рабочий плеер, встроенные публичные ключи, fail-closed VPN, паритет native

Проход /max по обращению пользователя: «плеер реально не работает; все ключи должны быть
заложены и готовы к использованию». Проведена сквозная диагностика Rust/Flutter/native и живые
пробы InnerTube/потоков; план и таблица причин — `docs/MAX_PLAN.md` §5.

- **Плеер Flutter (Windows/Android):**
  - маршрут выбирается классификатором Rust до передачи URL в плеер: libmpv получает
    `http-proxy=http://127.0.0.1:<port>` (sing-box `mixed` inbound) только для `viaProxy`-URL
    (вместо несовместимого `socks5://`), РФ/локальные URL и файлы — без прокси; при работающем
    VPN без порта — fail-closed ошибка;
  - ошибки libmpv поднимаются в `PlayerState.error`; сессия, now-playing и скробблинг стартуют
    только после реального старта; один авто-повтор с перерезолвом; `retryCurrent()` и
    «Повторить» в MiniPlayer; SnackBar ошибок в поиске;
  - обложки кэшируются через loopback-прокси и при VPN (палитра/artUri уведомления работают);
  - радио-плейлисты `.m3u/.m3u8/.pls` разрешаются через `radioResolvePlaylist`;
  - заголовок VPN показывает «нет узла» и ведёт на экран VPN вместо запуска прокси без узлов.
- **Плеер native Android:**
  - `PlaybackDataSourceFactory`: `DefaultDataSource` (локальные `file://`/`content://` играют),
    OkHttp через loopback HTTP-прокси при работающем VPN, `ResolvingDataSource` для заголовков
    потока; переключение VPN применяется к следующему треку;
  - UniFFI `NativeStreamResult` дополнен `headers` и `sponsorblockSkipRanges`;
  - удалённые треки всегда резолвятся заново (Rust-кэш 10 мин), URL/заголовки не сохраняются в
    БД/истории/избранном, `localPath` только для `file://`;
  - каскадный `resolveCatalogTrack`, разрешение радио-плейлистов, `onPlayFromSearch`;
  - паритет UI: OPML импорт/экспорт подкастов, «Добавить в плейлист», публичные ключи в настройках.
- **YouTube Music InnerTube:** клиент `IOS 20.10.4` первым (прямые `googlevideo`-URL без PO
  token), `key=` в player-запросе, глобальный visitor-кэш на процесс, один ретрай с новым visitor
  при `LOGIN_REQUIRED`, кэш резолвов 10 мин (`core_models::stream_cache`, 128 записей, общий для
  `ytm_resolve` и каскада), Smart Replace ограничен 3 кандидатами и отключает провайдеров с
  bot-check.
- **VPN и маршрутизация ([vpn-split-routing-guard]):**
  - fail-closed: без VPN-узла `auto` генерирует outbound `block` для EU/неизвестных хостов, РФ и
    `ip_is_private` идут напрямую; `VpnOnly` без узла отклоняется;
  - `SplitRouter`: неизвестные не-локальные хосты → proxy (fail-safe), LAN/loopback → direct,
    хосты `meta.*` учитываются по `route` (`direct_rf`/`eu_proxy`), добавлены `youtube-nocookie.com`
    и `googleusercontent.com`;
  - `VpnSettings` берётся из hot-reloadable `config/endpoints_override.json`; синглбокс-конфиг
    проходит `validate_loopback_only_config`, слушатель только `127.0.0.1:<port>`.
- **Публичные ключи приложения «из коробки»:**
  - `config/public_keys.json` → `core_models::public_keys` (Rust), `app/lib/core/public_keys.dart`,
    `native/PublicKeys.kt`; `public_api_keys_json` в FRB/UniFFI;
  - Last.fm API key/secret (Metrolist, F-Droid), AcoustID application key (Harmony, F-Droid),
    InnerTube web key — встроены и применяются при пустых полях; в Settings предзаполнены с
    пометкой «публичный ключ приложения встроен, можно переопределить»;
  - пользовательские секреты (Last.fm session key/логин/пароль, ListenBrainz token, AcoustID
    override, VPN-узлы) — только `flutter_secure_storage` / Android Keystore, в БД/логи/репозиторий
    не попадают.
- **Проверка воспроизведения:** новый `cargo xtask playback-smoke` (YTM search→resolve→HTTP 206 +
  аудио-байты + magic; каталог→каскад→аудио-байты; радио→аудио-байты; опционально через
  `--socks-port`).
- **Версия:** Flutter `0.4.0+6`, native Android versionCode 6, Rust workspace `0.4.0`; новых
  миграций нет (schema v5).
- **Тесты:** Rust — 218 тестов (42 бинарника): `core_models` 10, `network` 10, `vpn_engine` 20,
  `resolver` 6, `sources` 51, `core_api` 8, `uniffi_bridge` 5, `trackers` 10, остальные без
  регрессий; Flutter — 57 тестов (`playback_recovery_test.dart` 7,
  `public_keys_consistency_test.dart`, всего), `flutter analyze` чисто;
  native — 38 JVM-тестов (8 `PlaybackRoutingTest`, 6 `LibraryStoreCodecTest`, прежние 24),
  `assembleDebug` успешен; `check-all`, `db-migration-test`, `gms-audit`, `health-smoke`,
  `playback-smoke` зелёные (см. `docs/VERIFICATION.md` §10).

## 0.3.0 — продолжение /max: полировка трекеров, подкастов, плейлистов, Wrapped и тем

Реализованы остававшиеся пункты плана `docs/MAX_PLAN.md` (раздел 0.3.0) с учётом идей Pano
Scrobbler, Metrolist, Namida, SimpMusic, OuterTune и MusicPod:

- **Last.fm / ListenBrainz:**
  - пакетная отправка очереди ListenBrainz (`listen_type=import`) одним запросом, Last.fm — по
    одному с экспоненциальным backoff; native-очередь также батчит ListenBrainz;
  - regex-правила очистки метаданных (`clean_scrobble_metadata`: field title/artist/both,
    replacement, `strip_featuring`, `first_artist`, валидация regex) применяются к now-playing,
    scrobble и очереди (Flutter + native);
  - экспорт/импорт очереди и несекретных настроек трекеров (JSON, кнопки в Settings);
  - кнопки «Люблю» (Player и Tools), похожие треки Last.fm с воспроизведением в Tools;
  - фоновый flush очереди при старте приложения/сервиса.
- **Подкасты и аудиокниги:**
  - OPML импорт/экспорт (Rust `export_opml`/`parse_opml`, кнопки в PodcastsPage);
  - скачивание эпизодов через `NetworkClient` (учитывает VPN-маршрут) с атомарной записью;
    скачанный файл играется локально;
  - миграция `0005`: `podcast_episode_state` (позиция, прослушано, путь загрузки; без audio URL);
  - кнопки «Скачать»/«Скачать (готово)» и «Отметить прослушанным» в UI; native — скачивание в
    `filesDir/podcasts` и состояние эпизодов в `OmniDatabase`.
- **Плейлисты:**
  - новая страница `/playlists`: создание, удаление, play, reorder ↑/↓, удаление треков,
    экспорт M3U8/JSON/CSV, «Сохранить очередь как плейлист», экспорт избранного и радиостанций
    в M3U (radio stream URL — документированное исключение);
  - кнопка «Добавить в плейлист» в плеере (существующий или новый плейлист);
  - repo-методы `reorderPlaylistTracks`, `removeTrackFromPlaylist`; вход из меню/палитры/Tools.
- **Wrapped 2.0:** `top_albums` в `WrappedStats`; выбор периода 7/30/365/всё, часовая heatmap,
  активность по дням, топ-альбомы на экране «Волна».
- **Оформление:** палитра из обложки (`ArtworkPaletteController` → `seedOverride` темы),
  компактная плотность, переключатель анимаций, стиль фона плеера (градиент/простой); native
  `NativeThemeState` + `ThemeSettingsSection` (AMOLED/Dark/Light/System, 5 акцентов) без GMS.
- **Версия:** Flutter `0.3.0+5`, native Android versionCode 5, Rust workspace `0.3.0`,
  миграция `0005_0_3_podcast_state.sql`.
- **Тесты:** `trackers` 10, `sources` 50 (подкасты/OPML/скачивание/экспорт/радио), Flutter 48
  (включая `release_0_3_test.dart` — 6 тестов), native JVM 24, все остальные гейты без регрессий.

## 0.2.0 — трекеры, подкасты, экспорт и темы (/max)

Проанализированы доноры (`BloomeeTunes`, `Metrolist`, `Echo`, `YumaPlayer`, `MusicPod`,
`RadioDroid`, `Transistor`) и открытые аналоги Spotify/YouTube Music (Spotube, OuterTune,
SimpMusic, Metrolist, Namida, Pano Scrobbler и др.); план и статусы — `docs/MAX_PLAN.md`.

- **Скробблинг Last.fm и ListenBrainz** (`rust_core/crates/trackers`):
  - Last.fm: `auth.getMobileSession`, `track.updateNowPlaying`, `track.scrobble`,
    `track.love`, `track.getSimilar` с MD5-подписью `api_sig` и сортировкой параметров;
  - ListenBrainz: `validate-token`, `playing_now`, `single`, пакетный `import`;
  - порог скробблинга: длительность >30 с и ≥50% прослушивания (или завершение трека),
    для неизвестной длины — 4 минуты; radio/подкасты не скробблятся;
  - офлайн-очередь в `offline_action_queue` с экспоненциальным backoff и кнопкой
    «Отправить очередь»; `now playing` на старте трека;
  - секреты (Last.fm API key/secret/session, ListenBrainz token) — только в
    `flutter_secure_storage` / Android Keystore; настройки в Settings и native Tools.
- **Подкасты и аудиокниги**:
  - Rust `sources::podcasts`: поиск через iTunes Search API, парсинг RSS 2.0 и Atom
    (title/author/artwork/description, enclosure, duration `HH:MM:SS`/секунды, RFC 2822 и
    ISO-даты, очистка HTML), лимит 500 эпизодов;
  - миграция `0004`: `podcast_subscriptions` (только метаданные и feed URL; audio URL
    эпизодов не сохраняется в БД) + индекс офлайн-очереди;
  - Flutter-страница `/podcasts` (поиск, подписки, лента, воспроизведение через
    `PlaybackKind.podcast`, resume длинных эпизодов); native `PodcastsSection`.
- **Экспорт плейлистов**: M3U8 (с `#EXTINF/#EXTALB`, локальные пути или `omnimusic://track/…`),
  JSON (`schema_version: 1`), CSV с экранированием; round-trip с импортом; сохранение в
  `<storage>/exports` из экрана «Инструменты».
- **Темы и оформление**: режимы AMOLED / Dark / Light / System и 5 акцентов Material 3
  (violet, cyan, amber, rose, emerald); светлая тема; переключение в Settings без перезапуска.
- **Маршрутизация**: эндпоинты `lastfm`/`listenbrainz` и суффиксы `last.fm`,
  `audioscrobbler.com`, `listenbrainz.org` в `eu_proxy_suffixes` (in-app SOCKS5 в режиме Auto).
- **Версия**: Flutter `0.2.0+4`, native Android versionCode 4, Rust workspace `0.2.0`.
- **Тесты**: `trackers` 7, `sources` 46 (включая подкасты и экспорт), Flutter 42 (включая
  `release_0_2_test.dart`: правила скробблинга, очередь, подкасты, темы), native JVM 24
  (включая `ScrobblePolicyTest` 5), `xtask`/`sync_server` без регрессий.

## 0.1.2 — исправление воспроизведения YouTube Music

- Дополнение к 0.1.1: при `LOGIN_REQUIRED`/bot-check `resolve_video` делает до 3 раундов
  повтора (свежий `visitorData`, пауза 350 мс, клиенты `IOS → IOS_PRODUCER → VISIONOS →
TVHTML5 → ANDROID_VR`), так как анти-бот-гейт YouTube вероятностный по сетевому
  выходу/сессии; при стабильном VPN/домашней сети обычно достаточно первого раунда.
- **Живая проверка:** `resolve_video("4D7u5KF7SP8")` успешно вернул прямой `googlevideo` URL
  (AAC ~137 kbps, mp4) после повтора; `search_tracks` — 5 треков; мок-тест подтверждает
  сценарий «раунд LOGIN_REQUIRED → свежий visitor → успешный ответ».
- Версия приложения поднята до `0.1.2` (Flutter `0.1.2+3`, native Android versionCode 3).

## 0.1.1 — исправление воспроизведения YouTube Music

- `YtmSource` (`rust_core/crates/sources/src/ytm.rs`) переведён на актуальные публичные
  InnerTube-клиенты с прямыми `googlevideo` URL: `IOS`, `IOS_PRODUCER`, `VISIONOS`, `TVHTML5`
  (Samsung Tizen) и `ANDROID_VR`; запросы выполняются к `www.youtube.com/youtubei/v1/player`
  (тот же split-routing-суффикс `youtube.com`, что и `music.youtube.com`) с полным набором
  заголовков `X-YouTube-Client-*`, `X-Goog-Visitor-Id`, `Origin`, `Referer`, consent-cookie.
- Добавлено получение и кэширование `visitorData` из публичной страницы YouTube Music/YouTube
  (и из `responseContext` ответов InnerTube); без него YouTube отклоняет анонимные player-запросы
  как бот-трафик. Посещённый `visitorData` подставляется в контекст и заголовки поиска и player.
- Понятная ошибка при `LOGIN_REQUIRED`/bot-check: подсказывает включить встроенный VPN/прокси или
  сменить сеть (запросы к `youtube.com` уже маршрутизируются через in-app SOCKS5 в режиме Auto).
- Покрытие тестами: контракт клиентов и заголовков, извлечение `visitorData`, мок-сервер полного
  цикла «страница → visitorData → player → AudioStreamResult», плюс живой поиск YTM.
- Версия приложения поднята до `0.1.1` (Flutter `0.1.1+2`, native Android versionCode 2).

---

## 0.1.0 — состав релиза

Дата подготовки: 2026-12-29. Версия: `0.1.0` (schema SQLite v3).

## Что вошло в релиз

### Rust-ядро (17 крейтов + `sync_server`)

- Локальный сканер аудио/CUE, YTM InnerTube, агрегатор каталога Deezer/iTunes/MusicBrainz,
  каскадный резолвер со Smart Replace, lossless-релеи, YouTube video-to-audio + SponsorBlock,
  SoundCloud, Bandcamp, OpenSubsonic (отдельный режим).
- DSP-контракт libmpv/ffmpeg: ReplayGain/LUFS, 10-полосный EQ, AutoEQ, DRC, Vocal Remover,
  Skip Silence, mono/balance, micro-fade, crossfade, USB DAC/bit-perfect свойства.
- Загрузчик: `lofty`-теги и обложки, `.lrc`, pre-cache, Storage Manager (scan/quota/LRU),
  аудит медиатеки, WAV waveform и ringtone cut, FLAC→Opus через внешний `ffmpeg`.
- «Моя волна»: Taste Engine с временными корзинами, баны, Release Radar, Wrapped,
  Smart Playlists, Camelot/harmonic automix, инкогнито.
- Анализ аудио: BPM (onset-autocorrelation), тональность (chroma + Krumhansl → Camelot),
  энергия; FFT-спектр (`dsp::fft_magnitudes`/`spectrum_bands`).
- Тексты: LRCLIB → NetEase → YTM, LRC-парсер, перевод, поиск по строкам.
- Радио: Radio Browser + DNS SRV/зеркала, fallback-каталог, парсеры плейлистов, ICY-демодулятор,
  запись эфира без перекодирования, reconnect-бэкофф, Sleep Timer fade, AcoustID/Chromaprint
  адаптер (`fpcalc` + AcoustID API, явная ошибка без инструмента/ключа).
- Аккорды AmDm, импорт плейлистов/deep-link, E2EE-снимки (Argon2id + XChaCha20-Poly1305),
  backup (Argon2id + AES-256-GCM), WebDAV/GitHub, LAN-сервер с UDP discovery, Handoff/Jam,
  clock sync, апдейтер (`latest.json`/GitHub Release, SHA-256, Windows atomic replace).
- QR-код: генерация (`qrcode`) и локальное декодирование изображения (`rqrr`), без GMS/MLKit.
- Редактор тегов существующих файлов (`lofty`) и редактор глав (`track_chapters`).

### Flutter-клиент (`app/`)

- Вкладки «Волна», «Поиск», «Медиатека», «Радио»; маршруты `/player`, `/vpn`, `/diagnostics`,
  `/wave`, `/dsp`, `/downloads`, `/clips`, `/qr`, `/hud`, `/tools`, `/radio-tools`, `/sync`,
  `/settings`.
- Плеер `media_kit`: очередь, CUE, resume >20 мин, SponsorBlock, A-B loop, crossfade,
  Sleep Timer с fade-out и Shake-to-extend, AVRCP/MediaSession через `audio_service`,
  Windows SMTC, аудио-ducking и smart pause через `audio_session`.
- Android Auto: Browse Tree из 4 корневых узлов (`Моя волна`, `Медиатека`, `Радио`,
  Smart-плейлисты) с пагинацией ≤50, `onPlayFromSearch`, кастомные кнопки (лайк/дизлайк,
  wave, −15с/+30с, Smart Replace), локальный `ArtworkProvider` для обложек.
- Android: виджет «Now Playing», статические и динамические App Shortcuts, Pocket Lock
  (датчик приближения), кнопки громкости как медиа-клавиши при выключенном экране, Car Mode,
  системные будильники через `AlarmManager` + уведомление, PiP, deep-link `omnimusic://`.
- Windows: Mini-HUD (always-on-top окно через нативный MethodChannel), `Ctrl+K` палитра команд,
  `Ctrl+H` HUD, `Ctrl+L` текст, CLI-аргументы `--play/--next/--search/--hud`.
- DSP: полный редактор, AutoEQ с кэшем профилей (`auto_eq_cache`), сохранение пресетов
  (`eq_presets`), применение к `media_kit`.
- Синхронизация и LAN: аккаунт `sync_server`, push/pull, WebDAV, GitHub, backup, LAN-хост,
  discovery, Handoff, Jam, QR-пейринг; секреты только в secure storage.
- Радио: Radio Browser, запись, ICY-лог в `now_playing_log`, «В медиатеку»/«Скачать версию»
  по ICY-треку, распознавание записи через `fpcalc` + AcoustID, Sleep Timer, будильники.
- Инструменты: тексты + синхронное отображение в плеере (караоке-подсветка, перевод), аккорды,
  импорт с созданием плейлиста/треков в БД, главы, редактор тегов/обложек, QR.
- Клипы и PiP: сохранение клипов (`clips`), предпросмотр через `media_kit_video`, PiP-кнопка.
- FFT-визуализатор в плеере и HUD (реальные данные из Rust, режимы off/economy/full).
- Режимы Eco/Travel (снижение фоновой активности, лимит локальной медиатеки для волны, отказ
  от online-расширения при пустой библиотеке), настройки звука и системных интеграций в Settings.

### Нативный Android-клиент (`app_android_native/`)

- Kotlin/Compose/Media3/UniFFI-клиент: локальный скан, поиск YTM/каталог/OpenSubsonic, волна,
  Radio Browser, загрузки и хранилище, DSP (Android Equalizer через AudioSessionId), радио-запись
  и будильники, плейлисты/импорт/аккорды/синхронные тексты, синхронизация/E2EE/backup, LAN
  discovery, обновление приложения, история и now-playing лог, SQLite из общих миграций v1–v3
  с бэкапом, WAL и FTS5-fallback, `SecureSecretStore` на Android Keystore.
- Media3 `MediaLibraryService`: 4-корневой Browse Tree с пагинацией, `onGetSearchResult`,
  кастомные команды, `CoverArtProvider`, Android Auto-декларация.

### Синхронизация (`sync_server/`)

- Zero-knowledge сервер (axum + SQLite): register/login/logout, зашифрованный snapshot,
  rate limiting per-IP/per-username с `429`/`Retry-After` (per-username считает только неуспешные
  попытки — без lockout DoS), security-заголовки, лимиты тела и таймауты, `GET /health`.
  Инструкция деплоя — `docs/SYNC_SERVER_DEPLOY.md`.

### Сборка и качество

- `cargo xtask check-all`, `gms-audit`, `db-migration-test`, `health-smoke`, `build-release`,
  `apk-size-check`; CI `ci.yml` (check-all + native-android job), `release.yml`
  (verify → Android/Windows → GitHub Release).
- Миграции `0001_initial.sql`, `0002_sprints_2_7.sql`, `0003_sprint_extensions.sql` (append-only).

## Известные ограничения

- **Системные будильники Android:** `AlarmManager` показывает уведомление в назначенное время и
  запускает источник по тапу (deep link `omnimusic://alarm?id=...`) или при открытом приложении
  (fallback-проверка каждые 20 с); автозапуск звука из полностью убитого процесса без тапа не
  реализован.
- **Аппаратная приёмка:** реальное Android-устройство (API 26/36), Android Auto Desktop Head
  Unit и AVRCP 1.6 требуют физического устройства/DHU и в среде сборки не выполнялись.
- **Нативный Android-клиент (осознанные границы):** LAN — только discovery; будильники/Sleep Timer
  работают в foreground-процессе (без AlarmManager); OpenSubsonic-поиск без воспроизведения
  найденных треков; DSP применяет EQ и preamp через системный `Equalizer`/`LoudnessEnhancer`;
  нет UI для Chromaprint/QR-скана; storage scan смотрит `filesDir/storage`, а загрузки/записи
  лежат в app-specific external files.
- **Живые источники:** `health-smoke` в live-режиме проверен 2026-12-29 (повторно перед
  релизом): Deezer, iTunes, LRCLIB, Radio Browser SRV/API и YouTube Music InnerTube — OK
  (в первой половине дня YTM напрямую был недоступен из-за региональной блокировки и
  проверялся через встроенный VPN).
- **YTM cipher-only / n-param:** при ответе только с `signatureCipher` возвращается явная ошибка;
  поддельный поток не генерируется, каскад использует другие источники/Smart Replace.
- **PromoDJ:** намеренно отключён (закрытый AJAX/cookie-поиск и необходимость разрешения автора).
- **Внешние инструменты:** FLAC→Opus и анализ не-WAV файлов требуют `ffmpeg` в PATH; распознавание
  радио требует `fpcalc` (Chromaprint) и AcoustID application key (хранится только в secure
  storage). Без них возвращается понятная ошибка.
- **OpenSubsonic** доступен отдельным режимом поиска/воспроизведения, а не автоматическим
  уровнем общего каскада (требуются пользовательские креды).
- **slskd/Telegram** не реализованы как источники (в конфиге только флаги доступности).
- **LAN:** передача состояния воспроизведения идёт по локальному TCP-протоколу с UDP-discovery;
  TLS/mTLS для LAN-соединения не настроен (в состоянии нет секретов; секреты — только в secure
  storage). Discovery использует UDP-broadcast responder (mDNS-бэкенд не подключён).
- **GitHub Actions:** после публикации репозитория раннеры заработали; CI (`check-all` и
  `native-android`) зелёный, релизный workflow запускается по тегу `v0.1.0` (исправлен
  `Setup Android SDK` — используется предустановленный SDK раннера вместо падавшего
  `android-actions/setup-android@v3`).
- **Подпись:** релизный APK 0.1.0 подписан ключом CN=OmniMusic (SHA-256 сертификата
  `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5`); keystore хранится вне
  репозитория (`~/.config/omnimusic/release.keystore`), `key.properties` gitignored, секреты
  `ANDROID_KEYSTORE_*` добавлены в GitHub Secrets. Без `key.properties` локальная сборка
  подписывается debug-ключом.
- **Репозиторий:** публичный (`https://github.com/thodstein/OmniMusic`); тег `v0.1.0` и
  GitHub Release с APK/ZIP/`latest.json`/`SHA256SUMS` опубликованы, URL из `latest.json`
  доступны анонимно.
- **Подпись git:** коммиты и тег `v0.1.0` подписаны локальным SSH-ключом
  `~/.ssh/omnimusic_signing_ed25519` (ED25519, SHA256
  `MsODqufhrGRYOxi/wlLUhnRgsY8wHXOdnf4spei6b5M`); ключ не добавлен в GitHub-аккаунт
  (у токена нет scope `admin:ssh_signing_key`), поэтому GitHub показывает подпись как
  непроверенную — проверить локально: `git tag -v v0.1.0`.
