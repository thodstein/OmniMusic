---
name: ui-performance-sliver-guard
description: "Контроль производительности UI OmniMusic: 60/120 fps и Sliver-списки для 10 000+ треков без лишних rebuild, ограниченный кэш обложек в RAM, фоновое потребление Android ≤ 120 МБ, AMOLED #000000/#0B0F17 и Material 3, отсутствие фризов при смене динамической темы Material You."
---

# UI Performance Sliver Guard (OmniMusic)

## Назначение

Навык для экранов и виджетов Flutter-клиента `app/`: списки медиатеки/поиска/очереди/радио, обложки, темизация (Material 3 + Material You + AMOLED), тяжёлые анимации, переходы. Цель — держать 60/120 fps на списках 10 000+ треков, ограниченный кэш обложек в RAM, фоновое воспроизведение на Android ≤ 120 МБ и плавную смену динамической темы.

Загружай навык перед созданием/изменением любого экрана со списками, карточками треков, кэшем изображений, темой/палитрой, анимациями и перед профилированием UI.

## Карта путей

| Путь                                                                      | Назначение                                                                                                                                 |
| ------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `app/lib/features/`                                                       | Экраны: `home_wave`, `search`, `library`, `player`, `radio`, `downloads`, `smart_playlists`, `car_mode`, `vpn`, `diagnostics` и др.        |
| `app/lib/core/`                                                           | Тема Material 3/AMOLED, динамическая палитра, `go_router`, Drift-БД, настройки; сюда выносится сервис ограниченного кэша обложек и палитры |
| `app/lib/audio/`                                                          | Плеер и mini-player (не должен перестраивать список при каждом тике позиции)                                                               |
| `app/test/`, `app/integration_test/`                                      | Widget-тесты списков/темы, бенчмарки кадров (FrameTiming), проверка числа построенных элементов                                            |
| `app/analysis_options.yaml`, `app/pubspec.yaml`                           | Линтеры и зависимости (`flutter_riverpod`, `dynamic_color`/палитра, `cached_network_image`/`octo_image` и т.п.)                            |
| `app/android/app/src/main/kotlin/dev/thodstein/omnimusic/MainActivity.kt` | Glue для `onTrimMemory`/освобождения кэшей при нехватке памяти (при необходимости)                                                         |
| `shared/db_migrations/`, `app/lib/core/` (Drift)                          | Индексы/пагинация для быстрых выборок (см. `drift-sqlite-migration-guardian`)                                                              |
| `tools/xtask/`                                                            | `check-all` (flutter analyze/test), `apk-size-check` (размер APK после оптимизаций)                                                        |

## Инварианты и запреты

1. **Списки 10 000+ треков — только ленивые sliver-списки.**
   - Используй `CustomScrollView` + `SliverList.builder` / `SliverChildBuilderDelegate`, либо `ListView.builder` с `itemExtent`/`prototypeItem`.
   - Для строк треков — фиксированная высота (`itemExtent`, например 64–72 px) и стабильные ключи (`ValueKey(track.id)` + `findChildIndexCallback` при изменениях порядка).
   - **Запрещено** для длинных коллекций: `ListView(children: [...])`, `Column(children: [...])` внутри `SingleChildScrollView`, `ListView(shrinkWrap: true)`/`NeverScrollableScrollPhysics` внутри другого скролла, `SliverList(delegate: SliverChildListDelegate(allItems))`, вложенные вертикальные `GridView`/`ListView` без `sliver`-вариантов.
   - Секции и заголовки — `SliverToBoxAdapter`, `SliverPersistentHeader`, `SliverAppBar`; нижняя мини-панель плеера — вне скролла (Stack/Scaffold), без `BackdropFilter` поверх прокручиваемого списка.
2. **Одно viewport-строение.** На экране строится только видимая область (± cacheExtent): при 10 000 элементов число построенных строк-треков — порядка 15–40, а не 10 000. Это проверяется widget-тестом.
3. **Кэш обложек в RAM ограничен.**
   - Глобальный лимит: `PaintingBinding.instance.imageCache.maximumSize` (например, ≤ 150–200 изображений) и `maximumSizeBytes` (например, ≤ 32–48 МБ); на Android/low-RAM — меньше. Лимит фиксируй константой в `app/lib/core/` и не превышай.
   - Каждое изображение декодируется под размер виджета: `cacheWidth`/`memCacheWidth` = `(логическаяШирина × devicePixelRatio).round()` (или `ResizeImage`), а не в исходные 3000×3000 (одна такая обложка в ARGB ≈ 36 МБ!).
   - Полноэкранная HQ-обложка — отдельный слот/провайдер, освобождается при уходе с экрана; превью списка — только уменьшенные версии.
   - Дисковый кэш — LRU по квотам 5/10/20 ГБ (Smart Pre-cache/Storage Manager), не в RAM.
   - На `didHaveMemoryPressure` (`WidgetsBindingObserver`) и Android `onTrimMemory` — очистка/тримминг `imageCache` (`clear()`/`clearLiveImages()`, эвикт невидимых).
   - **Запрещено:** `precacheImage` для всех обложек списка, хранение `Uint8List`/`ui.Image` обложек в состоянии Riverpod/списка, BLOB-обложки в Drift, декодирование оригиналов в строках.
4. **Фоновое потребление Android ≤ 120 МБ.** При воспроизведении в фоне (с mini-player/очередью, без открытого полноэкранного плеера) `TOTAL PSS` процесса `dev.thodstein.omnimusic` ≤ 120 МБ (без учёта кэша аудиодорожки). После выхода из тяжёлых экранов кэши обложек/палитр триммятся; утечки `StreamSubscription`/`ScrollController`/`AnimationController`/`ImageStream` не допускаются.
5. **60/120 fps.** Цель — 60 fps на 60 Гц и 120 fps на 120 Гц дисплеях: кадр ≤ 16.6 мс / ≤ 8.3 мс. «Тяжёлое» (извлечение палитры из обложки, парсинг LRC, сортировка/фильтрация больших списков, декодирование) — вне UI-изолята (`Isolate.run`/`compute`) и/или с кэшированием. Никаких синхронных файловых/сетевых операций в `build`.
6. **Смена динамической темы Material You — без фризов.**
   - Палитра извлекается из обложки асинхронно в isolate и кэшируется по хэшу/URL обложки; `PaletteGenerator`/`DynamicColorBuilder` не вызываются на каждый rebuild и для каждого элемента списка.
   - Тема применяется на уровне оболочки (`AnimatedTheme`/`MaterialApp` + `ThemeData` Material 3); строки не должны инвалидироваться целиком из-за смены акцента: для точечных акцентов — `ValueNotifier`/`select`/локальный `InheritedWidget`, а не пересоздание всего дерева/списка.
   - Переключение темы (обложка → новая палитра, системный Material You) не должно сопровождаться заметными пропущенными кадрами: не перезагружай изображения без необходимости и не вызывай `setState` на весь экран.
7. **Визуальный стандарт.** Тёмная тема по умолчанию: AMOLED `#000000` (фон/Scaffold) и `#0B0F17` (поверхности/карточки), Material 3; динамические акценты — из обложки/Material You с проверкой контраста текста (≥ 4.5:1 для основного текста, ≥ 3:1 для крупного). Никаких «тяжёлых» эффектов по умолчанию: Live Canvas/FFT/Blur — по явному включению и отключаются в Travel/Eco Mode.
8. **Данные — порциями.** Keyset-пагинация (`ORDER BY … LIMIT`, курсор) вместо загрузки всех 10 000 строк в память; поиск — через FTS5 (`tracks_fts MATCH`) с debounce 250–300 мс и `LIMIT`; тяжёлые выборки — в isolate; подписки Riverpod — через `select`, чтобы тик позиции плеера не перестраивал список.
9. **Zero-Mock и никаких `print()`.** Никаких фейковых списков/заглушек для «красоты»; отладочный вывод — только через логгер и не в hot path. **Python не используется** в профилировочных/проверочных скриптах (только Flutter/Dart, adb, PowerShell).
10. **Честные замеры.** Метрики снимаются на профильной/релизной сборке на целевом устройстве (не на debug-сборке и не «на глаз»); в отчёте фиксируй устройство, Hz, сценарий и полученные числа.

## Пошаговый чек-лист

1. **Структура экрана.**
   - Замени длинные `Column`/`ListView` на `CustomScrollView` + `SliverList.builder`; для сеток — `SliverGrid.builder`; для заголовков — `SliverToBoxAdapter`/`SliverPersistentHeader`.
   - Задай `itemExtent`/`prototypeItem` (или `SliverFixedExtentList`) для строк треков; протестируй с `textScaler` 1.0–1.3, чтобы не было overflow.
   - Убери `shrinkWrap: true`, вложенные скроллы, `Clip.antiAliasWithSaveLayer`, `Opacity`/`BackdropFilter` в строках; `RepaintBoundary` — точечно на обложке/сложном элементе (не на каждой строке без нужды).
2. **Модель строки и ключи.**
   - Лёгкая immutable-модель строки (id, title, artists-строка, cover-URL/миниатюра, флаги); без хранения полных `CanonicalTrack`-деревьев и сырых байтов.
   - `key: ValueKey(track.id)` и `findChildIndexCallback` для reorder/вставок.
3. **Обложки.**
   - В строках — `Image`/`CachedNetworkImage`/`OctoImage` с `cacheWidth`/`memCacheWidth` по размеру виджета и `filterQuality: FilterQuality.low`; placeholder без layout-shift; `gaplessPlayback: true`.
   - Настрой единый лимит `imageCache` в `app/lib/core/` (константы + комментарий-бюджет), отдельный слот HQ-обложки, `didHaveMemoryPressure` → тримминг.
4. **Данные и rebuild-дисциплина.**
   - Ключевая пагинация Drift (индексы — по `drift-sqlite-migration-guardian`), debounce поиска, FTS5 с `LIMIT`; загрузка следующей страницы — при приближении к концу скролла, без блокировки UI.
   - В Riverpod — `ref.watch(provider.select((s) => ...))`; позиция/скорость плеера не должны инвалидировать список; `const`-конструкторы; `MediaQuery.sizeOf`/`textScalerOf` вместо `MediaQuery.of`.
5. **Тема и палитра.**
   - Тема — Material 3, `scaffoldBackgroundColor: Color(0xFF000000)`, поверхности `Color(0xFF0B0F17)`; проверь контраст текста и иконок для всех акцентов (включая светлые обложки).
   - Извлечение палитры (`PaletteGenerator`/`DynamicColorBuilder`) — в isolate/асинхронно с кэшем по хэшу обложки; переключение трека не должно синхронно пересчитывать палитру в UI-потоке.
   - Убедись, что смена темы/акцента не перестраивает весь список (только видимые элементы, без перезагрузки изображений).
6. **Тесты.**
   - Widget-тест на 10 000 элементов: после `pump` число построенных строк-треков мало́ (например, `< 50`), скролл не бросает исключений, `itemExtent` соблюдается.
   - Widget/integration-тест смены темы: переключение палитры не вызывает ошибок/overflow и укладывается в бюджет кадров (если доступен `FrameTiming`).
   - Тест кэша: после загрузки N обложек `imageCache.currentSizeBytes <= maximumSizeBytes`.
7. **Профилирование на устройстве (profile/release).**
   ```powershell
   cd app
   flutter run --profile -d <android-device>
   # либо: flutter build apk --profile --target-platform android-arm64 --split-per-abi
   ```
   Сценарии: быстрый скролл 10 000 треков вверх/вниз, поиск с вводом, переход в полноэкранный плеер и назад, смена обложки/темы Material You, воспроизведение в фоне.
   ```powershell
   adb shell dumpsys gfxinfo dev.thodstein.omnimusic reset
   # ... прогнать сценарии ...
   adb shell dumpsys gfxinfo dev.thodstein.omnimusic
   adb shell dumpsys meminfo dev.thodstein.omnimusic
   ```
   Критерии: janky frames в пределах бюджета (для 60 Гц — единицы процентов, без длинных `p95`/`max` кадров > 2× бюджета); в фоне `TOTAL PSS` ≤ 120 МБ; рост PSS после многократных заходов в список/плеер не накапливается (нет утечек).
8. **Финальные проверки:**
   ```powershell
   cd app; flutter analyze; flutter test; cd ..
   cargo xtask check-all
   ```
9. **Зафиксируй замеры** (устройство, Гц, сценарий, fps/janky/PSS до и после) в описании PR/отчёте спринта.

## Команды проверки

```powershell
# Статический анализ и тесты Flutter
cd app; flutter analyze; flutter test; cd ..

# Профилирование на устройстве
adb devices
cd app; flutter run --profile -d <android-device>; cd ..
adb shell dumpsys gfxinfo dev.thodstein.omnimusic reset
adb shell dumpsys gfxinfo dev.thodstein.omnimusic
adb shell dumpsys meminfo dev.thodstein.omnimusic

# Финальный гейт и размер APK
cargo xtask check-all
cargo xtask apk-size-check
```

## Типичные ловушки

- **`ListView(children: [...])` / `Column` в `SingleChildScrollView` / `shrinkWrap: true`** — строятся все 10 000 строк: секунды на открытие, OOM, джанк. Только ленивые sliver-билдеры.
- **`SliverChildListDelegate` со списком всех треков** — та же проблема, что и `ListView(children:)`; нужен `SliverChildBuilderDelegate`.
- **Обложки 3000×3000 без `cacheWidth`** — одна декодированная обложка ≈ 36 МБ; несколько таких выбивают бюджет 120 МБ и вызывают GC-фризы. Декодируй под размер виджета.
- **`imageCache` без лимитов / `precacheImage` всего списка** — неограниченный рост RAM; лимитируй `maximumSize`/`maximumSizeBytes` и триммь по memory pressure.
- **Хранение `ui.Image`/`Uint8List` обложек в состоянии** — утечка нативной памяти вне `imageCache`; храни URL/идентификатор и кэшируй через штатный кэш.
- **`Theme.of(context)`/`MediaQuery.of(context)` в каждом элементе** и `setState` на весь экран при смене темы — перестройка/перезагрузка списка; используй `select`, `ValueNotifier` локально для акцентов, `MediaQuery.sizeOf`.
- **Синхронное извлечение палитры (`PaletteGenerator.fromImage`) в `build`** — фризы при смене трека/темы; только isolate + кэш по хэшу обложки.
- **`BackdropFilter`/`ImageFiltered`/`Opacity` в строках и на мини-плеере поверх скролла** — тяжёлый GPU-путь; избегай или изолируй.
- **Тик позиции плеера в общем провайдере** — перестраивает список/шапку каждые 200 мс; выноси позицию в отдельный провайдер/`ValueListenable`, подписывай только индикатор прогресса.
- **Проверка на debug-сборке/эмуляторе** — цифры не показательны; профилируй на целевом устройстве в profile/release.
- **AMOLED-тема «серым»** — `#121212` вместо `#000000`/`#0B0F17` нарушает визуальный стандарт; и наоборот, чистый `#000000` для всех поверхностей ломает иерархию — следуй паре `#000000` фон + `#0B0F17` поверхности.
- **`AnimatedTheme` поверх всего приложения + тяжёлые анимации списка** — на 120 Гц заметны пропуски; анимируй оболочку, не список.
- **Утечки контроллеров/подписок** (`ScrollController`, `AnimationController`, `StreamSubscription`, `ImageStreamListener`) — рост PSS после повторных открытий экрана.
- **`print()`/`debugPrint` в `build`/itemBuilder** — шум и джанк в hot path.

## Критерии готовности (Definition of Done)

- [ ] Все длинные списки (10 000+ треков) построены на `SliverList.builder`/`ListView.builder` с `itemExtent`/`prototypeItem` и стабильными ключами; запрещённых паттернов (`shrinkWrap`, `Column` в скролле, `SliverChildListDelegate` на весь список) нет.
- [ ] Widget-тест подтверждает: на 10 000 элементов строятся только видимые строки (порядка десятков, не тысяч).
- [ ] Кэш обложек ограничен по количеству и байтам; изображения декодируются под размер виджета (`cacheWidth`/`memCacheWidth`); тримминг по memory pressure реализован; HQ-обложка — отдельный слот.
- [ ] Смена динамической темы Material You / палитры обложки не вызывает фризов и не перестраивает весь список; извлечение палитры асинхронное и кэшированное.
- [ ] Визуальный стандарт соблюдён: Material 3, тёмная тема по умолчанию, AMOLED `#000000`/`#0B0F17`, контраст текста проверен.
- [ ] Замеры на целевом устройстве (profile/release): скролл 10 000 треков и переключение темы в бюджете 60/120 fps (janky frames в допустимых пределах); в фоне `TOTAL PSS` ≤ 120 МБ; утечек при повторных заходах нет.
- [ ] `flutter analyze`, `flutter test`, `cargo xtask check-all` зелёные; замеры до/после зафиксированы в отчёте.
