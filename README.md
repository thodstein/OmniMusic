# OmniMusic

Персональный кроссплатформенный музыкальный центр для **Android + Windows** с открытым исходным кодом.
Одно Rust-ядро (`rust_core/`) и два клиента: основной Flutter-клиент (`app/`) и резервный нативный
Android-клиент (`app_android_native/`, Kotlin + Compose + Media3 + UniFFI).

> Статус: **Спринт 0 завершён, Спринт 1 (P0) реализован**: каркас монорепозитория, 8 агентских навыков,
> `cargo xtask`, Rust-ядро с локальным сканером (включая `.cue`), YTM InnerTube, In-App SOCKS5 VPN
> (sing-box sidecar), Flutter-клиент с `media_kit`, Drift SQLite (WAL + FTS5), `crash_guard`, CI/CD.
> Дорожная карта Спринтов 2–7 и точные границы реализации — в [docs/SPRINT_0_1_REPORT.md](docs/SPRINT_0_1_REPORT.md).

## Быстрый старт

```powershell
# 1. Обязательный гейт качества (Rust + Flutter + аудиты)
cargo xtask check-all

# 2. Живой smoke открытых источников (Deezer, iTunes, LRCLIB, Radio Browser, YTM InnerTube)
cargo xtask health-smoke

# 3. Аудит GMS-free Android и миграций SQLite
cargo xtask gms-audit
cargo xtask db-migration-test

# 4. Клиенты
cd app; flutter run -d windows
cd app; flutter run -d <android-device>

# 5. Релизная сборка (APK arm64-v8a + Windows portable ZIP), SHA-256 и latest.json
cargo xtask build-release --version 0.1.0
cargo xtask apk-size-check
```

## Структура

| Путь                    | Назначение                                                                                                                                                      |
| ----------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `rust_core/`            | Cargo Workspace: `core_models`, `plugin_traits`, `network`, `vpn_engine`, `sources`, `resolver`, `core_api`, `uniffi_bridge`, а также модули следующих спринтов |
| `app/`                  | Flutter-клиент (Android API 26+, Windows 10/11 x64), `flutter_rust_bridge` v2, `media_kit`, Drift, `audio_service`                                              |
| `app_android_native/`   | Резервный нативный Android-клиент (Kotlin, Compose, Media3, UniFFI)                                                                                             |
| `tools/xtask/`          | Единый Rust CLI автоматизации: `codegen`, `check-all`, `health-smoke`, `gms-audit`, `build-release`, `db-migration-test`, `apk-size-check`                      |
| `shared/db_migrations/` | Единые SQL-миграции SQLite (WAL + FTS5) для Flutter и нативного клиента                                                                                         |
| `.agents/skills/`       | 8 специализированных навыков агента                                                                                                                             |
| `config/`, `assets/`    | Горячие override-эндпоинты и fallback-каталог радиостанций                                                                                                      |
| `third_party/sing-box/` | Прекомпилированный sing-box с закреплённой версией и SHA-256                                                                                                    |
| `docs/`                 | Отчёт аудита, архитектура, ADR, отчёт Спринта 0–1                                                                                                               |
| `donors/`, `reference/` | Только для чтения; исключены из Git                                                                                                                             |

## Жёсткие инварианты

- **Никакого Python** в рантайме, скриптах и CI/CD: только Dart/Flutter, Rust, Kotlin (Android glue) и C++ (Windows glue).
- **GMS-free Android**: допускается только декларация Android Auto (`com.google.android.gms.car.application`), никаких Play Services/Firebase зависимостей.
- **In-App SOCKS5 VPN**: sing-box слушает только `127.0.0.1:<port>`, без TUN/VpnService; секреты — в `flutter_secure_storage`.
- **Никаких прямых ссылок на аудиопотоки в БД**: `CanonicalTrack` хранит только `source_hints` (ID источника → remote ID), URL резолвится в рантайме.
- **Zero-Mock**: в production-коде нет фиктивных источников и заглушек; функции поздних спринтов явно обозначены в отчёте и не маскируются под готовые.

## Лицензия

GPL-3.0-or-later. Сторонние компоненты сохраняют собственные лицензии (см. `third_party/` и `THIRD_PARTY_NOTICES.md`).
