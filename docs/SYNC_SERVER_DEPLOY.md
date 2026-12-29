# OmniMusic Sync Server — Deployment Guide

Self-hosted, zero-knowledge encrypted snapshot sync service for OmniMusic. The server is a single
Rust binary (`sync_server/`, `axum` + `tokio` + bundled SQLite). All tooling in this repository is
Rust, Dart/Flutter, Kotlin, or POSIX shell: **no Python is required or permitted** (see
`audit:no-python` in `cargo xtask check-all`).

## Zero-knowledge model

The server is deliberately dumb storage:

- Clients derive an authentication verifier (`auth_hash_hex`) locally from the user's password and
  send only that verifier to `/api/register` and `/api/login`. The password never leaves the
  device.
- The client encrypts the library snapshot locally. The server stores one opaque snapshot per user:
  `version`, `nonce_hex`, `ciphertext_base64`, `created_at_ms`, `device_id`. It never sees keys,
  plaintext snapshot data, or decrypted library contents.
- Login issues a random 32-byte bearer token (hex encoded) with a 30-day expiry. Session tokens are
  stored in SQLite (`sessions` table) and are bearer credentials: protect the database file.
- No stream URLs, tokens, VPN configs, or encryption keys are stored in the database. Secrets stay
  in `flutter_secure_storage` on clients.
- The server logs no request bodies, auth hashes, tokens, or snapshot ciphertext. Errors are returned
  as `{"error":"..."}` without internal details.

Because the server cannot decrypt snapshots, a compromised server exposes metadata (usernames,
timestamps, device ids, snapshot sizes) but not plaintext library contents.

## Build

Requirements: recent stable Rust (1.101+). SQLite is vendored via `rusqlite`'s `bundled` feature.

```sh
cd sync_server
cargo build --release --locked
# binary: target/release/omnimusic-sync-server
```

To install on a server:

```sh
install -Dm755 sync_server/target/release/omnimusic-sync-server \
  /usr/local/bin/omnimusic-sync-server
```

The Dockerfile in `sync_server/` is an alternative (multi-stage Rust builder, non-root UID/GID
`10001:10001`, `/data` volume).

## Configuration (environment variables)

| Variable              | Default                  | Description                                                              |
| --------------------- | ------------------------ | ------------------------------------------------------------------------ |
| `OMNIMUSIC_SYNC_DB`   | `omnimusic-sync.sqlite3` | SQLite database path. Missing parent directories are created on startup. |
| `OMNIMUSIC_SYNC_BIND` | `127.0.0.1:8787`         | TCP listen address. Keep it on loopback behind a TLS proxy.              |

The server speaks plain HTTP and does not terminate TLS. Bind it to `127.0.0.1` and expose it only
through a TLS-terminating reverse proxy (or a private VPN/mesh).

## systemd service example

The service runs as a dedicated unprivileged user and keeps its data under `/var/lib/omnimusic`.
`StateDirectory` creates the directory with the service user's ownership; the database is created
on first start.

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
Environment=OMNIMUSIC_SYNC_BIND=127.0.0.1:8787

# Restart on crashes; SIGTERM triggers graceful shutdown in main.rs.
Restart=on-failure
RestartSec=3
TimeoutStopSec=30

StateDirectory=omnimusic
StateDirectoryMode=0750
UMask=0077

# Hardening: the server only needs its state directory and outbound-free loopback sockets.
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

Setup:

```sh
sudo useradd --system --home /var/lib/omnimusic --shell /usr/sbin/nologin omnimusic
sudo install -d -o omnimusic -g omnimusic -m 0750 /var/lib/omnimusic
sudo systemctl daemon-reload
sudo systemctl enable --now omnimusic-sync
```

The database file (plus SQLite `-wal`/`-shm` sidecars) may contain auth hashes and active session
bearer tokens. Keep the directory mode at `0750`/`0700` and restrict backups accordingly.

## Reverse proxy TLS termination

Never expose the plain HTTP listener directly to the internet: bearer tokens and auth hashes would
travel in cleartext. The examples below terminate TLS and proxy to `127.0.0.1:8787`, keeping the
20 MiB request body limit in mind.

### Caddy

```caddyfile
# /etc/caddy/Caddyfile
sync.example.com {
    encode zstd gzip

    # Handlers enforce a 20 MiB body limit (413 JSON); raise the proxy cap above it.
    request_body {
        max_size 21MB
    }

    reverse_proxy 127.0.0.1:8787
}
```

Caddy obtains and renews certificates automatically. Do not add `header_up X-Forwarded-For` trust
assumptions on the server side; the server keys per-IP limits on the TCP peer address, so behind a
local proxy all proxied clients share the proxy's loopback address (see "Rate limiting" below).

### nginx

```nginx
# /etc/nginx/sites-available/omnimusic-sync
server {
    listen 443 ssl http2;
    server_name sync.example.com;

    ssl_certificate     /etc/letsencrypt/live/sync.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/sync.example.com/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;

    # Slightly above the server's 20 MiB limit so the server returns its JSON 413.
    client_max_body_size 21m;

    # Do not log bearer tokens in query strings; these endpoints use headers only.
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

Enable with `ln -s /etc/nginx/sites-available/omnimusic-sync /etc/nginx/sites-enabled/` and
`nginx -t && systemctl reload nginx`. Obtain certificates with `certbot` or your CA tooling.

Optional defence in depth: restrict `/api/register` and `/api/login` by source if only a small group
of devices uses the server, and always require HTTPS (HSTS at the proxy layer).

## Rate limiting and request limits

All limits are in-memory (per process), token-bucket based, and reset on restart. Buckets expire
after their window and stale entries are pruned periodically (at most every 60 seconds); the map is
capped at 16,384 buckets (oldest evicted first) to bound memory under abuse.

| Scope                     | Default limit        | Key                         |
| ------------------------- | -------------------- | --------------------------- |
| `POST /api/register`      | 20 requests / 10 min | client IP                   |
| `POST /api/login`         | 20 requests / 5 min  | client IP                   |
| `POST /api/login`         | 8 attempts / 5 min   | username (reset on success) |
| All other `/api/*` routes | 120 requests / 1 min | client IP                   |

- Exceeding a limit returns `429 Too Many Requests` with `{"error":"rate limit exceeded"}` and a
  `Retry-After` header in seconds.
- `GET /health` is never rate limited.
- The per-IP key uses the TCP peer address (`ConnectInfo`). When running behind a local reverse
  proxy, all clients appear as the proxy address; the per-username login limit still isolates
  accounts, but the per-IP register/login budget is shared across clients of that proxy. Scale the
  limits in `sync_server/src/lib.rs` (`RateLimitConfig`) or split proxies per network if needed.
- Global limits remain enforced independently: request bodies over **20 MiB** get `413` JSON,
  snapshot ciphertext is capped at **16 MiB**, requests time out after **30 seconds** (`408`), and
  auth hashes/tokens must be exactly 64 lowercase hex characters and are compared in constant time.
- Responses include security headers: `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`,
  `Referrer-Policy: no-referrer`, `Cache-Control: no-store`, and a restrictive
  `Content-Security-Policy`.

## Health endpoint

`GET /health` is unauthenticated and returns liveness plus the server version:

```sh
curl -fsS http://127.0.0.1:8787/health
# {"status":"ok","version":"0.1.0"}
```

Use it for systemd/proxy/container probes. For a public probe, route `/health` through the proxy or
check it locally; it does not touch the database.

## Backing up SQLite

The database runs in WAL mode. Do not copy only `omnimusic-sync.sqlite3` while the server is
running (the newest committed data may live in `-wal`). Use one of these SQL-safe methods, all
without Python:

1. Online backup with the SQLite CLI (consistent snapshot, server stays up):

   ```sh
   sudo -u omnimusic sqlite3 /var/lib/omnimusic/sync.sqlite3 \
     ".backup '/var/backups/omnimusic/sync-$(date +%Y%m%d-%H%M%S).sqlite3'"
   ```

2. Or inside SQLite (`VACUUM INTO` creates a compact copy):

   ```sh
   sudo -u omnimusic sqlite3 /var/lib/omnimusic/sync.sqlite3 \
     "VACUUM INTO '/var/backups/omnimusic/sync-$(date +%Y%m%d-%H%M%S).sqlite3';"
   ```

3. Offline copy: stop the service (`systemctl stop omnimusic-sync`), copy the `.sqlite3` file plus
   any `-wal`/`-shm` sidecars, then start it again.

Example daily systemd timer using `sqlite3 .backup`:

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

Enable with `systemctl enable --now omnimusic-sync-backup.timer`. Backups contain auth hashes and
active bearer tokens: store them encrypted/restricted, and prune old copies (for example with
`find /var/backups/omnimusic -name 'sync-*.sqlite3' -mtime +14 -delete`). Restore by stopping the
service, replacing the database file (removing stale `-wal`/`-shm` sidecars), and starting it.

Off-site copy can use any tool you already run (`restic`, `borg`, `rsync` over SSH, or object
storage). Never commit database files, dumps, or backups to Git.

## Operational checklist

- [ ] Binary built from a tagged/audited commit (`cargo test --manifest-path sync_server/Cargo.toml`).
- [ ] `OMNIMUSIC_SYNC_BIND=127.0.0.1:8787` (loopback only), service runs as unprivileged user.
- [ ] TLS terminates at Caddy/nginx; plain HTTP is not reachable from untrusted networks.
- [ ] Database directory permissions restricted (`0750`/`0700`), backups scheduled and encrypted.
- [ ] `/health` monitored; `429`, `413`, `408` behavior understood by clients (clients retry after
      `Retry-After`).
- [ ] No secrets, tokens, VPN configs, or database files committed to the repository; no Python in
      deployment scripts (Rust/Dart/Kotlin/shell only).
