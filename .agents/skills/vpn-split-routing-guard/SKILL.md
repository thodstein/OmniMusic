---
name: vpn-split-routing-guard
description: "Guard встроенного VPN OmniMusic: sing-box v1.14.11 только как sidecar с loopback inbound 127.0.0.1:<port> (mixed/socks), без TUN/VpnService, Split-Routing РФ DIRECT / ЕС и мир через выбранный outbound, validate_loopback_only_config, контроль утечек и секреты только в flutter_secure_storage."
---

# VPN Split-Routing Guard (OmniMusic)

## Назначение

Навык для любых работ по встроенному VPN и маршрутизации сети:

- `rust_core/crates/vpn_engine/`: генерация и валидация конфигурации sing-box, запуск/остановка sidecar, обновление списка узлов, замер задержек, классификатор маршрутов Split-Routing;
- `rust_core/crates/network/` (`reqwest`) и `app/lib/audio/` (`media_kit`): фактическое применение маршрута к каждому запросу/потоку;
- `app/lib/features/vpn/`: Quick Toggle в шапке, экран конфигурации/узлов, Split-Routing, «Обновить узлы и выбрать лучший», статус/пинг;
- секреты: только `flutter_secure_storage` (Android Keystore / Windows Credential Manager).

Загружай навык перед изменением конфига sing-box, правил маршрутизации, сетевого слоя, экрана VPN, диагностики/экспорта логов, QR-переноса конфигурации.

## Карта путей

| Путь                                                                                                                 | Назначение                                                                                                                                                                                                             |
| -------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `rust_core/crates/vpn_engine/`                                                                                       | Генерация конфига, `validate_loopback_only_config`, запуск/health-check sidecar, маршрутизация, замер задержек, парсинг узлов/списков (VLESS Reality, VMess, Trojan, Shadowsocks, Hysteria2, WireGuard, sing-box JSON) |
| `rust_core/crates/network/`                                                                                          | `reqwest`-клиент с SOCKS5/HTTP-прокси, пулом соединений, circuit breaker; выбор прокси по хосту через классификатор `vpn_engine`                                                                                       |
| `rust_core/crates/sources/`, `resolver/`, `radio_engine/`, `updater/`, `lyrics/`, `meta_aggregator/`, `sync_engine/` | Все сетевые клиенты обязаны ходить через `network` с профилем маршрута; прямые `reqwest::Client::new()` в обход запрещены                                                                                              |
| `rust_core/crates/core_models/`                                                                                      | Контракты статуса VPN, режима маршрутизации, `RegionRoute` (`DirectRF`/`ProxyEU`/`Auto`)                                                                                                                               |
| `rust_core/crates/core_api/`, `rust_core/crates/uniffi_bridge/`                                                      | Экспорт VPN-операций для Flutter (FRB) и Kotlin (UniFFI); менять синхронно + `cargo xtask codegen`                                                                                                                     |
| `third_party/sing-box/v1.14.11/android-arm64/`, `third_party/sing-box/v1.14.11/windows-x64/`                         | Прекомпилированный sidecar + закреплённые SHA-256                                                                                                                                                                      |
| `app/lib/features/vpn/`                                                                                              | UI: Quick Toggle в шапке, экран конфигурации/URL-списка, Split-Routing, «Обновить узлы», статус/пинг                                                                                                                   |
| `app/lib/core/`                                                                                                      | Доступ к `flutter_secure_storage`; `crash_guard` (не логировать секреты)                                                                                                                                               |
| `app/lib/audio/`                                                                                                     | Передача локального прокси в `media_kit` только для EU-класса URL                                                                                                                                                      |
| `app/lib/features/diagnostics/`, `app/lib/features/qr_transfer/`                                                     | «Здоровье источников» (санитизированный экспорт), шифрованный QR-перенос                                                                                                                                               |
| `config/endpoints_override.json`                                                                                     | Адреса источников/релеев/зеркал (без секретов!)                                                                                                                                                                        |
| `tools/xtask/`                                                                                                       | `check-all`, `health-smoke` (валидация конфигов и источников)                                                                                                                                                          |

## Инварианты и запреты

### 1. Только In-App SOCKS5/HTTP на loopback

- sing-box запускается **исключительно** как локальный прокси с inbound на `127.0.0.1:<port>` типа `mixed` или `socks` (порт — свободный loopback-порт, выбранный при старте; не `0.0.0.0`, не `::`, не LAN-адрес).
- **Запрещено:** TUN-inbound, `tun` где-либо в конфиге, Android `VpnService`/`Builder.establish`, WinTun/Wintun, изменение системной таблицы маршрутов, права администратора/root, системный DNS/hosts-хаки, SOCKS-инбаунд с `listen: "::"`.
- Любой конфиг **до запуска** обязан пройти `vpn_engine::validate_loopback_only_config(&config)` (вызывается в продакшн-пути старта, не только в тестах). Валидатор обязан отклонять:
  - любой inbound с `type != "mixed"` и `type != "socks"` (включая `tun`, `http`-инбаунд вне loopback, `redirect`, `tproxy`);
  - `listen` не равный строго `127.0.0.1` (никакие `0.0.0.0`, `::`, `localhost`-алиасы, LAN/публичные IP);
  - отсутствие/некорректный `listen_port` (0 или > 65535; порт должен быть валидным loopback-портом);
  - наличие TUN/`auto_route`/`strict_route`/`stack`-опций системного туннеля, `experimental`-секций, открывающих внешние API/Clash API на не-loopback;
  - пустой `outbounds`/неизвестный выбранный outbound.
- Ошибка валидации → VPN не стартует, статус `error` с понятным сообщением в UI/диагностике; секреты в сообщение не попадают.

### 2. Sidecar только прекомпилированный и проверенный

- Используется только бинарник из `third_party/sing-box/v1.14.11/{android-arm64,windows-x64}/` с проверкой SHA-256 по закреплённому манифесту перед каждым запуском.
- **Запрещено:** компилировать Go внутри `cargo build`/`tools/xtask`/CI, скачивать sing-box в рантайме, запускать бинарник из `donors/sing-box` или из пользовательской папки.
- Обновление версии sing-box — отдельная задача: новый каталог `third_party/sing-box/vX.Y.Z/`, обновление SHA-256, прогон `validate`/юнит-тестов маршрутизации/`sing-box check`.

### 3. Split-Routing: таблица классов маршрутов

Классификатор маршрутов — один на всё приложение (`vpn_engine`): им пользуются `network` (`reqwest`) и выбор прокси для `media_kit`. На вход — хост (и при необходимости IP), на выход — `Direct` / `Proxy(outbound)` / `Block`. Доменные правила матчатся по имени до DNS-резолва, с учётом границы домена, без учёта регистра, с удалением порта и завершающей точки, с поддержкой punycode/IDN.

| Класс                        | Домены / правила (минимум)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | Режим «Авто (РФ DIRECT / ЕС VPN)»            | Обоснование                                                                                                                               |
| ---------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| **РФ (DirectRF)**            | `domain_suffix: ru` (все `.ru`), `yandex.ru`, `yandex.net`, `ya.ru`, `yastatic.net`, `music.yandex.ru`, `strm.yandex.ru`, `vk.com`, `vk.ru`, `userapi.com`, `vk-cdn.net`, `vkuseraudio.net`, `mail.ru`, `imgsmail.ru`, `mycdn.me`, `sber.ru`, `sberbank.ru`, `sberdevices.ru`, `ozon.ru`, `ozone.ru`, `ozonusercontent.com`, `wildberries.ru`, `wb.ru`, `wbbasket.ru`, `kinopoisk.ru`, `ivi.ru`, `ivi.tv`, `rutube.ru`; потоки радиостанций с `country_code=RU` из каталога Radio Browser и `assets/radio_stations_fallback.json` (`RegionRoute::DirectRF`), их CDN-домены                                                                   | **DIRECT** (напрямую)                        | Геоблокировка РФ-сервисов с зарубежных IP и деградация пропускной способности через туннель; требование `01_ТЗ` §4.1.1 и `04_ТЗ` §1       |
| **ЕС / мир (ProxyEU)**       | `youtube.com`, `music.youtube.com`, `youtu.be`, `ytimg.com`, `googlevideo.com`, `ggpht.com`, `googleusercontent.com`, `soundcloud.com`, `sndcdn.com`, `bandcamp.com`, `bcbits.com`, `lrclib.net`, `github.com`, `api.github.com`, `raw.githubusercontent.com`, `githubusercontent.com`, `objects.githubusercontent.com`, `deezer.com`, `api.deezer.com`, `dzcdn.net`, `itunes.apple.com`, `mzstatic.com`, `musicbrainz.org`, `coverartarchive.org`, `listenbrainz.org`, `radio-browser.info`, `all.api.radio-browser.info`, `*.api.radio-browser.info`, `sponsor.ajay.app`; все Lossless-релеи и зеркала из `config/endpoints_override.json` | **VPN** (выбранный outbound)                 | Доступ к зарубежным источникам, текстам, метаданным, обновлениям и Lossless-релеям; запросы к Radio Browser API — `ProxyEU` по `04_ТЗ` §1 |
| **Локальные / LAN**          | `localhost`, `127.0.0.0/8`, `::1`, `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16`, `*.local` (mDNS), адрес LAN-интерфейса устройства                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      | **DIRECT** (всегда, в любом режиме)          | LAN Connect & Handoff, LAN Jam, P2P-синхронизация, локальный sync_server в LAN; никогда не отправлять LAN-трафик в туннель                |
| **Bootstrap VPN**            | Адрес личного VPN-сервера (из узла), URL подписки/списка узлов                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               | **DIRECT** (direct dial до поднятия туннеля) | Подключение к самому серверу и обновление подписки не могут идти через ещё не установленный туннель                                       |
| **Неизвестное / не совпало** | любой прочий хост                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | **VPN** (fail-safe)                          | Не выпускать зарубежный трафик напрямую при включённом VPN                                                                                |

Правила и приоритет:

- Порядок матчинга: локальные IP/домены → точные `domain` → `domain_suffix` (по границе метки!) → `domain_keyword` (только при необходимости) → `ip_cidr` (локальные) → default.
- Режимы: **«Авто»** (таблица выше), **«Весь трафик через VPN»** (все классы, кроме локальных и bootstrap, → выбранный outbound), **«Весь трафик DIRECT»** (sing-box не запускается, прокси не используется).
- `RegionRoute` конкретной радиостанции (`DirectRF`/`ProxyEU`/`Auto`) из БД/каталога имеет приоритет для её `stream_url`; `Auto` — по домену потока (после редиректов), неизвестный → `ProxyEU`.
- Правила хранятся в репозитории (генератор в `vpn_engine`, списки доменов — в коде/ресурсах крейта или `config/`), без скачивания сторонних rule-set с CDN в рантайме.
- `domain_suffix: "ru"` обязан матчить `ru` и `*.ru`, но **не** `evilru.com`; `yandex.ru` матчит `music.yandex.ru`, но не `notyandex.ru` и не `yandex.ru.evil.com`.

### 4. Запрет утечек (Leak Guard)

- **РФ → VPN запрещено** при режиме «Авто»: РФ-класс никогда не заворачивается в туннель (кроме явного режима «Весь трафик через VPN»). Проверяется юнит-тестами таблицы и интеграционным smoke: `music.yandex.ru`, `vk.com`, `ozon.ru`, РФ-станция → `DIRECT`.
- **ЕС/мир → DIRECT запрещено** при включённом VPN: `music.youtube.com`, `rr1---sn-*.googlevideo.com`, `i.ytimg.com`, `cdn.sndcdn.com`, `lrclib.net`, `api.github.com`, `api.deezer.com`, `itunes.apple.com`, `musicbrainz.org` → `VPN`.
- **Fail-closed для VPN-класса.** Если VPN включён, но туннель не готов/упал, запросы VPN-класса обязаны завершаться ошибкой/ставить задачу в `offline_action_queue`, а не уходить в DIRECT молча. РФ-класс при этом продолжает работать напрямую. Перед переводом статуса в `connected` — health-check через loopback-прокси.
- **DNS.** Для `DIRECT`-класса используется локальный/системный резолвер; для `VPN`-класса резолвинг идёт через туннель (или доменные правила матчатся по имени до резолва); в `validate_loopback_only_config` проверь, что `dns`-секция не открывает внешний DNS-сервер и не ломает loopback-inbound.
- **`media_kit`.** Плеер не умеет per-host split внутри одного процесса: решение `DIRECT`/`PROXY` принимается классификатором **до** передачи URL в плеер; для EU-URL в опции libmpv задаётся локальный SOCKS/HTTP-прокси, для РФ-URL — без прокси. Если редирект уводит на хост другого класса — переклассифицируй конечный URL (или отключи прокси для РФ-редиректа) и не подменяй маршрут молча.
- **Никаких прямых `reqwest::Client`** в обход `network`-фабрики с маршрутизацией (проверяется code review + `rg` по крейтам).
- **Слушатели.** После запуска VPN проверь, что sing-box слушает только `127.0.0.1:<port>`; слушателей на `0.0.0.0`/`::` у процесса sing-box быть не должно.

### 5. Секреты — только `flutter_secure_storage`

- В `flutter_secure_storage` (Android Keystore / Windows Credential Manager) хранятся: конфиги личного VPN-сервера, URL-списки узлов с токенами, UUID/пароли/private keys, ключи VLESS/Reality/VMess/Trojan/Shadowsocks/Hysteria2/WireGuard, пароль/токен подписки.
- **Запрещено хранить секреты:** в SQLite (`shared/db_migrations/` — никаких колонок `password`, `token`, `secret`, `private_key`, `vpn_config` с секретами в `settings`), в `config/endpoints_override.json`, в `assets/`, в `SharedPreferences`, в файлах настроек, в логах `tracing`/`flutter`, в crash-логах, в диагностическом экспорте, в git.
- Временный конфиг sing-box (если sidecar принимает файл) создаётся в приватном каталоге приложения с ограниченными правами, не логируется и удаляется после старта/остановки; сырой конфиг не передаётся в UI.
- Логи и «Здоровье источников»: только хост/порт/пинг/имя узла; IP личного сервера, UUID, ключи и заголовки подписки — маскируются. Экспорт лога — только после санитизации.
- QR-перенос конфигурации (`app/lib/features/qr_transfer/`) — только шифрованный payload с одноразовым сессионным ключом; plaintext-конфиг в QR запрещён.
- В FFI-логах и `Debug`-выводе секретных структур — редакция (нельзя `#[derive(Debug)]` на типах с ключами без ручного `Debug`).

## Пошаговый чек-лист

1. **Классификатор маршрутов.** Изменяешь/добавляешь домен — обнови правила в `vpn_engine` и тесты классификатора:
   - позитив/негатив по каждому классу из таблицы;
   - граничные случаи: `youtube.com.evil.ru` → DIRECT (это `.ru`), `notyoutube.com` → VPN (не матч), `yandex.ru.evil.com` → VPN, `sub.music.youtube.com:443` → VPN, `MUSIC.YANDEX.RU.` → DIRECT, punycode/IDN, IPv4/IPv6-литералы, `localhost:8080`, `192.168.1.10`;
   - все три режима: «Авто», «Весь VPN», «Весь DIRECT».
2. **Генерация конфига.** Конфиг собирается из выбранного узла + inbound `{type: mixed|socks, listen: "127.0.0.1", listen_port: <free loopback port>}` + маршрутные правила; **перед запуском** вызови `vpn_engine::validate_loopback_only_config`. Добавь негативные тесты валидатора: `0.0.0.0`, `::`, `tun`, `auto_route`, отсутствие loopback, `type: http` на внешнем адресе, порт 0.
3. **Проверь конфиг самим sidecar** (синтаксис/схема) при разработке:
   ```powershell
   # путь к сгенерированному конфигу — из лога/теста, не из продакшн-вывода секретов
   & "third_party\sing-box\v1.14.11\windows-x64\sing-box.exe" check -c "<generated-config.json>"
   ```
4. **Применение маршрута в сети.** Убедись, что `rust_core/crates/network/` и `media_kit`-обвязка используют классификатор; для VPN-класса прокси — `socks5h://127.0.0.1:<port>` (или выбранный локальный mixed-протокол), для РФ/LAN — без прокси. Проверь редиректы и `media_kit` URL-путь.
5. **Fail-closed и статус.** Quick Toggle в шапке (`app/lib/features/vpn/`): `off → starting → connected(port, node, latency) → error`. При падении sidecar VPN-класс не уходит в DIRECT; ошибка видна в «Здоровье источников». «Обновить узлы и выбрать лучший»: загрузка списка (bootstrap DIRECT), парсинг форматов, замер задержки, бесшовное переключение.
6. **Секреты.** Проверь, что весь ввод/вывод секретов идёт только через `flutter_secure_storage`; конфиг в `vpn_engine` принимается из рантайма, не пишется в БД/логи; `config/endpoints_override.json` не содержит ключей.
7. **Проверка слушателей и утечек** после запуска VPN на Windows/Android:
   ```powershell
   # Windows: должен быть только loopback-листенер
   Get-NetTCPConnection -State Listen | Where-Object { $_.LocalPort -eq <port> } | Format-Table LocalAddress, LocalPort, OwningProcess
   Get-NetTCPConnection -State Listen | Where-Object { $_.LocalAddress -in @('0.0.0.0', '::') -and $_.OwningProcess -eq (Get-Process sing-box).Id }
   ```
   На Android (debug): `adb shell run-as dev.thodstein.omnimusic cat /proc/net/tcp` / логи `vpn_engine`; inbound не должен фигурировать на не-loopback адресе.
8. **Автопроверки:**
   ```powershell
   cargo test --manifest-path rust_core/Cargo.toml -p vpn_engine -p network
   cargo clippy --manifest-path rust_core/Cargo.toml -p vpn_engine -p network --all-targets -- -D warnings

   # Секреты не должны встречаться в БД-миграциях, конфигах и коде VPN
   rg -n "vless://|vmess://|trojan://|hysteria2://|wireguard://|private[_-]?key|password|secret|token" shared/db_migrations config app/lib/features/vpn rust_core/crates/vpn_engine/src

   cargo xtask check-all
   cargo xtask health-smoke
   ```
9. **При изменении контрактов** (`core_models`/`core_api`/`uniffi_bridge`) — синхронно оба моста и `cargo xtask codegen`.

## Команды проверки

```powershell
# Юнит-тесты маршрутизации/валидатора и линт
cargo test --manifest-path rust_core/Cargo.toml -p vpn_engine -p network
cargo clippy --manifest-path rust_core/Cargo.toml -p vpn_engine -p network --all-targets -- -D warnings

# Синтаксис/схема сгенерированного конфига самим sidecar (путь к конфигу — из теста/отладки)
& "third_party\sing-box\v1.14.11\windows-x64\sing-box.exe" check -c "<generated-config.json>"

# Только loopback-listener после запуска VPN (Windows)
Get-NetTCPConnection -State Listen | Where-Object { $_.LocalPort -eq <port> } | Format-Table LocalAddress, LocalPort, OwningProcess

# Секреты не должны попадать в БД/конфиги/код VPN
rg -n "vless://|vmess://|trojan://|hysteria2://|private[_-]?key|password|secret|token" shared/db_migrations config app/lib/features/vpn rust_core/crates/vpn_engine/src

cargo xtask check-all
cargo xtask health-smoke
```

## Типичные ловушки

- **`listen: "0.0.0.0"` или `"::"` в inbound** — прокси доступен всей сети/устройству; валидатор обязан отклонять, тест на это обязателен.
- **TUN-inbound или `auto_route` в конфиге** (случайно скопирован из `donors/sing-box`) — нарушение In-App политики, конфликт с системным VPN; `validate_loopback_only_config` должен ловить `type: tun`.
- **Валидатор не вызывается в продакшн-пути** (только в тестах) — регрессия конфига проходит незаметно; вызывай всегда перед spawn.
- **Секреты в `settings` таблице / `endpoints_override.json` / логах / QR** — утечка; проверяй `rg` и ревью `tracing`-полей.
- **URL-список с токеном залогирован при ошибке HTTP** (`reqwest` error с полным URL) — обрезай query/заголовки в логах.
- **Ошибка классификации суффиксов**: `evil-youtube.com` не должен матчиться как YouTube, `youtube.com.evil.ru` — это РФ-домен; тестируй границы.
- **Утечка через `media_kit`**: URL передан напрямую без прокси для EU-хоста или прокси выставлен для РФ-станции → геоблок/лишний трафик. Классифицируй до передачи в плеер.
- **Молчаливый fallback в DIRECT** при упавшем туннеле → утечка зарубежного трафика; для VPN-класса — fail-closed.
- **Забыли дождаться готовности прокси** после старта sing-box — первые запросы уходят напрямую или падают; health-check loopback до статуса `connected`.
- **Подмена sidecar** (скачанный/собранный Go бинарник, запуск из `donors/`) — проверка SHA-256 перед запуском, только `third_party/sing-box/v1.14.11/...`.
- **Даты/порт**: жёстко зашитый порт 1080 конфликтует с другими приложениями; выбирай свободный loopback-порт на старте.
- **DNS-утечка**: VPN-домены резолвятся системным DNS напрямую — доменные правила должны матчиться по имени до резолва, а DNS для туннельных запросов идти через туннель.

## Критерии готовности (Definition of Done)

- [ ] sing-box запускается только из `third_party/sing-box/v1.14.11/{android-arm64,windows-x64}/` после проверки SHA-256; inbound — только `mixed`/`socks` на `127.0.0.1:<free port>`; TUN/VpnService/`auto_route` отсутствуют.
- [ ] `vpn_engine::validate_loopback_only_config` вызывается перед каждым запуском и покрыт негативными тестами (`0.0.0.0`, `::`, `tun`, и т.д.).
- [ ] Таблица классов маршрутов реализована единым классификатором; юнит-тесты покрывают РФ, ЕС/мир, LAN, bootstrap, default и граничные домены; режимы «Авто»/«Весь VPN»/«Весь DIRECT» работают.
- [ ] Нет утечек: РФ-класс → DIRECT в «Авто»; ЕС/мир → VPN; при недоступном туннеле VPN-класс fail-closed, а не DIRECT; `reqwest` и `media_kit` используют один классификатор.
- [ ] Слушатели sing-box проверены (только loopback); health-check перед статусом `connected`.
- [ ] Секреты хранятся только в `flutter_secure_storage`; отсутствуют в SQLite, `config/endpoints_override.json`, `assets/`, логах, crash-логах, диагностике и QR (QR только шифрованный).
- [ ] UI: Quick Toggle в шапке, экран узлов/Split-Routing, «Обновить узлы и выбрать лучший», статус/пинг работают; «Здоровье источников» санитизировано.
- [ ] `cargo test -p vpn_engine -p network`, `cargo clippy`, `cargo xtask check-all`, `cargo xtask health-smoke` зелёные; при изменении контрактов выполнен `cargo xtask codegen`.
