---
name: rust-ffi-bridge-architect
description: "Регламент изменения контрактов OmniMusic: core_models как единственный источник типов, синхронное обновление flutter_rust_bridge (core_api) и UniFFI (uniffi_bridge), zero-copy на FFI-границе и обязательный cargo xtask codegen."
---

# Rust FFI Bridge Architect (OmniMusic)

## Назначение

Навык для любых изменений публичного контракта между Rust-ядром и клиентами:

- основной клиент `app/` (Flutter/Dart) получает типы через `flutter_rust_bridge` v2 из фасада `core_api`;
- резервный клиент `app_android_native/` (Kotlin + Compose + Media3) получает те же типы через UniFFI из фасада `uniffi_bridge`;
- единственный источник контрактов — `core_models`. Оба моста обязаны описывать один и тот же контракт в одном изменении.

Загружай навык перед добавлением/изменением `CanonicalTrack`, `AudioStreamResult`, `WaveConfig`, `RadioStation`, `IcyMetadataEvent`, `RegionRoute`, `StreamRecordingConfig`, результатов поиска/резолва и любых новых FFI-методов.

## Карта путей

| Путь                                                                                                          | Назначение                                                                                                                                                                                               |
| ------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `rust_core/Cargo.toml`                                                                                        | Отдельный Cargo Workspace ядра (`core_models`, `plugin_traits`, `network`, `core_api`, `uniffi_bridge`, `vpn_engine`, `resolver`, `sources`, `radio_engine`, `wave_engine`, `sync_engine`, `updater`, …) |
| `Cargo.toml` (корень)                                                                                         | Workspace утилиты `tools/xtask`; `.cargo/config.toml` задаёт alias `cargo xtask`                                                                                                                         |
| `rust_core/crates/core_models/src/`                                                                           | Единственное место объявления доменных структур, enum'ов и ошибок контракта                                                                                                                              |
| `rust_core/crates/core_api/src/`                                                                              | FRB-фасад: экспорт контрактов и async-обёртки для Dart; здесь же сгенерированный `frb_generated.rs`                                                                                                      |
| `rust_core/crates/uniffi_bridge/src/`                                                                         | UniFFI-фасад: экспорт тех же контрактов и методов для Kotlin, `uniffi::setup_scaffolding!`                                                                                                               |
| `app/lib/` (Dart-биндинги FRB, каталог из конфига `flutter_rust_bridge` в `app/`, обычно `app/lib/src/rust/`) | Сгенерированный Dart-код — только чтение                                                                                                                                                                 |
| `app_android_native/` (сгенерированные Kotlin-биндинги UniFFI)                                                | Сгенерированный Kotlin-код — только чтение                                                                                                                                                               |
| `tools/xtask/`                                                                                                | Rust CLI: `codegen`, `check-all`, `gms-audit`, `db-migration-test`, `build-release`, `apk-size-check`, `health-smoke`                                                                                    |
| `docs/`                                                                                                       | ADR/отчёты об изменении контрактов                                                                                                                                                                       |

Фактические имена сгенерированных файлов сверяй с конфигами генерации (`app/` и `rust_core/crates/uniffi_bridge/`); правишь только исходники `core_models`, `core_api`, `uniffi_bridge`.

## Инварианты и запреты

1. **`core_models` — единственный источник контрактов.** Запрещено дублировать поля контракта в `core_api`, `uniffi_bridge`, Dart-моделях или Kotlin-дата-классах «рядом» с существующим типом. Фасады только экспортируют/вызывают типы `core_models`.
2. **Синхронность мостов.** Изменение публичного типа или сигнатуры в `core_models` требует в том же изменении:
   - обновить `core_api` (FRB);
   - обновить `uniffi_bridge` (UniFFI);
   - прогнать `cargo xtask codegen` из корня репозитория и включить сгенерированный diff.
     Изменение «только под Dart» или «только под Kotlin» запрещено.
3. **Абстракция от провайдеров.** `CanonicalTrack` хранит `source_hints: HashMap<String, String>` (`source_id -> remote_id`) и **не содержит** прямых stream URL (`stream_url`, `audio_url`, `url`, подписанных ссылок `googlevideo`, `sndcdn` и т.п.). `AudioStreamResult` (URL/путь, кодек, битрейт, частота, разрядность, `replay_gain_db`, `source_id`, `is_lossless`, `sponsorblock_skip_ranges`) живёт только в рантайме и не сохраняется в БД.
4. **FFI-совместимые типы.** На границе обоих мостов — только владеемые простые типы: `String`, `bool`, `u32`/`u64`/`i64`/`f32`/`f64`, `Option<T>`, `Vec<T>`, `HashMap<String, String>`, перечисления без generics и структуры-`Record`. Запрещены `&str`/`&[u8]`/`&mut` в публичных сигнатурах, `usize`/`isize`, `u128`/`i128`, `std::time::Instant`, `Box<dyn Trait>` без обёртки, типы `reqwest`/`sqlx`/`libmpv`/`lofty`.
5. **Zero-copy и объём данных.** Большие бинарные данные (обложки, waveform, крупные списки) не передаются JSON-строками и не дублируются без нужды: используй типизированные `Vec<u8>`/`Vec<Struct>` с явным владением, ограничивай размер, а тяжёлые объекты (аудиопоток, файлы) передавай путём/описателем. Проверяй сгенерированный код: это буфер/массив, а не строковый JSON.
6. **Async без собственных runtime.** Асинхронные операции ядра используют общий Tokio-runtime ядра; в фасадах запрещено создавать `Runtime::new()` на каждый вызов и вызывать `block_on` внутри уже асинхронного контекста (deadlock). UniFFI-обёртки блокирующие, но делегируют в общий runtime.
7. **Ошибки — не паника.** Публичные методы возвращают `Result<T, CoreError>` (единый тип ошибки из `core_models`); `unwrap()`/`expect()`/`panic!()`/`todo!()` на FFI-пути запрещены. `CoreError` маппится в Dart-исключение и Kotlin-исключение.
8. **`core_models` остаётся лёгким.** Только чистые данные и `serde`/`thiserror`/`uuid`-класс зависимостей. Никаких `tokio`, `reqwest`, `rusqlite`, файлового I/O, сети, платформенных API.
9. **Секреты не пересекают FFI в лог.** Не логировать и не возвращать в UI токены, ключи VPN, содержимое документов; `Debug`-выводы с секретами запрещены.
10. **Никакого Python** в кодогенерации, скриптах и проверках; генерацию и проверки выполняет Rust (`cargo xtask`).

## Пошаговый чек-лист

1. **Спроектируй контракт в `core_models`.**
   - Добавь/измени поля структуры или вариант enum в `rust_core/crates/core_models/src/`.
   - Derive: `Debug, Clone, PartialEq, Serialize, Deserialize` (плюс `Eq`/`Hash` где уместно). Для UniFFI — условные derive (`#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]` / `uniffi::Enum`) или эквивалентный механизм фасада, но **без второй копии полей**.
   - Время — `i64`/`u64` миллисекунды epoch, длительность — `u64` мс, ID — `String` UUID v4; никаких `usize`.
   - Убедись, что в трековых моделях нет stream URL; source hints — только `source_id -> remote_id`.
2. **Обнови FRB-фасад `core_api`.**
   - Экспортируй новый тип/метод в `rust_core/crates/core_api/src/`.
   - Для async-методов — `async fn`, без `block_on`; для больших данных — владеемые `Vec<u8>`/`Vec<T>`.
   - Добавь/обнови тонкий тест фасада (вызов метода на фикстуре/локальной БД, проверка маппинга ошибок).
3. **Обнови UniFFI-фасад `uniffi_bridge`.**
   - Экспортируй тот же тип/метод для Kotlin; сохрани те же имена операций и семантику ошибок.
   - Проверь, что все новые поля/варианты попали в сгенерированный Kotlin (без «ручных» DTO).
4. **Сгенерируй биндинги единой командой.**
   - Из корня: `cargo xtask codegen` (регенерирует `flutter_rust_bridge`, UniFFI и `drift_dev`).
   - Никогда не редактируй сгенерированные Dart/Kotlin/Rust-файлы руками.
   - Повторный запуск `cargo xtask codegen` должен быть идемпотентным (новых изменений нет).
5. **Проверь контракт тестами.**
   - Rust: serde-roundtrip и граничные значения для новых типов; тест паритета фасадов (оба моста экспортируют операцию и возвращают одинаковую модель на одной фикстуре).
   - Если менялся `CanonicalTrack`/`AudioStreamResult` — тест, что сериализованный/сохранённый `CanonicalTrack` не содержит ключей `url`, `stream_url`, `audio_url`.
6. **Проверь клиентов.**
   - `app/`: `flutter analyze` и `flutter test` (используй сгенерированные типы, не правь их).
   - `app_android_native/`: компиляция Kotlin-модуля (Gradle-задача компиляции доступна в окружении с JDK/Android SDK; иначе — CI/release workflow) и тест маппинга нового типа.
7. **Прогони общий гейт.**
   - `cargo xtask check-all` из корня — обязателен перед закрытием задачи.
8. **Зафиксируй решение.** Если контракт меняет внешнее поведение (новые поля, удаление, смена семантики) — короткая запись в `docs/` (ADR/отчёт спринта): что изменено, зачем, как затронуты оба клиента.

## Команды проверки

```powershell
# Из корня D:\OmniMusic
cargo xtask codegen
cargo test --manifest-path rust_core/Cargo.toml -p core_models -p core_api -p uniffi_bridge
cargo clippy --manifest-path rust_core/Cargo.toml -p core_models -p core_api -p uniffi_bridge --all-targets -- -D warnings

# Запрет прямых stream URL и тяжёлых зависимостей в контрактах
rg -n "stream_url|audio_url|googlevideo|sndcdn" rust_core/crates/core_models/src
rg -n "reqwest|tokio|rusqlite|libmpv" rust_core/crates/core_models/Cargo.toml

# Клиенты
cd app; flutter analyze; flutter test; cd ..
# app_android_native: компиляция/тесты через Gradle в окружении с Android SDK (или CI)

# Финальный гейт
cargo xtask check-all
```

## Типичные ловушки

- **Обновили только `core_api`.** Dart собирается, `flutter analyze` зелёный, а UniFFI-биндинги Kotlin устарели или не компилируются на Спринте 7. Всегда проверяй оба фасада и оба клиента.
- **Забыли `cargo xtask codegen`** или отредактировали сгенерированный файл руками — при следующей генерации правка исчезнет, а расхождение проявится в рантайме.
- **`usize`, `u128`, `&str`, `Box<dyn Trait>` на границе.** FRB может переварить часть типов, UniFFI/Kotlin — нет; используй фиксированные ширины и владеемые типы.
- **`CanonicalTrack.stream_url` «для удобства».** Это нарушение ключевого инварианта: гео/подписанные ссылки протухают, БД привязывается к провайдеру. В БД и контракте — только `source_hints`; URL — в `AudioStreamResult` в рантайме.
- **Дублирование DTO.** Появление `TrackDto` в `core_api` и `TrackRecord` в `uniffi_bridge` с ручным копированием полей приводит к расхождению мостов; конвертация допустима только автоматическая/тривиальная и покрытая тестом.
- **Свой Tokio runtime или `block_on` внутри async-метода** — утечка потоков и deadlock при вызове из FRB/UniFFI.
- **`panic!`/`unwrap()` на границе FFI** — падение всего приложения (в Flutter — краш процесса, в Kotlin — `ExceptionInInitializerError`/abort). Возвращай `CoreError`.
- **`u64` → `int` в Dart и `Long` в Kotlin** — проверяй знаковость/переполнение при преобразованиях на клиенте; отрицательные значения не должны проходить в `duration_ms`/`bitrate_kbps`.
- **`HashMap` в UniFFI** генерируется как `Map<String, String>` — проверь сгенерированный Kotlin; новые экзотические типы (вложенные generics, кортежи) сначала прогони через codegen на прототипе.
- **Тяжёлые зависимости в `core_models`** ломают лёгкость контракта и утягивают всё ядро в `core_models`-зависимые сборки.
- **Правка «только под тест»**: тестовые фикстуры и DTO должны лежать в тестовых модулях, а не в публичном контракте.

## Критерии готовности (Definition of Done)

- [ ] Новые/изменённые типы объявлены **только** в `rust_core/crates/core_models/`; в `core_api` и `uniffi_bridge` нет ручного дублирования полей.
- [ ] Оба фасада (`core_api`, `uniffi_bridge`) обновлены синхронно.
- [ ] `cargo xtask codegen` выполнен, сгенерированные файлы актуальны и идемпотентны; ручных правок в generated-файлах нет.
- [ ] В `CanonicalTrack` и персистентных моделях нет прямых stream URL; `AudioStreamResult` не сохраняется в БД.
- [ ] Публичные сигнатуры FFI используют только владеемые FFI-совместимые типы; нет `unwrap`/`panic`/собственных runtime на границе.
- [ ] Добавлены/обновлены Rust-тесты (roundtrip, паритет мостов, маппинг ошибок) и тесты/сборка обоих клиентов.
- [ ] `cargo xtask check-all` зелёный; `flutter analyze` и `flutter test` в `app/` зелёные.
- [ ] При значимом изменении контракта есть запись в `docs/`.
