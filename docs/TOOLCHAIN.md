# OmniMusic — окружение разработки и инструменты (Toolchain)

- **Обновлено:** 2026-12-28 (Спринт 0–1)
- **Подробности по архитектуре:** `docs/ARCHITECTURE.md`; по проверкам — `docs/SPRINT_0_1_REPORT.md`.

## 1. Версии

| Компонент           | Версия / примечание                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| ------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Rust                | 1.101 (канал `stable` в `rust-toolchain.toml`, profile `minimal`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| Cargo               | 1.101                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| Flutter / Dart      | 3.50.3 / 3.14.3                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| JDK                 | 21 (Temurin в CI; Gradle target Java 17)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| Android SDK         | `platforms;android-36`, `build-tools;36.0.0`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| Android NDK         | 28.2.13676358 (`app/android/app/build.gradle.kts`: `ndkVersion`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| Android min/target  | minSdk 26 (Android 8.0), targetSdk/compileSdk 36                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| Rust Android target | `aarch64-linux-android` (только arm64-v8a)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| cargo-ndk           | 4.1.2 (CI; `--locked`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| flutter_rust_bridge | 2.13.0 (crate `=2.13.0`, CLI `2.13.0`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| UniFFI              | 0.33 (crate `uniffi_bridge`, `libomnimusic_uniffi`; Kotlin-пакет `dev.thodstein.omnimusic.core`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| sing-box            | 1.14.11 (закреплённые бинарники, см. `third_party/sing-box/manifest.json`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| Rust-крейты (ядро)  | `reqwest 0.12` (rustls-tls, socks, gzip), `tokio 1`, `serde/serde_json 1`, `thiserror 2`, `lofty 0.22`, `sha2 0.10`, `url 2`, `uuid 1`, `walkdir 2`, `base64 0.22`                                                                                                                                                                                                                                                                                                                                                                                                            |
| xtask               | `clap 4.6`, `anyhow 1`, `rusqlite 0.44` (bundled), `hickory-resolver 0.24`, `zip 2`, `chrono 0.4`, `regex 1`, `tempfile 3`, `hex 0.4`, `reqwest 0.12` (blocking, rustls), `walkdir 2`                                                                                                                                                                                                                                                                                                                                                                                         |
| Flutter-пакеты      | `flutter_rust_bridge 2.13.0`, `drift ^2.36.0`, `sqlite3 ^3.9.4`, `sqlite3_flutter_libs 0.6.0+eol`, `media_kit ^1.2.6`, `media_kit_video ^2.0.1`, `media_kit_libs_video ^1.0.7`, `audio_service ^0.18.19`, `audio_service_win ^0.1.1`, `audio_session ^0.2.4`, `smtc_windows ^1.1.0`, `flutter_secure_storage ^11.2.0` (+ локальный патч Windows), `flutter_riverpod ^3.5.0`, `go_router ^18.2.1`, `file_picker ^13.6.3`, `path_provider ^2.1.7`, `path ^1.9.1`, `uuid ^4.7.0`, `material_ui ^1.1.0`; dev: `drift_dev ^2.36.0`, `build_runner ^2.17.2`, `flutter_lints ^6.0.0` |

Точные версии — в `app/pubspec.lock`, `rust_core/Cargo.lock`, `tools/xtask/Cargo.lock`, `Cargo.lock`.

## 2. Установка (Windows)

```powershell
# Rust
rustup toolchain install stable --profile minimal
rustup component add rustfmt clippy
rustup target add aarch64-linux-android

# Flutter 3.50.3 — установить SDK и добавить <flutter>\bin в PATH
flutter --version          # ожидается 3.50.3 / Dart 3.14.3
flutter doctor

# Инструменты кодогенерации/кросс-компиляции
cargo install cargo-ndk --version 4.1.2 --locked
cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked

# JDK 21 (пример через winget; подойдёт любой JDK 21 и JAVA_HOME)
winget install EclipseAdoptium.Temurin.21.JDK

# Android SDK (cmdline-tools) — затем:
sdkmanager "platform-tools" "platforms;android-36" "build-tools;36.0.0" "ndk;28.2.13676358"
sdkmanager --licenses

# Переменные окружения (пример)
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
$env:ANDROID_NDK_HOME = "$env:ANDROID_HOME\ndk\28.2.13676358"
```

Также нужны Visual Studio Build Tools (Desktop development with C++ для Windows-сборки Flutter) и Git.
UniFFI bindgen отдельно не устанавливается: используется бинарь `uniffi-bindgen` внутри workspace
(`cargo run -p uniffi_bridge --bin uniffi-bindgen`).

## 3. Команды `cargo xtask`

Алиас объявлен в `.cargo/config.toml`: `xtask = "run --quiet --package xtask --"`. Корень репозитория
определяется автоматически (или `--root <path>` / переменная `OMNIMUSIC_ROOT`).

| Команда                         | Что делает                                                                                                                                                                                                                                                                                                            | Флаги                                                                                                                                                                                                         |
| ------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `cargo xtask codegen`           | Синхронизирует `config/endpoints_override.json`, `assets/radio_stations_fallback.json`, `shared/db_migrations/*.sql` в `app/assets/…` и `app_android_native/app/src/main/assets/db_migrations/`, кладёт `sing-box` Android → `jniLibs/arm64-v8a/libsingbox.so`; генерирует FRB, Drift (`build_runner`), UniFFI Kotlin | `--skip-frb`, `--skip-uniffi`, `--skip-drift`, `--skip-sync`                                                                                                                                                  |
| `cargo xtask check-all`         | Полный гейт: аудиты `no-python`, `secrets`, `skills`, `url-policy`, `structure`, `gms-free`; `db:migrations`; локальная валидация health-ассетов; `cargo fmt --check`, `cargo clippy -D warnings`, `cargo test` (root + `rust_core`); `flutter analyze --no-pub`, `flutter test --no-pub`                             | —                                                                                                                                                                                                             |
| `cargo xtask gms-audit`         | Поиск GMS/Play Services/Firebase в Android-манифестах/Gradle; разрешена только строка `com.google.android.gms.car.application` в `AndroidManifest.xml`                                                                                                                                                                | `--json`                                                                                                                                                                                                      |
| `cargo xtask db-migration-test` | Проверка и применение миграций на чистой БД и снапшотах `test_snapshots/*.sql`; запрет destructive SQL; FTS5/CHECK/WAL/user_version                                                                                                                                                                                   | `--verbose`                                                                                                                                                                                                   |
| `cargo xtask health-smoke`      | Живой smoke: Deezer Public API, iTunes Search API, LRCLIB, Radio Browser DNS SRV + API, YTM InnerTube; всегда валидирует локальные JSON                                                                                                                                                                               | `--skip-live`, `--timeout <сек, по умолчанию 12>`                                                                                                                                                             |
| `cargo xtask playback-smoke`    | Живой smoke воспроизведения (запускает `core_api` example `playback_probe`): YTM search → resolve → HTTP 206 + байты аудио + magic; каталог → каскад → байты аудио; радио → байты аудио; опционально через loopback-прокси sidecar                                                                                    | `--query <строка>`, `--socks-port <порт>`                                                                                                                                                                     |
| `cargo xtask build-release`     | Собирает `dist/omnimusic-<ver>-android-arm64-v8a.apk` (`flutter build apk --release --target-platform android-arm64 --split-per-abi`) и `dist/omnimusic-<ver>-windows-x64.zip` (`flutter build windows --release` + `sing-box.exe`), проверяет их, пишет `latest.json` и `SHA256SUMS`                                 | `--version <X.Y.Z>` (иначе `GITHUB_REF_NAME`/`pubspec.yaml`), `--dist <dir>` (default `dist`), `--skip-android`, `--skip-windows`, `--pack-only`, `--base-url <url>`, `--repo <owner/name>`, `--notes <file>` |
| `cargo xtask apk-size-check`    | Лимит 220 MiB; APK только `arm64-v8a`, обязательны `lib/arm64-v8a/{libcore_api.so,libsingbox.so,libflutter.so}`; Windows ZIP содержит `omnimusic.exe` и `sing-box.exe`                                                                                                                                                | `--apk <path>`, `--windows-zip <path>`, `--max-apk-mb <N>`, `--max-windows-mb <N>`, `--skip-android`, `--skip-windows`, `--allow-missing-singbox` (только локальная отладка)                                  |

Примечания:

- `check-all` намеренно **не** делает живых сетевых проверок; для них — `health-smoke` (живой),
  `health-smoke --skip-live` (локальные JSON) и `playback-smoke` (реальные байты аудиопотока).
- `build-release` перед сборкой вызывает синхронизацию общих входов (`codegen::sync_generated_inputs`).
- `--pack-only` не запускает Flutter-сборки, но проверяет наличие и корректность обоих артефактов в
  `dist/` (без `--skip-*`) и заново формирует `latest.json`/`SHA256SUMS` из финальных файлов.

### Типовые последовательности

```powershell
# Полный локальный гейт
cargo xtask check-all
cargo xtask gms-audit
cargo xtask db-migration-test
cargo xtask health-smoke

# Кодогенерация после изменения контрактов/схемы/ассетов
cargo xtask codegen
cargo xtask check-all

# Локальная репетиция релиза (Windows + Android)
cargo xtask build-release --version 0.1.0
cargo xtask apk-size-check
```

## 4. Flutter-клиент: Windows

```powershell
cd app
flutter pub get
flutter run -d windows
```

### Трюк с junction'ами для Windows-плагинов (без Developer Mode)

В локальном окружении без включённого Developer Mode Flutter не может создать symlink'и для Windows-
плагинов, и `flutter build windows` падает на отсутствующем `app/windows/flutter/ephemeral/.plugin_symlinks/<plugin>`.
Обход — **junction'ы** (создаются без прав администратора), указывающие на корень плагина из pub cache.
`app/windows/flutter/ephemeral/` игнорируется Git, повторять после `flutter clean` / неудачного `pub get`:

```powershell
$app = "D:\OmniMusic\app"
$links = Join-Path $app "windows\flutter\ephemeral\.plugin_symlinks"
New-Item -ItemType Directory -Force -Path $links | Out-Null
$deps = Get-Content (Join-Path $app ".flutter-plugins-dependencies") -Raw | ConvertFrom-Json
foreach ($p in $deps.plugins.windows) {
    $target = ($p.path -replace '\\\\', '\').TrimEnd('\')
    $link = Join-Path $links $p.name
    if (-not (Test-Path -LiteralPath $link)) {
        New-Item -ItemType Junction -Path $link -Target $target | Out-Null
    }
}
```

Текущий набор Windows-плагинов (11 junction'ов): `audio_service_win`, `flutter_secure_storage_windows`
(локальный путь `app\packages\flutter_secure_storage_windows`), `jni`, `media_kit_libs_windows_video`,
`media_kit_video`, `omnimusic_rust_builder` (`app\rust_builder`), `package_info_plus`,
`path_provider_windows`, `smtc_windows`, `wakelock_plus`, `windows_file_picker`. В CI (`windows-latest`)
Developer Mode доступен, symlink'и создаются штатно.

### Локальный патч `flutter_secure_storage_windows`

`app/pubspec.yaml` переопределяет пакет на `app/packages/flutter_secure_storage_windows` (вендорная копия
4.2.2): upstream использовал ATL-макросы `CA2W`/`CW2A` (`atlstr.h`), которых нет в Visual Studio Build
Tools без компонента C++ ATL. Патч заменяет их на `MultiByteToWideChar`/`WideCharToMultiByte` без
изменения формата хранения (Windows Credential Manager + `*.secure`). Детали — в
`app/packages/flutter_secure_storage_windows/OMNIFORGE_PATCH.md`. При обновлении
`flutter_secure_storage` проверить, исправлено ли это в upstream, и убрать override при необходимости.

## 5. Flutter-клиент: Android (локально)

Требования: `ANDROID_HOME`, `ANDROID_NDK_HOME`, JDK 21, Rust target `aarch64-linux-android`, Flutter 3.50.3.

```powershell
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
$env:ANDROID_NDK_HOME = "$env:ANDROID_HOME\ndk\28.2.13676358"
cd app
flutter pub get
flutter run -d <device-id>
# или релизная сборка (собрана будет только arm64-v8a через --split-per-abi):
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

- `app/android/gradle.properties` уже содержит `kotlin.incremental=false` — обход блокировок
  Kotlin incremental cache на Windows.
- Rust-библиотека `libcore_api.so` собирается автоматически `cargokit` (`app/rust_builder/`) в рамках
  Gradle-сборки; `libsingbox.so` кладётся в `app/android/app/src/main/jniLibs/arm64-v8a/` командой
  `cargo xtask codegen` (файл игнорируется Git) и упаковывается с `useLegacyPackaging = true`.
- Подпись: `app/android/app/build.gradle.kts` читает `app/android/key.properties` (`storeFile`,
  `storePassword`, `keyAlias`, `keyPassword`); `storeFile=release-keystore.jks` разрешается относительно
  `app/android/app/`. Без `key.properties` release-сборка подписывается debug-ключом (только для локальной
  отладки, не для релиза). `key.properties` и `*.jks` — в `.gitignore`.
- Полная локальная сборка релизных артефактов: `cargo xtask build-release --version 0.1.0` (или
  `--skip-windows` / `--skip-android`).

## 6. Keystore и секреты CI (GitHub Actions)

Release-сборка APK в `.github/workflows/release.yml` требует 4 секрета репозитория
(`Settings → Secrets and variables → Actions`):

| Секрет                      | Значение                                  |
| --------------------------- | ----------------------------------------- |
| `ANDROID_KEYSTORE_BASE64`   | Base64 от файла `.jks` релизного keystore |
| `ANDROID_KEYSTORE_PASSWORD` | Пароль хранилища (`storePassword`)        |
| `ANDROID_KEY_ALIAS`         | Алиас ключа (`keyAlias`)                  |
| `ANDROID_KEY_PASSWORD`      | Пароль ключа (`keyPassword`)              |

Создание значения base64 (PowerShell):

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes("release-keystore.jks")) | Set-Clipboard
gh secret set ANDROID_KEYSTORE_BASE64 --repo <owner>/OmniMusic
# остальные три секрета — так же через gh secret set (значение не печатать в лог/файл в репозитории)
```

Как использует workflow (`android` job):

1. Guard-шаг проверяет, что все четыре переменные окружения непусты (значения **не** выводятся; guard
   использует `env`, а не `secrets.*` в `if:`), и падает до установки тяжёлых инструментов.
2. Keystore декодируется в `app/android/app/release-keystore.jks`, создаётся
   `app/android/key.properties` (`storeFile=release-keystore.jks`, пароли/алиас из env), права `600`.
3. `cargo xtask build-release --version "$VERSION" --skip-windows --dist dist`.
4. Подпись проверяется: `"$ANDROID_HOME/build-tools/36.0.0/apksigner" verify --print-certs <apk>`.
5. `cargo xtask apk-size-check --skip-windows`; затем `cargo xtask build-release --pack-only` в job
   `release` пересобирает `latest.json`/`SHA256SUMS` из финальных APK/ZIP.
6. Шаг `if: always()` удаляет `release-keystore.jks` и `key.properties` с раннера.

Правила: `*.jks`, `key.properties`, `.env*` никогда не коммитить (запрещено и в `opencode.json`);
отпечаток сертификата (SHA-256 из `apksigner`) должен быть неизменным между релизами, иначе Android не
установит APK поверх; новые секреты не добавлять в `config/endpoints_override.json` или логи.

## 7. MCP-инструменты и локальный adb-раннер

`opencode.json` в корне:

- **permissions:** запрет редактирования `donors/**`, `reference/**`, `.env*` (кроме `.env.example`),
  `**/*.jks`, `**/key.properties`, `**/*.keystore`; `git commit`/`git push` требуют подтверждения;
  `git reset --hard`, `git clean -fd` запрещены.
- **MCP `filesystem`** — локальный `npx -y @modelcontextprotocol/server-filesystem D:\OmniMusic`.
- **MCP `github`** — локальный `npx -y @modelcontextprotocol/server-github`, токен берётся из переменной
  окружения `GITHUB_PERSONAL_ACCESS_TOKEN` (плейсхолдер `{env:GITHUB_PERSONAL_ACCESS_TOKEN}`); токен
  задаётся в окружении пользователя, не в файлах репозитория.
- **MCP `context7`** — remote `https://mcp.context7.com/mcp` (актуальная документация крейтов/пакетов).

Формат конфига — OpenCode `mcp.servers`: локальные серверы `"type": "local"` с `"command"` (на Windows
через `cmd /c npx -y ...`), удалённый — `"type": "remote"` с `"url"`; `permissions` — массив записей
`{action, resource, effect}`.

**Нативный adb/PowerShell раннер** (только локальная разработка; не входит в APK/EXE и CI; не заменяет
`cargo xtask`; в скриптах нет Python):

```powershell
# Smoke: adb devices → (опционально) install -r APK → am start → logcat → поиск FATAL EXCEPTION/OmniMusic
.\tools\android\adb-smoke.ps1 -ApkPath .\dist\omnimusic-0.1.0-android-arm64-v8a.apk

# Только лог-фильтр (FATAL EXCEPTION / AndroidRuntime / OmniMusic / пакет), опционально follow и файл
.\tools\android\adb-logcat.ps1 -Lines 400 -OutputPath .\scratch\device-logcat.txt
.\tools\android\adb-logcat.ps1 -Clear -Follow
```

- `adb` ищется в `$env:ANDROID_HOME\platform-tools\adb.exe`, затем `$env:ANDROID_SDK_ROOT\platform-tools\adb.exe`,
  затем в `PATH`. Параметры: `-Serial <id>`, `-Package dev.thodstein.omnimusic`,
  `-Activity .MainActivity`, `-ApkPath`, `-WaitSeconds`, `-NoLaunch`, `-LogDir`.
- `adb-logcat.ps1`: `-All` (без фильтра), `-Filter <regex>`, `-Clear`, `-Follow`, `-Lines`, `-OutputPath`.

## 8. CI/CD workflows

- **`.github/workflows/ci.yml`** — `push` в `main`, `pull_request`, `workflow_dispatch`;
  `permissions: contents: read`; job `check-all` на `ubuntu-latest`: apt-пакеты для сборки
  (`clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libsqlite3-dev`), Rust stable
  (rustfmt, clippy), кеш Rust/Pub, Flutter 3.50.3, `flutter pub get`, `cargo xtask check-all`,
  `cargo xtask gms-audit`.
- **`.github/workflows/release.yml`** — `push` тегов `v*` + `workflow_dispatch` (`version`, `publish`,
  по умолчанию `false`); `permissions: contents: write`; `concurrency: release-<ref>`;
  jobs `verify` (гейт) → `android` + `windows` → `release` (только тег или `publish == true`):
  скачивает оба артефакта в `dist/`, запускает `build-release --pack-only` с `--base-url` и `--repo`,
  проверяет `apk-size-check`, создаёт/обновляет GitHub Release через `gh` (`GH_TOKEN: ${{ github.token }}`)
  и загружает `dist/*`.
- Версия: тег `vX.Y.Z` → `X.Y.Z`; при `workflow_dispatch` используется `inputs.version`, иначе версия из
  `app/pubspec.yaml` (без `+build`). `build-release --version` валидирует SemVer.
- Python-шагов и слова `python` в workflow нет (проверяется `audit_no_python`); `gh`, `base64`, `sed`,
  `apksigner`, `sdkmanager` — штатные инструменты ubuntu-раннера.

## 9. Диагностика проблем

| Симптом                                                                     | Причина / решение                                                                                                                                                                                                                   |
| --------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `flutter build windows`: отсутствуют плагины в `ephemeral/.plugin_symlinks` | Нет Developer Mode → создать junction'ы (раздел 4) после `flutter pub get`.                                                                                                                                                         |
| `error C1083: atlstr.h: No such file or directory`                          | Не подключён локальный патч `flutter_secure_storage_windows` (`dependency_overrides` в `app/pubspec.yaml`).                                                                                                                         |
| Kotlin daemon / incremental cache lock на Windows                           | `kotlin.incremental=false` уже в `app/android/gradle.properties`; при необходимости `flutter clean` и удалить `.gradle`.                                                                                                            |
| `sing-box binary not found`                                                 | Windows: `sing-box.exe` рядом с `omnimusic.exe` или `OMNIMUSIC_SINGBOX_BIN`; Android: `libsingbox.so` в `jniLibs` (сделать `cargo xtask codegen`) и путь из `nativeLibraryDir`; dev-fallback — `third_party/sing-box/v1.14.11/...`. |
| `adb` не найден                                                             | Задать `ANDROID_HOME`/`ANDROID_SDK_ROOT` или добавить `platform-tools` в `PATH`.                                                                                                                                                    |
| Release APK не обновляется поверх установленного                            | Другой keystore/пароль или `versionCode` не вырос; проверить `apksigner verify --print-certs` и секреты CI.                                                                                                                         |
| `audit:structure` / `db:migrations` падает на `app_android_native`          | Нативный клиент в разработке (другой агент): проверить `settings.gradle.kts` и синхронизировать ассеты/миграции через `cargo xtask codegen`.                                                                                        |
| `check-all` падает на `audit:no-python`                                     | В `.github/workflows/*.yml` или скрипте есть слово `python`/`pip install`/`setup-python` (даже в комментарии).                                                                                                                      |
| `audit:structure`: `out of sync` для ассетов/миграций                       | Запустить `cargo xtask codegen`.                                                                                                                                                                                                    |
| `cargo xtask codegen` без FRB                                               | Установить `flutter_rust_bridge_codegen 2.13.0` (или `--skip-frb` для только синхронизации).                                                                                                                                        |

## 10. Чек-лист перед пушем/релизом

1. `cargo xtask check-all` — зелёный (включая `audit:no-python`, `audit:secrets`, `audit:structure`, Flutter).
2. `cargo xtask gms-audit` — без запрещённых GMS/Firebase ссылок.
3. `cargo xtask health-smoke` — локальные ассеты валидны + живые источники доступны (или `--skip-live`
   в офлайн-среде; живой прогон обязателен перед релизом).
4. При изменении схемы — новая миграция и `cargo xtask db-migration-test`.
5. Для релиза: версия синхронизирована (`tag vX.Y.Z` = `app/pubspec.yaml` = Cargo-версии), секреты
   Android-подписи заданы, отпечаток сертификата стабилен; артефакты и `latest.json`/`SHA256SUMS`
   проверены; `docs/RELEASE_NOTES.md` (если есть) актуален.

## 11. Изменения Спринтов 2–7 (toolchain)

- **Rust workspace:** 17 крейтов (`meta_aggregator`, `dsp`, `downloader`, `lyrics`, `wave_engine`,
  `radio_engine`, `chords_provider`, `sync_engine`, `updater` добавлены к 8 базовым); отдельный
  крейт `sync_server/` (axum + rusqlite + tokio) проверяется шагами
  `rust:{fmt,clippy,test} (sync_server)`.
- **UniFFI:** `cargo xtask codegen --skip-frb --skip-drift` перегенерирует
  `app_android_native/.../core/omnimusic_uniffi.kt`; для Android `.so` собирается командой
  `cargo ndk -t arm64-v8a -P 26 -o app_android_native/app/src/main/jniLibs build
--manifest-path rust_core/Cargo.toml -p uniffi_bridge --release`.
- **Нативный Android:** `.\gradlew.bat :app:testDebugUnitTest :app:assembleDebug` (8 JVM-тестов:
  `CatalogAndMediaIdTest` 5 + `MigrationScriptTest` 3). `MigrationScriptTest` проверяет SQL-сплиттер
  с триггерами и побайтовую синхронизацию `shared/db_migrations/*.sql` с native-ассетами.
- **Flutter:** 22 теста (`database_test`, `controllers_test`, `widget_test`, `sprint_2_7_test`,
  `navigation_test`); `flutter analyze --no-pub` и `flutter test --no-pub` входят в `check-all`.
- **`check-all`:** 19 шагов (добавлены `rust:{fmt,clippy,test} (sync_server)` и расширенные
  `audit:*`).

## 12. Доработки 2026-12-29 (toolchain)

- **Flutter:** 35 тестов; добавлены `followup_test.dart` (10 тестов: миграция 0003 и repo,
  настройки/Eco, анализ `track_features`, ducking/smart pause/sleep/lyrics, Android Auto browse
  tree, импорт/главы/теги/QR/intents, радио ICY/распознавание/будильники, LAN/sync/clips,
  VPN-прокси для media_kit, AutoEQ-кэш/preset) и `followup_ui_test.dart` (3 widget-теста:
  `Ctrl+K`, Car Mode/Pocket Lock, lyrics panel).
- **Rust:** `cargo test --manifest-path rust_core/Cargo.toml --workspace` — 17 крейтов + новые
  тесты FFT/анализа/тегов/QR/fpcalc/AcoustID/UDP discovery; `sync_server` — 6 unit + 15 integration.
- **Нативный Android:** `.github/workflows/ci.yml` job `native-android` (JDK 21, NDK 28.2,
  `cargo ndk`, `gradlew :app:testDebugUnitTest :app:assembleDebug`); локальные JVM-тесты —
  `CatalogAndMediaIdTest`, `MigrationScriptTest` (v1–v3), `NativeParsersTest`.
- **Внешние утилиты:** `ffmpeg` (FLAC→Opus, анализ не-WAV/спектр), `fpcalc` + AcoustID key
  (распознавание радио) — проверяются через `settings-ffmpeg-status`/`downloads-ffmpeg-status`
  и явные ошибки; секреты только в secure storage.
- **sync_server:** rate limiting и security headers; деплой — `docs/SYNC_SERVER_DEPLOY.md`.
