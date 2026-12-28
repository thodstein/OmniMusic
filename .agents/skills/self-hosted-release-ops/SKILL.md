---
name: self-hosted-release-ops
description: "Регламент self-hosted релизов OmniMusic без Python: GitHub Actions release.yml на теги v*, APK arm64-v8a и Windows portable ZIP (EXE внутри), latest.json и SHA256SUMS, keystore-секреты ANDROID_KEYSTORE_BASE64/PASSWORD/KEY_ALIAS/KEY_PASSWORD, ведение config/endpoints_override.json и предрелизные проверки cargo xtask."
---

# Self-Hosted Release Ops (OmniMusic)

## Назначение

Навык описывает полный цикл выпуска релиза OmniMusic из личного репозитория `thodstein/OmniMusic` без Python и без сторонних сторов:

- CI/CD в `.github/workflows/release.yml` по тегам `v*`;
- артефакты: Android APK (`arm64-v8a`, подписанный постоянным keystore), Windows portable ZIP (внутри EXE), манифест `latest.json` с SHA-256 и `SHA256SUMS`;
- горячее обновление эндпоинтов через `config/endpoints_override.json` без пересборки приложения;
- предрелизные проверки через `cargo xtask ...`.

Загружай навык перед изменением `.github/workflows/release.yml`, `tools/xtask/` (команды сборки/релиза), `config/endpoints_override.json`, `assets/radio_stations_fallback.json`, `app/lib/features/updater/`, `rust_core/crates/updater/`, версий в `app/pubspec.yaml`, `app/android/app/build.gradle.kts`, `Cargo.toml`, `rust_core/Cargo.toml`.

## Карта путей

| Путь                                                     | Назначение                                                                                                                                                                               |
| -------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `.github/workflows/release.yml`                          | Единый релизный workflow: триггер `push: tags: ['v*']`, guard секретов, тесты, сборка Android/Windows, подпись/проверка APK, `latest.json`, `SHA256SUMS`, GitHub Release                 |
| `tools/xtask/`                                           | Rust CLI: `codegen`, `check-all`, `health-smoke`, `gms-audit`, `build-release`, `db-migration-test`, `apk-size-check` (запуск из корня через `.cargo/config.toml` как `cargo xtask ...`) |
| `Cargo.toml` (корень)                                    | Workspace `tools/xtask`; алиас `xtask` в `.cargo/config.toml`                                                                                                                            |
| `rust_core/Cargo.toml`                                   | Workspace ядра; версия крейтов синхронизируется с релизом                                                                                                                                |
| `app/pubspec.yaml`                                       | Версия Flutter-приложения (`version: X.Y.Z+N`)                                                                                                                                           |
| `app/android/app/build.gradle.kts`                       | `versionName`, `versionCode`, `signingConfigs`, `abiFilters` (`arm64-v8a`)                                                                                                               |
| `app/lib/features/updater/`, `rust_core/crates/updater/` | Проверка `latest.json`, SemVer-сравнение, загрузка, проверка SHA-256, установка (Android FileProvider / Windows atomic replace)                                                          |
| `config/endpoints_override.json`                         | Горячие эндпоинты/зеркала/заголовки (без секретов!), подтягивается приложением при обновлении                                                                                            |
| `assets/radio_stations_fallback.json`                    | Встроенный fallback-каталог радиостанций; валидируется `health-smoke`                                                                                                                    |
| `third_party/sing-box/v1.14.11/`                         | Прекомпилированный sing-box sidecar (android-arm64, windows-x64) + SHA-256                                                                                                               |
| `artifacts/`                                             | Локальный вывод сборки (игнорируется git: `/artifacts/`, `/dist/`)                                                                                                                       |
| `docs/`                                                  | Release notes, отчёт о проверке подписи/артефактов                                                                                                                                       |

## Инварианты и запреты

1. **Полный запрет Python.** В workflow, `tools/xtask`, скриптах и примерах — только Rust, Dart/Flutter, Kotlin, C++, PowerShell. Запрещены `actions/setup-python`, `pip`, inline-`python`, Python-экшены, а также любые `.py`-файлы в репозитории. Генерация JSON, SHA-256, упаковка и проверки — только `cargo xtask ...` (Rust). `cargo xtask check-all` обязан падать при появлении `.py`-файлов.
2. **Релиз — только по тегу `v*`.** `.github/workflows/release.yml` запускается на `push` тега вида `vX.Y.Z` (SemVer). Ручной запуск (`workflow_dispatch`) — только дополнительный путь с явной версией и публикацией лишь из разрешённой ветки; тег — основной источник версии.
3. **Единая версия.** Тег `vX.Y.Z` должен совпадать с версией в `app/pubspec.yaml`, `Cargo.toml`/`rust_core/Cargo.toml` и Android `versionName`; `versionCode` монотонно растёт (никогда не уменьшается) и вычисляется детерминированно в `tools/xtask`/Gradle. Расхождение версий — блокирующая ошибка сборки.
4. **Артефакты релиза (обязательный набор):**
   - Android APK только `arm64-v8a` (без `armeabi-v7a`, `x86`, `x86_64`), подписанный постоянным релизным keystore;
   - Windows **portable ZIP**, внутри которого лежит EXE (и необходимые DLL/данные по ожидаемой апдейтером структуре);
   - `latest.json` — манифест обновлений с версией, changelog и SHA-256 каждого артефакта;
   - `SHA256SUMS` — контрольные суммы артефактов (APK, ZIP).
5. **Подпись Android — постоянным ключом из GitHub Secrets.** Обязательные секреты: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. Keystore (`*.jks`), `key.properties`, пароли, `.env*` **никогда** не коммитятся и не печатаются в логах. Job сборки APK должен **падать рано** на guard-шаге, если хотя бы один секрет пуст, а не собирать неподписанный APK. После сборки CI обязан проверить подпись (`apksigner verify --print-certs`) и зафиксировать SHA-256 сертификата в `docs/` (следующий релиз должен иметь тот же отпечаток, иначе обновление поверх невозможно).
6. **НИКАКОЙ компиляции Go.** sing-box берётся только из `third_party/sing-box/v1.14.11/...` с проверкой SHA-256; в CI запрещены `go build`, `setup-go` для сборки sing-box и скачивание бинарников в рантайме.
7. **Zero-Mock.** Релиз не собирается с заглушками/фейковыми источниками; `latest.json` и `SHA256SUMS` генерируются из реально собранных файлов, а не вручную.
8. **Неизменяемость релиза.** Опубликованные ассеты и теги не перезаписываются и не удаляются — исправление выпускается новым тегом/патч-версией.
9. **`latest.json` доступен по стабильному URL:** `https://github.com/thodstein/OmniMusic/releases/latest/download/latest.json` (или `https://api.github.com/repos/thodstein/OmniMusic/releases/latest`). Не помечай стабильный релиз как prerelease, иначе GitHub не обновит `latest`.
10. **Секреты не попадают в артефакты и диагностику.** В `config/endpoints_override.json`, `assets/radio_stations_fallback.json`, APK/ZIP и логах CI нет токенов, ключей VPN, паролей.

## Формат `latest.json` и `SHA256SUMS`

`latest.json` (генерируется `cargo xtask build-release`, кладётся в ассеты GitHub Release):

```json
{
  "version": "0.2.0",
  "tag": "v0.2.0",
  "published_at": "2026-12-28T12:00:00Z",
  "changelog": "Краткие изменения релиза…",
  "assets": [
    {
      "name": "OmniMusic-0.2.0-arm64-v8a.apk",
      "platform": "android",
      "arch": "arm64-v8a",
      "url": "https://github.com/thodstein/OmniMusic/releases/download/v0.2.0/OmniMusic-0.2.0-arm64-v8a.apk",
      "size": 0,
      "sha256": "<64 hex>"
    },
    {
      "name": "OmniMusic-0.2.0-windows-x64-portable.zip",
      "platform": "windows",
      "arch": "x86_64",
      "url": "https://github.com/thodstein/OmniMusic/releases/download/v0.2.0/OmniMusic-0.2.0-windows-x64-portable.zip",
      "size": 0,
      "sha256": "<64 hex>"
    }
  ]
}
```

- Клиент (`rust_core/crates/updater` + `app/lib/features/updater/`) скачивает `latest.json`, сравнивает SemVer, показывает changelog, скачивает ассет, сверяет `sha256` и `size` и только затем устанавливает. При несовпадении — удалить загрузку и показать ошибку.
- `SHA256SUMS` — строки формата `<sha256>  <filename>` для APK и ZIP. Проверка без Python:
  ```powershell
  Get-Content SHA256SUMS | ForEach-Object {
    $hash, $file = $_ -split '\s+', 2
    $actual = (Get-FileHash -Algorithm SHA256 ($file.Trim())).Hash.ToLower()
    if ($actual -ne $hash.ToLower()) { throw "SHA-256 mismatch: $file" }
  }
  ```
- Android-обновление: установка подписанного APK через `FileProvider` + `REQUEST_INSTALL_PACKAGES`; подпись должна совпадать с установленной версией (единый keystore). Windows: распаковка portable ZIP, проверка EXE, атомарная замена файлов Rust/PowerShell-хелпером с сохранением локальной SQLite БД и перезапуском.

## Ведение `config/endpoints_override.json`

- Назначение: горячее обновление адресов зеркал/релеев/заголовков (YTM InnerTube, Lossless-релеи, Deezer/iTunes/MusicBrainz, LRCLIB, Radio Browser, SponsorBlock, РФ-парсеры) без пересборки APK/EXE.
- Требования к файлу:
  - валидный JSON с явной версией/датой (`schema_version`, `updated_at`) и секциями по сервисам;
  - только `https://` URL (исключение — локальные адреса для разработки, которых не должно быть в релизном файле);
  - **никаких секретов**, токенов, приватных ключей, UUID, cookies, логинов;
  - значения — только проверенные эндпоинты/зеркала/селекторы, без захардкоженных персональных данных.
- Приложение обязано иметь встроенный fallback: если удалённый `endpoints_override.json` недоступен/невалиден, используются дефолты из кода/бандла; ошибка не должна ломать запуск.
- Любое изменение файла сопровождается прогоном `cargo xtask health-smoke` (валидация `config/endpoints_override.json` и `assets/radio_stations_fallback.json` + живой smoke открытых источников: Deezer Public, iTunes, LRCLIB, Radio Browser SRV, YTM InnerTube).
- Обновление `endpoints_override.json` — отдельный коммит в репозиторий (не требует тега/релиза приложения) и может быть подтянуто кнопкой «Обновить»/при проверке обновлений.

## Пошаговый чек-лист релиза

1. **Код и версия готовы.** Обнови `changelog` в `docs/`/release notes; подними версию синхронно: `app/pubspec.yaml` (`X.Y.Z+N`), `Cargo.toml`, `rust_core/Cargo.toml`, `app/android/app/build.gradle.kts` (`versionName` = `X.Y.Z`, `versionCode` увеличен). Тег будет `vX.Y.Z`.
2. **Локальные гейты (обязательно до тега):**
   ```powershell
   cargo xtask check-all          # clippy, cargo test, flutter analyze, flutter test, скан .py и секретов
   cargo xtask gms-audit          # нет GMS-зависимостей, кроме декларации Android Auto
   cargo xtask db-migration-test  # миграции shared/db_migrations/ на снапшотах старых версий
   cargo xtask health-smoke       # валидация endpoints_override.json/radio fallback + живые источники
   ```
   Плюс проверь отсутствие Python и секретов в workflow/репозитории:
   ```powershell
   rg -n "setup-python|pip install|python[0-9 ]" .github tools config
   rg -n "ANDROID_KEYSTORE|key\.properties|\.jks|vless://|private[_-]?key" .github app/android config shared --glob '!**/build/**'
   ```
   (совпадения в `.github/workflows/release.yml` допустимы только для имён секретов `${{ secrets.* }}` и guard-проверок, не для значений).
3. **Локальная репетиция сборки (если окружение позволяет):**
   ```powershell
   cargo xtask build-release --version X.Y.Z
   cargo xtask apk-size-check
   ```
   Проверь `artifacts/`: APK (`arm64-v8a` only, подписан), Windows portable ZIP (внутри EXE), `latest.json`, `SHA256SUMS`. Сверь хэши и подпись APK (`apksigner verify --print-certs <apk>` из Android build-tools; SHA-256 сертификата совпадает с зафиксированным в `docs/`).
4. **Проверь workflow.** В `.github/workflows/release.yml`:
   - триггер `on: push: tags: ['v*']` (плюс, при необходимости, `workflow_dispatch` с версией);
   - ранний guard: все четыре секрета `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` непусты, иначе job падает до сборки; значения не печатаются;
   - keystore декодируется во временный файл только на раннере и удаляется после сборки; `key.properties` не коммитится;
   - шаги `verify` → `build-android` → `build-windows` → `release` (публикация только при успехе всех сборок);
   - `apksigner verify --print-certs` для APK; проверка наличия EXE внутри ZIP;
   - нет Python-шагов и Go-сборки sing-box;
   - публикация: GitHub Release с ассетами APK, ZIP, `latest.json`, `SHA256SUMS` (не prerelease для стабильных версий).
5. **Пуш тега** (только по явной просьбе пользователя): `git tag vX.Y.Z` + `git push origin vX.Y.Z` → workflow. Дождись зелёных jobs; при падении смотри реальный шаг (`gh run view <id> --log-failed`), исправляй и выпускай новый тег (старый не перезаписывай).
6. **Пост-релизная проверка.** Скачай ассеты из опубликованного релиза и сверь `SHA256SUMS`/`latest.json` (URL `https://github.com/thodstein/OmniMusic/releases/latest/download/latest.json`). Проверь обновление с предыдущей версии на Android (установка поверх, БД сохраняется) и Windows (portable ZIP, атомарная замена, БД сохраняется). Зафиксируй отпечаток сертификата APK и результат в `docs/`.
7. **Хотфикс эндпоинтов без релиза:** измени `config/endpoints_override.json` → `cargo xtask health-smoke` → коммит в основную ветку; приложение подтянет файл при обновлении. При изменении `assets/radio_stations_fallback.json` — новый релиз.

## Команды проверки

```powershell
# Предрелизные гейты (из корня репозитория)
cargo xtask check-all
cargo xtask gms-audit
cargo xtask db-migration-test
cargo xtask health-smoke

# Репетиция релизной сборки и контроль артефактов
cargo xtask build-release --version X.Y.Z
cargo xtask apk-size-check

# Сверка SHA256SUMS без Python
Get-Content SHA256SUMS | ForEach-Object {
  $hash, $file = $_ -split '\s+', 2
  $actual = (Get-FileHash -Algorithm SHA256 ($file.Trim())).Hash.ToLower()
  if ($actual -ne $hash.ToLower()) { throw "SHA-256 mismatch: $file" }
}

# Подпись APK в окружении с Android build-tools
apksigner verify --print-certs "artifacts\OmniMusic-X.Y.Z-arm64-v8a.apk"
```

## Типичные ловушки

- **Python в CI «для JSON/хешей».** Любой вызов интерпретатора Python или `actions/setup-python` — нарушение; всё делает `cargo xtask`.
- **Guard секретов отсутствует** → workflow собирает неподписанный APK или молча падает позже; guard должен быть первым шагом Android-job.
- **Keystore/пароли в логах или в репозитории.** `echo "$ANDROID_KEYSTORE_BASE64"`, закоммиченный `key.properties`, `*.jks` — утечка ключа подписи (критично: позволяет подменить обновление).
- **Разные ключи подписи между релизами** → Android отказывается обновлять поверх; отпечаток сертификата должен быть стабильным и проверяться `apksigner verify --print-certs`.
- **`versionName`/`versionCode` не синхронизированы с тегом** или `versionCode` уменьшился → установка поверх не сработает.
- **APK с лишними ABI** (x86/armeabi-v7a/x86_64) → раздутый APK и провал `apk-size-check`; только `arm64-v8a`.
- **Windows ZIP без EXE/неверная структура** → апдейтер не находит исполняемый файл; проверяй содержимое ZIP в CI.
- **Prerelease-флаг на стабильном релизе** → `/releases/latest` не обновляется, автообновление «не видит» версию.
- **Перезапись ассетов существующего релиза** → ломает контрольные суммы у пользователей; только новый тег.
- **`latest.json` с хэшем, посчитанным до подписи APK** (или после — с неподписанного файла) → SHA-256 не совпадёт при установке; хэш считается по финальным файлам.
- **Секреты/токены в `endpoints_override.json`** или `http://`-URL → утечка/небезопасный канал; только https и без ключей.
- **Сборка Go в CI/`cargo build`** для sing-box — запрещена; только `third_party/sing-box/v1.14.11/`.
- **Релиз с красным `check-all`/`gms-audit`/`db-migration-test`** — недопустим: workflow обязан прогонять тесты до сборки.
- **Ручная правка `latest.json`/`SHA256SUMS`** вместо генерации из реальных артефактов → рассинхрон хэшей.

## Критерии готовности (Definition of Done)

- [ ] `.github/workflows/release.yml` запускается на теги `v*`, не содержит Python и Go-сборки; guard четырёх `ANDROID_*` секретов стоит до сборки; значения секретов не логируются.
- [ ] По тегу собираются: подписанный APK `arm64-v8a` (проверен `apksigner verify --print-certs`, отпечаток стабилен), Windows portable ZIP с EXE внутри, `latest.json` с версией/changelog/SHA-256, `SHA256SUMS`.
- [ ] Версии синхронизированы (тег = `pubspec.yaml` = `Cargo.toml` = `versionName`); `versionCode` монотонно вырос.
- [ ] `latest.json` доступен по стабильному URL; клиент проверяет SHA-256 и корректно обновляется поверх предыдущей версии на Android и Windows с сохранением БД.
- [ ] `config/endpoints_override.json` валиден, без секретов и http-ссылок; `assets/radio_stations_fallback.json` валиден; `cargo xtask health-smoke` пройден.
- [ ] `cargo xtask check-all`, `cargo xtask gms-audit`, `cargo xtask db-migration-test`, `cargo xtask apk-size-check` зелёные перед релизом.
- [ ] Опубликованные ассеты проверены сверкой `SHA256SUMS`; результат и отпечаток сертификата зафиксированы в `docs/`.
