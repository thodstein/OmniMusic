# ADR 0004 — Автоматизация без Python: Rust CLI `tools/xtask` (`cargo xtask`)

- **Статус:** Accepted
- **Дата:** 2026-12-28
- **Контекст:** ТЗ 01/03/04 запрещают Python в рантайме, скриптах сборки и CI/CD. Нужны воспроизводимые
  проверки качества, кодогенерация, миграционные тесты, smoke источников и релизная сборка на Rust/
  Flutter/Kotlin. В BodyBuildHealth аналогичную роль играет нативный Rust guard-CLI (`tools/he-verify`).

## Решение

1. Крейт `tools/xtask` — единственный CLI автоматизации; подключается как workspace-член корневого
   `Cargo.toml` и вызывается через алиас `.cargo/config.toml`: `xtask = "run --quiet --package xtask --"`
   (`cargo xtask <command>`). Корень репозитория определяется по `--root`, `OMNIMUSIC_ROOT` или по
   ближайшему предку с `rust_core/Cargo.toml` + `config/endpoints_override.json`.
2. Команды:
   - `codegen` — синхронизация `config/`, `assets/`, миграций, `sing-box` в `app/`; генерация FRB
     (`flutter_rust_bridge_codegen`), Drift (`dart run build_runner build`) и UniFFI Kotlin.
   - `check-all` — полный гейт: аудиты `no-python`, `secrets`, `skills`, `url-policy`, `structure`,
     `gms-free`, `db:migrations`, локальная валидация health-ассетов, `cargo fmt --check`, `cargo clippy
-D warnings`, `cargo test` для корневого workspace и `rust_core`, `flutter analyze --no-pub`,
     `flutter test --no-pub`.
   - `health-smoke` — живой smoke Deezer Public API, iTunes Search API, LRCLIB, Radio Browser DNS SRV
     (`_api._tcp.radio-browser.info`) + API, YTM InnerTube; `--skip-live` — только локальная валидация
     `config/endpoints_override.json` и `assets/radio_stations_fallback.json`.
   - `gms-audit` — скан Android-манифестов/Gradle на GMS/Firebase; допускается только декларация
     `com.google.android.gms.car.application` в `AndroidManifest.xml`.
   - `build-release` — сборка APK `arm64-v8a` и Windows portable ZIP (`omnimusic.exe` + `sing-box.exe`),
     генерация `latest.json` и `SHA256SUMS`; `--pack-only` пересобирает манифест из готовых файлов в
     `dist/`; `--skip-android`/`--skip-windows` для частичных сборок; `--base-url`, `--repo`, `--notes`.
   - `db-migration-test` — см. ADR 0003.
   - `apk-size-check` — лимит 220 MiB, только ABI `arm64-v8a`, обязательные
     `lib/arm64-v8a/{libcore_api.so,libsingbox.so,libflutter.so}`, наличие `omnimusic.exe`/`sing-box.exe`
     в Windows ZIP.
3. **Аудиты — часть кода, а не внешних скриптов:** `tools/xtask/src/audits.rs` с unit-тестами;
   `audit_no_python` сканирует все `.github/workflows/*.yml|yaml` и скрипты с расширениями
   `ps1/sh/cmd/bat/mjs/js/zsh/fish` (запрет `python`, `pip install`, `setup-python`; строка с «no python»
   игнорируется); `audit_secrets` ищет высокоточные шаблоны токенов/ключей (с allow-маркером для публичного
   ключа YTM); `audit_url_policy` запрещает `stream_url` вне `radio_stations` и литералы
   `googlevideo.com/videoplayback` вне фикстур.
4. **CI:** `.github/workflows/ci.yml` и `release.yml` вызывают только `cargo xtask ...`;
   GitHub Actions не содержат Python-шагов. `release.yml` использует `verify` как обязательный гейт.
5. **PowerShell:** допускается только как локальный dev/adb-раннер (`tools/android/adb-smoke.ps1`,
   `adb-logcat.ps1`), не участвует в рантайме приложения или CI и не заменяет xtask; в PowerShell-скриптах
   также запрещены вызовы Python.

## Последствия

- Один инструмент для локальной разработки и CI; проверки типизированы, тестируются `cargo test` и
  переносимы между ОС (основной рантайм — Rust + Flutter).
- Нет JS/Node/Python-зависимостей на горячем пути проверок; `cargo xtask` требует установленного Rust и
  (для части команд) Flutter/Dart/FRB codegen.
- `check-all` намеренно не делает живых сетевых проверок — они вынесены в `health-smoke`.
- Ограничение: `audit_no_python` намеренно консервативен (ловит слово python в workflow-строках), поэтому
  в workflow нельзя упоминать его даже в комментариях; договорённость зафиксирована здесь и в AGENTS.md.

## Альтернативы

- Node/JS-скрипты или `just`/Makefile + PowerShell — отвергнуто: запрет Python не покрывает, но усложняет
  кросс-платформенность и дублирует уже выбранный Rust-стек; BodyBuildHealth-паттерн guard-CLI на Rust
  проверен практикой.
- Python-скрипты «только для CI» — прямо запрещено ТЗ.
- Отдельные shell-скрипты под каждую ОС — отвергнуто: расхождения поведения и сложность поддержки.
