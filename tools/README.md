# tools/ — автоматизация OmniMusic

Здесь живут только нативные инструменты без Python: единый Rust CLI `xtask`, конфиг UniFFI и
PowerShell-помощники для локального `adb`. Все проверки и сборка вызываются из корня репозитория через
`cargo xtask ...` (алиас из `.cargo/config.toml`).

## `tools/xtask` — Rust CLI качества и сборки

| Команда                         | Назначение                                                                                                                                                                                                                                                                                  |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `cargo xtask codegen`           | Синхронизация общих входов (`config/`, `assets/`, `shared/db_migrations/`, `sing-box`) и кодогенерация FRB / Drift / UniFFI Kotlin. Флаги: `--skip-frb`, `--skip-uniffi`, `--skip-drift`, `--skip-sync`.                                                                                    |
| `cargo xtask check-all`         | Полный гейт: аудиты `no-python`, `secrets`, `skills`, `url-policy`, `structure`, `gms-free`; `db:migrations`; валидация health-ассетов; `cargo fmt --check`, `cargo clippy -D warnings`, `cargo test` (root и `rust_core`); `flutter analyze --no-pub`, `flutter test --no-pub`.            |
| `cargo xtask gms-audit`         | Скан Android-манифестов и Gradle на Play Services / Firebase. Разрешена только декларация Android Auto `com.google.android.gms.car.application`. Флаг `--json`.                                                                                                                             |
| `cargo xtask db-migration-test` | Проверка и применение `shared/db_migrations/*.sql` на чистой БД и снапшотах `test_snapshots/*.sql`; запрет destructive SQL; WAL/FTS5/CHECK/`user_version`. Флаг `--verbose`.                                                                                                                |
| `cargo xtask health-smoke`      | Валидация `config/endpoints_override.json` и `assets/radio_stations_fallback.json` + живой smoke Deezer, iTunes, LRCLIB, Radio Browser DNS SRV/API, YTM InnerTube. Флаги: `--skip-live`, `--timeout <сек>`.                                                                                 |
| `cargo xtask build-release`     | Сборка APK `arm64-v8a` и Windows portable ZIP (`omnimusic.exe` + `sing-box.exe`), проверка артефактов, генерация `latest.json` и `SHA256SUMS` в `dist/`. Флаги: `--version`, `--dist`, `--skip-android`, `--skip-windows`, `--pack-only`, `--base-url`, `--repo`, `--notes`.                |
| `cargo xtask apk-size-check`    | Лимит 220 MiB; APK — только `arm64-v8a` и `lib/arm64-v8a/{libcore_api.so,libsingbox.so,libflutter.so}`; Windows ZIP — `omnimusic.exe` + `sing-box.exe`. Флаги: `--apk`, `--windows-zip`, `--max-apk-mb`, `--max-windows-mb`, `--skip-android`, `--skip-windows`, `--allow-missing-singbox`. |

Глобальный флаг `--root <path>` (или переменная `OMNIMUSIC_ROOT`) задаёт корень репозитория, если запуск
не из корня. Подробности по окружению и версиям — `docs/TOOLCHAIN.md`, по архитектуре —
`docs/ARCHITECTURE.md`.

Исходники аудитов: `tools/xtask/src/audits.rs`; команды: `tools/xtask/src/commands/`. Все аудиты покрыты
unit-тестами (`cargo test` в корневом workspace). Слово `python` (а также `pip install`, `setup-python`)
запрещено в `.github/workflows/*.yml|yaml` и скриптах `ps1/sh/cmd/bat/mjs/js/zsh/fish` — это проверяет
`audit_no_python`; сам `tools/xtask` написан на Rust.

## `tools/uniffi.toml`

Конфиг UniFFI для `rust_core/crates/uniffi_bridge`: Kotlin-пакет `dev.thodstein.omnimusic.core`, имя
cdylib `omnimusic_uniffi`. Используется `cargo xtask codegen` (`uniffi-bindgen generate --language kotlin`).

## `tools/android/` — локальные PowerShell-помощники для adb

Только для локальной разработки и проверки на устройстве/эмуляторе. Не входят в APK/EXE, не
используются в CI и не заменяют `cargo xtask`. `adb` берётся из
`$env:ANDROID_HOME\platform-tools\adb.exe`, затем `$env:ANDROID_SDK_ROOT\platform-tools\adb.exe`, затем из
`PATH`.

### `adb-smoke.ps1`

Устанавливает APK (опционально), запускает `MainActivity`, ждёт, снимает `logcat`, ищет
`FATAL EXCEPTION` / `AndroidRuntime` / `OmniMusic` / пакет приложения; сохраняет отфильтрованный лог во
временный каталог и завершается с ненулевым кодом при найденном `FATAL EXCEPTION`.

```powershell
# Устройство/эмулятор уже подключён; APK — из dist/ (см. cargo xtask build-release)
.\tools\android\adb-smoke.ps1 -ApkPath .\dist\omnimusic-0.1.0-android-arm64-v8a.apk

# Только запуск установленного приложения и снятие лога
.\tools\android\adb-smoke.ps1 -NoInstall -WaitSeconds 10

# Конкретное устройство из `adb devices -l`
.\tools\android\adb-smoke.ps1 -Serial <serial> -ApkPath <path.apk>
```

Параметры: `-ApkPath <path>` (установить `-r` перед запуском; если файла нет — ошибка), `-Package`
(по умолчанию `dev.thodstein.omnimusic`), `-Activity` (по умолчанию `.MainActivity`), `-Serial`,
`-WaitSeconds` (по умолчанию 8), `-NoLaunch`, `-NoInstall`, `-LogDir` (по умолчанию
`%TEMP%\OmniMusic-adb`).

### `adb-logcat.ps1`

Снимает и фильтрует `logcat` (по умолчанию — `FATAL EXCEPTION`, `AndroidRuntime`, `OmniMusic` и имя
пакета), умеет очищать буфер, следить в реальном времени и писать в файл.

```powershell
# Последние 400 строк, только релевантные записи
.\tools\android\adb-logcat.ps1 -Lines 400

# Очистить буфер и следить в реальном времени (Ctrl+C — выход)
.\tools\android\adb-logcat.ps1 -Clear -Follow

# Произвольный regex-фильтр и сохранение в файл
.\tools\android\adb-logcat.ps1 -Filter "FATAL EXCEPTION|DevIce|sing-box" -OutputPath .\scratch\logcat.txt

# Полный дамп без фильтра
.\tools\android\adb-logcat.ps1 -All -Lines 200
```

Параметры: `-Serial`, `-Package`, `-Lines` (по умолчанию 400, для `-d -t`), `-All` (без фильтра),
`-Filter <regex>`, `-Clear` (`adb logcat -c`), `-Follow` (потоковый режим), `-OutputPath <file>` (дозапись
UTF-8 в файл).
