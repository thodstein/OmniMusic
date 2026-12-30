//! Short-lived cache of resolved, signed audio stream URLs.
//!
//! Resolving a track through InnerTube costs a signed `googlevideo` URL that is bound to the
//! requesting client session/IP and expires. Resolving the same track repeatedly (replays,
//! queue restarts, duplicate playlist entries) both wastes requests and triggers YouTube's
//! anti-bot heuristic, so successful resolutions are reused for a few minutes and dropped early
//! when the URL itself is about to expire.

use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use crate::{now_ms, AudioStreamResult};

/// Maximum age of a cached stream resolution.
pub const STREAM_CACHE_TTL: Duration = Duration::from_secs(10 * 60);
/// Upper bound on cached resolutions (bounded memory for long sessions).
pub const STREAM_CACHE_MAX_ENTRIES: usize = 128;

struct CachedStream {
    stream: AudioStreamResult,
    stored_at: Instant,
}

fn cache() -> &'static Mutex<HashMap<String, CachedStream>> {
    static CACHE: OnceLock<Mutex<HashMap<String, CachedStream>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Returns a cached stream when it is still fresh and its signed URL has not nearly expired.
pub fn get(key: &str) -> Option<AudioStreamResult> {
    let guard = cache().lock().unwrap_or_else(|e| e.into_inner());
    let entry = guard.get(key)?;
    if entry.stored_at.elapsed() >= STREAM_CACHE_TTL {
        return None;
    }
    if let Some(expires_at_ms) = entry.stream.expires_at_ms {
        if expires_at_ms <= now_ms() + 60_000 {
            return None;
        }
    }
    Some(entry.stream.clone())
}

/// Stores a resolved stream, evicting the oldest entry when the cache is full.
pub fn put(key: String, stream: &AudioStreamResult) {
    let mut guard = cache().lock().unwrap_or_else(|e| e.into_inner());
    if guard.len() >= STREAM_CACHE_MAX_ENTRIES && !guard.contains_key(&key) {
        if let Some(oldest) = guard
            .iter()
            .min_by_key(|(_, entry)| entry.stored_at)
            .map(|(key, _)| key.clone())
        {
            guard.remove(&oldest);
        }
    }
    guard.insert(
        key,
        CachedStream {
            stream: stream.clone(),
            stored_at: Instant::now(),
        },
    );
}

/// Drops every cached resolution (used by tests and diagnostics).
pub fn clear() {
    cache().lock().unwrap_or_else(|e| e.into_inner()).clear();
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::AudioCodec;

    fn stream(expires_at_ms: Option<i64>) -> AudioStreamResult {
        AudioStreamResult {
            url_or_path: "https://example.invalid/audio".into(),
            codec: AudioCodec::Aac,
            container: "mp4".into(),
            bitrate_kbps: 128,
            sample_rate_hz: 48_000,
            bit_depth: None,
            replay_gain_db: None,
            source_id: "youtube".into(),
            is_lossless: false,
            expires_at_ms,
            sponsorblock_skip_ranges: Vec::new(),
            headers: HashMap::new(),
        }
    }

    /// The cache is process-global, so tests touching it must not run concurrently.
    fn test_lock() -> std::sync::MutexGuard<'static, ()> {
        static LOCK: Mutex<()> = Mutex::new(());
        LOCK.lock().unwrap_or_else(|e| e.into_inner())
    }

    #[test]
    fn fresh_stream_is_reused_and_expired_or_foreign_stream_is_not() {
        let _guard = test_lock();
        clear();
        put("a".into(), &stream(Some(now_ms() + 3_600_000)));
        assert!(get("a").is_some());
        assert!(get("missing").is_none());

        put("soon".into(), &stream(Some(now_ms() + 30_000)));
        assert!(
            get("soon").is_none(),
            "URL expiring within a minute must not be reused"
        );

        put("forever".into(), &stream(None));
        assert!(get("forever").is_some());
        clear();
        assert!(get("a").is_none());
    }

    #[test]
    fn cache_is_bounded() {
        let _guard = test_lock();
        clear();
        for index in 0..(STREAM_CACHE_MAX_ENTRIES + 10) {
            put(format!("k{index}"), &stream(None));
        }
        let guard = cache().lock().unwrap();
        assert_eq!(guard.len(), STREAM_CACHE_MAX_ENTRIES);
        drop(guard);
        clear();
    }
}
