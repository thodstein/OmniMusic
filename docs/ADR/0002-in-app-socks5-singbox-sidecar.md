# ADR 0002 — In-App SOCKS5 VPN на sing-box sidecar (loopback-only)

- **Статус:** Accepted
- **Дата:** 2026-12-28
- **Контекст:** ТЗ 01/02/03 требуют встроенный VPN по кнопке без прав администратора/root, без конфликта
  с системным VPN и без TUN/VpnService; трафик РФ — напрямую (`DIRECT`), ЕС/мир — через прокси; сборка Go
  внутри Cargo запрещена.

## Решение

1. **Только sidecar:** закреплённые официальные бинарники `sing-box 1.14.11` из
   `third_party/sing-box/v1.14.11/` (`windows-x64/sing-box.exe`, `android-arm64/sing-box` → в APK
   упаковывается как `lib/arm64-v8a/libsingbox.so` с `useLegacyPackaging = true`). SHA-256 и размеры
   зафиксированы в `third_party/sing-box/manifest.json`. Go не собирается в Cargo/CI.
2. **Только loopback inbound:** `vpn_engine::generate_singbox_config` всегда создаёт один inbound
   `{"type":"mixed","listen":"127.0.0.1","listen_port":<port>}` (по умолчанию 10808) и outbounds
   `direct` + `proxy` (из выбранного узла). Никаких TUN/redirect/tproxy/VpnService.
3. **Валидация как инвариант:** `validate_loopback_only_config` (в `vpn_engine::config`) вызывается при
   генерации и доступна снаружи (`core_api::vpn_validate_config`); отклоняет не-loopback inbound,
   недопустимые типы inbound/outbound, неизвестные теги маршрутов, строки `"type":"tun"`/`"auto_route":true`.
4. **Режимы (`VpnMode`):**
   - `Auto` — РФ-суффиксы (`rf_direct_suffixes`) идут `direct`, ЕС/мир (`eu_proxy_suffixes`) — `proxy`;
     без узла запускается loopback-прокси с `final=direct`.
   - `VpnOnly` — весь трафик в `proxy`; без узла ошибка конфигурации.
   - `DirectOnly` — sidecar не запускается, процесс останавливается, `classify_route` всегда `direct`.
5. **Жизненный цикл:** `VpnEngine` пишет временный `config.json` (секреты узлов) в уникальный temp-каталог,
   запускает `sing-box run -c <path>` (на Windows `CREATE_NO_WINDOW`), ждёт TCP-готовность
   `127.0.0.1:<port>` до 8 с; при остановке/ошибке/внезапном выходе убивает процесс и удаляет temp-каталог.
   Конфиг с секретами не сохраняется в БД/логи.
6. **Узлы:** парсер поддерживает share-ссылки `vless://` (включая Reality-параметры), `vmess://`,
   `trojan://`, `ss://`, `hysteria2://`/`hy2://` и sing-box JSON outbounds (включая `wireguard`);
   задержка измеряется TCP-connect (таймаут 2 с), выбирается быстрейший; подписка обновляется по URL
   (тело ≤ 2 МБ). Payload узлов и URL подписки хранятся только в `flutter_secure_storage`.
7. **Split-Routing в приложении:** `network::SplitRouter` классифицирует хосты для `reqwest`-клиентов
   (`NetworkClient` с двумя клиентами: напрямую и через `socks5h://127.0.0.1:<port>`), плюс дублирующие
   `domain_suffix`-правила в конфиге sing-box для `Auto`.

## Последствия

- Нет системных привилегий/конфликтов с системным VPN; работает на GMS-free прошивках и Windows без
  WinTun; конфигурация проверяема тестами.
- Проксируется только трафик, который приложение явно направляет через локальный SOCKS-порт. В Спринте 1
  это Rust `reqwest`-запросы (YTM, подписка); **`media_kit`/libmpv пока не настроен на SOCKS-прокси** —
  требуется доработка в Спринте 2 (честно зафиксировано в отчёте).
- Риск размера артефактов: sidecar ~74 МБ; контролируется `cargo xtask apk-size-check` (220 MiB).
- Лицензия sing-box GPL-3.0-or-later: бинарник распространяется с `LICENSE` и записью в
  `THIRD_PARTY_NOTICES.md`/манифесте.

## Альтернативы

- Системный `VpnService`/WinTun — отвергнуто ТЗ (права, конфликты, GMS/Store-ограничения).
- `libbox` Go-библиотека через cgo — отвергнуто: требование не компилировать Go в Cargo и сложность
  кросс-сборки; выбран официальный sidecar.
- Собственный SOCKS5-реализация на Rust — отвергнуто: не покрывает протоколы VLESS/Reality/VMess/Trojan/
  Hysteria2/WireGuard без значительных затрат.
