# syntax=docker/dockerfile:1

FROM rust:1.101-slim-bookworm AS builder

# rusqlite's `bundled` feature compiles SQLite from C source.
RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build

COPY Cargo.toml Cargo.lock ./
COPY src ./src
RUN cargo build --release --locked --bin omnimusic-sync-server

FROM debian:bookworm-slim AS runtime

# Run as an unprivileged numeric UID/GID. /data/store is pre-created with that
# ownership so a fresh named volume mounted at /data is writable by the server.
RUN mkdir -p /data/store && chown -R 10001:10001 /data

COPY --from=builder --chown=10001:10001 \
    /build/target/release/omnimusic-sync-server \
    /usr/local/bin/omnimusic-sync-server

ENV OMNIMUSIC_SYNC_DB=/data/store/omnimusic-sync.sqlite3 \
    OMNIMUSIC_SYNC_BIND=0.0.0.0:8787 \
    OMNIMUSIC_SYNC_DATA=/data

USER 10001:10001
WORKDIR /data
VOLUME ["/data"]
EXPOSE 8787

ENTRYPOINT ["/usr/local/bin/omnimusic-sync-server"]
