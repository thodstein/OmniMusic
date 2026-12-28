-- OmniMusic shared SQLite schema, migration 0002 (Sprints 2-7).
-- Append-only, non-destructive. Keeps tracks/track_sources free of stream URLs.
-- Secrets (VPN nodes, sync passwords/keys, tokens) never belong here; only derived local state.

-- Lyrics cache and translations (LRCLIB -> NetEase -> YouTube Music cascade).
CREATE TABLE IF NOT EXISTS lyrics_cache (
    track_key TEXT PRIMARY KEY,
    track_id TEXT,
    title TEXT NOT NULL,
    artist TEXT NOT NULL,
    provider TEXT NOT NULL,
    plain TEXT,
    synced_json TEXT NOT NULL DEFAULT '[]',
    language TEXT,
    raw_lrc TEXT,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS lyrics_translations (
    track_key TEXT NOT NULL,
    target_language TEXT NOT NULL,
    provider TEXT NOT NULL,
    lines_json TEXT NOT NULL DEFAULT '[]',
    updated_at_ms INTEGER NOT NULL,
    PRIMARY KEY (track_key, target_language)
);

CREATE INDEX IF NOT EXISTS idx_lyrics_translations_updated ON lyrics_translations(updated_at_ms);

-- Taste Engine time buckets (morning/day/evening/night) and Global Ban List.
CREATE TABLE IF NOT EXISTS taste_time_weights (
    entity_type TEXT NOT NULL CHECK (entity_type IN ('track', 'artist', 'genre', 'tag')),
    entity_key TEXT NOT NULL,
    time_bucket TEXT NOT NULL CHECK (time_bucket IN ('morning', 'day', 'evening', 'night')),
    weight REAL NOT NULL DEFAULT 0.0,
    updated_at_ms INTEGER NOT NULL,
    PRIMARY KEY (entity_type, entity_key, time_bucket)
);

CREATE TABLE IF NOT EXISTS ban_list (
    entity_type TEXT NOT NULL CHECK (entity_type IN ('track', 'artist', 'genre', 'tag', 'word')),
    entity_key TEXT NOT NULL,
    reason TEXT,
    created_at_ms INTEGER NOT NULL,
    PRIMARY KEY (entity_type, entity_key)
);

CREATE INDEX IF NOT EXISTS idx_ban_list_type ON ban_list(entity_type);

-- Release Radar: tracked artists + discovered releases.
CREATE TABLE IF NOT EXISTS tracked_artists (
    artist_key TEXT PRIMARY KEY,
    display_name TEXT NOT NULL,
    external_id TEXT,
    source_id TEXT,
    last_checked_at_ms INTEGER,
    created_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS release_radar (
    id TEXT PRIMARY KEY,
    artist_key TEXT NOT NULL,
    title TEXT NOT NULL,
    album TEXT,
    release_date TEXT,
    cover_url TEXT,
    source_id TEXT,
    remote_id TEXT CHECK (remote_id IS NULL OR instr(remote_id, '://') = 0),
    discovered_at_ms INTEGER NOT NULL,
    seen INTEGER NOT NULL DEFAULT 0 CHECK (seen IN (0, 1))
);

CREATE INDEX IF NOT EXISTS idx_release_radar_date ON release_radar(release_date DESC);

-- Long-track resume positions (>20 min) and chapters/bookmarks.
CREATE TABLE IF NOT EXISTS playback_positions (
    track_id TEXT PRIMARY KEY,
    position_ms INTEGER NOT NULL DEFAULT 0 CHECK (position_ms >= 0),
    duration_ms INTEGER NOT NULL DEFAULT 0 CHECK (duration_ms >= 0),
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS track_chapters (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    track_id TEXT NOT NULL,
    title TEXT NOT NULL,
    start_ms INTEGER NOT NULL CHECK (start_ms >= 0),
    end_ms INTEGER
);

CREATE INDEX IF NOT EXISTS idx_track_chapters_track ON track_chapters(track_id, start_ms);

-- Download manager tasks (format profiles: flac / opus / mp3).
CREATE TABLE IF NOT EXISTS downloads (
    id TEXT PRIMARY KEY,
    track_id TEXT,
    title TEXT NOT NULL,
    artists_json TEXT NOT NULL DEFAULT '[]',
    source_id TEXT,
    quality TEXT NOT NULL DEFAULT 'auto',
    format TEXT NOT NULL DEFAULT 'auto',
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'downloading', 'paused', 'done', 'failed', 'cancelled')),
    progress_bytes INTEGER NOT NULL DEFAULT 0 CHECK (progress_bytes >= 0),
    total_bytes INTEGER NOT NULL DEFAULT 0 CHECK (total_bytes >= 0),
    output_path TEXT,
    error TEXT,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_downloads_status ON downloads(status, created_at_ms);

-- Radio history, recordings and "What played nearby" log.
CREATE TABLE IF NOT EXISTS radio_history (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    station_id TEXT NOT NULL,
    started_at_ms INTEGER NOT NULL,
    ended_at_ms INTEGER,
    recording_path TEXT
);

CREATE INDEX IF NOT EXISTS idx_radio_history_station ON radio_history(station_id, started_at_ms DESC);

CREATE TABLE IF NOT EXISTS radio_recordings (
    id TEXT PRIMARY KEY,
    station_id TEXT NOT NULL,
    path TEXT NOT NULL,
    started_at_ms INTEGER NOT NULL,
    ended_at_ms INTEGER,
    size_bytes INTEGER NOT NULL DEFAULT 0 CHECK (size_bytes >= 0),
    format TEXT NOT NULL DEFAULT 'stream'
);

CREATE TABLE IF NOT EXISTS now_playing_log (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    title TEXT NOT NULL,
    artist TEXT,
    source TEXT NOT NULL DEFAULT 'radio',
    recognized_at_ms INTEGER NOT NULL,
    metadata_json TEXT NOT NULL DEFAULT '{}'
);

CREATE INDEX IF NOT EXISTS idx_now_playing_recognized ON now_playing_log(recognized_at_ms DESC);

-- E2EE sync (derived metadata only; session keys live in secure storage).
CREATE TABLE IF NOT EXISTS sync_documents (
    collection TEXT NOT NULL,
    entity_id TEXT NOT NULL,
    payload_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
    PRIMARY KEY (collection, entity_id)
);

CREATE TABLE IF NOT EXISTS sync_peers (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    address TEXT,
    fingerprint TEXT,
    last_sync_at_ms INTEGER,
    created_at_ms INTEGER NOT NULL
);

-- Chords/tabs cache (ChordPro, plain text, remote HTML parsed in Rust).
CREATE TABLE IF NOT EXISTS chords_cache (
    track_key TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    artist TEXT NOT NULL,
    original_key TEXT,
    content TEXT NOT NULL,
    format TEXT NOT NULL DEFAULT 'chordpro',
    source TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

-- Smart alarm (offline fallback local track) and per-output DSP profiles.
CREATE TABLE IF NOT EXISTS alarms (
    id TEXT PRIMARY KEY,
    label TEXT NOT NULL,
    hour INTEGER NOT NULL CHECK (hour BETWEEN 0 AND 23),
    minute INTEGER NOT NULL CHECK (minute BETWEEN 0 AND 59),
    days_mask INTEGER NOT NULL DEFAULT 127,
    source_type TEXT NOT NULL DEFAULT 'wave' CHECK (source_type IN ('wave', 'playlist', 'track', 'radio')),
    source_ref TEXT,
    fade_seconds INTEGER NOT NULL DEFAULT 60 CHECK (fade_seconds >= 0),
    enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
    last_fired_date TEXT
);

CREATE TABLE IF NOT EXISTS output_dsp_profiles (
    device_id TEXT PRIMARY KEY,
    preset_id TEXT,
    auto_eq_model TEXT,
    replay_gain_target_lufs REAL NOT NULL DEFAULT -14.0,
    drc_enabled INTEGER NOT NULL DEFAULT 0 CHECK (drc_enabled IN (0, 1)),
    crossfade_ms INTEGER NOT NULL DEFAULT 0 CHECK (crossfade_ms >= 0),
    bit_perfect INTEGER NOT NULL DEFAULT 0 CHECK (bit_perfect IN (0, 1)),
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS auto_eq_cache (
    model_id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    source TEXT NOT NULL,
    bands_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_auto_eq_name ON auto_eq_cache(name);

-- Playlist import jobs/deep links and smart-playlist support.
CREATE TABLE IF NOT EXISTS import_jobs (
    id TEXT PRIMARY KEY,
    source TEXT NOT NULL,
    input TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'running', 'done', 'failed')),
    total_items INTEGER NOT NULL DEFAULT 0,
    matched_items INTEGER NOT NULL DEFAULT 0,
    report_json TEXT NOT NULL DEFAULT '{}',
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

-- Per-track computed features (BPM / Camelot / energy) for harmonic automix.
CREATE TABLE IF NOT EXISTS track_features (
    track_id TEXT PRIMARY KEY,
    bpm REAL,
    camelot TEXT,
    energy REAL,
    analyzed_at_ms INTEGER NOT NULL
);

-- Favorites/playlists/radio availability index for fast Home/Wave queries.
CREATE INDEX IF NOT EXISTS idx_play_history_started_track ON play_history(track_id, started_at_ms DESC);
CREATE INDEX IF NOT EXISTS idx_favorites_created ON favorites(created_at_ms DESC);
CREATE INDEX IF NOT EXISTS idx_radio_stations_favorite ON radio_stations(is_favorite, name);

-- Search cache for offline titles in FTS-friendly form.
CREATE TABLE IF NOT EXISTS track_search_cache (
    track_key TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    artist TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);
