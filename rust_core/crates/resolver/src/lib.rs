//! Cascade stream resolver, cross-source deduplication and Smart Replace ranking.

use std::collections::{BTreeMap, HashMap};
use std::path::Path;
use std::sync::Arc;

use core_models::{
    normalize_for_match, AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, TimeRange,
};
use plugin_traits::{MusicSource, SourceError};

/// Hard budget for one Smart Replace provider search. A blocked YouTube egress typically times
/// out after 8 s per request; bounding every provider keeps full-track resolution responsive.
const SMART_SEARCH_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(7);
/// Hard budget for one candidate × provider stream resolution attempt.
const SMART_RESOLVE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(8);
/// Hedged cascade: every source resolves concurrently, and after the first provider yields a
/// stream the higher-priority providers get this grace window to answer before the lower-priority
/// winner is accepted. Keeps playback fast on egresses where high-priority providers hang.
const CASCADE_GRACE: std::time::Duration = std::time::Duration::from_millis(1_500);
/// Hard budget for a single cascade source attempt (a hanging provider never blocks resolution
/// for longer than this, even when every provider is unreachable).
const CASCADE_SOURCE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(12);

/// Result of one Smart Replace provider search task with its cascade index.
type ProviderSearchOutcome = (
    usize,
    String,
    Result<Result<Vec<CanonicalTrack>, SourceError>, tokio::time::error::Elapsed>,
);
/// Result of one Smart Replace candidate × provider stream resolve task.
type ProviderResolveOutcome = (
    usize,
    String,
    Result<Result<AudioStreamResult, SourceError>, tokio::time::error::Elapsed>,
);

/// Error returned when no cascade level can produce a playable stream.
#[derive(Debug, thiserror::Error)]
pub enum ResolveError {
    #[error("track has neither a usable local file nor any provider hint")]
    NoPlayableSource,
    #[error("all cascade levels failed: {}", .0.join(" | "))]
    CascadeExhausted(Vec<String>),
}

/// Result of one successful cascade resolution.
#[derive(Debug, Clone)]
pub struct ResolvedStream {
    pub stream: AudioStreamResult,
    pub attempts: Vec<String>,
}

/// Boxed future used by [`StreamValidator`].
pub type BoxFuture<'a, T> = std::pin::Pin<Box<dyn std::future::Future<Output = T> + Send + 'a>>;

/// Optional async check that a resolved stream URL actually serves bytes. Guarding against
/// 403/expired signed URLs inside the cascade lets it fall through to the next provider
/// (e.g. previews) instead of handing a dead URL to the player.
pub trait StreamValidator: Send + Sync {
    fn validate<'a>(&'a self, stream: &'a AudioStreamResult) -> BoxFuture<'a, bool>;
}

/// Executes the 6-level audio cascade for one canonical track.
///
/// Level 1 is the local file/cache and is handled here. Further levels are the ordered
/// [`MusicSource`] adapters. Smart Replace is intrinsic: any provider failure (403/404/410,
/// cipher-only response, missing remote id, network error) falls through to the next provider.
pub struct CascadeResolver {
    sources: Vec<Arc<dyn MusicSource>>,
}

impl CascadeResolver {
    pub fn new(sources: Vec<Arc<dyn MusicSource>>) -> Self {
        Self { sources }
    }

    pub fn sources(&self) -> &[Arc<dyn MusicSource>] {
        &self.sources
    }

    /// Resolves a track and, when every hinted source fails, performs a Smart Replace search across
    /// all configured providers (exact ISRC / fuzzy Artist+Title / duration ±5s / Explicit priority).
    pub async fn resolve_with_smart_replace(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<ResolvedStream, ResolveError> {
        self.resolve_with_smart_replace_validated(track, quality, None)
            .await
    }

    /// Same as [`Self::resolve_with_smart_replace`] but verifies each candidate stream with
    /// `validator` before accepting it; a rejected stream falls through to the next source.
    pub async fn resolve_with_smart_replace_validated(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
        validator: Option<&dyn StreamValidator>,
    ) -> Result<ResolvedStream, ResolveError> {
        match self.resolve_validated(track, quality, validator).await {
            Ok(result) => Ok(result),
            Err(first_err) => {
                let attempts = match &first_err {
                    ResolveError::CascadeExhausted(list) => list.clone(),
                    ResolveError::NoPlayableSource => vec!["local: miss".to_string()],
                };
                let query = format!(
                    "{} {}",
                    track.artists.first().cloned().unwrap_or_default(),
                    track.title
                );
                let filter = core_models::SearchFilter {
                    limit: 15,
                    include_explicit: true,
                    country: None,
                };
                // Providers that already refused this egress (anti-bot / proxy required) are not
                // hammered again for every Smart Replace candidate: that only deepens the block.
                let mut disabled_sources: Vec<String> = attempts
                    .iter()
                    .filter(|line| is_egress_blocked(line))
                    .filter_map(|line| line.split(':').next().map(ToOwned::to_owned))
                    .collect();
                let mut candidates: Vec<CanonicalTrack> = Vec::new();
                let mut try_attempts = attempts.clone();
                // Search every remaining provider concurrently with a hard per-provider timeout:
                // a blocked YouTube egress must never delay SoundCloud/JioSaavn full-track
                // candidates by tens of seconds.
                let mut search_set = tokio::task::JoinSet::new();
                for (index, source) in self.sources.iter().enumerate() {
                    if disabled_sources.iter().any(|s| s == source.source_id()) {
                        continue;
                    }
                    let source = Arc::clone(source);
                    let query = query.trim().to_string();
                    let filter = filter.clone();
                    search_set.spawn(async move {
                        let outcome = tokio::time::timeout(
                            SMART_SEARCH_TIMEOUT,
                            source.search(&query, &filter),
                        )
                        .await;
                        (index, source.source_id().to_string(), outcome)
                    });
                }
                let mut search_outcomes: Vec<ProviderSearchOutcome> = Vec::new();
                while let Some(joined) = search_set.join_next().await {
                    if let Ok(outcome) = joined {
                        search_outcomes.push(outcome);
                    }
                }
                // Keep cascade order deterministic regardless of task completion order.
                search_outcomes.sort_by_key(|(index, _, _)| *index);
                for (_, source_id, outcome) in search_outcomes {
                    match outcome {
                        Ok(Ok(mut found)) => {
                            for candidate in &mut found {
                                // Preserve provenance even if a provider did not add its hint.
                                candidate
                                    .source_hints
                                    .entry(source_id.clone())
                                    .or_insert_with(|| candidate.id.clone());
                            }
                            candidates.extend(found);
                        }
                        Ok(Err(err)) => {
                            let line = format!("{source_id} search: {err}");
                            if is_egress_blocked(&line) && !disabled_sources.contains(&source_id) {
                                disabled_sources.push(source_id);
                            }
                            try_attempts.push(line);
                        }
                        Err(_) => {
                            let line = format!(
                                "{source_id} search: timed out after {}s",
                                SMART_SEARCH_TIMEOUT.as_secs()
                            );
                            if !disabled_sources.contains(&source_id) {
                                disabled_sources.push(source_id);
                            }
                            try_attempts.push(line);
                        }
                    }
                }
                let ranked = rank_smart_replace(track, &candidates);
                // Bounded fan-out: 3 best candidates × enabled providers keeps the fallback fast
                // and avoids triggering anti-bot rate limits on any single provider.
                for (candidate, score) in ranked.into_iter().take(3) {
                    let mut resolve_set = tokio::task::JoinSet::new();
                    for (index, source) in self.sources.iter().enumerate() {
                        if disabled_sources.iter().any(|s| s == source.source_id()) {
                            continue;
                        }
                        let source = Arc::clone(source);
                        let candidate = candidate.clone();
                        let quality = quality.clone();
                        resolve_set.spawn(async move {
                            let outcome = tokio::time::timeout(
                                SMART_RESOLVE_TIMEOUT,
                                source.resolve_stream(&candidate, &quality),
                            )
                            .await;
                            (index, source.source_id().to_string(), outcome)
                        });
                    }
                    let mut outcomes: Vec<ProviderResolveOutcome> = Vec::new();
                    while let Some(joined) = resolve_set.join_next().await {
                        if let Ok(outcome) = joined {
                            outcomes.push(outcome);
                        }
                    }
                    outcomes.sort_by_key(|(index, _, _)| *index);
                    for (_, source_id, outcome) in outcomes {
                        match outcome {
                            Ok(Ok(stream)) => {
                                if let Some(check) = validator {
                                    if !check.validate(&stream).await {
                                        try_attempts.push(format!(
                                            "smart-replace {} via {}: stream rejected by HTTP check",
                                            candidate.title, source_id
                                        ));
                                        continue;
                                    }
                                }
                                try_attempts.push(format!(
                                    "smart-replace: {} via {} (score {score})",
                                    candidate.title, source_id
                                ));
                                return Ok(ResolvedStream {
                                    stream,
                                    attempts: try_attempts,
                                });
                            }
                            Ok(Err(err)) => {
                                let line = format!(
                                    "smart-replace {} via {}: {err}",
                                    candidate.title, source_id
                                );
                                if is_egress_blocked(&line)
                                    && !disabled_sources.contains(&source_id)
                                {
                                    disabled_sources.push(source_id);
                                }
                                try_attempts.push(line);
                            }
                            Err(_) => try_attempts.push(format!(
                                "smart-replace {} via {}: timed out after {}s",
                                candidate.title,
                                source_id,
                                SMART_RESOLVE_TIMEOUT.as_secs()
                            )),
                        }
                    }
                }
                Err(ResolveError::CascadeExhausted(try_attempts))
            }
        }
    }

    /// Resolves `track` starting from the local file, then each provider in order.
    pub async fn resolve(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<ResolvedStream, ResolveError> {
        self.resolve_validated(track, quality, None).await
    }

    /// Resolves `track` starting from the local file, then each provider in order, optionally
    /// validating each stream URL before accepting it.
    pub async fn resolve_validated(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
        validator: Option<&dyn StreamValidator>,
    ) -> Result<ResolvedStream, ResolveError> {
        let mut attempts = Vec::new();
        if let Some(local) = resolve_local(track) {
            attempts.push("local: hit".to_string());
            return Ok(ResolvedStream {
                stream: local,
                attempts,
            });
        }
        attempts.push("local: miss".to_string());

        if self.sources.is_empty() {
            return Err(ResolveError::NoPlayableSource);
        }

        // Hedged parallel cascade: every source resolves concurrently, so a hanging high-priority
        // provider (e.g. YouTube on a blocked egress) never delays a fast lower-priority one.
        // Priority is still honoured: after the first provider yields a stream, the higher-priority
        // providers keep a short grace window to answer before the lower-priority winner is taken.
        enum CascadeSlot {
            Pending,
            Success(AudioStreamResult),
            Rejected,
            Failed(String),
        }

        fn slot_attempt_line(source_id: &str, slot: &CascadeSlot) -> String {
            match slot {
                CascadeSlot::Pending => format!("{source_id}: no outcome"),
                CascadeSlot::Success(_) => format!("{source_id}: ok"),
                CascadeSlot::Rejected => format!("{source_id}: stream rejected by HTTP check"),
                CascadeSlot::Failed(line) => line.clone(),
            }
        }

        let total = self.sources.len();
        let mut slots: Vec<CascadeSlot> = (0..total).map(|_| CascadeSlot::Pending).collect();
        let mut pending = total;
        let mut set = tokio::task::JoinSet::new();
        for (index, source) in self.sources.iter().enumerate() {
            let source = Arc::clone(source);
            let track = track.clone();
            let quality = quality.clone();
            set.spawn(async move {
                let outcome = tokio::time::timeout(
                    CASCADE_SOURCE_TIMEOUT,
                    source.resolve_stream(&track, &quality),
                )
                .await;
                (index, source.source_id().to_string(), outcome)
            });
        }

        let mut grace_deadline: Option<tokio::time::Instant> = None;
        let mut deadline_passed = false;
        loop {
            let grace_expired = deadline_passed
                || grace_deadline.is_some_and(|deadline| tokio::time::Instant::now() >= deadline);
            if let Some(index) = slots
                .iter()
                .position(|slot| matches!(slot, CascadeSlot::Success(_)))
            {
                let settled_before = slots[..index]
                    .iter()
                    .all(|slot| !matches!(slot, CascadeSlot::Pending));
                if settled_before || grace_expired {
                    let stream = match &slots[index] {
                        CascadeSlot::Success(stream) => stream.clone(),
                        _ => unreachable!("slot was matched as Success"),
                    };
                    let accepted = match validator {
                        Some(check) => check.validate(&stream).await,
                        None => true,
                    };
                    if accepted {
                        for i in 0..index {
                            attempts
                                .push(slot_attempt_line(self.sources[i].source_id(), &slots[i]));
                        }
                        attempts.push(format!("{}: ok", self.sources[index].source_id()));
                        return Ok(ResolvedStream { stream, attempts });
                    }
                    slots[index] = CascadeSlot::Rejected;
                    continue;
                }
            }
            if pending == 0 {
                for (index, slot) in slots.iter().enumerate() {
                    attempts.push(slot_attempt_line(self.sources[index].source_id(), slot));
                }
                return Err(ResolveError::CascadeExhausted(attempts));
            }
            let next = if deadline_passed {
                set.join_next().await
            } else if let Some(deadline) = grace_deadline {
                tokio::select! {
                    joined = set.join_next() => joined,
                    _ = tokio::time::sleep_until(deadline) => {
                        deadline_passed = true;
                        continue;
                    }
                }
            } else {
                set.join_next().await
            };
            let Some(joined) = next else {
                pending = 0;
                continue;
            };
            pending = pending.saturating_sub(1);
            let Ok((index, source_id, outcome)) = joined else {
                continue;
            };
            match outcome {
                Ok(Ok(stream)) => {
                    slots[index] = CascadeSlot::Success(stream);
                    if grace_deadline.is_none() {
                        grace_deadline = Some(tokio::time::Instant::now() + CASCADE_GRACE);
                    }
                }
                Ok(Err(err)) => slots[index] = CascadeSlot::Failed(format!("{source_id}: {err}")),
                Err(_) => {
                    slots[index] = CascadeSlot::Failed(format!(
                        "{source_id}: timed out after {}s",
                        CASCADE_SOURCE_TIMEOUT.as_secs()
                    ))
                }
            }
        }
    }
}

/// True when a provider failure means the whole egress is blocked (anti-bot check or missing
/// proxy), not just that one title is unavailable. Such providers are skipped for Smart Replace.
fn is_egress_blocked(line: &str) -> bool {
    let lower = line.to_ascii_lowercase();
    lower.contains("login_required")
        || lower.contains("bot check")
        || lower.contains("proxy is required")
        || lower.contains("proxy_unavailable")
        || lower.contains("client challenge")
        || lower.contains("innertube недоступен")
        || lower.contains("недоступен напрямую")
        || lower.contains("error sending request")
        || lower.contains("timed out")
}

/// Level 1: a local file that exists on disk and is marked as cached/downloaded.
pub fn resolve_local(track: &CanonicalTrack) -> Option<AudioStreamResult> {
    let path = match track.local_path.as_deref() {
        Some(path) if Path::new(path).is_file() => path.to_string(),
        _ => {
            // CUE virtual tracks may carry only cue_path + file_name; resolve relative to the sheet.
            let cue = track.cue.as_ref()?;
            let candidate = Path::new(&cue.cue_path)
                .parent()
                .unwrap_or_else(|| Path::new("."))
                .join(&cue.file_name);
            if candidate.is_file() {
                candidate.to_string_lossy().to_string()
            } else {
                return None;
            }
        }
    };
    let path = path.as_str();
    if !Path::new(path).is_file() {
        return None;
    }
    let codec = track
        .codec
        .or_else(|| {
            Path::new(path)
                .extension()
                .and_then(|e| e.to_str())
                .and_then(AudioCodec::from_extension)
        })
        .unwrap_or(AudioCodec::Flac);
    let container = track
        .container
        .clone()
        .or_else(|| {
            Path::new(path)
                .extension()
                .and_then(|e| e.to_str())
                .map(|e| e.to_ascii_lowercase())
        })
        .unwrap_or_else(|| "audio".to_string());
    Some(AudioStreamResult {
        url_or_path: path.to_string(),
        codec,
        container,
        bitrate_kbps: track.bitrate_kbps.unwrap_or(0),
        sample_rate_hz: 0,
        bit_depth: None,
        replay_gain_db: None,
        source_id: "local".to_string(),
        is_lossless: codec.is_lossless(),
        sponsorblock_skip_ranges: Vec::<TimeRange>::new(),
        headers: HashMap::new(),
        expires_at_ms: None,
    })
}

const PARASITE_MARKERS: &[&str] = &[
    "cover",
    "tribute",
    "karaoke",
    "instrumental",
    "slowed",
    "reverb",
    "sped up",
    "nightcore",
];

/// True when a candidate title carries a parasitic marker that was not requested by the user.
pub fn has_unwanted_parasite_marker(original_title: &str, candidate_title: &str) -> bool {
    let original = original_title.to_ascii_lowercase();
    let candidate = candidate_title.to_ascii_lowercase();
    PARASITE_MARKERS.iter().any(|marker| {
        candidate.contains(marker)
            && !original.contains(marker)
            // "cover" must match as a word, otherwise "discover"/"recover" false-positive.
            && (*marker != "cover"
                || candidate
                    .split(|c: char| !c.is_alphanumeric())
                    .any(|word| word == *marker))
    })
}

/// Ranks Smart Replace candidates for `target`. Returns candidates sorted best-first with score.
/// Hard filters: parasite markers and duration drift > 5 seconds (when both durations are known).
pub fn rank_smart_replace<'a>(
    target: &CanonicalTrack,
    candidates: &'a [CanonicalTrack],
) -> Vec<(&'a CanonicalTrack, i32)> {
    let mut ranked: Vec<(&CanonicalTrack, i32)> = candidates
        .iter()
        .filter_map(|candidate| {
            if has_unwanted_parasite_marker(&target.title, &candidate.title) {
                return None;
            }
            let mut score = 0i32;

            if let (Some(a), Some(b)) = (&target.isrc, &candidate.isrc) {
                if !a.is_empty() && a.eq_ignore_ascii_case(b) {
                    score += 100;
                }
            }
            let target_title = normalize_for_match(&target.title);
            let cand_title = normalize_for_match(&candidate.title);
            if target_title == cand_title && !target_title.is_empty() {
                score += 80;
            } else {
                // Partial token overlap keeps fuzzy matches possible without hard-matching.
                let overlap = token_overlap(&target_title, &cand_title);
                score += (overlap * 30.0) as i32;
            }
            let target_artists = normalize_for_match(&target.artists.join(" "));
            let cand_artists = normalize_for_match(&candidate.artists.join(" "));
            if !target_artists.is_empty() && target_artists == cand_artists {
                score += 20;
            } else if !target_artists.is_empty() && cand_artists.contains(&target_artists) {
                score += 10;
            }

            if target.duration_ms > 0 && candidate.duration_ms > 0 {
                let delta = target.duration_ms.abs_diff(candidate.duration_ms);
                if delta > 5_000 {
                    return None;
                }
                score += if delta <= 3_000 { 45 } else { 35 };
            }
            // Prefer the explicit variant when the target is explicit, never prefer a clean edit.
            if target.is_explicit {
                if candidate.is_explicit {
                    score += 30;
                } else {
                    score -= 40;
                }
            } else if candidate.is_explicit {
                score += 10;
            }
            if candidate.local_path.is_some() {
                score += 5;
            }
            Some((candidate, score))
        })
        .collect();

    ranked.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.id.cmp(&b.0.id)));
    ranked
}

fn token_overlap(a: &str, b: &str) -> f64 {
    let a_tokens: std::collections::BTreeSet<&str> = a.split_whitespace().collect();
    let b_tokens: std::collections::BTreeSet<&str> = b.split_whitespace().collect();
    if a_tokens.is_empty() || b_tokens.is_empty() {
        return 0.0;
    }
    let common = a_tokens.intersection(&b_tokens).count();
    common as f64 / a_tokens.len().max(b_tokens.len()) as f64
}

/// Merges duplicate canonical tracks across RF/EU providers into one card per entity.
/// Preference on collision: explicit > clean, downloaded/cached > metadata, richer metadata fills gaps.
pub fn deduplicate_tracks(tracks: Vec<CanonicalTrack>) -> Vec<CanonicalTrack> {
    let mut order: Vec<String> = Vec::new();
    let mut merged: BTreeMap<String, CanonicalTrack> = BTreeMap::new();
    for track in tracks {
        let key = track.dedup_key();
        if let Some(existing) = merged.get_mut(&key) {
            merge_into(existing, track);
        } else {
            order.push(key.clone());
            merged.insert(key, track);
        }
    }
    order
        .into_iter()
        .filter_map(|key| merged.remove(&key))
        .collect()
}

fn merge_into(existing: &mut CanonicalTrack, mut incoming: CanonicalTrack) {
    let hints = std::mem::take(&mut incoming.source_hints);
    for (source, remote) in hints {
        existing.source_hints.entry(source).or_insert(remote);
    }
    if incoming.is_explicit && !existing.is_explicit {
        let old = std::mem::replace(existing, incoming);
        // Keep the canonical identity stable but adopt explicit metadata/quality.
        existing.id = old.id;
        existing.added_at_ms = old.added_at_ms;
        for (source, remote) in old.source_hints {
            existing.source_hints.entry(source).or_insert(remote);
        }
        return;
    }
    if existing.album.is_none() {
        existing.album = incoming.album;
    }
    if existing.year.is_none() {
        existing.year = incoming.year;
    }
    if existing.isrc.is_none() {
        existing.isrc = incoming.isrc;
    }
    if existing.cover_url.is_none() {
        existing.cover_url = incoming.cover_url;
    }
    if existing.local_path.is_none() {
        existing.local_path = incoming.local_path;
    }
    if existing.duration_ms == 0 {
        existing.duration_ms = incoming.duration_ms;
    }
    if existing.bitrate_kbps.is_none() {
        existing.bitrate_kbps = incoming.bitrate_kbps;
    }
    if existing.codec.is_none() {
        existing.codec = incoming.codec;
    }
    if existing.artists.is_empty() {
        existing.artists = incoming.artists;
    }
    // Prefer the cleaner (shorter) title when two providers differ only by decoration.
    if normalize_for_match(&incoming.title) == normalize_for_match(&existing.title)
        && incoming.title.chars().count() < existing.title.chars().count()
    {
        existing.title = incoming.title;
    }
    existing.has_clean_version |= incoming.has_clean_version;
}

#[cfg(test)]
mod tests {
    use super::*;
    use async_trait::async_trait;
    use core_models::SearchFilter;

    fn track(title: &str, artist: &str, duration_ms: u64) -> CanonicalTrack {
        let mut t = CanonicalTrack::new(title, vec![artist.into()]);
        t.duration_ms = duration_ms;
        t
    }

    #[test]
    fn duplicate_tracks_merge_source_hints_and_metadata() {
        let mut a = track("Around The World", "Daft Punk", 429_000);
        a.source_hints
            .insert("youtube".into(), "K0HSD_i2DvA".into());
        a.album = Some("Homework".into());
        let mut b = track("Around The World (Remastered)", "Daft Punk", 429_000);
        b.source_hints.insert("deezer".into(), "3135556".into());
        b.isrc = Some("GBDUW0000059".into());
        b.is_explicit = true;
        let merged = deduplicate_tracks(vec![a, b]);
        assert_eq!(merged.len(), 1);
        assert_eq!(merged[0].source_hints.len(), 2);
        assert_eq!(
            merged[0].source_hints.get("youtube").map(String::as_str),
            Some("K0HSD_i2DvA")
        );
        assert_eq!(
            merged[0].source_hints.get("deezer").map(String::as_str),
            Some("3135556")
        );
        assert!(merged[0].is_explicit);
        assert_eq!(merged[0].isrc.as_deref(), Some("GBDUW0000059"));
    }

    #[test]
    fn smart_replace_ranks_isrc_match_first_and_rejects_parasites() {
        let mut target = track("Around The World", "Daft Punk", 429_000);
        target.isrc = Some("GBDUW0000059".into());
        target.is_explicit = true;

        let mut karaoke = track("Around The World (Karaoke)", "Daft Punk", 429_000);
        karaoke.id = "karaoke".into();
        let mut slowed = track("Around The World slowed", "Daft Punk", 430_000);
        slowed.id = "slowed".into();
        let mut wrong_duration = track("Around The World", "Daft Punk", 450_000);
        wrong_duration.id = "wrong".into();
        let mut isrc = track("Around The World", "Daft Punk", 429_500);
        isrc.id = "isrc".into();
        isrc.isrc = Some("GBDUW0000059".into());
        isrc.is_explicit = true;
        let mut explicit = track("Around The World", "Daft Punk", 429_000);
        explicit.id = "explicit".into();
        explicit.is_explicit = true;
        let mut clean = track("Around The World", "Daft Punk", 429_000);
        clean.id = "clean".into();

        let candidates = [karaoke, slowed, wrong_duration, clean, explicit, isrc];
        let ranked = rank_smart_replace(&target, &candidates);
        let ids: Vec<&str> = ranked.iter().map(|(t, _)| t.id.as_str()).collect();
        assert_eq!(ids.first().copied(), Some("isrc"));
        assert!(!ids.contains(&"karaoke"));
        assert!(!ids.contains(&"slowed"));
        assert!(!ids.contains(&"wrong"));
        assert!(ranked.iter().any(|(t, _)| t.id == "explicit"));
    }

    #[test]
    fn parasite_filter_does_not_reject_discover_or_requested_karaoke() {
        assert!(!has_unwanted_parasite_marker("Discover", "Discover"));
        assert!(has_unwanted_parasite_marker("Song", "Song (Cover)"));
        assert!(!has_unwanted_parasite_marker(
            "Song (Karaoke)",
            "Song (Karaoke)"
        ));
        assert!(has_unwanted_parasite_marker("Song", "Song (Sped Up)"));
    }

    #[test]
    fn local_resolution_returns_file_without_network() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("track.flac");
        std::fs::write(&file, b"fLaC").unwrap();
        let mut t = track("Local", "Artist", 1_000);
        t.local_path = Some(file.to_string_lossy().to_string());
        let resolved = resolve_local(&t).unwrap();
        assert_eq!(resolved.source_id, "local");
        assert_eq!(resolved.codec, AudioCodec::Flac);
        assert!(resolved.is_lossless);
    }

    struct FailingSource;
    #[async_trait]
    impl MusicSource for FailingSource {
        fn source_id(&self) -> &str {
            "failing"
        }
        async fn search(
            &self,
            _: &str,
            _: &SearchFilter,
        ) -> Result<Vec<CanonicalTrack>, SourceError> {
            Err(SourceError::Network("offline".into()))
        }
        async fn resolve_stream(
            &self,
            _: &CanonicalTrack,
            _: &QualityProfile,
        ) -> Result<AudioStreamResult, SourceError> {
            Err(SourceError::Network("HTTP 403".into()))
        }
    }

    struct WorkingSource;
    #[async_trait]
    impl MusicSource for WorkingSource {
        fn source_id(&self) -> &str {
            "working"
        }
        async fn search(
            &self,
            _: &str,
            _: &SearchFilter,
        ) -> Result<Vec<CanonicalTrack>, SourceError> {
            Ok(Vec::new())
        }
        async fn resolve_stream(
            &self,
            _: &CanonicalTrack,
            _: &QualityProfile,
        ) -> Result<AudioStreamResult, SourceError> {
            Ok(AudioStreamResult {
                url_or_path: "https://example.invalid/stream".into(),
                codec: AudioCodec::Opus,
                container: "webm".into(),
                bitrate_kbps: 160,
                sample_rate_hz: 48_000,
                bit_depth: None,
                replay_gain_db: None,
                source_id: "working".into(),
                is_lossless: false,
                sponsorblock_skip_ranges: vec![],
                headers: HashMap::new(),
                expires_at_ms: None,
            })
        }
    }

    struct SmartSource;
    #[async_trait]
    impl MusicSource for SmartSource {
        fn source_id(&self) -> &str {
            "smart"
        }
        async fn search(
            &self,
            _: &str,
            _: &SearchFilter,
        ) -> Result<Vec<CanonicalTrack>, SourceError> {
            let mut candidate = track("Song (Remastered)", "Artist", 1_000);
            candidate.isrc = Some("USRC17607839".into());
            candidate.is_explicit = true;
            candidate.source_hints.clear();
            Ok(vec![candidate])
        }
        async fn resolve_stream(
            &self,
            track: &CanonicalTrack,
            _: &QualityProfile,
        ) -> Result<AudioStreamResult, SourceError> {
            if track.title == "Song (Remastered)" {
                Ok(AudioStreamResult {
                    url_or_path: "https://relay.example/song.flac".into(),
                    codec: AudioCodec::Flac,
                    container: "flac".into(),
                    bitrate_kbps: 1411,
                    sample_rate_hz: 44_100,
                    bit_depth: Some(16),
                    replay_gain_db: None,
                    source_id: "smart".into(),
                    is_lossless: true,
                    sponsorblock_skip_ranges: vec![],
                    headers: HashMap::new(),
                    expires_at_ms: None,
                })
            } else {
                Err(SourceError::NotFound)
            }
        }
    }

    struct HintedFailure;
    #[async_trait]
    impl MusicSource for HintedFailure {
        fn source_id(&self) -> &str {
            "hinted_failure"
        }
        async fn search(
            &self,
            _: &str,
            _: &SearchFilter,
        ) -> Result<Vec<CanonicalTrack>, SourceError> {
            Ok(vec![])
        }
        async fn resolve_stream(
            &self,
            _: &CanonicalTrack,
            _: &QualityProfile,
        ) -> Result<AudioStreamResult, SourceError> {
            Err(SourceError::Network("HTTP 410 Gone".into()))
        }
    }

    #[tokio::test]
    async fn smart_replace_searches_and_resolves_equivalent_when_hinted_stream_fails() {
        let resolver = CascadeResolver::new(vec![Arc::new(HintedFailure), Arc::new(SmartSource)]);
        let mut target = track("Song", "Artist", 1_000);
        target.isrc = Some("USRC17607839".into());
        target.is_explicit = true;
        let resolved = resolver
            .resolve_with_smart_replace(&target, &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(resolved.stream.source_id, "smart");
        assert!(resolved
            .attempts
            .iter()
            .any(|a| a.contains("smart-replace: Song (Remastered)")));
    }

    #[tokio::test]
    async fn cascade_falls_through_failed_sources() {
        let resolver = CascadeResolver::new(vec![Arc::new(FailingSource), Arc::new(WorkingSource)]);
        let target = track("Song", "Artist", 1_000);
        let result = resolver
            .resolve(&target, &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(result.stream.source_id, "working");
        assert_eq!(result.attempts.len(), 3);
        assert!(result.attempts[1].contains("HTTP 403"));
        let empty = CascadeResolver::new(vec![Arc::new(FailingSource)]);
        let err = empty
            .resolve(&target, &QualityProfile::default())
            .await
            .unwrap_err();
        assert!(matches!(err, ResolveError::CascadeExhausted(_)));
        let none = CascadeResolver::new(vec![]);
        assert!(matches!(
            none.resolve(&target, &QualityProfile::default()).await,
            Err(ResolveError::NoPlayableSource)
        ));
    }

    struct TimedSource {
        id: String,
        delay: std::time::Duration,
    }

    impl TimedSource {
        fn new(id: &str, delay_ms: u64) -> Self {
            Self {
                id: id.to_string(),
                delay: std::time::Duration::from_millis(delay_ms),
            }
        }
    }

    #[async_trait]
    impl MusicSource for TimedSource {
        fn source_id(&self) -> &str {
            &self.id
        }
        async fn search(
            &self,
            _: &str,
            _: &SearchFilter,
        ) -> Result<Vec<CanonicalTrack>, SourceError> {
            Ok(Vec::new())
        }
        async fn resolve_stream(
            &self,
            _: &CanonicalTrack,
            _: &QualityProfile,
        ) -> Result<AudioStreamResult, SourceError> {
            tokio::time::sleep(self.delay).await;
            Ok(AudioStreamResult {
                url_or_path: format!("https://example.invalid/{}", self.id),
                codec: AudioCodec::Mp3,
                container: "mp3".into(),
                bitrate_kbps: 320,
                sample_rate_hz: 44_100,
                bit_depth: None,
                replay_gain_db: None,
                source_id: self.id.clone(),
                is_lossless: false,
                sponsorblock_skip_ranges: vec![],
                headers: HashMap::new(),
                expires_at_ms: None,
            })
        }
    }

    #[tokio::test]
    async fn hedged_cascade_does_not_wait_for_hanging_high_priority_source() {
        let resolver = CascadeResolver::new(vec![
            Arc::new(TimedSource::new("hanging", 30_000)),
            Arc::new(TimedSource::new("fast", 10)),
        ]);
        let target = track("Song", "Artist", 1_000);
        let started = std::time::Instant::now();
        let resolved = resolver
            .resolve(&target, &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(resolved.stream.source_id, "fast");
        // 10 ms fallback + 1.5 s grace window, far below the 30 s hanging provider.
        assert!(
            started.elapsed() < std::time::Duration::from_secs(4),
            "took {:?}",
            started.elapsed()
        );
        assert_eq!(
            resolved.attempts.first().map(String::as_str),
            Some("local: miss")
        );
        assert!(resolved.attempts.iter().any(|line| line == "fast: ok"));
    }

    #[tokio::test]
    async fn hedged_cascade_prefers_higher_priority_provider_within_grace() {
        let resolver = CascadeResolver::new(vec![
            Arc::new(TimedSource::new("primary", 250)),
            Arc::new(TimedSource::new("fallback", 10)),
        ]);
        let target = track("Song", "Artist", 1_000);
        let resolved = resolver
            .resolve(&target, &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(resolved.stream.source_id, "primary");
        assert_eq!(resolved.attempts.len(), 2);
        assert_eq!(resolved.attempts[1], "primary: ok");
    }

    struct RejectingValidator;

    impl StreamValidator for RejectingValidator {
        fn validate<'a>(&'a self, stream: &'a AudioStreamResult) -> BoxFuture<'a, bool> {
            Box::pin(async move { stream.source_id != "primary" })
        }
    }

    #[tokio::test]
    async fn hedged_cascade_falls_through_when_validator_rejects_stream() {
        let resolver = CascadeResolver::new(vec![
            Arc::new(TimedSource::new("primary", 10)),
            Arc::new(TimedSource::new("fallback", 40)),
        ]);
        let target = track("Song", "Artist", 1_000);
        let resolved = resolver
            .resolve_validated(
                &target,
                &QualityProfile::default(),
                Some(&RejectingValidator),
            )
            .await
            .unwrap();
        assert_eq!(resolved.stream.source_id, "fallback");
        assert_eq!(
            resolved.attempts[1],
            "primary: stream rejected by HTTP check"
        );
        assert_eq!(resolved.attempts[2], "fallback: ok");
    }
}
