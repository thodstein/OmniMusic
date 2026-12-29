# OmniMusic — журнал верификации

Обновлено: 2026-12-29.

## 1. Локальные гейты

| Проверка         | Команда                                                                                                               | Результат                                                                               |
| ---------------- | --------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------- |
| Полный гейт      | `cargo xtask check-all`                                                                                               | 19/19 PASS (36 Flutter-тестов, все Rust-крейты)                                         |
| Миграции         | `cargo xtask db-migration-test`                                                                                       | 3 миграции, 2 снапшота, 0 issues                                                        |
| GMS-free         | `cargo xtask gms-audit`                                                                                               | PASS                                                                                    |
| Rust fmt/clippy  | `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings` (rust_core, xtask, sync_server) | PASS                                                                                    |
| Flutter analyze  | `flutter analyze --no-pub`                                                                                            | No issues found                                                                         |
| Flutter tests    | `flutter test --no-pub`                                                                                               | 36 тестов (`followup_test.dart` 11, `followup_ui_test.dart` 3, включая bulk 10k треков) |
| `sync_server`    | `cargo test --manifest-path sync_server/Cargo.toml`                                                                   | 6 unit + 16 integration PASS                                                            |
| Нативный Android | `gradlew :app:testDebugUnitTest :app:assembleDebug`                                                                   | см. раздел 3                                                                            |

Итоговый `cargo xtask check-all` (2026-12-29): **19/19 PASS**; `flutter test`: 36 тестов;
`rust_core` workspace: все крейты/тесты PASS; `sync_server`: 6 unit + 16 integration PASS;
`xtask`: 17 тестов PASS.

## 2. Живой health-smoke (2026-12-29)

Команда: `cargo xtask health-smoke` (без `--skip-live`).

```text
local validation: endpoints_override.json + radio_stations_fallback.json OK

source                       state        ms  detail
--------------------------------------------------------------------------------------
Deezer Public API            OK          839  data items: 1
iTunes Search API            OK          808  resultCount: 1
LRCLIB                       OK          710  track: One More Time; syncedLyrics: true
Radio Browser DNS SRV + API  OK        35956  SRV targets: 2; stations: 70466
YouTube Music InnerTube      BLOCK      8005  недоступен напрямую в текущей сети (нужен встроенный VPN)
health-smoke: live checks passed; 1 source(s) unreachable directly (expected behind regional block — route via the in-app VPN)
```

## 3. Нативный Android-клиент

- `cargo ndk -t arm64-v8a -P 26 ... uniffi_bridge --release` пересобирает
  `libomnimusic_uniffi.so` из текущего Rust-ядра (файл в `jniLibs` gitignored, собирается CI/локально).
- `libomnimusic_uniffi.so` пересобран под `arm64-v8a` (API 26) из текущего Rust-ядра
  (8 822 096 байт; содержит новые символы `analyze_track_file_json`, `sync_push_json`,
  `ringtone_cut_wav` и др.).
- `.\gradlew.bat :app:testDebugUnitTest :app:assembleDebug --console=plain` — **BUILD SUCCESSFUL**
  (в том числе после финальной пересборки `.so` из текущего Rust-ядра: network/downloader/
  sync_engine/uniffi_bridge); JVM-тесты: `CatalogAndMediaIdTest` 5/5, `MigrationScriptTest` 3/3,
  `NativeParsersTest` 11/11 — **19 тестов, 0 failures**; debug APK содержит обновлённый
  `libomnimusic_uniffi.so`.
- Реализовано в native: DSP Equalizer/LoudnessEnhancer + экран, downloads/storage scan/prune/audit/
  ringtone/FLAC→Opus, sync/E2EE/backup + LAN discovery, радио-запись/ICY-log/будильники/Sleep Timer,
  плейлисты/импорт/аккорды/синхронные тексты/перевод, каталог/OpenSubsonic-поиск/Smart Replace,
  канонические таблицы favorites/radio/downloads/playlists и updater через FileProvider.
- Инструментальные тесты (`connectedDebugAndroidTest`) и Compose UI на реальном устройстве
  требуют подключённого Android-устройства/эмулятора и здесь не выполнялись.
- Осознанные ограничения native: LAN только discovery (нет UniFFI-экспорта сервера/handoff),
  будильники/Sleep Timer работают в foreground-процессе, Subsonic-поиск без воспроизведения
  найденных треков, DSP применяет только EQ и preamp, нет UI для Chromaprint/QR-скана; storage scan
  смотрит `filesDir/storage`, тогда как загрузки/записи пишутся в app-specific external files.

## 4. Релизные артефакты

Команда: `cargo xtask build-release --version 0.1.0` (+ `cargo xtask apk-size-check`).

- Артефакты в `dist/` (gitignored):
  - `omnimusic-0.1.0-android-arm64-v8a.apk` — 40.4 MiB (42 349 828 байт),
    SHA-256 `456f81c640a4899663f41b435fbafc75f7cbd8c9237e6254f66cf41b7ad4afc6`;
  - `omnimusic-0.1.0-windows-x64.zip` — 62.1 MiB (65 067 206 байт), 36 записей,
    SHA-256 `505a4a8784e07c54f83044b07c1f2a327e20e94792ce302a7dbab7fccef73f37`;
  - `latest.json`, `SHA256SUMS`.
- APK подписан релизным ключом (CN=OmniMusic, OU=Personal, O=OmniMusic, L=Local, ST=Local, C=RU;
  SHA-256 сертификата `b7591ce3a156731dfe378703bdd5b0c331ca346c7059ff3e7e053dc400fc35d5`);
  проверка `apksigner verify --print-certs` пройдена. Keystore и `key.properties` в репозиторий
  не коммитятся; секреты `ANDROID_KEYSTORE_*` добавлены в GitHub Secrets.
- `cargo xtask apk-size-check` — OK (APK 40.4 MiB, arm64-v8a, обязательные `.so` на месте;
  Windows ZIP 62.1 MiB).
- Windows EXE startup-smoke: ZIP распакован во временную папку, `omnimusic.exe` запущен и
  оставался живым через 8 секунд (PID 15484), затем остановлен; crash-логи не появились.
  Интерактивная проверка UI на Windows 10/11 остаётся ручным шагом.

## 5. Внешние ограничения

- **GitHub Actions:** запуск workflow (`gh workflow run ci.yml`, push) в текущем приватном
  репозитории завершается ошибкой до старта шагов (job без steps, runner_id=0) — инфраструктура
  аккаунта GitHub; локальные проверки эквивалентны шагам `check-all`/`native-android`.
- **Android-устройство / DHU / AVRCP 1.6:** не проверялись (нет устройства/DHU).
- **Windows EXE smoke:** startup-smoke пройден (процесс жив 8 с); визуальная приёмка UI и
  файловых диалогов на Windows 10/11 не выполнялась.
- **Репозиторий приватный:** анонимные ссылки `latest.json`/Release недоступны без публикации.
