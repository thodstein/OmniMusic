---
name: drift-sqlite-migration-guardian
description: "Протокол безопасных миграций SQLite/Drift OmniMusic: единый источник shared/db_migrations/NNNN_name.sql (WAL + FTS5), обязательный бэкап БД перед миграцией, запрет destructive DDL (DROP TABLE, TRUNCATE, DELETE без WHERE), 100% совместимость схемы Flutter app/ и нативного app_android_native/, проверка cargo xtask db-migration-test."
---

# Drift SQLite Migration Guardian (OmniMusic)

## Назначение

Навык для любых изменений схемы локальной БД OmniMusic:

- единый источник истины — чистые SQL-миграции в `shared/db_migrations/NNNN_name.sql`;
- одна и та же схема используется Flutter-клиентом (`app/`, Drift) и резервным нативным Android-клиентом (`app_android_native/`, Room/Media3-стек);
- режим SQLite WAL + полнотекстовый поиск FTS5;
- перед любой миграцией — автоматический снимок (бэкап) БД; destructive-миграции запрещены; проверка — `cargo xtask db-migration-test`.

Загружай навык перед созданием/изменением `shared/db_migrations/*.sql`, Drift-таблиц/запросов в `app/lib/core/`, Room-сущностей/миграций в `app_android_native/`, логики бэкапа/восстановления и `crash_guard`.

## Карта путей

| Путь                                                                | Назначение                                                                                                                                    |
| ------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| `shared/db_migrations/NNNN_name.sql`                                | Единственный источник схемы: `0001_initial.sql`, далее `0002_…`, `0003_…` (4 цифры, snake_case, строго по возрастанию)                        |
| `shared/db_migrations/snapshots/vNNNN.sqlite`                       | Эталонные снапшоты БД предыдущих версий для upgrade-тестов (создаются/обновляются при изменении схемы)                                        |
| `app/lib/core/` (Drift: `app_database.dart`, таблицы, DAO)          | Drift-схема и запросы; `schemaVersion` = максимальный номер миграции; генерация через `cargo xtask codegen` (`drift_dev`)                     |
| `app/lib/core/offline_action_queue*`, `app/lib/core/crash_guard*`   | Очередь отложенных действий и локальный crash guard (бэкап/восстановление БД)                                                                 |
| `app_android_native/` (Room/`SupportSQLiteOpenHelper` + SQL-ассеты) | Нативный клиент: те же миграции/версия, те же таблицы; собственные `CREATE TABLE` в обход `shared/` запрещены                                 |
| `tools/xtask/` (`db-migration-test`)                                | Rust-команда: fresh install, upgrade со снапшотов, parity Flutter↔native, `integrity_check`/`foreign_key_check`, скан запрещённых конструкций |
| `app/test/`                                                         | Тесты Drift-миграций/запросов на Flutter-стороне                                                                                              |
| `.github/workflows/release.yml`, `cargo xtask check-all`            | Обязательный прогон `db-migration-test` до релиза                                                                                             |

## Требуемый набор таблиц `shared/db_migrations/0001_initial.sql`

> На момент создания навыка файл `shared/db_migrations/0001_initial.sql` ещё не создан. Контракт требует, чтобы первая миграция содержала приведённый ниже набор из 13 объектов (12 таблиц + FTS5-виртуальная таблица) с триггерами синхронизации FTS. Имена и назначение фиксированы; детали типов можно уточнять до первой публикации `0001`, после применения миграция неизменяема.

| Объект                 | Назначение и ключевые колонки                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| ---------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `schema_migrations`    | Учёт применённых миграций: `version INTEGER PRIMARY KEY`, `name TEXT NOT NULL`, `checksum TEXT NOT NULL`, `applied_at INTEGER NOT NULL` (epoch ms)                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `tracks`               | Канонические треки (`CanonicalTrack`): `id TEXT PRIMARY KEY` (UUID v4), `title TEXT NOT NULL`, `artists_json TEXT NOT NULL` (JSON-массив строк), `album TEXT`, `duration_ms INTEGER NOT NULL DEFAULT 0`, `isrc TEXT`, `is_explicit INTEGER NOT NULL DEFAULT 0`, `cover_url TEXT`, `local_path TEXT`, `added_at INTEGER NOT NULL`, `updated_at INTEGER NOT NULL`. **Без** `stream_url`/`audio_url`/`url` — прямые ссылки на аудиопоток запрещены                                                                                                                                                                      |
| `track_sources`        | `source_hints` (`source_id -> remote_id`): `track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE`, `source_id TEXT NOT NULL`, `remote_id TEXT NOT NULL`, `is_lossless INTEGER NOT NULL DEFAULT 0`, `available INTEGER NOT NULL DEFAULT 1`, `updated_at INTEGER NOT NULL`, `PRIMARY KEY (track_id, source_id)`. `remote_id` — идентификатор источника, не URL потока. Индексы: `(source_id, remote_id)`, `(track_id)`                                                                                                                                                                                       |
| `playlists`            | `id TEXT PRIMARY KEY`, `name TEXT NOT NULL`, `description TEXT`, `cover_url TEXT`, `is_smart INTEGER NOT NULL DEFAULT 0`, `smart_rules_json TEXT`, `created_at INTEGER NOT NULL`, `updated_at INTEGER NOT NULL`                                                                                                                                                                                                                                                                                                                                                                                                      |
| `playlist_tracks`      | `playlist_id TEXT NOT NULL REFERENCES playlists(id) ON DELETE CASCADE`, `track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE`, `position INTEGER NOT NULL`, `added_at INTEGER NOT NULL`, `PRIMARY KEY (playlist_id, track_id)`; индекс `(playlist_id, position)`                                                                                                                                                                                                                                                                                                                                          |
| `favorites`            | `track_id TEXT PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE`, `created_at INTEGER NOT NULL`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `play_history`         | `id INTEGER PRIMARY KEY AUTOINCREMENT`, `track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE`, `played_at INTEGER NOT NULL`, `position_ms INTEGER NOT NULL DEFAULT 0`, `duration_ms INTEGER NOT NULL DEFAULT 0`, `completed INTEGER NOT NULL DEFAULT 0`, `skipped INTEGER NOT NULL DEFAULT 0`, `source_id TEXT`, `context_json TEXT`; индексы `(track_id, played_at)`, `(played_at)`. В Incognito-режиме записи не создаются                                                                                                                                                                              |
| `taste_weights`        | Веса «Моей волны»: `entity_type TEXT NOT NULL CHECK(entity_type IN ('track','artist','genre','tag'))`, `entity_id TEXT NOT NULL`, `context TEXT NOT NULL DEFAULT 'any'`, `weight REAL NOT NULL DEFAULT 0`, `updated_at INTEGER NOT NULL`, `PRIMARY KEY (entity_type, entity_id, context)`                                                                                                                                                                                                                                                                                                                            |
| `eq_presets`           | `id TEXT PRIMARY KEY`, `name TEXT NOT NULL`, `kind TEXT NOT NULL CHECK(kind IN ('ten_band','autoeq','custom'))`, `device_id TEXT`, `bands_json TEXT NOT NULL`, `preamp_db REAL NOT NULL DEFAULT 0`, `created_at INTEGER NOT NULL`, `updated_at INTEGER NOT NULL`                                                                                                                                                                                                                                                                                                                                                     |
| `radio_stations`       | `id TEXT PRIMARY KEY`, `name TEXT NOT NULL`, `stream_url TEXT NOT NULL` (это станция, а не трек — поле легитимно по контракту `RadioStation`), `homepage TEXT`, `favicon_url TEXT`, `country_code TEXT NOT NULL`, `tags_json TEXT`, `codec TEXT`, `bitrate_kbps INTEGER NOT NULL DEFAULT 0`, `region_route TEXT NOT NULL DEFAULT 'auto' CHECK(region_route IN ('direct_rf','proxy_eu','auto'))`, `is_custom INTEGER NOT NULL DEFAULT 0`, `is_favorite INTEGER NOT NULL DEFAULT 0`, `last_played_at INTEGER`, `created_at INTEGER NOT NULL`, `updated_at INTEGER NOT NULL`; индексы `(country_code)`, `(is_favorite)` |
| `settings`             | `key TEXT PRIMARY KEY`, `value TEXT NOT NULL`, `updated_at INTEGER NOT NULL`. **Только несекретные настройки**; пароли/токены/ключи VPN/private keys — в `flutter_secure_storage`, не здесь                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `offline_action_queue` | `id INTEGER PRIMARY KEY AUTOINCREMENT`, `action_type TEXT NOT NULL`, `payload_json TEXT NOT NULL`, `dedupe_key TEXT`, `status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','running','done','failed'))`, `attempts INTEGER NOT NULL DEFAULT 0`, `last_error TEXT`, `next_attempt_at INTEGER`, `created_at INTEGER NOT NULL`, `updated_at INTEGER NOT NULL`; индекс `(status, next_attempt_at)`                                                                                                                                                                                                         |
| `tracks_fts`           | FTS5: `CREATE VIRTUAL TABLE tracks_fts USING fts5(title, artists, album, content='tracks', content_rowid='rowid', tokenize='unicode61 remove_diacritics 2');` + триггеры `AFTER INSERT/UPDATE/DELETE ON tracks` (внешний контент: `'delete'`-команда перед вставкой новых значений), поддерживающие индекс в актуальном состоянии; пересборка — `INSERT INTO tracks_fts(tracks_fts) VALUES('rebuild');`                                                                                                                                                                                                              |

Общие требования к `0001_initial.sql` и всем последующим миграциям:

- В начале/на уровне соединения: `PRAGMA journal_mode=WAL;`, `PRAGMA foreign_keys=ON;` (включать на **каждом** соединении приложения/Drift/Room), `PRAGMA busy_timeout=5000;`, `PRAGMA synchronous=NORMAL;`.
- Все временные метки — `INTEGER` epoch milliseconds (не смешивать TEXT/ISO-строки).
- Для `FTS5` не использовать `WITHOUT ROWID` на `tracks` (иначе ломается `content_rowid='rowid'`).
- `settings`/`tracks`/`track_sources` не содержат секретов и прямых аудио-URL.

## Инварианты и запреты

1. **Единый источник схемы.** Любое изменение схемы — только новый файл `shared/db_migrations/NNNN_name.sql`. Ручные `CREATE TABLE`/`ALTER TABLE` в Drift-коде (`app/lib/core/`) и в `app_android_native/` в обход `shared/db_migrations/` запрещены. Drift и нативный клиент обязаны иметь одинаковые версию (`schemaVersion` == max `NNNN`), таблицы, колонки, индексы и триггеры.
2. **Применённая миграция неизменяема.** Нельзя редактировать `0001_initial.sql` или иную уже выпущенную миграцию — только добавлять новую. `schema_migrations.checksum` (SHA-256 содержимого) должен совпадать; расхождение — ошибка запуска/теста.
3. **Запрещены destructive-миграции.** Без явного одобрения пользователя и записи в ADR запрещены:
   - `DROP TABLE`;
   - `TRUNCATE` (в SQLite — семантика полной очистки; использовать нельзя);
   - `DELETE FROM <table>` без `WHERE`;
   - `UPDATE <table> SET ...` без `WHERE`;
   - удаление данных через пересоздание таблицы (`CREATE TABLE new …; INSERT …; DROP TABLE old; ALTER TABLE new RENAME …`) без backup-плана и утверждения;
   - `ALTER TABLE … DROP COLUMN` (SQLite 3.35+) — тоже destructive, только по явному согласованию.
     Удаление сущности/колонки — через депрекацию: новая колонка/таблица → копирование/dual-write → deprecation-период → отдельное согласованное изменение.
4. **Только additive-first.** Новые таблицы — `CREATE TABLE IF NOT EXISTS`, индексы/триггеры — `CREATE INDEX IF NOT EXISTS`/`CREATE TRIGGER IF NOT EXISTS`; новая NOT NULL-колонка в существующей таблице обязана иметь `DEFAULT` (иначе `ALTER TABLE … ADD COLUMN` упадёт на непустой таблице). Никаких переименований «на месте» без нового имени/совместимого представления.
5. **Бэкап перед миграцией — обязателен.** Перед применением любых pending-миграций приложение делает консистентный снимок БД (через SQLite Backup API / `VACUUM INTO`, а не копированием файла в обход WAL, иначе теряются транзакции из `-wal`). Бэкап хранится в приватном каталоге приложения с метаданными (`from_version`, `to_version`, `app_version`, `created_at`), хранить последние N (например, 5). При ошибке миграции — `ROLLBACK`, восстановление из бэкапа, запись в `crash_guard`-лог (без секретов и содержимого документов), понятное сообщение пользователю.
6. **Транзакционность.** Каждая миграция применяется в транзакции (`BEGIN IMMEDIATE`/`COMMIT` либо транзакция Drift/Room); при ошибке — откат и восстановление бэкапа. Частично применённая миграция недопустима.
7. **WAL + FTS5.** База работает в WAL; FTS5-таблица `tracks_fts` и триггеры обязаны поддерживаться в каждой миграции, затрагивающей `tracks`. После изменения схемы FTS — проверить `INSERT INTO tracks_fts(tracks_fts) VALUES('rebuild')` на снапшоте и поиск по русским/латинским запросам.
8. **Прямые stream URL запрещены в трековых таблицах.** `tracks` и `track_sources` не содержат URL аудиопотоков; URL живёт в `AudioStreamResult` в рантайме. `radio_stations.stream_url` — допустимое исключение (это станция).
9. **Секреты — не в SQLite.** В `settings` и других таблицах запрещены пароли, токены, VPN-ключи/конфиги, private keys; они хранятся только в `flutter_secure_storage`.
10. **Никакого Python.** Проверки, снапшоты и сверка схемы — через `cargo xtask db-migration-test` и Rust/Dart-тесты.
11. **Zero-Mock.** Нельзя «проглотить» ошибку миграции и продолжить с пустой/частичной БД; нельзя подменять восстановление фиктивными данными.

## Пошаговый чек-лист

1. **Оцени изменение.** Определи максимальную применённую версию в `shared/db_migrations/` (`0001`, `0002`, …). Убедись, что изменение additive или требует явного согласования (destructive/rename).
2. **Создай новую миграцию** `shared/db_migrations/NNNN_name.sql` со следующим номером и snake_case-именем. Только additive-конструкции; для `tracks`/FTS — обнови триггеры/индекс; для новых запросов — добавь индексы.
3. **Не трогай старые миграции.** Проверь `git diff -- shared/db_migrations` — изменены только новые файлы и новые снапшоты.
4. **Обнови оба клиента:**
   - Flutter/Drift (`app/lib/core/`): `schemaVersion` = новый номер, таблицы/DAO, миграционный callback/чтение SQL из `shared/db_migrations/`; затем `cargo xtask codegen` (включает `drift_dev`).
   - `app_android_native/`: та же версия БД и те же SQL-шаги (Room `Migration`/ассеты из `shared/db_migrations/`), без дублирующих `CREATE TABLE`.
5. **Добавь/обнови снапшот** предыдущей версии БД в `shared/db_migrations/snapshots/vNNNN.sqlite` (для upgrade-теста), если меняется существующая схема.
6. **Реализуй/проверь бэкап-хук.** В `app/lib/core/` перед запуском миграции — создание бэкапа (Backup API/`VACUUM INTO`), при ошибке — restore + crash-лог. Убедись, что бэкап создаётся и когда миграций нет необходимости (только при наличии pending).
7. **Запусти проверку миграций:**
   ```powershell
   cargo xtask db-migration-test
   ```
   Она обязана проверить:
   - применение всех миграций на пустой БД (fresh install);
   - upgrade со снапшотов всех предыдущих версий (с данными) без потерь;
   - `PRAGMA integrity_check` = `ok` и `PRAGMA foreign_key_check` без строк;
   - parity схемы Flutter↔native (таблицы, колонки, типы, индексы, триггеры);
   - отсутствие запрещённых конструкций (`DROP TABLE`, `TRUNCATE`, `DELETE`/`UPDATE` без `WHERE`, `DROP COLUMN`) и запрещённых колонок (`stream_url` в трековых таблицах, секреты в `settings`);
   - совпадение `schema_migrations.checksum`.
8. **Проверь данные и производительность.** На снапшоте с данными: `FTS5`-поиск (`tracks_fts MATCH …`) возвращает ожидаемые строки; `EXPLAIN QUERY PLAN` для новых запросов использует индексы; каскадные удаления не ломают `foreign_key_check`.
9. **Прогони тесты и гейт:**
   ```powershell
   cd app; flutter test; flutter analyze; cd ..
   cargo xtask check-all
   ```
10. **Зафиксируй изменение** в `docs/` (какая миграция, зачем, как проверено; для destructive-исключений — обязательное обоснование и одобрение).

## Команды проверки

```powershell
# Главный гейт миграций
cargo xtask db-migration-test

# Поиск запрещённых destructive-конструкций в новых миграциях (быстрый глазной контроль)
rg -n -i "drop\s+table|truncate|delete\s+from\s+\w+\s*;|update\s+\w+\s+set" shared/db_migrations

# Секреты и stream URL в схеме
rg -n -i "password|token|secret|private_key|stream_url|audio_url" shared/db_migrations

# Проверка схемы на применённой БД (пример для локального файла БД; sqlite3 CLI)
sqlite3 app.db "PRAGMA integrity_check; PRAGMA foreign_key_check; SELECT version, name FROM schema_migrations ORDER BY version;"

# Клиент и общий гейт
cd app; flutter test; flutter analyze; cd ..
cargo xtask check-all
```

## Типичные ловушки

- **Отредактировали уже применённую миграцию** → у пользователей с прошлой версией схема отличается; checksum-контроль и parity-тест обязательны.
- **`ALTER TABLE tracks ADD COLUMN x TEXT NOT NULL` без DEFAULT** → ошибка на непустой БД; добавляй `DEFAULT` или nullable-колонку.
- **`DELETE FROM tracks;` / `UPDATE tracks SET …` без `WHERE`** в миграции — молчаливая потеря данных; guard `db-migration-test` должен ловить, ревью — блокировать.
- **`DROP TABLE old` после копирования** — destructive; даже «безопасный» rebuild таблицы в SQLite требует backup и утверждения.
- **Бэкап простым копированием `*.sqlite` при активном WAL** → потеря последних транзакций из `-wal`; используй Backup API/`VACUUM INTO` (или предварительный checkpoint под блокировкой).
- **`PRAGMA foreign_keys` выключен** (по умолчанию в SQLite) → `ON DELETE CASCADE` не работает, `foreign_key_check` находит сирот; включай на каждом соединении Drift/Room.
- **FTS5 без триггеров / с `WITHOUT ROWID` на `tracks`** → поиск не обновляется или падает; проверяй `INSERT/UPDATE/DELETE` на `tracks` в тесте.
- **Разные версии/схемы у Drift и Room** → нативный клиент не открывает БД или теряет данные; parity-тест в `cargo xtask db-migration-test`.
- **Несколько statement'ов без транзакции** → частично применённая миграция; оборачивай целиком.
- **Хранение stream URL в `track_sources.remote_id`** (замаскированный URL) или VPN-секретов в `settings` — нарушение инвариантов; проверяй `rg` и guard-тесты.
- **Забыли Incognito**: запись в `play_history`/`taste_weights` в приватной сессии искажает статистику и «Мою волну» — миграции/триггеры не должны писать историю в этом режиме (контроль на уровне DAO).
- **SQLite-версия на устройстве старше фич** (например, `DROP COLUMN`/FTS5 tokenizer) — проверяй минимальную версию SQLite в целевых Android API 26+ и Windows-сборке; не полагайся на новейший синтаксис без проверки.

## Критерии готовности (Definition of Done)

- [ ] `shared/db_migrations/0001_initial.sql` (или актуальная цепочка миграций) содержит все 13 объектов требуемого набора: `schema_migrations`, `tracks`, `track_sources`, `playlists`, `playlist_tracks`, `favorites`, `play_history`, `taste_weights`, `eq_presets`, `radio_stations`, `settings`, `offline_action_queue`, `tracks_fts` (+ FTS-триггеры), в режиме WAL + FTS5.
- [ ] Новая миграция additive, с следующим номером; ранее выпущенные миграции не изменены; checksum совпадает.
- [ ] Нет destructive DDL (`DROP TABLE`, `TRUNCATE`, `DELETE`/`UPDATE` без `WHERE`, `DROP COLUMN` без утверждения); в трековых таблицах нет stream URL, в `settings` — секретов.
- [ ] Автоматический бэкап перед миграцией (Backup API/`VACUUM INTO`) и восстановление при ошибке реализованы и проверены тестом.
- [ ] `schemaVersion` Drift == версия Room/нативного клиента == max `NNNN`; parity-тест Flutter↔native зелёный.
- [ ] `cargo xtask db-migration-test` зелёный: fresh install, upgrade со всех снапшотов, `integrity_check`, `foreign_key_check`, FTS-поиск, запрещённые конструкции.
- [ ] `flutter test`, `flutter analyze`, `cargo xtask check-all` зелёные; изменение задокументировано в `docs/`.
