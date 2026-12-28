# **ИНСТРУКЦИЯ ДЛЯ ИИ-АГЕНТА РАЗРАБОТКИ (AGENT\_GUIDE)**

## **Системный манифест архитектора и исполнителя проекта**

Настоящий документ регламентирует полный цикл проектирования, портирования донорских решений, сборки и тестирования персонального кроссплатформенного музыкального центра. Документ является обязательным руководством к действию для автономных ИИ-агентов кодинга (Claude Code, DeepSeek Coder, OpenCode Interpreter).

# **1\. Роль агента и главные правила разработки**

## **Профиль роли**

Вы выступаете в роли ведущего системного инженера мобильных и десктопных решений, а также Rust-архитектора. Ваша задача — спроектировать и поэтапно реализовать персональный музыкальный комбайн для Android и Windows на базе технологического стека **Flutter (Dart) \+ Rust (`flutter_rust_bridge`) \+ `media_kit` (libmpv) \+ Drift (SQLite)**. Клонированные репозитории-доноры служат исключительно справочниками архитектурных паттернов, готовых протоколов и парсеров.

## **Фундаментальные ограничения проекта**

* **Полный запрет на Python:** Категорически запрещено подключать Python как в рантайме, так и в CI/CD или скриптах сборки. Допустимы только Dart/Flutter, Rust и минимальный платформенный glue-код на Kotlin (Android) и C++ (Windows).  
* **Независимость от Google Play Services (GMS-free):** Приложение обязано полноценно компилироваться и функционировать на окружениях без GMS (включая чистые AOSP-сборки и устройства Huawei HarmonyOS/EMUI). Фоновые процессы, уведомления и сессии мультимедиа реализуются нативными механизмами AndroidX Media3 / `audio_service`.  
* **Абстракция от провайдеров (Никаких жестких ссылок):** В базе данных Drift категорически запрещено сохранять прямые URL аудиопотоков YouTube, Qobuz или SoundCloud. Любой трек хранится строго в виде `CanonicalTrack`. Разрешение фактического аудиопотока в URL происходит динамически в рантайме перед началом воспроизведения.  
* **Строгая модульность через Rust Traits:** Все адаптеры источников стриминга, поставщики текстов (LRC) и радио-провайдеры оформляются как независимые реализации интерфейсов (trait). Dart-слой никогда не взаимодействует с внешними API напрямую — только через безопасные типизированные интерфейсы `flutter_rust_bridge`.  
* **Полная автономность (Self-Hosted в личном репозитории thodstein):** Никаких зависимостей от внешних бэкендов сторонних разработчиков, сторонних каталогов плагинов или централизованных апдейтеров. Все плагины источников (РФ и ЕС), база резервных радиостанций, ядро встроенного VPN и система автообновления (через GitHub Releases личного репозитория `thodstein`) располагаются непосредственно внутри монорепозитория.  
* **Изучение и перенос опыта из BodyBuildHealth:** Перед написанием первого файла агент обязан проанализировать существующий репозиторий пользователя `thodstein/BodyBuildHealth` (локально или с GitHub), извлечь оттуда лучшие агентские навыки (skills), конфиги, инструменты разработки, паттерны offline-first/биометрии/сборки и адаптировать их под текущий проект.  
* **Подбор дополнительных навыков, плагинов и инструментов:** На основе анализа всех 4 документов ТЗ агент обязан составить и согласовать (или подключить) список дополнительных агентских навыков, MCP-инструментов, Flutter/Rust крейтов и инструментов сборки/тестирования (включая `flutter_rust_bridge`, `drift_dev`, `cargo-ndk`, FFI к `sing-box`, `media_kit`, `lofty`, GitHub Actions для автосборки релизов).  
* **Ноль платных подписок на сторонние сервисы:** Приложение НЕ должно требовать платных подписок (Яндекс Плюс, Spotify Premium, Apple Music, Qobuz/Tidal аккаунтов и т.д.) или платных API-ключей. Полная база РФ \+ ЕС треков обеспечивается исключительно через открытые/бесплатные источники (YouTube Music InnerTube, открытые Lossless-релеи Monochrome/QBDLX, SoundCloud, открытые РФ-каталоги, LRCLIB, ListenBrainz, Radio Browser) с дедупликацией в `CanonicalTrack`.  
* **In-App SOCKS5 VPN (без системного TUN/VpnService):** `sing-box` запускается строго как локальный прокси (`127.0.0.1:port`), через который маршрутизируются только `reqwest` и `media_kit` приложения — без прав администратора на Windows и без конфликта с системным VPN на Android.  
* **Защищённое хранилище секретов:** Конфигурации личного VPN-сервера пользователя хранятся строго в `flutter_secure_storage` (Android Keystore / Windows Credential Manager), а не в открытой SQLite БД.  
* **Единый источник истины для SQLite (WAL mode \+ shared/db\_migrations/):** Чтобы Flutter (Drift) и резервный нативный Android-клиент (app\_android\_native/ — Kotlin/Room) не конфликтовали за общую базу данных, схема БД описывается в виде чистых SQL-миграций в единой директории `shared/db_migrations/` (режим SQLite WAL \+ полнотекстовый поиск FTS5) с обязательной верификацией совместимости через `cargo xtask db-migration-test`.  
* **Стратегия сборки sing-box (без компиляции Go внутри Cargo):** Сетевое ядро `sing-box` подключается исключительно как версионированный прекомпилированный нативный бинарник/библиотека (`libbox` / sidecar под `android-arm64` и `windows-x64`) с обязательной верификацией контрольных сумм SHA-256. Агенту категорически запрещено настраивать компиляцию Go-кода внутри сборщика `cargo build`.  
* **Политика Zero-Mock (Запрет заглушек):** Категорически запрещено закрывать спринт фиктивными моками, захардкоженными списками треков или `TODO`\-заглушками вместо реальных сетевых, парсинговых и аудио компонентов. Если фича относится к более позднему приоритету (P1/P2), она должна оставаться за изолированным feature-флагом до профильного спринта. Весь функционал текущего спринта обязан полностью работать end-to-end и проходить проверку `cargo xtask check-all`.

# **2\. Подготовка рабочего пространства (Шаг 0\)**

Перед генерацией основного кода агент обязан сформировать чистую структуру рабочего каталога и клонировать репозитории-доноры в изолированную директорию.

## **Структура инициализации**

* `.gitignore` — содержит обязательные директории `/donors/` и `/reference/` для предотвращения раздувания Git-индекса.  
* `donors/` — внешние репозитории-доноры (только для чтения и переноса логики).  
* `reference/` — референсные проекты пользователя (включая `BodyBuildHealth`) для извлечения навыков и архитектурных наработок.  
* `app/` — корневая папка клиентского Flutter-приложения.  
* `rust_core/` — корневая папка Cargo Workspace с системными модулями.

## **Команды подготовки репозитория**

```sh
mkdir -p donors reference
# Музыкальные доноры
git clone --depth 1 https://github.com/HemantKArya/BloomeeTunes.git donors/BloomeeTunes
git clone --depth 1 https://github.com/MuwMx/YumaPlayer.git donors/YumaPlayer
git clone --depth 1 https://github.com/brahmkshatriya/echo.git donors/Echo
git clone --depth 1 https://github.com/MetrolistGroup/Metrolist.git donors/Metrolist
# Радио-доноры
git clone --depth 1 https://github.com/ubuntu-flutter-community/musicpod.git donors/MusicPod
git clone --depth 1 https://github.com/segler-alex/RadioDroid.git donors/RadioDroid
git clone --depth 1 https://github.com/y20k/transistor.git donors/Transistor
# Сеть и VPN-доноры
git clone --depth 1 https://github.com/hiddify/hiddify-app.git donors/hiddify-app
git clone --depth 1 https://github.com/SagerNet/sing-box.git donors/sing-box
# Референс пользователя для переноса навыков и конфигов
git clone --depth 1 https://github.com/thodstein/BodyBuildHealth.git reference/BodyBuildHealth
```

# **3\. Целевая архитектура монорепозитория**

Проект строится по принципу монорепозитория с жестким разграничением ответственности между UI/аудио-пайплайном и сетевым/парсинговым ядром.

## **Структура каталогов монорепозитория**

* `app/` — Клиентское Flutter-приложение (Android и Windows)  
  * `lib/core/` — Точки входа, темы Material 3, конфигурация `go_router`, локальная реляционная БД `drift`, настройки прокси-соединений, `crash_guard` (перехват ошибок Flutter \+ Rust panic hook с сохранением локального crash-лога для экрана диагностики) и `offline_action_queue` (очередь отложенных действий при отсутствии сети).  
  * `lib/audio/` — Высокоуровневый плеер: интеграция `media_kit`, сервисы `audio_service`, программная поддержка ReplayGain, 10-полосный эквалайзер, AutoEQ (офлайн-база пресетов 5000+ наушников), Ночной режим DRC (динамический компрессор), DSP-фильтр Skip Silence (авто-подрезка пауз и тишины в `libmpv` / Media3), Micro Fade-in / Fade-out (150–300 мс при паузе/переключении), Stereo Balance L/R \+ Mono Downmix в DSP-панели, Audio Ducking & Smart Pause (пауза при звонках/мессенджерах, мягкое приглушение при подсказках навигатора и коммуникаторах Windows WASAPI, кнопка быстрого приглушения), глобальный таймер автовыключения (Sleep Timer: по времени, «до конца трека/альбома», плавный fade-out, Shake-to-extend на Android), Crossfade/Automix, DSP-переключатель Vocal Remover (Караоке-минус на базе аудиофильтров `libmpv` / Media3), нативный мост для захвата `AudioSessionId` (Android), интеграция с Windows SMTC, Smart Pre-cache (предзагрузка 3–5 треков вперёд с LRU-кэшем 5/10/20 ГБ) и запоминание позиции воспроизведения для длинных треков (\>20 мин) с кнопками `-15с / +30с`.  
  * `lib/features/home_wave/` — Домашний экран, контроллер генератора «Моя волна», селекторы настроения, фильтрация новизны, Smart Autoplay (бесконечное продолжение после любого альбома/плейлиста), Global Ban List (управляемый чёрный список артистов/треков/тегов) и календарь истории «В этот день год назад».  
  * `lib/features/search/` — Унифицированная поисковая строка со сквозной выдачей по сетевым провайдерам и локальным дискам, а также поддержка Lyrics Search (поиск трека по строчке из текста песни через LRCLIB / YouTube).  
  * `lib/features/library/` — Управление плейлистами, избранным, офлайн-кэшем, мониторинг локальных папок, импорт/экспорт фонотеки, Clean Discography Grouping (группировка дискографии артиста со склейкой Deluxe/Remastered/Clean/Explicit в одну карточку с переключателем издания).  
  * `lib/features/player/` — Мини-панель плеера, полноэкранный плеер, очередь воспроизведения с быстрыми свайпами Play Next / Play Later и сохранением текущей очереди в плейлист, режим Pocket Lock (блокировка экрана плеера/клипа от случайных нажатий с разблокировкой долгим удержанием), синхронизированный LRC-экран, интеграция распознавания музыки, Track Chapters & Bookmarks (именованные таймкоды на полосе прогресса) и Share Card Generator (офлайн-экспорт карточки трека с обложкой и 2–4 строками текста в PNG для Telegram).  
  * `lib/features/sync/` — Экран входа/регистрации личного профиля (**Логин \+ Пароль**), выбор режима облачной E2EE-синхронизации (свой `sync_server` / приватный GitHub / WebDAV / только LAN), список подключённых устройств, кнопка принудительной синхронизации и пользовательский интерфейс P2P-синхронизации внутри локальной сети (Android ↔ Windows).  
  * `lib/features/vpn/` — Кнопка VPN в шапке (Quick Toggle), экран управления конфигурацией/URL-списком узлов личного VPN-сервера, кнопка «Обновить узлы и выбрать лучший», настройки Split-Routing (РФ напрямую / ЕС через VPN).  
  * `lib/features/downloads/` — Менеджер скачивания треков, альбомов и плейлистов, индикация прогресса, фоновая очередь, экспорт файлов в хранилище устройства.  
  * `lib/features/radio/` — Полноценный модуль онлайн-радио (каталог станций РФ \+ ЕС, отображение ICY-метаданных, запись живого эфира, быстрая кнопка «Скачать трек из эфира»).  
  * `lib/features/updater/` — Проверка обновлений из личного GitHub Releases репозитория, кнопка «Обновить приложение», отображение чейнджлога, автоустановка APK на Android и самообновление на Windows.  
  * `lib/features/import_export/` — Мастер миграции плейлистов из российских и зарубежных сервисов (Яндекс Музыка, VK, Звук, Spotify, YouTube Music, Apple Music, файлы M3U/CSV/JSON).  
  * `lib/features/diagnostics/` — Экран «Здоровье источников» (пинг/статус VPN, YTM, Lossless-релеев, РФ-источников, LRCLIB, Radio Browser \+ экспорт лога).  
  * `lib/features/car_mode/` — Режим для авто (крупные кнопки управления, автозапуск при подключении Bluetooth, поддержка протокола AVRCP 1.6).  
  * `lib/features/lan_remote/` — LAN Connect и Handoff (управление воспроизведением на Windows ПК со смартфона Android по Wi-Fi и бесшовная передача текущего трека/очереди между устройствами).  
  * `lib/features/smart_playlists/` — Конструктор умных автоплейлистов по SQL-правилам (темп/энергия, FLAC, новинки, находки с радио).  
  * `lib/features/stats_wrapped/` — Локальная статистика прослушиваний и экран «Итоги месяца/года» из локальной БД Drift SQLite.  
  * `lib/features/release_radar/` — Локальный трекер новых релизов любимых артистов (мониторинг дискографий без облачных аккаунтов).  
  * `android/` — Нативные платформенные компоненты: опциональный перехват длинного нажатия кнопок громкости (Volume \+ / Volume \-) при выключенном экране Android для переключения треков (Next / Prev), виджет рабочего стола Android (управление плеером, кнопка «Моя волна», тумблер VPN), полная конфигурация Android Auto (дескриптор `res/xml/automotive_app_desc.xml`, интеграция `MediaBrowserServiceCompat` в `audio_service`, локальный `ContentProvider` для обложек, голосовой поиск `onPlayFromSearch` и иерархическое дерево категорий: «Моя волна», «Медиатека», «Радио», «Умные плейлисты»).  
  * `lib/features/video_clips/` — Переключатель «Песня / Клип» на экране плеера (воспроизведение видео через `media_kit`, фоновый режим Picture-in-Picture (PiP), выбор разрешения).  
  * `lib/features/chords_tabs/` — Вкладка «Аккорды / Гитарные табы» (транспонирование тональности, интерактивные схемы аппликатур, плавный автоскролл, связка с A-B повтором и замедлением темпа для репетиций).  
  * `lib/features/cover_tag_editor/` — Полноэкранный просмотр HQ-обложек, анимации Live Canvas и встроенный редактор метаданных/обложек на базе `lofty`.  
  * `lib/features/alarm/` — Умный будильник (пробуждение под музыку или онлайн-радио, плавное нарастание громкости fade-in, автоматический офлайн-откат на локальный трек при отсутствии сети).  
  * `lib/features/ringtone_cutter/` — Нарезка фрагментов треков с интерактивным отображением формы волны (waveform), плавным fade-in/fade-out и прямой установкой на звонок/уведомление Android.  
  * `lib/features/library_audit/` — Аудит и гигиена локальной медиатеки (поиск дубликатов, битых аудиофайлов, пакетное автозаполнение недостающих тегов и вшивание HQ-обложек через `lofty`).  
  * `lib/features/visualizer/` — Опциональный настраиваемый FFT-визуализатор аудиоспектра в плеере с минимальной нагрузкой на GPU/CPU.  
  * `lib/features/now_playing_history/` — Локальный журнал распознанных треков «Что играло рядом» (микрофон \+ радио).  
  * `lib/features/qr_transfer/` — Перенос настроек, пресетов EQ и конфига личного VPN по зашифрованному QR-коду.  
  * `lib/features/windows_hud/` — Плавающий компактный Mini-HUD поверх окон на Windows (с режимом click-through).  
  * `lib/features/storage_manager/` — Менеджер хранилища: квоты кэша, перенос фонотеки на SD-карту / внешний диск, интеллектуальное сжатие старого FLAC-кэша в Opus 256 кбит/с при дефиците памяти.  
  * `lib/features/travel_eco_mode/` — Режим поездки (Travel / Eco Mode): принудительный переход на офлайн-кэш, пониженный битрейт при мобильной сети, отключение фоновых анимаций и экономия заряда батареи.  
  * `lib/features/incognito/` — Приватная сессия (Инкогнито): временный режим прослушивания без сохранения истории, без влияния на профиль «Моей волны» и без записи в годовую статистику Wrapped.  
  * `lib/features/shortcuts_automation/` — Инструменты быстрого доступа и автоматизации: командная палитра `Ctrl+K` на Windows, App Shortcuts рабочего стола Android (быстрый пуск «Моей волны», поиска и избранного), поддержка Android USB DAC Direct / bit-perfect аудио, а также Intents / CLI-триггеры автоматизации.  
* `sync_server/` — Опциональный ультралёгкий self-hosted сервер синхронизации профилей на чистом Rust (`axum` \+ SQLite \+ Docker-файл, \~15 МБ ОЗУ, без Python), который пользователь может развернуть на своём VPS рядом с личным VPN для мгновенного входа по `Логин + Пароль` на любом количестве устройств (хранит только зашифрованные E2EE-блобы и дельты).  
* `app_android_native/` — Резервный нативный Android-клиент (Вариант А: Kotlin \+ Jetpack Compose \+ Media3 ExoPlayer с поддержкой Android Auto через `MediaLibraryService`, локальный `ContentProvider` для обложек и опциональный перехват кнопок громкости Volume \+ / Volume \- при выключенном экране для переключения треков), подключаемый к общему `rust_core` через `UniFFI` (запасной ход с переиспользованием 100% бизнес-логики Rust).  
* `rust_core/` — Ядро на Rust (компилируется в статическую/динамическую библиотеку через `flutter_rust_bridge`)  
  * `crates/core_models/` — Базовые структуры данных: `CanonicalTrack`, `AudioStreamResult`, `TasteProfile`, метаданные источников.  
  * `crates/plugin_traits/` — Трейты: `MusicSource`, `LyricsProvider`, `TrackerProvider`, `RadioProvider`, `VpnProvider`.  
  * `crates/meta_aggregator/` — Объединённый поиск метаданных и полных дискографий без подписок (Deezer Public API, iTunes Search API, MusicBrainz, YTM).  
  * `crates/resolver/` — Логика каскадного поиска потоков, алгоритмы Smart Replace, антицензурный модуль и нормализатор названий.  
  * `crates/sources/` — Адаптеры интеграций: `rf_sources` (`promodj_rf_parsers`, открытые РФ веб\-парсеры через `endpoints_override.json`, локальный диск `local_fs` с поддержкой .cue), `eu_sources` (Lossless-релеи Qobuz/Tidal, YouTube Music InnerTube, SoundCloud, `bandcamp`), запасной резолвер `yt_video_fallback` (обычный YouTube audio-only \+ SponsorBlock), управляемые через `config/endpoints_override.json`, и расширяемые мосты `optional_bridges` (OpenSubsonic/Navidrome, `slskd`, личный Telegram-канал).  
  * `crates/downloader/` — Многопоточный асинхронный загрузчик треков и альбомов, запись тегов через `lofty` (ID3/Vorbis Comments, вшитые обложки и сохранение сопутствующих файлов `.lrc`).  
  * `crates/lyrics/` — Каскадный поиск текстов (LRCLIB → NetEase Cloud Music → YTM), разбор таймингов синхронизации и кэширование переводов текстов.  
  * `crates/radio_engine/` — Интеграция Radio Browser API с отказоустойчивым DNS SRV перебором, парсер форматов M3U/PLS, обработка ICY-метаданных в потоке, запись эфира на локальный накопитель.  
  * `crates/vpn_engine/` — Встроенный туннель / прокси на базе `sing-box`, парсер конфигураций и URL-списков узлов (VLESS, Reality, VMess, Trojan, WireGuard, Hysteria2), фоновый замер задержек узлов и Split-Routing (РФ `DIRECT` / ЕС `VPN`).  
  * `crates/wave_engine/` — Автономный Taste Engine: профилирование предпочтений, взвешивание истории, алгоритмы подмешивания рекомендаций, локальный анализ BPM и тональности (Camelot Wheel) для гармонического Automix.  
  * `crates/sync_engine/` — Криптографический модуль Zero-Knowledge E2EE (`Argon2id` для деривации ключа из логина/пароля \+ `XChaCha20-Poly1305` / `AES-256-GCM` для шифрования дельт БД и конфигов), клиенты для `sync_server` (REST/WebSocket) и бессерверного GitHub/WebDAV-хранилища, встроенный асинхронный HTTP/WebSocket клиент и сервер для прямого обмена треками и БД по LAN, протокол LAN Connect / Remote Control & Handoff (управление плеером ПК со смартфона и передача сессии), а также протокол LAN Jam для синхронного группового прослушивания аудиопотока на нескольких устройствах в домашней сети с миллисекундной синхронизацией таймкода.  
  * `crates/network/` — Обертка над `reqwest`: поддержка SOCKS5/HTTP прокси, ротация User-Agent, пул соединений и фолбэк-релеи.  
  * `crates/updater/` — Клиент GitHub Releases API (с возможностью маршрутизации через `vpn_engine`), проверка контрольных сумм SHA-256 и верификация целостности обновлений.  
  * `crates/chords_provider/` — Парсер и локальный кэш аккордов и гитарных табулатур (каталоги РФ \+ ЕС, поддержка ChordPro, алгоритмы транспонирования тональностей).  
  * `crates/uniffi_bridge/` — FFI-обвязка для подключения общего ядра `rust_core` к резервному нативному Android-клиенту (Вариант А: Kotlin \+ Jetpack Compose).  
* `config/endpoints_override.json` — Конфигурационный файл в корне репозитория для горячего обновления адресов релеев и параметров парсеров без необходимости пересборки APK/EXE.  
* `.github/workflows/release.yml` — Автоматическая CI/CD сборка Android APK (arm64-v8a) и Windows EXE при пуше тега с обязательным предварительным прогоном тестов (`cargo test` и `flutter test`), формированием `latest.json` и хэшей SHA-256 (строго без использования Python).  
* `.agents/skills/` — Локальные специализированные навыки агента (создаются на Спринте 0 дополнительно к перенесённым из `BodyBuildHealth` — итого 8 навыков):  
  * **`rust-ffi-bridge-architect`**: регламент синхронного изменения контрактов `core_models` сразу для двух мостов: `flutter_rust_bridge` (Dart) и `UniFFI` (Kotlin), проверка zero-copy типов и обязательная регенерация биндингов.  
  * **`donor-porting-extractor`**: протокол портирования логики из `donors/` (Kotlin/Dart → Rust): изоляция протоколов (InnerTube, Monochrome, RadioDroid DNS SRV, SponsorBlock) от Android-зависимостей и создание fixture-тестов на реальных JSON-ответах.  
  * **`audio-dsp-pipeline-specialist`**: правила настройки `media_kit` (`libmpv`) и AndroidX Media3: WASAPI Exclusive, Android USB DAC Direct / `AudioSessionId`, порядок DSP-цепочки (ReplayGain → AutoEQ → DRC → Vocal Remover → Skip Silence) без клиппинга.  
  * **`android-auto-media-compliance`**: чек-лист Android Auto (`automotive_app_desc.xml`, пагинация Browse Tree, локальный `ContentProvider` для обложек, `onPlayFromSearch`, GMS-free совместимость на Huawei/AOSP).  
  * **`vpn-split-routing-guard`**: правила работы `sing-box` строго в режиме In-App SOCKS5 (`127.0.0.1:port`), контроль отсутствия утечек РФ-трафика в VPN и ЕС-трафика в DIRECT, проверка хранения секретов исключительно в `flutter_secure_storage`.  
  * **`self-hosted-release-ops`**: регламент сборки релизов без Python, ведение `config/endpoints_override.json`, генерация `latest.json` с SHA-256 и предрелизные проверки.  
  * **`drift-sqlite-migration-guardian`**: протокол безопасных миграций SQLite/Drift: обязательный авто-бэкап БД перед миграцией, запрет destructive-миграций, гарантия 100% совместимости схемы между Flutter `app/` и нативным `app_android_native/`.  
  * **`ui-performance-sliver-guard`**: контроль 60/120 fps на списках 10 000+ треков, лимит кэша обложек в RAM (фоновое потребление на Android \<= 120 МБ) и отсутствие фризов при смене динамической темы Material You.  
* `tools/xtask/` — Единый сборочно-проверочный CLI-инструмент на чистом Rust (паттерн `cargo xtask`, строго без Python):  
  * **`cargo xtask codegen`** — единая команда регенерации `flutter_rust_bridge`, `UniFFI` и `drift_dev`.  
  * **`cargo xtask check-all`** — комплексный гейт качества: `cargo clippy`, `cargo test`, `flutter analyze`, `flutter test`, плюс автоматическая проверка отсутствия `.py`\-файлов и захардкоженных секретов/URL.  
  * **`cargo xtask health-smoke`** — живой smoke-тест открытых источников (Deezer Public, iTunes, LRCLIB, Radio Browser SRV, YTM InnerTube) и валидация `config/endpoints_override.json` и `assets/radio_stations_fallback.json`.  
  * **`cargo xtask gms-audit`** — сканер `AndroidManifest.xml` и `build.gradle` на случайное попадание зависимостей Google Play Services (кроме декларации Android Auto).  
  * **`cargo xtask build-release`** — сборка Android APK (`cargo-ndk` \+ Flutter) и Windows EXE с подсчётом SHA-256 и генерацией `latest.json`.  
  * **`cargo xtask db-migration-test`** — прогон миграций Drift на тестовых снапшотах старых версий БД.  
  * **`cargo xtask apk-size-check`** — контроль размера релизного APK/EXE и проверка, что в APK попадает только нужная ABI (`arm64-v8a`) без лишнего мусора.  
* **Рекомендуемые MCP-инструменты для среды агента:**`filesystem`, `git`/`github` (управление репозиторием `thodstein`, релизами и тегами), `context7` (актуальная документация Rust-крейтов и Flutter-плагинов: `flutter_rust_bridge v2`, `media_kit`, `drift`, `sing-box`), а также нативный раннер `adb` / PowerShell для снятия `logcat` и smoke-проверки с реального Android-устройства.

# **4\. Ключевые контракты данных**

Все типы данных сначала определяются в крейте `core_models` на языке Rust, после чего экспортируются в Dart-код с помощью кодогенератора `flutter_rust_bridge`.

## **Структура CanonicalTrack**

Каноническая модель единицы медиатеки, исключающая привязку к конкретному вендору:

```rust
pub struct CanonicalTrack {
    pub id: String, // UUID v4
    pub title: String,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub duration_ms: u64,
    pub isrc: Option<String>,
    pub is_explicit: bool,
    pub cover_url: Option<String>,
    pub local_path: Option<String>,
    pub source_hints: std::collections::HashMap<String, String>, // SourceId -> RemoteId
}
```

## **Структура AudioStreamResult**

Результат работы каскадного резолвера, передаваемый движку `media_kit`:

```rust
pub struct AudioStreamResult {
    pub url_or_path: String,
    pub codec: AudioCodec, // FLAC, Opus, AAC, MP3
    pub bitrate_kbps: u32,
    pub sample_rate_hz: u32,
    pub bit_depth: Option<u8>,
    pub replay_gain_db: Option<f32>,
    pub source_id: String,
    pub is_lossless: bool,
    pub sponsorblock_skip_ranges: Vec<(u64, u64)>, // Срезы рекламы и интро в миллисекундах
}
```

## **Структура WaveConfig**

Параметры генерации бесконечного стрима рекомендаций «Моя волна».

```rust
pub struct WaveConfig {
    pub mood: WaveMood, // Energetic, Calm, Focus, Any
    pub discovery_ratio: f32, // 0.0 (только знакомое) .. 1.0 (полный поиск новинок)
    pub vocal_mode: VocalMode, // Any, Instrumental, Russian, Foreign
    pub exclude_artists: Vec<String>,
}
```

# **5\. Правила портирования с Kotlin на Rust \+ Flutter**

| Компонент / Задача | Исходный подход (Доноры Kotlin) | Целевой подход (Rust \+ Flutter) |
| :---- | :---- | :---- |
| Сетевые запросы и InnerTube | `OkHttp` \+ Kotlin Coroutines | Изолированный `reqwest` в `rust_core` с пулом соединений |
| Парсинг Protobuf / JSON | `kotlinx.serialization` | `serde` \+ `prost` внутри Rust (нулевая нагрузка на UI-поток) |
| Аудио-пайплайн | Android `ExoPlayer` / `Media3` | `media_kit` (движок `libmpv`) с аппаратным ускорением на обеих ОС |
| Android AudioSession | Нативные вызовы `AudioManager` | Методчейн в `android/.../MainActivity.kt` для системных эквалайзеров |
| Интеграция Windows SMTC | Нативные C\# WinRT компоненты | Flutter-плагин `smtc_windows` \+ прямое управление свойствами плеера |

## **Стратегия переноса донорской кодовой базы**

* **YumaPlayer & Metrolist:** Извлечь из Kotlin-файлов заголовки InnerTube API, форматы запросов шифрования параметров плеера и переписать на Rust. Не копировать архитектуру сервисов Android — всю абстракцию вынести в Rust-модуль `crates/sources/ytm_innertube`.  
* **Echo:** Изучить реализацию обхода ограничений и каскадного перебора зеркал. Перенести логику парсинга метаданных в `crates/resolver`.  
* **BloomeeTunes:** Использовать как эталон для построения UI-экранов на Flutter, стилизации компонентов Material 3 и организации плейлистов.

# **6\. Пошаговый протокол работы агента**

| Спринт | Фокус задач | Критерий успешной приемки (Definition of Done) |
| :---- | :---- | :---- |
| **Спринт 0: Аудит \+ Инструменты \+ Инфраструктура** | Глубокий аудит `thodstein/BodyBuildHealth`, извлечение навыков/конфигов, подбор инструментов (MCP, Rust/Dart крейты), клонирование доноров, инициализация структуры монорепозитория, создание `shared/db_migrations/`, реализация 8 специализированных навыков в `.agents/skills/` и сборочного CLI `tools/xtask/` (codegen, check-all, health-smoke, gms-audit, build-release, db-migration-test, apk-size-check). | Сформирован отчет аудита, создана структура монорепозитория, репозитории клонированы, базовый Cargo Workspace и Flutter-проект инициализированы, развернуты навыки в `.agents/skills/`, заложена единая директория SQL-миграций, утилита `cargo xtask check-all` успешно выполняется без ошибок. |
| **Спринт 1 (P0): Скелет \+ Звук \+ In-App VPN** | Связка `flutter_rust_bridge`, интеграция аудиодвижка `media_kit`, интеграция предсобранного бинарника `sing-box` в `vpn_engine` (локальный SOCKS5 `127.0.0.1:port`, Split-Routing РФ DIRECT / ЕС VPN, кнопка в шапке), базовый клиент YTM InnerTube, сканирование локальных папок с поддержкой `.cue` и модуль `crash_guard`. | Успешная сборка Android APK и Windows EXE. Локальные треки (включая .cue) и сетевой аудиопоток воспроизводятся через media\_kit. VPN-прокси стабильно стартует, переключает маршрутизацию без прав администратора и падений. |
| **Спринт 2 (P0): 6-уровневый каталог \+ Качество \+ Загрузки** | Сквозной мета-агрегатор (`meta_aggregator`), 6-уровневый каскад аудиоисточников с алгоритмом Smart Replace, аудиофильтры высокого качества (FLAC, ReplayGain, 10-полосный эквалайзер, AutoEQ пресеты для 5000+ наушников, компрессор DRC, Skip Silence, поддержка Android USB DAC Direct), модуль Smart Pre-cache, асинхронный многопоточный менеджер загрузок (`downloader` с записью тегов через `lofty` и файлов `.lrc`), Storage Manager и экран «Здоровье источников». | Полноценный бесшовный поиск по РФ и зарубежным каталогам без платных подписок. Автозамена недоступных ссылок. Многопоточное скачивание с корректным заполнением метаданных и обложек на диск. Работают все DSP-эффекты и предзагрузка треков. |
| **Спринт 3 (P0): «Моя волна» \+ Тексты \+ Импорт фонотеки** | Автономный рекомендательный движок `wave_engine` (весовые коэффициенты Drift SQLite, селекторы настроения, BPM/Camelot Automix), приватная сессия (Инкогнито), трекер новых релизов Release Radar, офлайн-статистика прослушиваний Local Wrapped, конструктор Smart Playlists по SQL-правилам, каскадный резолвер синхронизированных текстов (LRCLIB → NetEase → YTM с переводом и поиском Lyrics Search), всеядный мастер миграции медиатек (Яндекс, VK, Звук, Spotify, Apple Music, M3U/JSON) и очередь отложенных действий `offline_action_queue`. | Генерация бесконечного потока «Моя волна» с гармоническим сведением. Субтитры синхронизированы с точностью до миллисекунд. Успешный импорт тестовых плейлистов из российских и зарубежных сервисов. Очередь действий корректно синхронизируется при возврате сети. |
| **Спринт 4 (P0): Полноценное Интернет-Радио** | Модуль радио строго по спецификации `04_ТЗ_Модуль_Радио_и_доноры`: полный каталог станций РФ и мира через Radio Browser с DNS SRV отказоустойчивостью, локальный кэш fallback-станций, непрерывный парсинг ICY-метаданных в потоке, запись прямого радиоэфира без перекодирования и кнопка «Скачать трек из эфира в медиатеку». | Бесперебойное воспроизведение радиостанций, моментальное отображение текущего трека/исполнителя из ICY-потока, чистая запись фрагментов эфира в аудиофайлы, успешное распознавание звучащего трека и добавление в очередь загрузки. |
| **Спринт 5 (P1): Android Auto, Car Mode, Windows UX и бытовые утилиты** | Полноценная интеграция с автомобилями: конфигурация Android Auto (дескриптор `automotive_app_desc.xml`, Browse Tree, голосовой поиск `onPlayFromSearch`, `ContentProvider` для обложек), экран Car Mode и поддержка AVRCP 1.6. Нативные виджеты Android, перехват аппаратных кнопок громкости при выключенном экране, режим защиты Pocket Lock, App Shortcuts на рабочем столе. Windows Mini-HUD поверх окон и командная палитра `Ctrl+K`. Механизм Audio Ducking & Smart Pause, глобальный таймер сна (Sleep Timer \+ Shake-to-extend), режим поездки (Travel / Eco Mode), триггеры автоматизации Intents / CLI и журнал истории «Что играло рядом». | Прохождение чек-листа Android Auto в эмуляторе/DHU без GMS-зависимостей. Корректная работа Car Mode по Bluetooth. Плавное управление мини-плеером на Windows поверх окон. Быстрое переключение громкости и жестов на Android. |
| **Спринт 6 (P1): Клипы, Аккорды/Табы, Мультимедиа и LAN-сеть** | Личный аккаунт (вход по Логину и Паролю на нескольких устройствах, Zero-Knowledge E2EE, `sync_server/` на Rust и бессерверный GitHub/WebDAV режим), переключатель режима «Песня / Клип» (воспроизведение видео через `media_kit`, Picture-in-Picture, интеграция SponsorBlock), вкладка «Аккорды / Гитарные табы» (транспонирование, интерактивные аппликатуры, автоскролл), полноэкранный просмотр HQ-обложек и редактор тегов/обложек на базе `lofty`, DSP-фильтр Vocal Remover (караоке-минус), модуль умного будильника с офлайн-откатом, встроенный редактор нарезки рингтонов с waveform-визуализацией, аудит и очистка дубликатов медиатеки, настраиваемый FFT-визуализатор, протокол LAN Connect & Handoff (управление воспроизведением ПК со смартфона), групповое синхронное прослушивание LAN Jam и передача конфигов по QR-коду. | Бесшовное переключение аудио/видео с PiP. Интерактивная транспозиция аккордов. Успешная передача управления воспроизведением и P2P-синхронизация сессий в домашней локальной сети. Чистая нарезка рингтонов и работа караоке-фильтра. |
| **Спринт 7 (P2): Резервный нативный Android-клиент \+ Релиз CI/CD** | Развертывание резервного нативного клиента `app_android_native/` (Вариант А: Kotlin \+ Jetpack Compose \+ AndroidX Media3 ExoPlayer \+ Android Auto через `MediaLibraryService`), подключение к единому ядру `rust_core` через мост `UniFFI` с единой схемой БД `shared/db_migrations/`. Настройка механизма автообновления из личного GitHub Releases (`thodstein`) с подписью релизных APK постоянным `.jks` ключом из GitHub Secrets, горячее переопределение эндпоинтов через `config/endpoints_override.json`, сквозной запуск `cargo xtask gms-audit` и полный прогон проверок `cargo xtask check-all`. | Резервный нативный клиент успешно компилируется и делит общую базу данных и Rust-ядро. Пайплайн GitHub Actions автоматически формирует релизы с контрольными суммами SHA-256 и latest.json. Полный зеленый прогон всех тестов и отсутствие несанкционированных GMS-зависимостей. |

# **7\. Стартовый промпт для запуска агента**

Для немедленного старта скопируйте следующий блок инструкций и передайте его ИИ-агенту разработки в терминале или среде кодинга:

```sh
Ты выступаешь в роли ведущего системного инженера, Flutter-разработчика и Rust-архитектора проекта.
Твоя задача — реализовать персональный кроссплатформенный музыкальный центр (Android + Windows) с открытым исходным кодом строго по спецификациям.

ОБЯЗАТЕЛЬНЫЕ ДЕЙСТВИЯ ПЕРЕД НАЧАЛОМ РАБОТЫ:
1. Внимательно прочитай и синтезируй требования из всех 4 проектных документов:
   - 01_ТЗ_Музыкальное_приложение_Android_Windows
   - 02_Карта_доноров_и_источники
   - 03_Инструкция_для_ИИ_агента_AGENT_GUIDE
   - 04_ТЗ_Модуль_Радио_и_доноры
2. Проанализируй существующий репозиторий пользователя thodstein/BodyBuildHealth (локально в reference/BodyBuildHealth или через GitHub API):
   - Извлеки лучшие агентские навыки (skills), проверенные конфиги, инструменты сборки, подходы к offline-first архитектуре и биометрии/безопасности.
   - Адаптируй извлеченный опыт под архитектуру текущего музыкального центра.

3. На основе анализа ТЗ составь, согласуй и подключи полный перечень дополнительных навыков агента, MCP-инструментов, Flutter-плагинов и Rust-крейтов:
   - Создай в .agents/skills/ 8 специализированных навыков: rust-ffi-bridge-architect, donor-porting-extractor, audio-dsp-pipeline-specialist, android-auto-media-compliance, vpn-split-routing-guard, self-hosted-release-ops, drift-sqlite-migration-guardian, ui-performance-sliver-guard.
   - Реализуй единую Rust-утилиту автоматизации tools/xtask/ (команды: codegen, check-all, health-smoke, gms-audit, build-release, db-migration-test, apk-size-check строго без Python) и запускай `cargo xtask check-all` как обязательный критерий закрытия каждого спринта.
   - Настрой MCP-инструменты: filesystem, git/github (управление репо thodstein), context7 (документация flutter_rust_bridge v2, media_kit, drift, sing-box) и нативный раннер adb/PowerShell для Android logcat/smoke-проверок.
   - flutter_rust_bridge, drift / drift_dev, cargo-ndk, sing-box FFI, media_kit, lofty, reqwest, smtc_windows, audio_service.
   - Настрой GitHub Actions CI/CD (.github/workflows/release.yml) для автосборки Android APK (arm64-v8a) и Windows EXE с latest.json и SHA-256 при публикации тегов.

ЖЕСТКИЕ ПРАВИЛА И ОГРАНИЧЕНИЯ:

- ПОЛИТИКА ZERO-MOCK И ПРИОРИТЕТЫ (P0 -> P1 -> P2): разработка и сдача задач ведется строго последовательно по спринтам (Спринт 0 -> Спринт 7) без фейковых моков, хардкода и TODO-заглушек в сдаваемом коде. Единая SQLite-схема в shared/db_migrations/ (режим WAL + FTS5) строго синхронизируется между Flutter и нативным клиентом. Ядро sing-box подключается как версионированный прекомпилированный бинарник/библиотека (без сборки Go внутри Cargo). Подпись Android APK выполняется постоянным .jks ключом из GitHub Secrets.
- ДВА КЛИЕНТА НА ОДНОМ RUST-ЯДРЕ (ВАРИАНТ Б + ВАРИАНТ А): основной кроссплатформенный клиент app/ (Flutter: Android + Windows) + резервный нативный Android-клиент app_android_native/ (Kotlin + Jetpack Compose + Media3), подключённые к единому rust_core (flutter_rust_bridge + UniFFI).
- ANDROID AUTO + CAR MODE: полноценная интеграция Android Auto (automotive_app_desc.xml, Browse Tree: Моя волна / Медиатека / Радио / Умные плейлисты, голосовой поиск onPlayFromSearch, кастомные кнопки плеера, локальный ContentProvider для обложек) + резервный Car Mode и AVRCP 1.6.



- РАСШИРЕННЫЕ ФИЧИ: личный аккаунт для входа на нескольких устройствах по Логину и Паролю (Zero-Knowledge E2EE Argon2id + XChaCha20-Poly1305, свой лёгкий sync_server/ на Rust + бессерверный GitHub/WebDAV режим), умный будильник (с офлайн-откатом), караоке-минус (Vocal Remover DSP), LAN Jam (совместное прослушивание по Wi-Fi), нарезка рингтонов, аудит/очистка локальной медиатеки, опциональный FFT-визуализатор, AutoEQ (5000+ наушников), Harmonic Automix (BPM/тональность), ночной режим DRC, глобальное автовыключение (Sleep Timer + «до конца трека»), умное приглушение громкости при разговоре/навигаторе (Audio Ducking & Smart Pause), плавающий Mini-HUD на Windows, перенос конфига VPN/настроек по QR-коду, журнал «Что играло рядом», пропуск тишины (Skip Silence), поиск по строчке из текста (Lyrics Search), быстрое управление очередью (Play Next / Play Later + сохранение очереди в плейлист), переключение треков кнопками громкости при выключенном экране Android, защита от случайных нажатий (Pocket Lock), USB DAC Direct (bit-perfect аудио на Android), приватная сессия (Incognito без записи в историю и Wrapped), Storage Manager (квоты + сжатие старого FLAC-кэша в Opus 256), режим поездки (Travel / Eco Mode), командная палитра Ctrl+K на Windows, App Shortcuts на Android, триггеры автоматизации (Intents / CLI), поддержка .cue-листов для разбиения цельных FLAC/APE-образов на треки, Offline Action Queue (очередь действий при отсутствии сети), Local Crash Guard с авто-бэкапом БД перед миграциями, Micro Fade-in/out при паузе, баланс каналов L/R + Mono Downmix, бесконечное продолжение очереди (Smart Autoplay), управляемый чёрный список (Global Ban List), музыкальный календарь «В этот день год назад», временные закладки в треках/сетах (Track Bookmarks), чистая дискография без дублей (Clean Discography Grouping) и офлайн-генератор карточек с цитатами (Share Card Generator).

- КЛИПЫ, АККОРДЫ, ОБЛОЖКИ И ТЕСТЫ: переключатель «Песня / Клип» (видео через media_kit + PiP + SponsorBlock), вкладка аккордов и гитарных табов (аппликатуры, транспонирование, автоскролл), HQ-обложки + редактор тегов (lofty), обязательное покрытие автотестами (cargo test + flutter test в CI/CD).
- ПОЛНЫЙ ЗАПРЕТ НА PYTHON: в рантайме, скриптах, плагинах и CI/CD допустимы ТОЛЬКО Dart/Flutter, Rust, Kotlin (Android glue) и C++ (Windows glue).
- ПОЛНАЯ АВТОНОМНОСТЬ (Self-Hosted в thodstein): никаких внешних серверов разработчиков или сторонних каталогов плагинов. Все модули (РФ+ЕС), радио, VPN-ядро и обновления живут внутри репозитория.
- НОЛЬ ПЛАТНЫХ ПОДПИСОК: полная база РФ + ЕС без подписок и платных аккаунтов сторонних сервисов (только открытые и бесплатные источники с дедупликацией в CanonicalTrack).
- ДВУХКОНТУРНЫЙ ПОЛНЫЙ КАТАЛОГ (6 УРОВНЕЙ): отдельный мета-каталог (Deezer Public / iTunes / MusicBrainz / YTM) + 6-уровневый каскад аудио (Local -> Lossless Relays -> YTM -> YouTube Video-to-Audio Fallback -> SoundCloud/Bandcamp/PromoDJ/открытые РФ-парсеры -> опциональный мост OpenSubsonic/slskd/Telegram).
- ФЛАГМАНСКИЕ ФИЧИ: LAN Connect & Handoff (управление ПК с телефона), Smart Playlists по правилам, локальный Release Radar, офлайн-статистика Wrapped, каскад текстов LRCLIB -> NetEase с переводом, реальный индикатор битрейта из libmpv, A-B повтор и скорость/питч.
- IN-APP SOCKS5 VPN: sing-box строго в режиме локального прокси 127.0.0.1:port (без системного TUN/VpnService), конфиги и секреты в flutter_secure_storage.
- GMS-FREE ANDROID: 100% работоспособность на чистом AOSP и HarmonyOS без Google Play Services.
- ЕДИНЫЙ КАТАЛОГ И АБСТРАКЦИЯ: никакой привязки к прямым ссылкам в Drift DB, сквозной каталог РФ+ЕС, каскадный Smart Replace.
- ВСТРОЕННЫЙ VPN: кнопка-тумблер в шапке, кнопка «Обновить узел», Split-Routing (РФ прямой / ЕС через VPN).
- ПОЛНОЦЕННОЕ РАДИО И ЗАГРУЗКИ: каталог станций, ICY-метаданные, запись эфира, скачивание треков и импорт плейлистов.
- АВТООБНОВЛЕНИЕ: проверка релизов по кнопке из личного репозитория thodstein на GitHub Releases.
- ГОРЯЧЕЕ ОБНОВЛЕНИЕ И ДИАГНОСТИКА: поддержка config/endpoints_override.json, экран «Здоровье источников», Smart Pre-cache, Car Mode + AVRCP 1.6, виджет Android и запоминание позиции длинных треков (>20 мин).


Начни выполнение прямо сейчас: выполни Спринт 0 (аудит reference/BodyBuildHealth, создание 8 специализированных навыков в .agents/skills/, развертывание tools/xtask/, клонирование доноров, структура монорепозитория app/ и rust_core/, успешный прогон `cargo xtask check-all`) и переходи к Спринту 1. Предоставь отчет по плану и выбранным инструментам перед генерацией основного кода.

```

