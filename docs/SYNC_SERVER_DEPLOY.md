# OmniMusic Sync Server — руководство по развёртыванию

Самостоятельно размещаемый (self-hosted) сервис синхронизации с нулевым знанием (zero-knowledge)
для OmniMusic. Сервер — один бинарник на Rust (`sync_server/`, `axum` + `tokio` + встроенный
SQLite). Все инструменты в репозитории — Rust, Dart/Flutter, Kotlin или POSIX shell:
**Python не требуется и запрещён** (проверка `audit:no-python` в `cargo xtask check-all`).

## Модель нулевого знания

Сервер намеренно является «тупым» хранилищем:

- Клиенты локально выводят проверочный хеш (`auth_hash_hex`) из пароля и отправляют на
  `/api/register` и `/api/login` только его. Пароль никогда не покидает устройство.
- Клиент локально шифрует снимок библиотеки. Сервер хранит один непрозрачный снимок на
  пользователя: `version`, `nonce_hex`, `ciphertext_base64`, `created_at_ms`, `device_id`.
  Он не видит ключей, открытых данных и расшифрованной библиотеки.
- Вход выдаёт случайный 32-байтный bearer-токен (hex) со сроком 30 дней. Токены сессий
  хранятся в SQLite (`sessions`) и являются bearer-учётными данными: защищайте файл БД.
- В БД не хранятся stream URL, токены сторонних сервисов, VPN-конфиги и ключи шифрования.
  Секреты остаются в `flutter_secure_storage` на клиентах.
- Сервер не журналирует тела запросов, хеши аутентификации, токены и шифротекст снимков.
  Ошибки возвращаются как `{"error":"..."}` без внутренних деталей.

Поскольку сервер не может расшифровать снимки, его компрометация раскрывает метаданные
(имена пользователей, временные метки, id устройств, размеры снимков), но не содержимое
библиотеки.

## Сборка

Требуется Rust 1.101+ (или свежий стабильный toolchain). SQLite компилируется из встроенных
исходников через `rusqlite` с фичей `bundled`.

```sh
cd sync_server
cargo build --release --locked
# бинарник: target/release/omnimusic-sync-server
```

Установка на сервер:

```sh
install -Dm755 sync_server/target/release/omnimusic-sync-server \
  /usr/local/bin/omnimusic-sync-server
```

`Dockerfile` в `sync_server/` — альтернатива (многоступенчатая сборка на Rust, запуск от
непривилегированного UID/GID `10001:10001`, том `/data`).

## Конфигурация (переменные окружения и аргументы)

| Переменная                   | По умолчанию             | Назначение                                                    |
| ---------------------------- | ------------------------ | ------------------------------------------------------------- |
| `OMNIMUSIC_SYNC_DB`          | `omnimusic-sync.sqlite3` | Путь к SQLite БД; недостающие каталоги создаются при старте   |
| `OMNIMUSIC_SYNC_BIND`        | `127.0.0.1:8787`         | Адрес прослушивания TCP                                       |
| `OMNIMUSIC_SYNC_TLS`         | `off`                    | Режим TLS: `off`, `pem`, `self-signed`, `acme` (см. ниже)     |
| `OMNIMUSIC_SYNC_CERT`        | —                        | PEM-цепочка сертификата для режима `pem`                      |
| `OMNIMUSIC_SYNC_KEY`         | —                        | PEM-закрытый ключ для режима `pem`                            |
| `OMNIMUSIC_SYNC_SELF_SIGNED` | `localhost`              | Список `host[,ip]` для SAN самоподписанного сертификата       |
| `OMNIMUSIC_SYNC_DATA`        | `data`                   | Каталог данных; самоподписанные файлы пишутся в `<data>/tls/` |

Аргументы командной строки:

| Аргумент                    | Назначение                                                                 |
| --------------------------- | -------------------------------------------------------------------------- |
| `--tls-cert <path>`         | PEM-сертификат (при не заданном `OMNIMUSIC_SYNC_TLS` включает режим `pem`) |
| `--tls-key <path>`          | PEM-ключ                                                                   |
| `--self-signed <host[,ip]>` | Сгенерировать/переиспользовать самоподписанный сертификат в `<data>/tls/`  |
| `--help`                    | Показать справку                                                           |

Режим TLS определяется так: `OMNIMUSIC_SYNC_TLS`, если задан; иначе `self-signed` при наличии
`--self-signed`/`OMNIMUSIC_SYNC_SELF_SIGNED`, иначе `pem` при наличии сертификата/ключа,
иначе `off`.

## Встроенный TLS

Сервер умеет завершать TLS самостоятельно через `axum-server` 0.9.2 + `rustls` (провайдер
`ring`, без aws-lc toolchain) — reverse proxy в этом случае не обязателен.

### Режим `pem`

Используйте существующие сертификаты (Let's Encrypt/certbot, acme.sh, корпоративный CA):

```sh
OMNIMUSIC_SYNC_TLS=pem \
OMNIMUSIC_SYNC_CERT=/etc/omnimusic/fullchain.pem \
OMNIMUSIC_SYNC_KEY=/etc/omnimusic/privkey.pem \
OMNIMUSIC_SYNC_BIND=0.0.0.0:8787 \
/usr/local/bin/omnimusic-sync-server
```

или:

```sh
omnimusic-sync-server --tls-cert /etc/omnimusic/fullchain.pem \
  --tls-key /etc/omnimusic/privkey.pem
```

При старте сервер печатает SHA-256 SPKI fingerprint сертификата (`TLS SHA-256 SPKI
fingerprint: <64 hex>`). Он не является секретом и используется для пиннинга на клиентах и
пейринга. Для `pem` сервер не перечитывает файлы автоматически: после обновления сертификата
перезапустите сервис. При TLS ответы дополнительно содержат
`Strict-Transport-Security: max-age=31536000; includeSubDomains`.

### Режим `self-signed`

Подходит для LAN/домашнего сервера без публичного DNS:

```sh
OMNIMUSIC_SYNC_TLS=self-signed \
OMNIMUSIC_SYNC_SELF_SIGNED=sync.home.lan,192.168.1.20 \
OMNIMUSIC_SYNC_BIND=0.0.0.0:8787 \
OMNIMUSIC_SYNC_DATA=/var/lib/omnimusic \
/usr/local/bin/omnimusic-sync-server
```

или `omnimusic-sync-server --self-signed sync.home.lan,192.168.1.20`.

- Сертификат (ECDSA P-256) генерируется через `rcgen` 0.14 (ring, PEM) с SAN: указанные
  хосты/IP, `localhost`, `127.0.0.1`, `::1` и все обнаруженные LAN IP.
- Файлы `<data>/tls/cert.pem` и `<data>/tls/key.pem` создаются с правами `0600` на Unix.
  Если оба файла уже существуют, они переиспользуются (fingerprint стабилен между
  перезапусками). Чтобы перегенерировать сертификат (например, после смены LAN IP),
  удалите каталог `<data>/tls/` и перезапустите сервер.
- В лог выводятся путь к сертификату, список SAN и SHA-256 SPKI fingerprint.
- Клиенты подключаются по `https://` с режимом `tls_mode = pinned` или `self_signed` и
  отпечатком из пейринга; `danger_accept_invalid_certs` не используется, проверка hostname
  и срока действия сертификата сохраняется.

### Пейринг по отпечатку

Отпечаток SPKI (SHA-256) можно передать клиенту в QR/коде пейринга вместе с параметрами
соединения. Отпечаток вычисляется от DER `SubjectPublicKeyInfo` сертификата сервера:

- сервер печатает его при старте;
- клиентский Rust API `sync_engine` предоставляет `spki_sha256_hex_from_der`,
  `spki_sha256_hex_from_pem`, `normalize_spki_fingerprint` и `probe_tls_pinned` (проверка
  «TLS: срок/цепочка/SPKI»);
- отпечаток можно вычислить вручную без Python:
  `openssl x509 -in fullchain.pem -pubkey -noout | openssl pkey -pubin -outform der | sha256sum`.

Если сертификат перевыпущен, отпечаток меняется — обновите пейринг/пин на клиентах.

### Статус ACME

Режим `OMNIMUSIC_SYNC_TLS=acme` **не скомпилирован** в этой сборке: автоматическое получение
сертификатов через ACME (TLS-ALPN-01 на 443 / HTTP-01 на 80, `rustls-acme`) не доступно.
При попытке запуска сервер завершается с понятной ошибкой и не создаёт вид, что TLS работает.
Варианты:

1. Выпустите сертификаты через `certbot`/`acme.sh` и используйте `OMNIMUSIC_SYNC_TLS=pem`
   (с автоматическим перезапуском сервиса после обновления).
2. Завершайте TLS на Caddy/nginx/Traefik (ниже) и запускайте сервер в режиме `off` на
   loopback.
3. Для LAN используйте `self-signed` с пиннингом.

### systemd (встроенный TLS)

```ini
# /etc/systemd/system/omnimusic-sync.service
[Unit]
Description=OmniMusic sync server (zero-knowledge snapshot sync)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=omnimusic
Group=omnimusic
ExecStart=/usr/local/bin/omnimusic-sync-server
Environment=OMNIMUSIC_SYNC_DB=/var/lib/omnimusic/sync.sqlite3
Environment=OMNIMUSIC_SYNC_BIND=0.0.0.0:8787
Environment=OMNIMUSIC_SYNC_DATA=/var/lib/omnimusic
Environment=OMNIMUSIC_SYNC_TLS=pem
Environment=OMNIMUSIC_SYNC_CERT=/etc/omnimusic/fullchain.pem
Environment=OMNIMUSIC_SYNC_KEY=/etc/omnimusic/privkey.pem

# Перезапуск при падении; SIGTERM инициирует корректное завершение (graceful shutdown).
Restart=on-failure
RestartSec=3
TimeoutStopSec=30

StateDirectory=omnimusic
StateDirectoryMode=0750
UMask=0077

# Ограничения: серверу нужен только StateDirectory и loopback-сокеты.
NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictAddressFamilies=AF_INET AF_INET6
RestrictNamespaces=true
LockPersonality=true
MemoryDenyWriteExecute=true
CapabilityBoundingSet=
AmbientCapabilities=

[Install]
WantedBy=multi-user.target
```

Для режима `self-signed` достаточно `Environment=OMNIMUSIC_SYNC_TLS=self-signed` и
`Environment=OMNIMUSIC_SYNC_SELF_SIGNED=sync.home.lan,192.168.1.20` — сертификаты будут
созданы в `/var/lib/omnimusic/tls/` с правами `0600` (каталог `StateDirectory` принадлежит
пользователю сервиса). Для `pem` каталог с ключом должен быть доступен только `omnimusic`
(`chown root:omnimusic`, `chmod 640`), а `ProtectSystem=strict` не мешает чтению
`/etc/omnimusic`.

Установка:

```sh
sudo useradd --system --home /var/lib/omnimusic --shell /usr/sbin/nologin omnimusic
sudo install -d -o omnimusic -g omnimusic -m 0750 /var/lib/omnimusic
sudo systemctl daemon-reload
sudo systemctl enable --now omnimusic-sync
```

Файл БД (и sidecar-файлы SQLite `-wal`/`-shm`) может содержать хеши аутентификации и
активные bearer-токены сессий. Держите каталог с правами `0750`/`0700` и ограничивайте
резервные копии.

### Docker

```sh
docker build -t omnimusic-sync-server ./sync_server

# Встроенный self-signed TLS, данные и сертификат в томе /data
docker run --rm \
  -p 0.0.0.0:8787:8787 \
  -v omnimusic-sync-data:/data \
  -e OMNIMUSIC_SYNC_TLS=self-signed \
  -e OMNIMUSIC_SYNC_SELF_SIGNED=sync.home.lan,192.168.1.20 \
  omnimusic-sync-server
```

В образе уже заданы `OMNIMUSIC_SYNC_BIND=0.0.0.0:8787`,
`OMNIMUSIC_SYNC_DB=/data/store/omnimusic-sync.sqlite3`, `VOLUME /data`,
`EXPOSE 8787`, пользователь `10001:10001`. Для `pem` смонтируйте сертификаты только на
чтение и задайте `OMNIMUSIC_SYNC_TLS=pem`, `OMNIMUSIC_SYNC_CERT`, `OMNIMUSIC_SYNC_KEY`;
`OMNIMUSIC_SYNC_DATA=/data` (или другой каталог в томе) нужен для `self-signed`, чтобы
`<data>/tls/` сохранялся между перезапусками контейнера. При bind-mount хостового каталога
владелец должен быть UID `10001` (`chown -R 10001:10001 /srv/omnimusic-sync`).

## Альтернатива: TLS на reverse proxy

Если TLS завершается на прокси, запускайте sync_server в режиме `off` только на loopback
(`OMNIMUSIC_SYNC_BIND=127.0.0.1:8787`): plain HTTP с bearer-токенами и хешами нельзя
выставлять в недоверенную сеть. Прокси должен принимать тело не меньше 20 MiB, чтобы сервер
сам возвращал JSON `413`.

### Caddy

```caddyfile
# /etc/caddy/Caddyfile
sync.example.com {
    encode zstd gzip

    # Сервер сам ограничивает тело 20 MiB (JSON 413); лимит прокси чуть выше.
    request_body {
        max_size 21MB
    }

    reverse_proxy 127.0.0.1:8787
}
```

Caddy автоматически получает и продлевает сертификаты. Сервер ключует rate limit по
TCP-адресу клиента, поэтому за локальным прокси все клиенты выглядят как loopback (см.
«Ограничения скорости»).

### nginx

```nginx
# /etc/nginx/sites-available/omnimusic-sync
server {
    listen 443 ssl http2;
    server_name sync.example.com;

    ssl_certificate     /etc/letsencrypt/live/sync.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/sync.example.com/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;

    # Чуть больше лимита сервера 20 MiB, чтобы сервер вернул свой JSON 413.
    client_max_body_size 21m;

    access_log /var/log/nginx/omnimusic-sync.access.log;

    location / {
        proxy_pass http://127.0.0.1:8787;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 35s;
        proxy_send_timeout 35s;
        proxy_request_buffering off;
    }
}
```

Включение: `ln -s /etc/nginx/sites-available/omnimusic-sync /etc/nginx/sites-enabled/`,
затем `nginx -t && systemctl reload nginx`. Сертификаты — `certbot` или ваш CA.

### Traefik

```yaml
# docker-compose.yml (фрагмент)
services:
  sync:
    image: omnimusic-sync-server
    environment:
      OMNIMUSIC_SYNC_TLS: "off"
      OMNIMUSIC_SYNC_BIND: "0.0.0.0:8787"
    volumes:
      - sync-data:/data
    labels:
      - traefik.enable=true
      - traefik.http.routers.omnimusic-sync.rule=Host(`sync.example.com`)
      - traefik.http.routers.omnimusic-sync.entrypoints=websecure
      - traefik.http.routers.omnimusic-sync.tls.certresolver=letsencrypt
      - traefik.http.services.omnimusic-sync.loadbalancer.server.port=8787
```

Traefik терминирует TLS и сам получает сертификаты (certresolver). Не публикуйте порт
`8787` контейнера наружу — только через Traefik.

При любом варианте с прокси включайте HSTS на уровне прокси (встроенный сервер добавляет
HSTS только при собственном TLS).

## Ограничения скорости и запросов

Все лимиты хранятся в памяти процесса (token bucket) и сбрасываются при перезапуске.
Корзины истекают по окну и периодически чистятся (не чаще раза в 60 секунд); карта
ограничена 16 384 корзинами (при переполнении вытесняется самая старая) для защиты памяти.

| Область              | Лимит по умолчанию   | Ключ                               |
| -------------------- | -------------------- | ---------------------------------- |
| `POST /api/register` | 20 запросов / 10 мин | IP клиента                         |
| `POST /api/login`    | 20 запросов / 5 мин  | IP клиента                         |
| `POST /api/login`    | 8 попыток / 5 мин    | username (сбрасывается при успехе) |
| Остальные `/api/*`   | 120 запросов / 1 мин | IP клиента                         |

- Превышение лимита: `429 Too Many Requests`, `{"error":"rate limit exceeded"}` и заголовок
  `Retry-After` в секундах.
- `GET /health` не ограничивается.
- Ключ IP — адрес TCP-пира (`ConnectInfo`). За локальным reverse proxy все клиенты имеют
  адрес прокси; лимит по username всё равно изолирует аккаунты, но общий лимит IP делится
  между клиентами прокси. При необходимости измените `RateLimitConfig` в
  `sync_server/src/lib.rs` или разделите прокси по сетям.
- Глобальные лимиты действуют независимо: тело запроса > **20 MiB** → `413` JSON; шифротекст
  снимка ≤ **16 MiB**; запросы таймаутятся через **30 секунд** (`408`); хеши/токены — ровно
  64 hex-символа, сравнение постоянного времени.
- Заголовки безопасности ответов: `X-Content-Type-Options: nosniff`,
  `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store`,
  `Content-Security-Policy: default-src 'none'; frame-ancestors 'none'`, а при включённом TLS
  дополнительно `Strict-Transport-Security: max-age=31536000; includeSubDomains`.

## Проверка здоровья

`GET /health` не требует аутентификации и возвращает статус и версию:

```sh
curl -fsS http://127.0.0.1:8787/health
# {"status":"ok","version":"0.1.0"}

# или для встроенного TLS с пиннингом/-k на этапе проверки:
curl -fsS --cacert /path/to/cert.pem https://sync.example.com:8787/health
```

Используйте для systemd-проб, прокси и контейнеров. Наружу `/health` можно не публиковать.

## Резервное копирование SQLite

БД работает в режиме WAL. Не копируйте только `omnimusic-sync.sqlite3` при работающем
сервере (свежие данные могут быть в `-wal`). Используйте безопасные методы, все без Python:

1. Онлайн-бэкап через SQLite CLI (консистентный снимок, сервер продолжает работу):

   ```sh
   sudo -u omnimusic sqlite3 /var/lib/omnimusic/sync.sqlite3 \
     ".backup '/var/backups/omnimusic/sync-$(date +%Y%m%d-%H%M%S).sqlite3'"
   ```

2. Либо внутри SQLite (`VACUUM INTO` создаёт компактную копию):

   ```sh
   sudo -u omnimusic sqlite3 /var/lib/omnimusic/sync.sqlite3 \
     "VACUUM INTO '/var/backups/omnimusic/sync-$(date +%Y%m%d-%H%M%S).sqlite3';"
   ```

3. Офлайн-копия: остановите сервис (`systemctl stop omnimusic-sync`), скопируйте
   `.sqlite3` и sidecar-файлы `-wal`/`-shm`, запустите снова.

Пример ежедневного systemd-таймера с `sqlite3 .backup`:

```ini
# /etc/systemd/system/omnimusic-sync-backup.service
[Unit]
Description=Backup OmniMusic sync SQLite database

[Service]
Type=oneshot
User=omnimusic
Group=omnimusic
UMask=0077
ExecStart=/bin/sh -c 'mkdir -p /var/backups/omnimusic && sqlite3 /var/lib/omnimusic/sync.sqlite3 ".backup \"/var/backups/omnimusic/sync-$(date +%%Y%%m%%d-%%H%%M%%S).sqlite3\""'
```

```ini
# /etc/systemd/system/omnimusic-sync-backup.timer
[Unit]
Description=Daily OmniMusic sync backup

[Timer]
OnCalendar=daily
Persistent=true

[Install]
WantedBy=timers.target
```

Включите: `systemctl enable --now omnimusic-sync-backup.timer`. Бэкапы содержат хеши
аутентификации и активные bearer-токены: храните их зашифрованными/с ограниченным доступом
и удаляйте старые копии (например,
`find /var/backups/omnimusic -name 'sync-*.sqlite3' -mtime +14 -delete`). Восстановление:
остановите сервис, замените файл БД (удалив устаревшие `-wal`/`-shm`), запустите сервис.

Офлайн-копии можно отправлять любым привычным инструментом (`restic`, `borg`, `rsync` по SSH,
объектное хранилище). Никогда не коммитьте БД, дампы и бэкапы в Git.

## Эксплуатационный чек-лист

- [ ] Бинарник собран из отмеченного/проверенного коммита
      (`cargo test --manifest-path sync_server/Cargo.toml`).
- [ ] TLS включён одним из способов: `OMNIMUSIC_SYNC_TLS=pem`, `self-signed` (с пиннингом
      отпечатка на клиентах) или reverse proxy с HSTS; plain HTTP недоступен из недоверенных
      сетей.
- [ ] При `off` сервер слушает только `127.0.0.1:8787` и запущен от непривилегированного
      пользователя.
- [ ] Файлы ключей и `<data>/tls/` доступны только пользователю сервиса (`0600`/`0640`).
- [ ] Сертификат/отпечаток SPKI передан клиентам для пиннинга; при перевыпуске сертификата
      пейринг обновлён.
- [ ] Каталог БД с правами `0750`/`0700`; бэкапы запланированы и защищены.
- [ ] `/health` под мониторингом; поведение `429`, `413`, `408` понятно клиентам (повтор
      после `Retry-After`).
- [ ] Секреты, токены, VPN-конфиги и файлы БД не закоммичены; в скриптах развёртывания нет
      Python (только Rust/Dart/Kotlin/shell).
