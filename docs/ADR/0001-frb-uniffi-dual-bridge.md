# ADR 0001 — Двойной FFI-мост: flutter_rust_bridge (`core_api`) + UniFFI (`uniffi_bridge`)

- **Статус:** Accepted
- **Дата:** 2026-12-28
- **Контекст:** ТЗ 01/03 требуют основной Flutter-клиент (`app/`) и резервный нативный Android-клиент
  (`app_android_native/`, Kotlin + Compose + Media3) поверх одного Rust-ядра `rust_core/`.

## Решение

1. Единственный источник типов и контрактов — крейт `core_models` (а также `plugin_traits` для трейтов).
   Бизнес-логика живёт в `network`, `sources`, `resolver`, `vpn_engine`; фасады логики не содержат.
2. **Flutter:** крейт `rust_core/crates/core_api` (lib name `core_api`, `crate-type = ["cdylib",
"staticlib", "rlib"]`) — фасад для `flutter_rust_bridge` 2.13.0. Типы `core_models` подключаются
   через `#[flutter_rust_bridge::frb(mirror(...))]`; генерация — `flutter_rust_bridge_codegen generate`
   из `app/`. Сгенерированные файлы (`app/lib/src/rust/*`, `core_api/src/frb_generated.rs`) коммитятся.
3. **Нативный Android:** крейт `rust_core/crates/uniffi_bridge` (lib name `omnimusic_uniffi`,
   `cdylib/staticlib/rlib`) — фасад для UniFFI 0.33 с `uniffi::setup_scaffolding!()`. Kotlin-пакет
   `dev.thodstein.omnimusic.core` задаётся в `tools/uniffi.toml`. Биндинги генерируются в
   `app_android_native/app/src/main/java` через `cargo run -p uniffi_bridge --bin uniffi-bindgen`.
   Для UniFFI используются отдельные record/enum-типы `Native*`, конвертируемые из `core_models`.
4. Оба фасада предоставляют одинаковый набор операций: версия ядра, crash guard (только FRB), классификация
   маршрута, локальный скан, YTM поиск/резолв, жизненный цикл VPN, узлы, подписка, выбор быстрого узла.
5. Любое изменение публичного контракта сопровождается синхронным обновлением `core_api` и
   `uniffi_bridge` и запуском `cargo xtask codegen` (навык `rust-ffi-bridge-architect`).

## Последствия

- **Плюсы:** обе платформенные оболочки используют одну проверенную логику и одну схему БД; Dart не ходит
  в сеть напрямую; Kotlin-клиент не дублирует резолвер/VPN.
- **Минусы:** двойная поверхность контрактов требует дисциплины и кодогенерации; типы зеркалируются
  вручную (FRB) или маппятся в `Native*` (UniFFI); при рассинхроне возможны drift-ошибки — ловятся
  `cargo xtask check-all`/тестами и ревью.
- **Ограничение Спринта 0–1:** нативный клиент `app_android_native/` ещё не реализован (Спринт 7);
  готовы крейт `uniffi_bridge` и сгенерированный Kotlin-файл.

## Альтернативы

- Только FRB + отдельный Kotlin-клиент на JNI вручную — отвергнуто: больше платформенного кода и рисков.
- Только UniFFI для обоих клиентов — отвергнуто: FRB даёт нативный для Flutter async-опыт и уже выбран ТЗ.
- Дублирование бизнес-логики в Kotlin/Dart — отвергнуто (нарушает единое ядро и Zero-Mock).
