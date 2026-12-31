# OmniMusic Sync Server

Self-hosted, zero-knowledge sync server for OmniMusic. It is a small standalone Rust service
(`axum` + `tokio` + bundled SQLite) that stores account verifiers, bearer sessions, and **one
opaque encrypted snapshot per user**.

The server never receives or stores passwords or plaintext library data. Clients derive
`auth_hash_hex` locally, encrypt the snapshot locally, and send only ciphertext plus metadata.

- License: GPL-3.0-or-later
- Binary: `omnimusic-sync-server`
- Version: `0.1.0`
- Pure Rust and GMS-free (no Google Play Services dependencies)

## Quick start

Requirements: Rust 1.101 (or a recent stable toolchain) with Cargo. SQLite is compiled from the
vendored source via `rusqlite`'s `bundled` feature, so no system SQLite library is needed.

```sh
cd sync_server
cargo build --release --locked
cargo run --release --locked
```

The server listens on `http://127.0.0.1:8787` and creates `omnimusic-sync.sqlite3` in the current
directory by default.

### Environment variables

| Variable                     | Default                  | Description                                                       |
| ---------------------------- | ------------------------ | ----------------------------------------------------------------- |
| `OMNIMUSIC_SYNC_DB`          | `omnimusic-sync.sqlite3` | SQLite database path (created on startup)                         |
| `OMNIMUSIC_SYNC_BIND`        | `127.0.0.1:8787`         | TCP listen address                                                |
| `OMNIMUSIC_SYNC_TLS`         | `off`                    | Transport security: `off`, `pem`, `self-signed` (or `acme` error) |
| `OMNIMUSIC_SYNC_CERT`        | —                        | PEM certificate chain for `pem` mode                              |
| `OMNIMUSIC_SYNC_KEY`         | —                        | PEM private key for `pem` mode                                    |
| `OMNIMUSIC_SYNC_SELF_SIGNED` | `localhost`              | `host[,ip]` list for generated self-signed SANs                   |
| `OMNIMUSIC_SYNC_DATA`        | `data`                   | Data directory; generated TLS files live in `<data>/tls/`         |

Command-line flags: `--tls-cert <path>`, `--tls-key <path>`, `--self-signed <host[,ip]>`,
`--help`.

PowerShell example:

```powershell
$env:OMNIMUSIC_SYNC_DB = "D:\omnimusic-data\sync.sqlite3"
$env:OMNIMUSIC_SYNC_BIND = "127.0.0.1:8787"
cargo run --release --locked
```

POSIX shell example with generated self-signed TLS:

```sh
OMNIMUSIC_SYNC_TLS=self-signed \
OMNIMUSIC_SYNC_SELF_SIGNED=sync.home.lan,192.168.1.20 \
OMNIMUSIC_SYNC_DATA=/var/lib/omnimusic \
OMNIMUSIC_SYNC_BIND=0.0.0.0:8787 \
cargo run --release --locked
```

Stop the server with `Ctrl+C` (or `SIGTERM` on Unix). It shuts down gracefully in both plain
HTTP and TLS modes.

## Docker

The image is multi-stage: a Rust bookworm builder compiles the release binary, and the runtime is
`debian:bookworm-slim` running as non-root UID/GID `10001:10001` with a `/data` volume.

From the repository root:

```sh
docker build -t omnimusic-sync-server ./sync_server
docker run --rm \
  -p 127.0.0.1:8787:8787 \
  -v omnimusic-sync-data:/data \
  omnimusic-sync-server
```

Inside the image:

- `OMNIMUSIC_SYNC_BIND=0.0.0.0:8787`
- `OMNIMUSIC_SYNC_DB=/data/store/omnimusic-sync.sqlite3`
- `VOLUME /data`, `EXPOSE 8787`
- Non-root user `10001:10001`
- `/data/store` is pre-created with UID/GID `10001:10001`, so a fresh named volume mounted at
  `/data` is writable by the non-root process.

If you use a host bind mount instead of a named volume, make the host directory writable by UID
`10001` (for example `chown -R 10001:10001 /srv/omnimusic-sync`); the binary creates missing
parent directories of `OMNIMUSIC_SYNC_DB` when permitted.

### Transport security

The listener defaults to loopback for local use. Three deployment options exist:

- `OMNIMUSIC_SYNC_TLS=pem` with `--tls-cert/--tls-key` (or `OMNIMUSIC_SYNC_CERT/KEY`): built-in
  TLS 1.2/1.3 via `axum-server` 0.9.2 + `rustls` (ring). The SHA-256 SPKI fingerprint is
  printed on startup for client pinning; responses include `Strict-Transport-Security`.
- `OMNIMUSIC_SYNC_TLS=self-signed` (or `--self-signed host[,ip]`): `rcgen` generates an ECDSA
  P-256 certificate with SANs (configured hosts/IPs, `localhost`, `127.0.0.1`, `::1`, LAN IPs).
  Files are written to `<data>/tls/cert.pem` and `key.pem` with mode `0600` on Unix and reused
  on restart while keeping the printed fingerprint stable.
- `OMNIMUSIC_SYNC_TLS=off` (default): plain HTTP for loopback or a TLS-terminating reverse
  proxy (Caddy/nginx/Traefik).

`OMNIMUSIC_SYNC_TLS=acme` is not compiled into this build and fails at startup with an explicit
message; issue certificates with certbot/acme.sh and use `pem`, or terminate TLS at a proxy. See
`docs/SYNC_SERVER_DEPLOY.md` for systemd/Docker/nginx/Caddy/Traefik examples and fingerprint
pairing. Never expose plain HTTP bearer tokens to untrusted networks.

## HTTP API

Base URL: `http://<host>:<port>`

- Request bodies are JSON (`Content-Type: application/json`).
- Responses with content are JSON. Errors always have the shape `{"error":"..."}`.
- Maximum request body size is **20 MiB** (`DefaultBodyLimit`); requests over the limit receive
  `413` with a JSON error.
- Request handling has a **30 second** timeout; a timed-out request receives `408` with a JSON
  error.
- `/api/register` and `/api/login` are rate limited per client IP and (for login) per username;
  see `docs/SYNC_SERVER_DEPLOY.md` for limits and `429`/`Retry-After` behavior.
- Authenticated endpoints require `Authorization: Bearer <token>`.
- `204 No Content` responses have an empty body.

### Endpoints

| Method   | Path                       | Auth   | Success                                     |
| -------- | -------------------------- | ------ | ------------------------------------------- |
| `GET`    | `/health`                  | No     | `200 {"status":"ok","version":"0.1.0"}`     |
| `POST`   | `/api/register`            | No     | `201 {"username":"..."}`                    |
| `POST`   | `/api/login`               | No     | `200 {"token":"<hex>","expires_at_ms":...}` |
| `POST`   | `/api/logout`              | Bearer | `204`                                       |
| `GET`    | `/api/snapshot/{username}` | Bearer | `200` snapshot JSON, or `404`               |
| `PUT`    | `/api/snapshot/{username}` | Bearer | `200 {"version":n,"saved":true}`            |
| `DELETE` | `/api/snapshot/{username}` | Bearer | `204`                                       |
| `GET`    | `/api/devices/{username}`  | Bearer | `200` array of device entries               |

#### `GET /health`

Returns liveness and the crate version:

```json
{ "status": "ok", "version": "0.1.0" }
```

#### `POST /api/register`

Request:

```json
{
  "username": "alice",
  "auth_hash_hex": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
}
```

Validation:

- `username`: 3-64 characters from `[a-zA-Z0-9_.-]`.
- `auth_hash_hex`: exactly 64 lowercase hexadecimal characters.

Responses:

- `201 {"username":"alice"}` on success.
- `400` with JSON error on validation failure.
- `409 {"error":"username already exists"}` if the username is taken.

#### `POST /api/login`

Request uses the same fields as registration. The supplied auth hash is compared against the
stored value in constant-time-ish fashion (same error for unknown user and wrong hash).

- `200 {"token":"<64 lowercase hex chars>","expires_at_ms":<unix ms>}` on success.
  The token is 32 random bytes encoded as hex; it expires 30 days after login.
- `401 {"error":"invalid credentials"}` on mismatch or unknown user.
- `400` on malformed request fields.

#### `POST /api/logout`

Requires `Authorization: Bearer <token>`. Revokes only that session.

- `204` on success.
- `401` with JSON error if the token is missing, malformed, unknown, or expired.

#### Snapshot JSON

The snapshot object is:

```json
{
  "version": 1,
  "nonce_hex": "0123456789abcdef0123456789abcdef0123456789abcdef",
  "ciphertext_base64": "Y2lwaGVydGV4dA==",
  "created_at_ms": 1700000000000,
  "device_id": "laptop-1"
}
```

All payload fields are opaque to the server except for the validation rules below. The server
never decrypts or inspects `ciphertext_base64`.

#### `GET /api/snapshot/{username}`

- `401` if the bearer token is missing, invalid, or expired.
- `403` if the token belongs to a different username.
- `404 {"error":"snapshot not found"}` if the user has no saved snapshot.
- `200` with the snapshot JSON above otherwise.

#### `PUT /api/snapshot/{username}`

Request body: snapshot JSON. The path username must match the bearer token's owner
(`401` for invalid/expired token, `403` for a different user). Authentication is checked before
body validation.

Validation:

- `version` >= `1`
- `created_at_ms` >= `0`
- `nonce_hex`: exactly 48 hexadecimal characters (24 bytes)
- `ciphertext_base64`: non-empty and at most 16 MiB (`16 * 1024 * 1024` bytes)
- `device_id`: string (stored opaquely)

Write semantics are **last-write-wins by `created_at_ms`**:

- If the user has no snapshot, it is created.
- If `incoming.created_at_ms >= existing.created_at_ms`, the snapshot is replaced and the
  response is `200 {"version":<incoming.version>,"saved":true}`.
- If `incoming.created_at_ms < existing.created_at_ms`, the write is rejected with
  `409 {"error":"stale snapshot"}` and the stored snapshot is unchanged.
- Validation failures return `400` with a JSON error.

#### `DELETE /api/snapshot/{username}`

Requires a bearer token belonging to `{username}` (`401`/`403` otherwise). Deletes the stored
snapshot. The operation is idempotent: it returns `204` even if no snapshot exists.

#### `GET /api/devices/{username}`

Requires a bearer token belonging to `{username}`. Returns distinct `device_id` +
`created_at_ms` pairs from snapshots as a JSON array:

```json
[{ "device_id": "laptop-1", "created_at_ms": 1700000000000 }]
```

Because the current schema keeps one snapshot per user, the array has zero or one entry. It
returns `403` for a token belonging to another user and `401` for an invalid/expired token.

### Error status summary

All error responses are `{"error":"<message>"}`:

| Status | When                                                           |
| ------ | -------------------------------------------------------------- |
| `400`  | Validation failure, malformed JSON, invalid path/body shape    |
| `401`  | Missing/invalid/expired bearer token, wrong login credentials  |
| `403`  | Valid token, but it belongs to a different username            |
| `404`  | Unknown route or missing snapshot                              |
| `405`  | Known route with unsupported HTTP method                       |
| `408`  | Request exceeded the 30-second timeout                         |
| `409`  | Duplicate username on registration, or stale snapshot on `PUT` |
| `413`  | Request body exceeds 20 MiB                                    |
| `415`  | JSON endpoint called without `Content-Type: application/json`  |
| `429`  | Rate limit exceeded (JSON error + `Retry-After` header)        |
| `500`  | Internal error (details are logged server-side, not returned)  |

### Example session with curl

The values below are placeholders. Replace `AUTH_HASH` with the 64-character lowercase hex hash
derived by the real client, and copy the token returned by login.

```sh
BASE=http://127.0.0.1:8787
AUTH_HASH=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
NONCE=0123456789abcdef0123456789abcdef0123456789abcdef

curl -sS -X POST "$BASE/api/register" \
  -H 'Content-Type: application/json' \
  -d "{\"username\":\"alice\",\"auth_hash_hex\":\"$AUTH_HASH\"}"

curl -sS -X POST "$BASE/api/login" \
  -H 'Content-Type: application/json' \
  -d "{\"username\":\"alice\",\"auth_hash_hex\":\"$AUTH_HASH\"}"
# => {"token":"<TOKEN>","expires_at_ms":...}

export TOKEN='<TOKEN>'

curl -sS -X PUT "$BASE/api/snapshot/alice" \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -d "{\"version\":1,\"nonce_hex\":\"$NONCE\",\"ciphertext_base64\":\"Y2lwaGVydGV4dA==\",\"created_at_ms\":1700000000000,\"device_id\":\"laptop-1\"}"

curl -sS "$BASE/api/snapshot/alice" \
  -H "Authorization: Bearer $TOKEN"

curl -sS "$BASE/api/devices/alice" \
  -H "Authorization: Bearer $TOKEN"

curl -sS -X DELETE "$BASE/api/snapshot/alice" \
  -H "Authorization: Bearer $TOKEN"

curl -sS -X POST "$BASE/api/logout" \
  -H "Authorization: Bearer $TOKEN"
```

## Storage

SQLite is initialized on startup with idempotent `CREATE TABLE IF NOT EXISTS` statements. WAL
journal mode, foreign keys, a 5-second busy timeout, and `synchronous=NORMAL` are enabled.

```sql
CREATE TABLE IF NOT EXISTS users (
    username TEXT PRIMARY KEY NOT NULL,
    auth_hash_hex TEXT NOT NULL,
    created_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS sessions (
    token TEXT PRIMARY KEY NOT NULL,
    username TEXT NOT NULL REFERENCES users(username) ON DELETE CASCADE,
    expires_at_ms INTEGER NOT NULL,
    created_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_sessions_username ON sessions(username);
CREATE INDEX IF NOT EXISTS idx_sessions_expires_at ON sessions(expires_at_ms);

CREATE TABLE IF NOT EXISTS snapshots (
    username TEXT PRIMARY KEY NOT NULL REFERENCES users(username) ON DELETE CASCADE,
    version INTEGER NOT NULL,
    nonce_hex TEXT NOT NULL,
    ciphertext_base64 TEXT NOT NULL,
    created_at_ms INTEGER NOT NULL,
    device_id TEXT NOT NULL
);
```

Notes:

- The database stores no passwords, plaintext snapshots, VPN configs, or encryption keys.
- Session tokens are bearer credentials and are stored in the `sessions` table; protect the
  SQLite file (including `-wal`/`-shm` sidecars) with filesystem permissions and backups.
- Expired sessions are cleaned up when a user logs in, and rejected on all authenticated calls.
- `ON DELETE CASCADE` removes a user's sessions/snapshot if a user row is deleted manually.

## Development and checks

Run from `sync_server/`:

```sh
cargo fmt --check
cargo clippy -- -D warnings
cargo test
```

The integration tests in `tests/api.rs` use `tower::ServiceExt::oneshot` with a temporary SQLite
database and cover health, registration validation/duplicates, login (including wrong
credentials and token randomness), logout revocation, snapshot round-trip, last-write-wins stale
rejection, cross-user authorization, snapshot validation, JSON error handling, body-size limits,
and session expiry.

`tests/tls.rs` starts real TLS listeners and verifies self-signed handshakes with a
`tokio-rustls` client that trusts the generated certificate, rejection of a wrong hostname, PEM
file loading, HSTS on TLS responses, and unchanged plain HTTP (`off`) behavior. Unit tests in
`src/tls.rs` cover SAN construction, fingerprint stability and 0600 permissions on Unix.

Server code layout:

- `src/lib.rs`: database initialization, router, handlers, validation, and unit tests
- `src/tls.rs`: TLS modes, PEM/self-signed material, SPKI fingerprints, SAN discovery
- `src/main.rs`: binary entry point, CLI/env configuration, HTTP/TLS listeners, graceful shutdown
- `tests/api.rs`: HTTP-level integration tests
- `tests/tls.rs`: TLS handshake and PEM/self-signed integration tests

## License

GPL-3.0-or-later.
