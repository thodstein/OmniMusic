# OmniMusic

Персональный кроссплатформенный музыкальный центр для **Android + Windows** с открытым исходным кодом.
Одно Rust-ядро (`rust_core/`) и два клиента: основной Flutter-клиент (`app/`) и резервный нативный
Android-клиент (`app_android_native/`, Kotlin + Compose + Media3 + UniFFI).

> Статус: **0.7.0** — экосистема и закрытие ограничений: YouTube Music с зеркалами
> Piped/Invidious (`YtmSettings`, таймауты, cooldown, счётчики клиентов в «Диагностике»),
> мастер скробблинга (Last.fm web-auth + парольный fallback, ListenBrainz, AcoustID user key),
> без внешних `ffmpeg`/`fpcalc` (чистый Rust: FLAC→Opus, декод, Chromaprint), TLS `sync_server`
> (`pem`/`self-signed`, HSTS) и SPKI-пиннинг клиентов, LAN-пейринг HMAC + TLS + QR,
> кроссфейд 0–12 с, micro-fade, Smart Pre-cache, Incognito, Smart Autoplay, TTL-кэш поиска,
> бенчмарки 10k и CI-job `bench`, аудит пустых `catch`, автообновления с 0.6.1. Подробности и
> доказательства — в [docs/VERIFICATION.md](docs/VERIFICATION.md),
> [docs/RELEASE_NOTES.md](docs/RELEASE_NOTES.md), [docs/PERFORMANCE.md](docs/PERFORMANCE.md),
> [docs/PLAN_0_5.md](docs/PLAN_0_5.md); честный список ограничений — в [PROGRESS.md](PROGRESS.md).

## Быстрый старт

```powershell
# 1. Обязательный гейт качества (Rust + Flutter + аудиты)
cargo xtask check-all

# 2. Живой smoke открытых источников (Deezer, iTunes, LRCLIB, Radio Browser, YTM InnerTube)
cargo xtask health-smoke

# 2a. Живой smoke воспроизведения: search -> resolve -> первые байты аудиопотока (YTM, каскад, радио)
cargo xtask playback-smoke

# 3. Аудит GMS-free Android и миграций SQLite + офлайн-бенчмарки (10k, бюджеты в docs/PERFORMANCE.md)
cargo xtask gms-audit
cargo xtask db-migration-test
cargo xtask bench --out target/bench-report.json

# 4. Клиенты
cd app; flutter run -d windows
cd app; flutter run -d <android-device>

# 5. Релизная сборка (APK arm64-v8a + Windows portable ZIP), SHA-256 и latest.json
cargo xtask build-release --version 0.4.0
cargo xtask apk-size-check
```

## Структура

| Путь                    | Назначение                                                                                                                                                            |
| ----------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `rust_core/`            | Cargo Workspace: `core_models`, `plugin_traits`, `network`, `vpn_engine`, `sources`, `resolver`, `core_api`, `uniffi_bridge`, а также модули следующих спринтов       |
| `app/`                  | Flutter-клиент (Android API 26+, Windows 10/11 x64), `flutter_rust_bridge` v2, `media_kit`, Drift, `audio_service`                                                    |
| `app_android_native/`   | Резервный нативный Android-клиент (Kotlin, Compose, Media3, UniFFI)                                                                                                   |
| `tools/xtask/`          | Единый Rust CLI автоматизации: `codegen`, `check-all`, `health-smoke`, `playback-smoke`, `gms-audit`, `build-release`, `db-migration-test`, `apk-size-check`, `bench` |
| `benches/`              | Отдельный Cargo-workspace офлайн-бенчмарков ядра и SQLite (`cargo xtask bench`, бюджеты в `docs/PERFORMANCE.md`)                                                      |
| `shared/db_migrations/` | Единые SQL-миграции SQLite (WAL + FTS5) для Flutter и нативного клиента                                                                                               |
| `.agents/skills/`       | 8 специализированных навыков агента                                                                                                                                   |
| `config/`, `assets/`    | Горячие override-эндпоинты и fallback-каталог радиостанций                                                                                                            |
| `third_party/sing-box/` | Прекомпилированный sing-box с закреплённой версией и SHA-256                                                                                                          |
| `docs/`                 | Аудит, архитектура, ADR, отчёты спринтов, план остатка, верификация, релизные заметки, деплой sync-server                                                             |
| `donors/`, `reference/` | Только для чтения; исключены из Git                                                                                                                                   |

## Жёсткие инварианты

- **Никакого Python** в рантайме, скриптах и CI/CD: только Dart/Flutter, Rust, Kotlin (Android glue) и C++ (Windows glue).
- **GMS-free Android**: допускается только декларация Android Auto (`com.google.android.gms.car.application`), никаких Play Services/Firebase зависимостей.
- **In-App SOCKS5 VPN**: sing-box слушает только `127.0.0.1:<port>`, без TUN/VpnService; секреты — в `flutter_secure_storage`.
- **Никаких прямых ссылок на аудиопотоки в БД**: `CanonicalTrack` хранит только `source_hints` (ID источника → remote ID), URL резолвится в рантайме.
- **Zero-Mock**: в production-коде нет фиктивных источников и заглушек; функции поздних спринтов явно обозначены в отчёте и не маскируются под готовые.

## Лицензия

GPL-3.0-or-later. Сторонние компоненты сохраняют собственные лицензии (см. `third_party/` и `THIRD_PARTY_NOTICES.md`).
