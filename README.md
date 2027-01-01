# OmniMusic

Персональный кроссплатформенный музыкальный центр для **Android + Windows** с открытым исходным кодом.
Одно Rust-ядро (`rust_core/`) и два клиента: основной Flutter-клиент (`app/`) и резервный нативный
Android-клиент (`app_android_native/`, Kotlin + Compose + Media3 + UniFFI).

> Статус: **0.8.1** — закрытие оставшихся хвостов 0.8.0: реальная отмена активных загрузок
> (уникальный ключ, не конфликтует с прекэшем), MPD `consume` в плеере, авто-синхронизация по
> расписанию/возобновлению с реальным снимком живых таблиц, офлайн-очередью и LWW-применением
> remote-изменений, визуальный редактор Smart-плейлистов (v1) с совместимостью legacy Wave,
> Cast DIAL (список приложений и запуск), native Android TLS/LAN auth UI (UniFFI), LAN-адрес в
> Handoff (не loopback), виджет на главном экране. Экосистема 0.8.0: плагины на JS-песочнице
> (Boa, подпись ed25519, репозиторий), экран «Расширения», Cast/DLNA (SSDP, UPnP AVTransport,
> локальный Range-сервер), Discord RPC (opt-in), MPD-сервер, read-only Clash API в «Диагностике»,
> mDNS-анонс LAN и отзыв устройств, лирика 2.0 (TTML/YRC word-level, караоке, романизация, сдвиг,
> AI-перевод opt-in), очередь загрузок 2.0, полки «В этот день»/«На репите»/«Забытые», бан-лист,
> маркеры глав, импорт M3U/PLS, живые ICY-титры, Canvas-арт, Share Card, онбординг, плотный
> desktop, темы, трей/медиа-клавиши Windows, AlarmManager/QS Tile/TV/native en. Подробности и
> доказательства — [docs/VERIFICATION.md](docs/VERIFICATION.md),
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
