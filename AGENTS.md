# AGENTS.md — OmniMusic

Личный кроссплатформенный музыкальный центр для Android 8.0+ (API 26) и Windows 10/11: одно Rust-ядро и два клиента.
Правила обязательны для агентов и людей. Детали — в `docs/` и `.agents/skills/`.

## Стек

- **Ядро:** Rust 1.101 (`rust_core/`, 8 крейтов: `core_models`, `plugin_traits`, `network`, `vpn_engine`, `sources`, `resolver`, `core_api`, `uniffi_bridge`).
- **Клиенты:** Flutter 3.50.3 / Dart 3.14.3 (`app/`: FRB 2.13, `media_kit`, Drift/SQLite WAL+FTS5, `audio_service`, `flutter_secure_storage`) и Kotlin/Compose/Media3 (`app_android_native/`: UniFFI 0.33, пакет `dev.thodstein.omnimusic.core`).
- **Автоматизация:** `tools/xtask` — Rust CLI с алиасом `cargo xtask`; `tools/android/*.ps1` — только локальный dev/adb-раннер.
- **Сеть:** sing-box 1.14.11 только как sidecar (`127.0.0.1:<port>`, mixed inbound), Split-Routing РФ `DIRECT` / ЕС+мир через proxy.

## Источники истины

- Контракты данных: `rust_core/crates/core_models/src/lib.rs` (зеркала FRB в `core_api`, UniFFI в `uniffi_bridge`).
- Схема БД: `shared/db_migrations/NNNN_name.sql` → `cargo xtask codegen` копирует в `app/assets/db_migrations/` и `app_android_native/app/src/main/assets/db_migrations/`.
- Эндпоинты и маршруты: `config/endpoints_override.json`; радио fallback: `assets/radio_stations_fallback.json`.
- Зависимости: `rust_core/Cargo.lock`, `tools/xtask/Cargo.lock`, `app/pubspec.lock`.
- sing-box: `third_party/sing-box/manifest.json` + `third_party/sing-box/v1.14.11/` (SHA-256 закреплены).
- Документы: `PROGRESS.md`, `docs/ARCHITECTURE.md`, `docs/AUDIT_REPORT.md`, `docs/SPRINT_0_1_REPORT.md`, `docs/TOOLCHAIN.md`, `docs/ADR/`.

## Команды (из корня репозитория)

```powershell
cargo xtask check-all          # обязательный гейт: аудиты, миграции, fmt/clippy/test, flutter analyze/test
cargo xtask gms-audit          # GMS-free аудит Android (единственное исключение — декларация Android Auto)
cargo xtask db-migration-test  # миграции на чистой БД и снапшотах старых версий
cargo xtask health-smoke       # живой smoke Deezer/iTunes/LRCLIB/Radio Browser SRV/YTM (--skip-live — локально)
cargo xtask codegen            # FRB + UniFFI + Drift + синхронизация ассетов/миграций/sing-box
cargo xtask build-release --version 0.1.0   # APK arm64-v8a + Windows portable ZIP + latest.json + SHA256SUMS в dist/
cargo xtask apk-size-check     # порог 220 MiB, только arm64-v8a, обязательные .so (--skip-android / --skip-windows)
```

- CI: `.github/workflows/ci.yml` (push/PR → `check-all`) и `.github/workflows/release.yml` (теги `v*` → verify → android/windows → GitHub Release).
- `flutter analyze` и `flutter test` запускай с `--no-pub`, если `flutter pub get` уже выполнялся.

## Жёсткие запреты

1. **Никакого Python** в коде, скриптах, CI и сборке (`.py`, `setup-python`, `pip`). Только Rust, Dart/Flutter, Kotlin, C++ и PowerShell для локального dev/adb.
2. **GMS-free:** запрещены Play Services, Firebase и Google Services plugin. Единственное исключение — `<meta-data android:name="com.google.android.gms.car.application" android:resource="@xml/automotive_app_desc"/>`.
3. **Никаких stream URL треков в БД и `source_hints`:** только `track_sources.remote_id` (CHECK запрещает `://`). Исключение — `radio_stations.stream_url` по контракту радио. `AudioStreamResult` транзиентный.
4. **Секреты только в `flutter_secure_storage`:** запрещены VPN-конфиги, токены и ключи в SQLite, логах, `config/` и артефактах. Не печатать секреты в CI; `*.jks`, `key.properties`, `.env*` не коммитить.
5. **VPN только in-app:** sing-box без TUN/VpnService/root/администратора, inbound строго loopback; не собирать Go внутри Cargo или CI.
6. **Zero-Mock:** никаких фиктивных источников, заглушек и TODO вместо реализации в production-коде; нереализованное честно отмечать в `PROGRESS.md` и отчётах.
7. **Миграции:** только append-only SQL в `shared/db_migrations/`; запрещены `DROP TABLE`, `TRUNCATE`, `DELETE FROM` без `WHERE`, `ALTER TABLE ... DROP COLUMN`; перед миграцией — бэкап БД.
8. **Не трогать** `donors/**`, `reference/**` (read-only, gitignored) и не коммитить `/dist/`, `/target/`, `build/`, `ephemeral/`, keystore.

## Карта каталогов

| Путь                                           | Назначение                                                                                                                             |
| ---------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| `rust_core/`                                   | Cargo workspace ядра; `core_api` — FRB-фасад (`libcore_api`), `uniffi_bridge` — UniFFI-фасад (`omnimusic_uniffi`)                      |
| `app/`                                         | Flutter-клиент: `lib/core` (БД, crash guard, бридж), `lib/audio`, `lib/features/*`, `android/`, `windows/`, `rust_builder/` (cargokit) |
| `app/packages/flutter_secure_storage_windows/` | Локальный патч плагина (убрана зависимость от ATL), подключён через `dependency_overrides`                                             |
| `app_android_native/`                          | Нативный Android-клиент (Kotlin/Compose/Media3/UniFFI)                                                                                 |
| `tools/xtask/`                                 | Rust CLI качества/сборки; `tools/uniffi.toml`; `tools/android/*.ps1`                                                                   |
| `shared/db_migrations/`                        | Единые SQL-миграции и снапшоты (`test_snapshots/v0_empty.sql`)                                                                         |
| `config/`, `assets/`, `third_party/`           | Эндпоинты, радио fallback, закреплённый sing-box                                                                                       |
| `.agents/skills/`                              | Ровно 8 обязательных навыков (проверяет `audit:skills`)                                                                                |
| `docs/`                                        | Аудит, архитектура, ADR, toolchain, отчёт спринта                                                                                      |
| `donors/`, `reference/`                        | Внешние доноры и референсы — только чтение, не в Git                                                                                   |

## Работа с донорами и навыками

- `donors/` (BloomeeTunes, YumaPlayer, Echo, Metrolist, MusicPod, RadioDroid, Transistor, sing-box) и `reference/BodyBuildHealth` — read-only справочники: переносить только идеи и протоколы, без Android/JVM-зависимостей и без копирования кода целиком.
- Перед портированием загрузи навык `donor-porting-extractor`: сначала fixture-тест на реальном ответе, затем Rust-реализация в `rust_core/`.
- Навыки: `rust-ffi-bridge-architect`, `donor-porting-extractor`, `audio-dsp-pipeline-specialist`, `android-auto-media-compliance`, `vpn-split-routing-guard`, `self-hosted-release-ops`, `drift-sqlite-migration-guardian`, `ui-performance-sliver-guard`.
- MCP: `opencode.json` (`filesystem`, `github`, `context7`); adb-раннер: `tools/android/adb-smoke.ps1`, `tools/android/adb-logcat.ps1` (см. `docs/TOOLCHAIN.md`).

## Правила изменений

- Меняешь `core_models` → синхронно обнови `core_api` и `uniffi_bridge`, затем `cargo xtask codegen`.
- Меняешь схему → новая миграция + `cargo xtask codegen` + `cargo xtask db-migration-test`.
- Меняешь workflow, скрипты, зависимости или docs → `cargo xtask check-all` (включая `audit:no-python`, `audit:secrets`, `audit:structure`).
- Не коммить и не пушь без явной просьбы; не откатывай чужие изменения.
