# Shared SQLite migrations

`shared/db_migrations/NNNN_name.sql` is the single source of truth for the OmniMusic SQLite schema.
Both clients consume these files:

- Flutter (`app/lib/core/database/`) copies them into app assets at codegen time and executes pending
  migrations inside a transaction after creating a timestamped backup copy of the database.
- Native Android (`app_android_native/`) ships the same files in assets and applies them with the same
  `PRAGMA user_version` protocol.

Rules enforced by `cargo xtask check-all` and `cargo xtask db-migration-test`:

1. File names match `^\d{4}_[a-z0-9_]+\.sql$`, versions are contiguous starting from `0001`.
2. Migrations are append-only. Editing an already released migration requires a new migration instead.
3. Destructive statements (`DROP TABLE`, `TRUNCATE`, `DELETE FROM` without `WHERE`, `ALTER TABLE ... DROP COLUMN`)
   are rejected.
4. Settings: `PRAGMA journal_mode=WAL` is applied by the opener (WAL is persistent), `PRAGMA foreign_keys=ON`
   on every connection.
5. No audio stream URLs in track tables. `radio_stations.stream_url` is the documented radio-contract exception.
6. Every migration set is tested on a fresh database and on every snapshot in `test_snapshots/`.
