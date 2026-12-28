---
name: audio-dsp-pipeline-specialist
description: "Аудиопайплайн OmniMusic: media_kit (libmpv) и AndroidX Media3, WASAPI Exclusive и Android USB DAC Direct/AAudio с постоянным AudioSessionId, строгий порядок DSP (ReplayGain/LUFS → AutoEQ/10-полосный EQ → DRC → Vocal Remover → Skip Silence), micro fade 150–300 мс и контроль клиппинга."
---

# Audio DSP Pipeline Specialist (OmniMusic)

## Назначение

Навык для задач звукового тракта: интеграция `media_kit` (`libmpv`) во Flutter-клиенте и Media3 ExoPlayer в нативном клиенте, вывод на Windows (WASAPI Exclusive/Shared) и Android (AudioTrack/AAudio, USB DAC Direct, постоянный `AudioSessionId`), DSP-цепочка, громкость/клиппинг, micro fade, Audio Ducking, Smart Pre-cache и отображение реальных параметров потока.

Загружай навык перед изменением `app/lib/audio/`, `app/lib/features/player/` (DSP-панель), нативного моста `MainActivity.kt`, Media3-пайплайна `app_android_native/` и контрактов `AudioStreamResult`/DSP-настроек.

## Карта путей

| Путь                                                                                       | Назначение                                                                                                                                                                                                                         |
| ------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `app/lib/audio/`                                                                           | Высокоуровневый плеер: обёртка `media_kit`, `audio_service`, ReplayGain, 10-полосный EQ, AutoEQ, DRC, Vocal Remover, Skip Silence, micro fade, Stereo Balance/Mono, Crossfade/Automix, Audio Ducking, Sleep Timer, Smart Pre-cache |
| `app/lib/features/player/`                                                                 | UI плеера и DSP-панель (переключатели, пресеты, индикатор реального формата)                                                                                                                                                       |
| `app/android/app/src/main/kotlin/dev/thodstein/omnimusic/MainActivity.kt`                  | MethodChannel: постоянный `AudioSessionId`, AudioManager/AudioFocus, USB DAC/AAudio, системные эффекты                                                                                                                             |
| `app/android/app/build.gradle.kts`, `app/android/app/src/main/AndroidManifest.xml`         | Зависимости `audio_service`/Media3, `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `mediaPlayback`-сервис                                                                                                                                    |
| `app/android/app/src/main/kotlin/dev/thodstein/omnimusic/` (нативный аудио-сервис)         | Foreground `MediaBrowserService`/AudioHandler, мост к Flutter                                                                                                                                                                      |
| `app_android_native/`                                                                      | Резервный клиент: Media3 ExoPlayer, `AudioProcessor` (Biquad/EQ/DRC/phase-cancel/Skip Silence), `AudioSessionId`                                                                                                                   |
| `app/windows/`                                                                             | Windows runner/glue: SMTC (`smtc_windows`), системные медиа-клавиши, WASAPI-устройства                                                                                                                                             |
| `rust_core/crates/core_models/`                                                            | `AudioStreamResult` (`url_or_path`, `codec`, `bitrate_kbps`, `sample_rate_hz`, `bit_depth`, `replay_gain_db`, `source_id`, `is_lossless`, `sponsorblock_skip_ranges`)                                                              |
| `rust_core/crates/resolver/`, `rust_core/crates/sources/`, `rust_core/crates/wave_engine/` | Резолв `AudioStreamResult`, SponsorBlock-сегменты, BPM/Camelot для Automix                                                                                                                                                         |
| `app/test/`, `app/integration_test/`                                                       | Тесты DSP-цепочки, widget-тесты DSP-панели, замеры                                                                                                                                                                                 |

## Инварианты и запреты

1. **Порядок DSP-цепочки строго фиксирован:**
   **ReplayGain/LUFS → AutoEQ / 10-полосный EQ → DRC (ночной режим) → Vocal Remover (phase cancellation) → Skip Silence.**
   Не переставлять, не дублировать, не применять фильтры «до» ReplayGain. В коде цепочка строится в одном месте (единый builder/список шагов), а не разрозненными `if` по экранам.
2. **Без клиппинга.** ReplayGain/auto preamp учитывает положительные усиления EQ/AutoEQ; после DRC и EQ стоит прозрачный True Peak limiter (цель ≤ −1 dBTP, например `alimiter=limit=0.891:level=disabled` в lavfi-цепочке). Ни один сценарий (EQ +10 дБ на всех полосах, AutoEQ с большим boost, громкий трек) не должен давать срез пиков или перегруз.
3. **Micro fade только 150–300 мс** на Play/Pause, Seek, ручное переключение трека и смену источника. Меньше 150 мс — слышен щелчок; больше 300 мс — ощущается «вязкость» (для Sleep Timer/Automix используется отдельный длинный fade).
4. **ReplayGain — только при наличии данных.** `AudioStreamResult.replay_gain_db` применяется как track/album gain; для живого радио и потоков без gain — ReplayGain не подменяется выдуманным значением (Zero-Mock), допускается только LUFS loudnorm как явно выбранная пользователем опция.
5. **Vocal Remover — только phase cancellation** (mid/side, вычитание центра, `stereotools`/`pan` в lavfi или кастомный `AudioProcessor` на Media3). Без ML-моделей, без сетевых вызовов; на моно/радио по умолчанию не включается.
6. **Skip Silence — последний фильтр цепочки.** Порог тишины и минимальная длительность паузы настраиваемы; короткие паузы не трогаются; при включённом Skip Silence позиция/синхронизация LRC и SponsorBlock-пропусков должна оставаться корректной (маппинг временной шкалы), иначе фильтр выключен.
7. **Целевые режимы вывода — Bit-perfect:** Windows WASAPI Exclusive и Android USB DAC Direct / AAudio. В bit-perfect режиме никакой скрытой передискретизации и «тихого» применения лоссовых DSP-фильтров: либо цепочка явно bypass (с индикацией в UI), либо вывод переводится в режим с обработкой (WASAPI Shared / AudioTrack). Фактический формат (кодек, битрейт, sample rate, bit depth) берётся **из движка** (`libmpv`/Media3), а не из метаданных источника.
8. **Постоянный `AudioSessionId` на Android.** Не менять session id при переключении треков/пауз, иначе системные эквалайзеры (Wavelet, Poweramp EQ) сбрасываются.
9. **Фон = foreground service.** Воспроизведение в фоне — через `audio_service`/Media3 foreground service с типом `mediaPlayback` и корректным аудиофокусом; без этого Android убивает процесс.
10. **Zero-Mock и честность UI.** Тумблер DSP не существует без реально работающего фильтра в тракте; нереализованные фичи поздних спринтов — за feature-флагом и явно помечены, а не имитируют работу.
11. **Никаких `print()`/`println!`** и логирования URL/секретов; только структурированный логгер с уровнями, без содержимого аудио и токенов.
12. **Никакого Python** в тестах/скриптах замера и генерации тестовых сигналов — только Rust/Dart/PowerShell.

## Пошаговый чек-лист

1. **Проверь контракт.** Если меняются поля `AudioStreamResult`/DSP-настроек в `rust_core/crates/core_models/` — синхронно обнови `core_api` и `uniffi_bridge`, затем `cargo xtask codegen` (см. навык `rust-ffi-bridge-architect`). Не добавляй в `CanonicalTrack` аудио-URL или DSP-состояние.
2. **Построй цепочку фильтров в одном месте** (`app/lib/audio/` для Flutter, Media3 `AudioProcessor` цепочка — в `app_android_native/`):
   - шаг 1: ReplayGain/LUFS (`replay_gain_db`, `loudnorm=I=-14:TP=-1:LRA=11` только как отдельная опция);
   - шаг 2: AutoEQ-пресет (по модели наушников/устройству, 5000+ офлайн-пресетов) + пользовательский 10-полосный EQ (−15…+15 дБ), auto preamp = −max(0, max boost) − запас;
   - шаг 3: DRC (`acompressor`/кастомный компрессор: мягкий threshold, ratio 2–4, attack 10–30 мс, release 150–400 мс) + финальный limiter;
   - шаг 4: Vocal Remover (phase cancellation центра, включается per-track);
   - шаг 5: Skip Silence (например, `silenceremove`, порог −50 дБ, паузы ≥ 0.6–1.0 с; настраиваемо).
     Напиши unit-тест, который проверяет **порядок шагов** (golden-список активных фильтров для набора настроек).
3. **Проверь headroom математически.** Тест на синтетическом сигнале: синус 997 Гц на −1 dBFS + худший пресет (все полосы +15 дБ или максимальный boost AutoEQ) + DRC on/off → пик на выходе ≤ −1 dBTP (True Peak). Тест должен ломаться, если убрать limiter/preamp.
4. **Реализуй micro fade.** На Play/Pause/Seek/Next/Prev — ramp громкости 150–300 мс (константа в одном месте, например `kMicroFadeMs = 200`); тест/аудит: ни один путь управления плеером не вызывает резкий старт/стоп без fade.
5. **Windows: WASAPI Exclusive.**
   - В `media_kit`/`libmpv` задай `ao=wasapi`, выбранное устройство и `audio-exclusive=yes` (через свойства `NativePlayer`/конфигурацию `media_kit`; сверяй актуальные имена параметров по документации версии).
   - Проверь, что при Exclusive DSP либо выключен явным bypass, либо пользователь предупреждён о переключении в Shared; при смене устройства плеер не падает и продолжает с текущей позиции.
   - Фактический формат показывай из движка (свойства `audio-params`/`audio-codec`/`audio-bitrate` libmpv), а не из `AudioStreamResult`.
6. **Android: AudioSessionId + AAudio/USB DAC.**
   - В `MainActivity.kt` выдели постоянный session id (`AudioManager.generateAudioSessionId()`/`AudioTrack`), прокинь в Flutter и Media3 (через MethodChannel/настройку `ExoPlayer`/`AudioSink`); не пересоздавай при смене трека.
   - Целевой режим USB DAC: `AudioTrack`/AAudio с нативным форматом потока (24-bit PCM там, где поддерживает API/ЦАП), `AudioManager.getDevices(GET_DEVICES_OUTPUTS)` для определения USB-устройства, профили DSP/EQ по `audio_device_id`.
   - Убедись, что foreground-сервис `audio_service` запущен с `mediaPlayback` и обрабатывает аудиофокус (звонки → пауза, навигатор → ducking 20–30%, Smart Pause с fade-in при возврате).
7. **Проверь Audio Ducking & Smart Pause** на Android (`AudioFocusRequest`, `AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK`) и Windows (WASAPI ducking/сессии коммуникатора); после ducking громкость возвращается плавно, позиция не сбрасывается.
8. **Проверь производительность и память.**
   - `flutter run --profile -d <android-device>` + `adb shell dumpsys meminfo dev.thodstein.omnimusic` в фоне с включённой DSP-цепочкой → TOTAL PSS ≤ 120 МБ (без учёта буфера аудиодорожки).
   - Нет `underrun`/xrun в логах аудио при 24-bit/192 kHz на целевом устройстве/ЦАП.
9. **Прогони тесты и гейт:** `flutter analyze`, `flutter test`, `cargo xtask check-all`.

## Команды проверки

```powershell
# Flutter-клиент
cd app; flutter analyze; flutter test; cd ..

# Нативный Android-клиент (в окружении с Android SDK/JDK)
# cd app_android_native; .\gradlew :app:compileDebugKotlin

# Профилирование на устройстве
adb shell dumpsys meminfo dev.thodstein.omnimusic
adb logcat -s AudioTrack AAudio AudioService MediaSession

# Rust-контракты/ядро
cargo test --manifest-path rust_core/Cargo.toml -p core_models -p resolver
cargo xtask check-all
```

## Типичные ловушки

- **Перепутанный порядок DSP.** EQ до ReplayGain или Skip Silence до DRC — перегруз/искажения; порядок проверяется тестом, а не «на слух».
- **EQ без preamp/limiter.** Boost-полосы дают клиппинг; AutoEQ-пресеты содержат собственный preamp — его нужно применять, а не только полосы.
- **ReplayGain для радио/потоков без gain.** Подстановка фиктивного `-14 LUFS` как «ReplayGain» нарушает Zero-Mock; loudnorm — только явная пользовательская опция.
- **Exclusive + DSP одновременно.** Скрытая передискретизация или тишина; явно разводи режимы bypass/processing и показывай реальный формат.
- **Смена `AudioSessionId`** при каждом треке → системные эквалайзеры теряют привязку; храни один session id на процесс/вывод.
- **Резкий старт/стоп без fade** → щелчки в наушниках/авто; или fade 500 мс на каждое нажатие → «резиновый» плеер.
- **Skip Silence ломает таймлайн.** Позиция LRC/SponsorBlock/длинных треков (>20 мин, кнопки −15с/+30с) должна маппиться; иначе фильтр несовместим с треком.
- **Утечка/пересоздание аудио-фильтров на каждый UI-rebuild** → хрипы и щелчки; DSP-параметры меняй на лету свойствами движка, без перезапуска трека.
- **Vocal Remover «нейросетью»/через сеть** — запрещено; только phase cancellation.
- **Фиктивные бейджи качества** (`FLAC · 24-bit` из метаданных, а не из движка) — нарушение требования реального анализатора.
- **`print()`/логи с URL потока** — шум и утечка подписанных ссылок.
- **Забыть `mediaPlayback` foreground service** → фоновая музыка убивается системой, особенно на Huawei/AOSP.

## Критерии готовности (Definition of Done)

- [ ] DSP-цепочка реализована в одном месте в строгом порядке: ReplayGain/LUFS → AutoEQ/10-полосный EQ → DRC → Vocal Remover (phase cancellation) → Skip Silence; порядок покрыт тестом.
- [ ] Нет клиппинга: тестовый вектор с худшим усилением проходит limiter с пиком ≤ −1 dBTP; auto preamp учитывает boost.
- [ ] Micro fade 150–300 мс применяется на Play/Pause/Seek/переключении трека (единая константа, покрыта аудитом/тестом).
- [ ] WASAPI Exclusive (Windows) и USB DAC Direct/AAudio + постоянный `AudioSessionId` (Android) реализованы и проверены на целевом устройстве/ЦАП; при Exclusive DSP явно в bypass или переключён в processing-режим.
- [ ] Фактические параметры потока (кодек, битрейт, sample rate, bit depth) отображаются из движка, а не из метаданных источника.
- [ ] Audio Ducking/Smart Pause и foreground-сервис `audio_service` работают; позиция не сбрасывается.
- [ ] Фоновое воспроизведение на Android с DSP укладывается в ≤ 120 МБ PSS (замер `dumpsys meminfo`).
- [ ] `flutter analyze`, `flutter test`, `cargo xtask check-all` зелёные; новых `print()`/`println!` в production-коде нет.
