---
name: donor-porting-extractor
description: "Протокол переноса логики из donors/ в Rust-ядро OmniMusic: карта доноров, изоляция протоколов (InnerTube, Monochrome/QBDLX, Radio Browser DNS SRV, SponsorBlock) от Android-зависимостей, правило «сначала fixture-тест, потом порт»."
---

# Donor Porting Extractor (OmniMusic)

## Назначение

Навык описывает, как безопасно и воспроизводимо извлекать проверенные алгоритмы из репозиториев-доноров в `donors/` и переносить их в Rust-ядро `rust_core/` (и, где уместно, в UI-паттерны Flutter `app/`), не копируя Android/Kotlin-зависимости и не ломая инварианты проекта.

Загружай навык перед любой задачей вида «взять парсер/резолвер/алгоритм из донора», «портировать InnerTube», «сделать Smart Replace как в BloomeeTunes», «радио как в RadioDroid/Transistor/MusicPod», «импорт плейлистов как в Metrolist», «split-routing как в sing-box».

Базовое правило: **сначала fixture-тест на реальном ответе/файле — потом порт**. Никакого копирования Android-зависимостей (`android.*`, `androidx.*`, `okhttp3.*`, `kotlinx.coroutines.*`, `ExoPlayer`, `Context`, `ContentResolver`, `MediaSession`) в Rust-ядро.

## Доноры и что именно портируем

| Донор (`donors/...`)  | Стек                                        | Что портируем                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | Куда в OmniMusic                                                                                                                                                                         | Что отбрасываем                                                                                                           |
| --------------------- | ------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| `donors/BloomeeTunes` | Flutter + Rust (FRB, media_kit)             | Связка Flutter ↔ Rust через `flutter_rust_bridge`, архитектура плагинов (`rust/src/api/plugin/{traits.rs,loader.rs,manifest.rs,registrar.rs,plugin.rs}`), Smart Replace, софтверный кроссфейд, офлайн-очередь скробблинга Last.fm; UI-паттерны Material 3 и организация плейлистов (`lib/...`)                                                                                                                                                                                                               | `rust_core/crates/core_api/` (FRB-фасад), `rust_core/crates/plugin_traits/`, `rust_core/crates/resolver/`, `rust_core/crates/sync_engine/` + `offline_action_queue`, `app/lib/features/` | Хардкод-привязки к JioSaavn по умолчанию, Android/iOS-обвязку, готовые экраны целиком без адаптации                       |
| `donors/YumaPlayer`   | Kotlin + Compose                            | Резолвер Lossless-потоков: Monochrome (`flaccore/src/re/muwmix/yuma/flaccore/monochrome/*`), QBDLX (`.../qbdlx/*`), матчинг треков (`.../flaccore/match/TrackMatcher.kt`); InnerTube-запросы и расшифровка параметров плеера (`core/innertube/src/main/kotlin/re/muwmix/yuma/innertube/*`); DSP-модели (`core/audio-dsp/...`: `BiquadFilter.kt`, `CrossfadeConfig.kt`, `AutomixModels.kt`); SponsorBlock (`music_offtopic`); постоянный `AudioSessionId`; гибридные рекомендации (Spotify Daily Mixes + YTM) | `rust_core/crates/sources/` (Lossless-релеи, `ytm_innertube`), `rust_core/crates/resolver/`, `rust_core/crates/wave_engine/`, `app/lib/audio/`, `app/android/.../MainActivity.kt`        | Android-сервисы и Compose-экраны целиком, монолитные ViewModel, шифрование/обфускацию через Android WebView               |
| `donors/Echo`         | Kotlin / Compose Multiplatform              | Модель канонического трека без вендор-лока; декомпозиция контрактов (`common/src/commonMain/kotlin/dev/brahmkshatriya/echo/common/clients/*Client.kt`: `RadioClient`, `LyricsClient`, `LyricsSearchClient`, `TrackChapterClient`, `PlaylistClient` и др.) → Rust traits `MusicSource`, `LyricsProvider`, `TrackerProvider`, `RadioProvider`, `VpnProvider`; изоляция источников (падение одного не ломает плеер)                                                                                             | `rust_core/crates/core_models/`, `rust_core/crates/plugin_traits/`, `rust_core/crates/resolver/`                                                                                         | JVM-загрузчик APK-расширений и плагины под Android runtime                                                                |
| `donors/Metrolist`    | Kotlin + Compose (KMP)                      | Импорт/экспорт плейлистов и deep-link резолвер (`shared/src/commonMain/kotlin/com/metrolist/shared/backup/ForeignLibraryImport.kt`, `api/YouTubePlaylistParser.kt`, `db/daos/ImportTrackMatchDao.kt` и др.); ListenBrainz (`shared/.../api/listenbrainz/ListenBrainz.kt`); UI-паттерны Material 3 Expressive; подход к схемам БД/миграциям                                                                                                                                                                   | `rust_core/crates/resolver/` + `app/lib/features/import_export/`, `rust_core/crates/sync_engine/` (ListenBrainz-клиент), UI — `app/lib/`                                                 | Завязку на YouTube Music как единственный бэкенд, Android-зависимые модули и `scripts/`                                   |
| `donors/MusicPod`     | Flutter / Dart (media_kit, Drift, Riverpod) | Клиент Radio Browser API и модели станций (`lib/radio/manager/*`), работа с живыми потоками через `media_kit`, ICY-метаданные, адаптивная сетка станций; справочная связка Drift + Riverpod + media_kit                                                                                                                                                                                                                                                                                                      | `rust_core/crates/radio_engine/`, `app/lib/features/radio/`, `app/lib/audio/`                                                                                                            | Подкасты, Linux/Yaru-специфичные плагины и упаковку                                                                       |
| `donors/RadioDroid`   | Android (Java/Kotlin)                       | DNS SRV-резолвинг зеркал Radio Browser (`_api._tcp.radio-browser.info`), запись эфира без транскодирования (`app/src/main/java/net/programmierecke/radiodroid2/recording/{DataRecording.java,RecordingsManager.java}`), авто-reconnect, ICY-поток (`players/exoplayer/IcyDataSource.java`), Sleep Timer, трек-история                                                                                                                                                                                        | `rust_core/crates/radio_engine/`, `app/lib/features/radio/`                                                                                                                              | XML Views, Android Service/ExoPlayer-обвязку, старый MediaSession, `PlaylistM3U.java` как есть (переписать парсер в Rust) |
| `donors/Transistor`   | Android (Kotlin)                            | Детерминированные парсеры `.m3u/.m3u8/.pls/.xspf` с рекурсивным извлечением конечного аудио-URL и адаптивная буферизация при переключении Wi-Fi ↔ LTE (`app/src/main/java/org/y20k/transistor/**`)                                                                                                                                                                                                                                                                                                           | `rust_core/crates/radio_engine/` (парсер плейлистов), `rust_core/crates/network/` (буфер/ретраи)                                                                                         | Compose/Views UI, ExoPlayer-обвязку, ярлыки станций                                                                       |
| `donors/sing-box`     | Go                                          | Семантика правил маршрутизации и схема конфигурации (`route/`, `option/`, `docs/configuration/route/`) — для генерации loopback-only конфига и Split-Routing; знания о протоколах VLESS/Reality, VMess, Trojan, Shadowsocks, Hysteria2, WireGuard                                                                                                                                                                                                                                                            | `rust_core/crates/vpn_engine/`; сам бинарник — только прекомпилированный sidecar `third_party/sing-box/v1.14.11/{android-arm64,windows-x64}`                                             | Компиляцию Go внутри Cargo/CI, TUN/VpnService-режимы, `auto_route`, UI универсального VPN-клиента                         |

> `donors/` — только чтение: не редактируй, не коммить, не импортируй его файлы в сборку.

## Инварианты и запреты

1. **Fixture-first.** До написания порта должен существовать падающий или фиксирующий ожидание тест на реальном снимке ответа/файла донора. Без fixture-теста порт не принимается.
2. **Никакого копирования Android-зависимостей.** В `rust_core/**` не должно быть импортов и упоминаний `android.*`, `androidx.*`, `okhttp3`, `kotlinx.coroutines`, `ExoPlayer`/`media3`, `Context`, `ContentResolver`, `ContentProvider`, `MediaSession`, `WebView`, `AudioTrack` в логике. Платформенный glue — только в `app/android/.../MainActivity.kt`, `app_android_native/`, `app/windows/`.
3. **Логика — в Rust, UI — во Flutter.** Сетевые запросы — через `rust_core/crates/network/` (`reqwest` с пулом соединений, прокси, ротацией заголовков и circuit breaker); парсинг — `serde`/`prost`; ни одного сетевого вызова из Dart напрямую к внешним API.
4. **Никаких прямых stream URL в доменных моделях.** Результат парсинга/резолва трека → `CanonicalTrack` с `source_hints`; итоговый URL — `AudioStreamResult`, который живёт только в рантайме.
5. **Контракты — в `core_models`.** Новые типы, выходящие на клиентов, объявляются в `rust_core/crates/core_models/`, экспортируются синхронно в `core_api` (FRB) и `uniffi_bridge` (UniFFI) и регенерируются `cargo xtask codegen` (см. навык `rust-ffi-bridge-architect`).
6. **Эндпоинты и селекторы — не в коде.** Зеркала, релеи, заголовки, правила парсинга и шаблоны выносятся в `config/endpoints_override.json` с валидным встроенным fallback; адреса не хардкодятся по коду россыпью.
7. **Zero-Mock.** Никаких захардкоженных списков треков, «демо-ответов» и `TODO`-заглушек в production-пути. Тестовые fixtures лежат в `tests/fixtures/` и не попадают в рантайм.
8. **Секреты и персональные данные.** Реальные cookies/токены/телефоны/IP/логины из снятых ответов вычищаются до коммита fixture. Личные VPN-секреты — только `flutter_secure_storage`.
9. **Лицензии и происхождение.** Проверь `donors/<name>/LICENSE*` перед переносом (проект — GPL-3.0-or-later; несовместимые лицензии не переносим). Для каждого порта фиксируй provenance: донор, файл, коммит (`git -C donors/<name> rev-parse --short HEAD`), лицензия, что именно перенесено — в `docs/` и/или `THIRD_PARTY_NOTICES.md`.
10. **Никакого Python.** Снятие/обработка fixtures, тесты и проверки — только Rust/Dart/PowerShell; запрещены Python-скрипты и конвертеры.

## Пошаговый чек-лист

1. **Определи цель и донора.** Найди конкретный файл/класс через `rg` в `donors/<name>`; зафиксируй путь и коммит донора:
   ```powershell
   git -C donors/YumaPlayer rev-parse --short HEAD
   rg -n "class TrackMatcher|MonochromeSession|QbdlxApiClient" donors/YumaPlayer
   ```
2. **Проверь лицензию донора** (`Get-Content donors/<name>/LICENSE* -TotalCount 30`) и реши, допустим ли перенос кода/алгоритма; при сомнении — переписывай алгоритм по спецификации, не копируя код.
3. **Сними реальный fixture.** Сохрани ответ API/файл плейлиста/JSON-ответ ICY как есть (без правок структуры), удали токены/персональные данные, зафиксируй дату и URL-источник в комментарии рядом. Куда: `rust_core/crates/<crate>/tests/fixtures/<protocol>/<case>.json|m3u|pls|xspf` (например, `sources/ytm_innertube/tests/fixtures/player_response_2026-12.json`, `radio_engine/tests/fixtures/m3u/nested_redirect.m3u`).
4. **Напиши fixture-тест до реализации.**
   - Для парсеров — table-driven тест: валидный ответ, пустой ответ, изменившаяся схема (degraded), не-UTF8/битые байты, вложенные редиректы.
   - Для резолвера — тест «каскадный выбор»: уровни 1→6, откат при HTTP 403/404/410/таймауте, приоритет Explicit и Lossless.
   - Для матчинга/дедупликации — тест нормализации (`Remastered`, `Radio Edit`, `Feat.`, `[Explicit]`, дельта длительности ≤ 5 с, ISRC).
   - Запусти тест и убедись, что он падает/не компилируется, пока порт не готов: `cargo test --manifest-path rust_core/Cargo.toml -p <crate>`.
5. **Спроектируй чистый Rust-модуль.**
   - Вход: байты/строка/DTO запроса; выход: типы `core_models` или внутренние модели.
   - Сеть: только `rust_core/crates/network/` с явным выбором маршрута (РФ `DIRECT` / ЕС `VPN`, см. `vpn-split-routing-guard`), таймаутами и circuit breaker.
   - Зависимости: `serde`, `serde_json`, `prost` (если protobuf), `thiserror`, `tracing`; без Android-, JVM- и UI-зависимостей.
   - Ошибки: `Result<T, Error>` через `thiserror`; никаких `unwrap()` на внешних данных.
6. **Перенеси поведение, а не структуру классов.**
   - Kotlin `suspend`/`Flow` → Rust `async fn`/`Stream` (каналы/`async-stream`); JVM-коллекции → итераторы/slice/Vec.
   - OkHttp-интерсепторы → middleware/декораторы `network`; kotlinx.serialization → `serde`.
   - Зависимости от `Context`/ресурсов Android заменить параметрами (пути, конфиг, таймаут).
   - Для крипто-параметров (InnerTube/сигнатуры) не тащи Android WebView: используй реализацию на Rust/разрешённом движке и покрывай fixture-тестом запрос+ответ.
7. **Подключи к каскаду/фасаду.** Зарегистрируй источник/провайдер как реализацию trait из `rust_core/crates/plugin_traits/`; экспортируй необходимое через `core_api` и `uniffi_bridge`, выполни `cargo xtask codegen` при изменении контрактов.
8. **Добавь provenance-запись** в `docs/` (или `THIRD_PARTY_NOTICES.md`): донор, файл(ы), коммит, лицензия, что перенесено, что изменено.
9. **Проверь изоляцию и качество:**
   ```powershell
   rg -n "android\.|androidx\.|okhttp3|kotlinx\.coroutines|ExoPlayer|MediaSession" rust_core/crates
   cargo test --manifest-path rust_core/Cargo.toml -p <crate>
   cargo clippy --manifest-path rust_core/Cargo.toml -p <crate> --all-targets -- -D warnings
   cargo xtask check-all
   ```
10. **Проверь живой источник** (если применимо): `cargo xtask health-smoke` — валидирует `config/endpoints_override.json`, `assets/radio_stations_fallback.json` и открытые источники (Deezer, iTunes, LRCLIB, Radio Browser SRV, YTM InnerTube).

## Карта «протокол → целевой крейт»

| Протокол / логика                                          | Донор                                             | Целевой модуль OmniMusic                                                              | Минимальный fixture                                                            |
| ---------------------------------------------------------- | ------------------------------------------------- | ------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| YTM InnerTube (search/browse/player, itag 251/141, cipher) | YumaPlayer, Metrolist                             | `rust_core/crates/sources/` (`ytm_innertube`)                                         | JSON `player`/`next`/`browse` ответов 2026 года                                |
| Lossless-релеи Monochrome / QBDLX                          | YumaPlayer (`flaccore`)                           | `rust_core/crates/sources/` + `config/endpoints_override.json`                        | JSON-сессия/поток-инфо, ответ 403/429/500                                      |
| Smart Replace + нормализация названий                      | BloomeeTunes, `01_ТЗ` §4.1                        | `rust_core/crates/resolver/`                                                          | Пары `CanonicalTrack` + список кандидатов с дельтой длительности               |
| SponsorBlock (`music_offtopic`)                            | YumaPlayer                                        | `rust_core/crates/resolver/` (`AudioStreamResult.sponsorblock_skip_ranges`)           | JSON сегментов по videoId                                                      |
| Radio Browser API + DNS SRV зеркала                        | RadioDroid, MusicPod                              | `rust_core/crates/radio_engine/`                                                      | DNS SRV ответ `_api._tcp.radio-browser.info`, JSON станций, ICY `StreamTitle`  |
| Парсеры `.m3u/.m3u8/.pls/.xspf`                            | Transistor, RadioDroid                            | `rust_core/crates/radio_engine/`                                                      | Файлы с комментариями, относительными URL, редиректами, вложенными плейлистами |
| Запись эфира без перекодирования                           | RadioDroid (`DataRecording`, `RecordingsManager`) | `rust_core/crates/radio_engine/`                                                      | Байтовый поток + ожидаемый файл/срезы по ICY-событиям                          |
| Импорт плейлистов, deep-link, ListenBrainz                 | Metrolist                                         | `rust_core/crates/resolver/` + `sync_engine/`, UI — `app/lib/features/import_export/` | Экспорт Spotify/YTM/Apple/M3U/CSV/JSON, listen payload                         |
| Split-Routing конфиг sing-box                              | sing-box (`donors/sing-box/route`, `option`)      | `rust_core/crates/vpn_engine/`                                                        | JSON конфига + таблица домен → DIRECT/VPN                                      |

## Команды проверки

```powershell
# Фиксация донора и проверка изоляции от Android-зависимостей
git -C donors/<name> rev-parse --short HEAD
rg -n "android\.|androidx\.|okhttp3|kotlinx\.coroutines|ExoPlayer|MediaSession" rust_core/crates

# Тесты и линт затронутого крейта
cargo test --manifest-path rust_core/Cargo.toml -p <crate>
cargo clippy --manifest-path rust_core/Cargo.toml -p <crate> --all-targets -- -D warnings

# Живой smoke источников/валидация конфигов и общий гейт
cargo xtask health-smoke
cargo xtask check-all
```

## Типичные ловушки

- **Порт без fixture.** Написали «по памяти» — ломается на первом же реальном ответе с новым полем или редиректом. Сначала снимок, потом код.
- **Скопировали Kotlin-иерархию классов.** В Rust нужен алгоритм и данные, а не `OkHttpClient`/`Context`/`ViewModel`; иначе ядро потянет Android-зависимости и не соберётся под Windows.
- **Забыли вычистить fixture.** В JSON остаются cookie/токены/персональные данные — утечка секретов в репозиторий.
- **Хрупкий парсер.** Селекторы/индексы по позиции в JSON без теста на «degraded/empty» ответ; нужны явные ошибки и fallback на следующий уровень каскада.
- **Прямые stream URL в `CanonicalTrack`** после парсинга радио/InnerTube — нарушение абстракции; URL допустим только в `AudioStreamResult` и в `radio_stations.stream_url` (это станция, а не трек).
- **Хардкод зеркал/заголовков.** Адреса релеев и правила парсинга должны жить в `config/endpoints_override.json` с дефолтами в коде; иначе любая смена домена требует релиза.
- **`unwrap()` на внешних данных** — паника в FFI-потоке роняет приложение; все ошибки парсинга — в `Result`.
- **Лицензионный конфликт.** Копирование кода из донора с несовместимой лицензией без проверки; фиксируй provenance и при сомнении переписывай алгоритм самостоятельно.
- **Python-конвертер для fixtures** — нарушение запрета; обрабатывай данные вручную/Rust-тестом.
- **Редактирование `donors/`** — донор должен оставаться нетронутым (`git -C donors/<name> status --short` пуст); эксперименты — только в `rust_core/`.

## Критерии готовности (Definition of Done)

- [ ] Есть fixture-тест на реальных (санитизированных) данных донора; тест покрывает happy path и минимум один сбойный/пустой кейс.
- [ ] Порт реализован в Rust-крейте из целевой карты; сеть — через `rust_core/crates/network/`; ошибки — `Result`/`thiserror`; `unwrap` на внешних данных отсутствует.
- [ ] В `rust_core/**` нет Android/JVM/UI-зависимостей (проверено `rg`); платформенный glue — только в `app/android/`, `app_android_native/`, `app/windows/`.
- [ ] Новые эндпоинты/селекторы вынесены в `config/endpoints_override.json` (при необходимости), `cargo xtask health-smoke` проходит или документировано, почему источник недоступен.
- [ ] При изменении контрактов обновлены `core_models`, `core_api`, `uniffi_bridge` и выполнен `cargo xtask codegen`.
- [ ] Provenance (донор, файл, коммит, лицензия) зафиксирован в `docs/`/`THIRD_PARTY_NOTICES.md`; `donors/` не изменён.
- [ ] `cargo test`/`clippy` по затронутому крейту и `cargo xtask check-all` зелёные.
