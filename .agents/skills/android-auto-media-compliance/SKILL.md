---
name: android-auto-media-compliance
description: 'Чек-лист Android Auto для OmniMusic: automotive_app_desc.xml с <uses name="media"/>, 4 корневых узла Browse Tree с пагинацией, onPlayFromSearch, кастомные кнопки (лайк/дизлайк, волна по треку, −15с/+30с, Smart Replace), локальный ContentProvider обложек, GMS-free Car Mode + AVRCP 1.6.'
---

# Android Auto Media Compliance (OmniMusic)

## Назначение

Навык для реализации и проверки автомобильной интеграции в обоих клиентах:

- основной Flutter-клиент `app/` — через `audio_service` / `MediaBrowserServiceCompat`;
- резервный нативный клиент `app_android_native/` — через AndroidX Media3 `MediaLibraryService` / `MediaSession`;
- GMS-free резерв для устройств без Android Auto (Huawei/EMUI, чистый AOSP/GrapheneOS/CalyxOS) — собственный `Car Mode` + Bluetooth AVRCP 1.6.

Загружай навык перед правками `AndroidManifest.xml`, `res/xml/automotive_app_desc.xml`, MediaBrowser/MediaLibrary-сервисов, Browse Tree, обработчиков голосового поиска и кастомных команд, ContentProvider обложек, `app/lib/features/car_mode/`.

## Карта путей

| Путь                                                            | Назначение                                                                                                                                                                                                                             |
| --------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `app/android/app/src/main/res/xml/automotive_app_desc.xml`      | Дескриптор Android Auto: `<automotiveApp><uses name="media" /></automotiveApp>`                                                                                                                                                        |
| `app/android/app/src/main/AndroidManifest.xml`                  | `<meta-data android:name="com.google.android.gms.car.application" android:resource="@xml/automotive_app_desc" />`; объявление MediaBrowser-сервиса, foreground `mediaPlayback`, `REQUEST_INSTALL_PACKAGES`/FileProvider для обновлений |
| `app/android/app/src/main/kotlin/dev/thodstein/omnimusic/`      | `MainActivity.kt`, аудио-сервис/AudioHandler, обработчики Browse Tree и кастомных действий, `CarArtworkProvider.kt` (ContentProvider обложек)                                                                                          |
| `app/android/app/build.gradle.kts`                              | Зависимости `audio_service`/`androidx.media3` только без GMS; `namespace dev.thodstein.omnimusic`                                                                                                                                      |
| `app/lib/features/car_mode/`                                    | Резервный Car Mode: крупные контрастные кнопки, минимум текста, управление очередью/волной/радио, AVRCP 1.6-метаданные                                                                                                                 |
| `app/lib/audio/`                                                | `audio_service` AudioHandler, MediaSession-состояние, очереди для AA                                                                                                                                                                   |
| `app_android_native/`                                           | Kotlin + Compose + Media3: `MediaLibraryService`, `MediaSession.Callback`, `CommandButton`, тот же Browse Tree и ContentProvider                                                                                                       |
| `rust_core/crates/core_api/`, `rust_core/crates/uniffi_bridge/` | Вызовы лайка/дизлайка, «Моя волна», Smart Replace, ±15/30 с — через оба фасада синхронно                                                                                                                                               |
| `rust_core/crates/wave_engine/`, `rust_core/crates/resolver/`   | Запуск волны по треку, каскадный Smart Replace, каталог умных плейлистов                                                                                                                                                               |
| `shared/db_migrations/`                                         | Источник данных для «Медиатека» (избранное, плейлисты, недавние, скачанное) и «Умные плейлисты»                                                                                                                                        |
| `.github/workflows/release.yml`, `tools/xtask/`                 | `cargo xtask gms-audit` в гейте; сборка APK                                                                                                                                                                                            |

## Инварианты и запреты

1. **Дескриптор AA.** `app/android/app/src/main/res/xml/automotive_app_desc.xml` содержит ровно:
   ```xml
   <?xml version="1.0" encoding="utf-8"?>
   <automotiveApp>
       <uses name="media" />
   </automotiveApp>
   ```
   В `<application>` манифеста обязателен `<meta-data android:name="com.google.android.gms.car.application" android:resource="@xml/automotive_app_desc" />`. Это **единственная** разрешённая GMS-декларация.
2. **GMS-free.** Запрещены зависимости `com.google.android.gms:*`, `play-services-*`, `firebase-*`, `com.google.android.gms:play-services-cast`, любые Play Services runtime API. `cargo xtask gms-audit` должен быть зелёным. Android Auto-хост может отсутствовать (Huawei/EMUI, AOSP) — приложение обязано полноценно работать без него.
3. **Browse Tree — ровно 4 корневых узла** со стабильными ID (не менять между версиями):
   - `wave` — «Моя волна»: быстрый запуск в один тап + пресеты «В дорогу», «Бодрое», «Спокойное»;
   - `library` — «Медиатека»: «Избранные треки», «Плейлисты», «Недавние», «Скачанное офлайн»;
   - `radio` — «Радио»: избранные станции РФ/ЕС + каталог быстрого выбора;
   - `smart_playlists` — «Умные плейлисты»: список умных плейлистов из локальной БД.
     Корневые узлы — `browsable`, не `playable`; листья-треки — `playable`; папки — `browsable`.
4. **Пагинация обязательна.** Ни один список (10 000+ треков, плейлисты, радиостанции) не отдаётся целиком одним ответом: используй постраничную выдачу (`EXTRA_PAGE`/`EXTRA_PAGE_SIZE` в `MediaBrowserServiceCompat`/`audio_service`; `page`/`pageSize` в Media3 `onGetChildren`), фиксированный `pageSize` (например, 25–50) и корректный `totalCount`/`nextPage`. Учитывай системные ограничения Android Auto на длину списков в движении: длинные коллекции доступны через пагинацию, поиск и «Недавние».
5. **Голосовой поиск `onPlayFromSearch`** обрабатывает как минимум:
   - «Включи <артист/трек>» → поиск через каскад ядра и немедленный запуск лучшего результата;
   - «Включи Мою волну» → запуск `wave_engine` с дефолтным/подходящим пресетом;
   - «Включи радио <название>» → поиск станции (РФ/ЕС) и запуск потока;
   - пустой `query` → продолжить текущую очередь или запустить «Мою волну» (не падать и не молчать).
     Ошибки/пустые результаты должны возвращать `PlaybackState` без падения сервиса.
6. **Кастомные кнопки плеера (обязательный набор):**
   - Лайк / Дизлайк (пишет в локальную БД; дизлайк исключает трек/артиста из волны);
   - «Волна по этому треку» (запуск `wave_engine` с seed-треком);
   - Перемотка −15 с / +30 с (для длинных треков >20 мин, сетов, радиозаписей);
   - «Следующий источник (Smart Replace)» — принудительная смена аудиопотока на лету через `resolver`.
     В Media3 — `CommandButton` с `SessionCommand`/слотами команд; в Flutter `audio_service` — кастомные `MediaControl`/custom actions, проброшенные в `PlaybackStateCompat`/MediaSession. Кнопки должны реально менять состояние (лайк в БД, волна стартует, ±15/30 двигает позицию, Smart Replace переключает поток), а не только отображаться.
7. **Локальный ContentProvider обложек.** Отдавай обложки на ГУ по `content://` URI (authority вида `dev.thodstein.omnimusic.artwork`), только из локального кэша; никаких сетевых запросов в `openFile`/`openAssetFile`; защита от path traversal (`..`, абсолютные пути), строгий whitelist ID/хэшей; `grantUriPermissions` для чтения; MIME `image/jpeg|png|webp`; не передавай bitmap в extras (лимит Binder → `TransactionTooLargeException`). Бейдж офлайн-доступности передавай через extras элемента (`offline=true`) и используй в UI/иконках.
8. **Никаких блокирующих операций в главном потоке** обработчиков Browse Tree/команд: запросы к БД/ядру — асинхронно, с быстрым ответом и понятным состоянием загрузки.
9. **Резервный Car Mode + AVRCP 1.6.** Для устройств без Android Auto: `app/lib/features/car_mode/` с крупными контрастными кнопками (Play/Pause, Next/Prev, волна, лайк, радио, громкость/приглушение), тёмная тема; метаданные (название, исполнитель, альбом, обложка, длительность, позиция) и команды передаются через MediaSession — Bluetooth-ГУ отображает их по AVRCP 1.6. Автозапуск Car Mode при подключении Bluetooth-автомобиля — опциональная настройка (не ломает обычный запуск).
10. **Никакого Python** в сборке/проверках; аудит GMS и артефакты — через `cargo xtask`.
11. **Zero-Mock.** Нет фиктивных «демо-треков» и пустых обработчиков ради прохождения чек-листа: каждый узел дерева берёт данные из реальной БД/ядра.

## Пошаговый чек-лист

1. **Манифест и дескриптор.**
   - Создай/проверь `app/android/app/src/main/res/xml/automotive_app_desc.xml` (см. выше).
   - В `app/android/app/src/main/AndroidManifest.xml` добавь `<meta-data android:name="com.google.android.gms.car.application" android:resource="@xml/automotive_app_desc" />`.
   - Проверь сервис-медиабраузер: `android:exported="true"`, intent-filter `<action android:name="android.media.browse.MediaBrowserService" />` (для `audio_service` — `com.ryanheise.audioservice.AudioService`; для Media3 — дополнительно `androidx.media3.session.MediaLibraryService`), `android:foregroundServiceType="mediaPlayback"`.
   - Проверь отсутствие GMS-зависимостей в `app/android/app/build.gradle.kts` и `app_android_native/**/build.gradle.kts`.
2. **Реализуй дерево каталога.**
   - 4 корневых узла с ID `wave`, `library`, `radio`, `smart_playlists` и локализованными названиями.
   - Дочерние узлы и листья из реальных источников: `wave_engine` (пресеты), Drift/Room (`shared/db_migrations/`: `favorites`, `playlists`, `playlist_tracks`, `play_history`, `radio_stations`, умные плейлисты), файловый кэш/загрузки.
   - Реализуй пагинацию и проверь на тестовой БД с 10 000+ треками: запрос страницы не дольше ~50 мс, ответ содержит только страницу.
3. **Голосовой поиск.** Реализуй `onPlayFromSearch` (и эквивалент в Media3 `MediaLibraryService`) с разбором `query`/`EXTRA_QUERY`; покрой сценарии «артист/трек», «Мою волну», «радио <name>», пустой запрос; проверь, что запуск идёт через ядро (`resolver`/`wave_engine`/`radio_engine`), а не по захардкоженному списку.
4. **Кастомные кнопки.** Зарегистрируй команды в сессии/сервисе и обработай их в AudioHandler/MediaSession.Callback:
   - лайк/дизлайк → запись в `favorites`/`taste_weights`/Global Ban List (через ядро);
   - волна по треку → `wave_engine` (`seed_track_id`);
   - −15 с / +30 с → `seekTo(position ± delta)` с clamping;
   - Smart Replace → `resolver` (следующий источник для текущего `CanonicalTrack`, обновление `AudioStreamResult` без остановки сессии).
     Пробрось состояние кнопок (активность лайка и т.п.) в `MediaSession`.
5. **ContentProvider обложек.** Реализуй `CarArtworkProvider` (или аналог) в `app/android/app/src/main/kotlin/dev/thodstein/omnimusic/`; зарегистрируй в манифесте (`android:authorities`, `android:exported="false"`, `android:grantUriPermissions="true"`); в `MediaMetadata` указывай `content://` URI; выдавай read-permission контроллеру; покрой тестом/проверкой path traversal и отсутствие сети.
6. **Резервный Car Mode + AVRCP 1.6.** Проверь `app/lib/features/car_mode/`: крупные кнопки, контраст, работа без Android Auto; проверь передачу метаданных/обложки в MediaSession и управление с Bluetooth-ГУ.
7. **Нативный клиент (Спринт 7).** В `app_android_native/` повтори те же 4 узла, пагинацию, `onPlayFromSearch`, `CommandButton`, ContentProvider на Media3 `MediaLibraryService`; дерево и данные — из того же Rust-ядра/схемы БД.
8. **Проверки:**
   ```powershell
   cargo xtask gms-audit
   rg -n "play-services|firebase|com\.google\.android\.gms" app/android/app/build.gradle.kts app_android_native
   cd app; flutter analyze; flutter test; cd ..
   cargo xtask check-all
   ```
9. **Проверка на устройстве/эмуляторе.** При наличии Android Auto emulator/DHU (Desktop Head Unit) или реального ГУ/телефона: подключись, пройди все 4 корня, пагинацию, голосовой поиск, кастомные кнопки, отображение обложек; сними логи:
   ```powershell
   adb devices
   adb logcat -s MediaBrowserService MediaSession MediaLibraryService AudioService
   ```
   Если DHU/устройство недоступно — явно зафиксируй в отчёте, что проверено статически/юнит-тестами, а что требует проверки на железе; не выдавай непроверенное за пройденное.

## Команды проверки

```powershell
# GMS-free аудит и поиск запрещённых зависимостей
cargo xtask gms-audit
rg -n "play-services|firebase|com\.google\.android\.gms" app/android/app/build.gradle.kts app_android_native

# Flutter-клиент и общий гейт
cd app; flutter analyze; flutter test; cd ..
cargo xtask check-all

# Проверка на устройстве/эмуляторе (логи медиа-сервиса)
adb devices
adb logcat -s MediaBrowserService MediaSession MediaLibraryService AudioService
```

## Типичные ловушки

- **Нет `<uses name="media" />` или неверный `automotive_app_desc.xml`** → Android Auto вообще не показывает приложение.
- **Забыли `<meta-data>` в манифесте** → дескриптор не читается хостом Android Auto.
- **Сервис не экспортирован или без intent-filter** → `MediaBrowserService` не подключается; на Flutter это часто ломается при обновлении `audio_service`.
- **Отдача всех 10 000 треков одним списком** → обрезка/ANR на ГУ; всегда пагинация и быстрые ответы.
- **`onPlayFromSearch` не обрабатывает пустой query или «Мою волну»/«радио»** → голосовые команды «молчат».
- **Кнопки объявлены, но не подключены к `SessionCommand`/AudioHandler** → в AA не видны или ничего не делают; отдельно проверь, что Smart Replace реально переключает поток, а не только меняет UI.
- **ContentProvider `exported="true"` без ограничений** — утечка файлов; **сетевой запрос в `openFile`** — ANR; **bitmap в extras** — `TransactionTooLargeException`.
- **Play Services в зависимостях** (например, случайный `play-services-cast` или `firebase-analytics` от плагина) → падение на Huawei/AOSP; `cargo xtask gms-audit` обязателен после любого изменения зависимостей.
- **Ожидание Android Auto на GMS-free устройстве** — его там нет; пользователь должен получить Car Mode + AVRCP 1.6, а не пустой экран/краш.
- **Тяжёлые синхронные запросы в `onLoadChildren`/`onGetChildren`** (сеть, полный скан БД) → ANR и «зависшее» ГУ.
- **Локализация.** Названия узлов/кнопок — через ресурсы/локализацию, без хардкода строк в коде.
- **Проверка «только по коду».** Без DHU/устройства невозможно подтвердить отображение кнопок/обложек; фиксируй реальный статус проверки.

## Критерии готовности (Definition of Done)

- [ ] `automotive_app_desc.xml` содержит `<uses name="media" />`; в манифесте есть `<meta-data android:name="com.google.android.gms.car.application" .../>`; сервис медиабраузера экспортирован и имеет `foregroundServiceType="mediaPlayback"`.
- [ ] 4 корневых узла (`wave`, `library`, `radio`, `smart_playlists`) с оговорёнными детьми; данные — из реальной БД/ядра.
- [ ] Пагинация работает на списках 10 000+ треков; ответы асинхронные, без блокировки главного потока.
- [ ] `onPlayFromSearch` покрывает «артист/трек», «Мою волну», «радио <name>», пустой запрос.
- [ ] Кастомные кнопки (лайк/дизлайк, волна по треку, −15с/+30с, Smart Replace) зарегистрированы в сессии и реально работают.
- [ ] Локальный ContentProvider обложек отдаёт только кэшированные файлы по `content://`, без сети и path traversal.
- [ ] Резервный Car Mode + AVRCP 1.6 работает на устройстве без Android Auto.
- [ ] `cargo xtask gms-audit` зелёный; в зависимостях нет Play Services/Firebase (кроме декларации AA).
- [ ] Пройдена проверка на Android Auto emulator/DHU или реальном устройстве (либо явно зафиксировано, что именно не проверено); `flutter analyze`, `flutter test`, `cargo xtask check-all` зелёные.
