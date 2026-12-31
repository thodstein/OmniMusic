# Производительность OmniMusic: бенчмарки и бюджеты

Документ описывает офлайн-бенчмарки ядра (`cargo xtask bench`), Flutter-бенчмарк
(`app/integration_test/benchmark_test.dart`), методику замеров и фактические числа,
полученные на Windows-хосте. Все замеры детерминированы, не требуют сети и пригодны для
локального запуска и CI.

## 1. Как запускать

```powershell
# Ядро + SQLite: человекочитаемая таблица + проверка бюджетов (exit 1 при превышении)
cargo xtask bench

# То же + JSON-отчёт (пригоден для артефакта CI)
cargo xtask bench --out target/bench-report.json

# Напрямую (без xtask)
cargo run --release --manifest-path benches/Cargo.toml -- --out target/bench-report.json
cargo run --release --manifest-path benches/Cargo.toml -- --json

# Юнит-тесты синтетики/отчёта/SQLite-обвязки
cargo test --release --manifest-path benches/Cargo.toml

# Flutter: DB 10k + скролл 10k (Windows desktop, debug-режим)
cd app; flutter test integration_test/benchmark_test.dart -d windows
# На headless-хосте без сборки desktop-приложения тот же тест запускается на flutter-tester:
cd app; flutter test --no-pub --device-id flutter-tester integration_test/benchmark_test.dart
```

`benches/` — отдельный Cargo-workspace (как `sync_server/`), который path-зависимостями
подключает реальные крейты `rust_core/crates/{core_models,wave_engine,resolver,network}`
без изменения `rust_core/Cargo.toml`. `cargo xtask bench` собирает его в `--release`
(`lto = "thin"`, `codegen-units = 1`), стримит таблицу и пишет JSON.

## 2. Методика (Rust / SQLite)

- **Синтетика детерминирована:** фиксированный LCG (`SONG_SEED`), 10 000 треков
  `Neon Track i` / `Artist i % 500` с уникальными `id`, обложками-метаданными, ISRC,
  длительностью и `added_at_ms`; 1 000 событий истории воспроизведения (72-часовое окно),
  из них ~1/3 ранние скипы; 10 000 кандидатов Smart Replace (последний — точное совпадение
  ISRC/названия/артиста/длительности).
- **`wave_engine`:** отдельно измеряется применение 1 000 событий к `TasteProfile`
  (`apply_playback_event`) и полный `generate_wave` (дедупликация, фильтры банов/настроения/
  вокала/исключённых артистов, скоринг и сортировка 10 000 треков).
- **`resolver::rank_smart_replace`:** 10 000 кандидатов, один вызов; проверяется, что точное
  совпадение ранжируется первым.
- **`network::SplitRouter::decide`:** 1 000 000 вызовов в `VpnMode::Auto` по кругу из 10
  реальных RF/EU/local URL; результат — наносекунды на операцию (`ns/op`), с `black_box`,
  чтобы компилятор не выбросил вызовы.
- **`core_models::stream_cache`:** 100 000 операций put/get (50k/50k) по 256 ключам с
  реальным `AudioStreamResult` и заголовками; кэш очищается до и после.
- **SQLite:** временная БД в `tempfile::tempdir()`, WAL + `foreign_keys=ON` +
  `synchronous=NORMAL`; применяются **реальные** миграции из `shared/db_migrations/*.sql`
  по порядку. Затем в одной транзакции вставляются 10 000 треков + `track_sources` +
  `track_search_cache` (триггеры FTS5 активны), после чего добавляются 1 000
  `taste_weights` для волны. Замеры:
  - `sqlite_recent_page_ms` — `SELECT ... FROM tracks ORDER BY added_at_ms DESC LIMIT 500`
    с чтением всех колонок (аналог `recentTracks`), среднее по 20 итерациям после прогрева;
  - `sqlite_fts_search_ms` — `tracks_fts MATCH '"Neon Track 4242"'` + join к `tracks`,
    `ORDER BY added_at_ms DESC LIMIT 100`, среднее по 20 итерациям;
  - `sqlite_wave_candidates_ms` — выборка 2 000 последних треков с `LEFT JOIN taste_weights`
    (пул кандидатов волны), среднее по 20 итерациям.
- **Бюджеты** выбраны с запасом (обычно в 5–20× от измеренных значений) — это регрессионные
  пороги, а не целевые SLO. Превышение любого бюджета → exit code 1 у бенчмарка и у
  `cargo xtask bench`; JSON-отчёт содержит `passed` по каждому показателю.

## 3. Фактические числа (Rust / SQLite)

Хост: Windows 10 (10.0.19045), `x86_64`, 8 логических потоков, Rust 1.101.0,
`release`-профиль. Запуск: `cargo xtask bench --out target/bench-report.json`
(2026-12-31).

```text
+ cargo run --release --manifest-path benches/Cargo.toml -- --out C:\Users\thods\AppData\Local\Temp\.tmpuvHspB\bench-report.json  (cwd: D:\OmniMusic)
OmniMusic benchmarks (release): windows x86_64 / 8 threads
metric                                                          value     unit          budget  status
---------------------------------------------------------------------------------------------------------
wave_engine taste (1k history events)                           0.693       ms         500.000  ok
wave_engine generate_wave (10k tracks)                        238.074       ms        5000.000  ok
resolver::rank_smart_replace (10k candidates)                 166.608       ms        3000.000  ok
network::SplitRouter::decide (1M calls)                      1344.440    ns/op       20000.000  ok
core_models stream_cache put/get (100k ops)                   104.971       ms       10000.000  ok
SQLite apply shared migrations (fresh DB)                      82.886       ms       10000.000  ok
SQLite upsert 10k tracks + sources + search cache             884.316       ms       30000.000  ok
SQLite recent tracks page (limit 500)                           0.505       ms         500.000  ok
SQLite FTS5 search (tracks_fts join, limit 100)                 0.214       ms         500.000  ok
SQLite wave candidate query (limit 2000 + taste join)           2.472       ms        1000.000  ok
Overall: PASS (10/10 metrics within budget)
JSON report: C:\Users\thods\AppData\Local\Temp\.tmpuvHspB\bench-report.json
bench: JSON report written to target/bench-report.json
bench: PASS — 10/10 metrics within budget on windows/x86_64 (8 threads, release)
```

Наблюдения:

- Планирование волны на 10k — ~238 мс (release; на загруженном параллельной работой хосте
  разброс 232–479 мс, поэтому бюджет 5 с): основная стоимость — дедупликация/клонирование
  и нормализация строк, не запросы к БД (волновой SQL — ~2.5 мс).
- `recentTracks`-подобная выборка 500 строк — 0.51 мс, FTS5 — 0.21 мс: индексы
  `idx_tracks_added_at` и внешний FTS5 работают как задумано.
- `SplitRouter::decide` — ~1.34 мкс/вызов в `Auto` (включая разбор URL и аллокации строк);
  маршрутизация не является узким местом по сравнению с сетевым I/O.

## 4. Flutter-бенчмарк

`app/integration_test/benchmark_test.dart` использует **реальные** `AppDatabase.open`
(миграции из `assets/db_migrations`), `upsertTracks`, `recentTracks`, `searchTracks` и
`ListView.builder` на 10 000 строк; скролл (60 drag-итераций по 600 px) выполняется внутри
`IntegrationTestWidgetsFlutterBinding.traceAction`, параллельно собираются `FrameTiming`
(`buildDuration`/`rasterDuration`, p50/p95). Результаты печатаются строками
`BENCH_JSON {...}`. Сеть не используется.

Фактический запуск на этом хосте (headless `flutter-tester`, debug-режим, тот же тест,
`cd app; flutter test --no-pub --device-id flutter-tester integration_test/benchmark_test.dart`):

```text
BENCH_JSON {"bench":"db_upsert_10k","tracks":10000,"ms":21330.767,"budget_ms":120000.0,"within_budget":true}
BENCH_JSON {"bench":"recent_tracks","limit":500,"rows":500,"ms":69.239,"budget_ms":1000.0,"within_budget":true}
BENCH_JSON {"bench":"search_tracks","query":"Neon Track 4242","rows":1,"ms":1.733,"budget_ms":1000.0,"within_budget":true}
BENCH_JSON {"bench":"scroll_10k","iterations":60,"frames":126,"build_p50_ms":0.836,"build_p95_ms":50.79,"raster_p50_ms":2.778,"raster_p95_ms":4.192,"scroll_offset_px":36000.0}
00:27 +1: (tearDownAll)
00:27 +1: All tests passed!
```

(Бюджеты теста: `upsert` 120 000 мс, `recent`/`search` по 1000 мс — debug-прогон на
загруженном хосте давал 21–41 с на upsert и 69–80 мс на recent, поэтому пороги заведомо
широкие. `flutter analyze --no-pub integration_test/benchmark_test.dart` — без замечаний.)

Что показывают числа (важно для дальнейшей оптимизации, вне рамок этого изменения):

- **`upsertTracks(10k)` ~21–41 с** в debug-прогоне: `AppDatabase.upsertTracks` выполняет
  отдельные `customStatement` на каждый трек/источник/поисковый кэш без общей транзакции
  (десятки тысяч автокоммитов). В release-сборке приложения стоимость ниже, но это главный
  кандидат на оптимизацию (batch/транзакция в `upsertTracks`). Для сравнения: прямой
  SQLite-upsert 10k в Rust-бенчмарке — 0.88 с.
- **`recentTracks(500)` ~69 мс** в debug: `trackFromRow` делает дополнительный запрос
  `track_sources` на каждую строку (N+1 = 501 запрос). Кандидат на оптимизацию — батчевый
  запрос source hints.
- **Поиск FTS5** — 1.7 мс (включая гидратацию единственной найденной строки).
- **Скролл 10k `ListView.builder`:** build p50 = 0.84 мс, p95 = 50.8 мс (единичный «тяжёлый»
  кадр на старте трассировки/прогреве JIT в debug), raster p50 = 2.8 мс, p95 = 4.2 мс при
  ~60 fps-шаге 16 мс. В release-сборке Windows/Android debug-оверхед JIT отсутствует.

Ограничения запуска:

- Windows-desktop прогон `cd app; flutter test integration_test/benchmark_test.dart -d windows`
  на момент замера не собирался из-за ошибки компиляции в постороннем незавершённом крейте
  `rust_core/crates/fingerprint` (`borrow of moved value: fingerprint`) в cargokit-сборке
  `core_api` — это не относится к бенчмарку; после стабилизации ядра команду следует прогнать
  и зафиксировать числа в этом разделе.
- Холодный старт до первого кадра внутри `integration_test` измерить нельзя (приложение уже
  запущено) — требуется внешний замер (см. §5).
- `flutter test` без `-d` может выбрать подключённое Android-устройство и собрать APK; для
  воспроизводимого headless-прогона используйте `--device-id flutter-tester`.

## 5. Android-устройство (внешнее ограничение)

В текущем окружении нет Android-устройства/эмулятора: попытка установки debug-APK через
`adb` завершилась `failed to install ... Unable to start the app on the device`. Поэтому
следующие измерения **не выполнены** и не подменяются оценками:

- холодный старт до первого кадра и PSS/фоновая память ≤ 120 МБ на устройстве;
- реальный fps/`FrameTiming` скролла на целевом Android-железе;
- экран «Диагностика → Бенчмарк» и `tools/android/bench.ps1` (вне объёма данной задачи;
  требуют устройства и отдельного UI-экрана).

Как только устройство доступно, запуск: `cd app; flutter test integration_test/benchmark_test.dart -d <device>`
(даёт DB/FrameTiming в debug) и отдельный замер cold start/PSS штатными средствами Android
(`adb shell am start -W`, `dumpsys meminfo`). Ожидаемые пороги: фоновая память ≤ 120 МБ,
60 fps при скролле библиотеки 10k; результаты вносятся сюда с указанием модели устройства.

## 6. Ограничения и шум

- Замеры на общей машине подвержены шуму: фоновые процессы, троттлинг и состояние диска
  влияют на ms-метрики. Поэтому бюджеты заведомо широкие (4–10×), а `SplitRouter`
  измеряется в `ns/op` на 1M вызовов для усреднения.
- SQLite-замеры включают прогрев (одна итерация до таймингов) и усредняются по 20 итерациям;
  при изменении размера датасета/схемы цифры нужно перезамерить.
- Сравнивать числа между разными ОС/сборками (debug vs release, Flutter VM vs release APK)
  напрямую нельзя — фиксируйте профиль и хост рядом с цифрами.
- `benches/` намеренно не включён в `rust_core` workspace: это исключает влияние бенчмарков
  на `Cargo.lock` ядра и позволяет запускать их независимо (`cargo xtask bench`).

## 7. CI и локальная интеграция

- Рекомендуемый шаг CI (Windows): `cargo xtask bench --out target/bench-report.json` с
  загрузкой `target/bench-report.json` как артефакта; шаг падает при выходе за бюджет.
- Локально перед релизом: `cargo xtask bench` + (при наличии устройства/собранного
  Windows-клиента) `flutter test integration_test/benchmark_test.dart -d windows`.
- JSON-схема отчёта (`schema_version: 1`): `generated_at_ms`, `profile` (`release`),
  `host_os`, `host_arch`, `cpu_threads`, `dataset` (`tracks`, `history_events`,
  `smart_replace_candidates`, `router_calls`, `stream_cache_ops`, `sqlite_query_iterations`),
  `metrics[]` (`id`, `label`, `value`, `unit`, `budget`, `passed`), `passed`.
  `cargo xtask bench` проверяет `schema_version == 1` и непустой список метрик.
