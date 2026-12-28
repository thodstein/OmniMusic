# ADR 0003 — Единый источник SQL-миграций `shared/db_migrations/`

- **Статус:** Accepted
- **Дата:** 2026-12-28
- **Контекст:** Flutter-клиент (Drift) и резервный нативный Android-клиент (Room/SQLiteOpenHelper) должны
  работать с одной и той же локальной БД без расхождений схемы. ТЗ требует WAL, FTS5, запрет stream URL
  в треках, бэкап перед миграцией и защиту от destructive-миграций.

## Решение

1. **Канон:** физическая схема описывается только чистыми SQL-файлами
   `shared/db_migrations/NNNN_name.sql` (`^\d{4}_[a-z0-9_]+\.sql$`, версии непрерывны с `0001`).
   Первая миграция — `0001_initial.sql`.
2. **Синхронизация:** `cargo xtask codegen` (и `build-release`) копирует миграции в
   `app/assets/db_migrations/` и `app_android_native/app/src/main/assets/db_migrations/`;
   `audit:structure` в `check-all` падает при рассинхроне копий. `app_database.dart` читает бандл-ассеты и
   применяет их через `PRAGMA user_version` (таблица `schema_migrations` хранит применённые версии).
3. **Параметры БД:** `PRAGMA journal_mode = WAL` (персистентно), `foreign_keys = ON`,
   `synchronous = NORMAL`; все временные метки — Unix epoch миллисекунды. FTS5-таблица `tracks_fts`
   (external content `tracks`) поддерживается триггерами `tracks_ai` / `tracks_ad` / `tracks_au`.
4. **Политика URL:** `tracks` не имеет `stream_url`, `track_sources.remote_id` имеет
   `CHECK (instr(remote_id, '://') = 0)`, `tracks.local_path` запрещает `http%`. Единственное исключение —
   `radio_stations.stream_url` по контракту ТЗ 04. Проверяется `db-migration-test` и `audit_url_policy`.
5. **Миграции только append-only:** запрещены `DROP TABLE`, `TRUNCATE`, `DELETE FROM` без `WHERE`,
   `ALTER TABLE ... DROP COLUMN`; уже выпущенные файлы не редактируются — только новая миграция.
6. **Бэкап перед миграцией:** перед открытием существующей БД (`AppDatabase.backupBeforeOpen`) создаётся
   копия `omnimusic-pre-migration-<utc>.sqlite` (+`-wal`) в каталоге `backups`, хранятся 5 последних
   копий; затем миграции применяются в транзакциях `BEGIN IMMEDIATE`…`COMMIT` с rollback при ошибке.
   В `db-migration-test` бэкап также создаётся перед применением и проверяется `integrity_check`.
7. **Гейт:** `cargo xtask db-migration-test` прогоняет миграции на чистой БД и на всех снапшотах
   `shared/db_migrations/test_snapshots/*.sql` (сейчас `v0_empty.sql`), проверяет `integrity_check`,
   `foreign_key_check`, WAL, `user_version`, наличие таблиц, FTS-триггеры и CHECK-ограничения; входит в
   `check-all`.

## Последствия

- Одна схема для обоих клиентов, предсказуемые обновления, защита данных пользователя.
- Требуется дисциплина: любое изменение схемы — новый файл + `cargo xtask codegen` +
  `cargo xtask db-migration-test` (навык `drift-sqlite-migration-guardian`).
- Генерация типизированного кода Drift (`app_database.g.dart`) — через `dart run build_runner build`
  (часть `cargo xtask codegen`); SQL остаётся источником истины, таблицы Drift используются точечно
  (raw SQL в `AppDatabase`).
- Нативный клиент обязан применять те же файлы и `user_version`-протокол (Спринт 7).

## Альтернативы

- Генерировать миграции только из Drift (`drift_dev schema steps`) — отвергнуто: нативный клиент не
  смог бы использовать ту же схему без дублирования.
- Room-only или Drift-only схема — отвергнуто из-за двух клиентов.
- Хранить только `CREATE TABLE IF NOT EXISTS` без миграций — отвергнуто: невозможно безопасно обновлять
  существующие БД пользователей.
