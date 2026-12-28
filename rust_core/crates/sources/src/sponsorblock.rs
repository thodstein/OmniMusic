//! SponsorBlock client: fetches `music_offtopic`/intro/outro skip ranges for YouTube videos.

use core_models::TimeRange;
use network::{NetworkClient, NetworkError};
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use serde_json::Value;

pub const SPONSORBLOCK_DEFAULT_BASE: &str = "https://sponsor.ajay.app";

#[derive(Debug, Clone)]
pub struct SponsorBlockClient {
    network: NetworkClient,
    base_url: String,
    categories: Vec<String>,
}

impl SponsorBlockClient {
    pub fn new(
        network: NetworkClient,
        base_url: impl Into<String>,
        categories: Vec<String>,
    ) -> Self {
        Self {
            network,
            base_url: base_url.into().trim_end_matches('/').to_string(),
            categories,
        }
    }

    pub fn with_defaults(network: NetworkClient) -> Self {
        Self::new(
            network,
            SPONSORBLOCK_DEFAULT_BASE,
            vec!["music_offtopic".into(), "intro".into(), "outro".into()],
        )
    }

    /// Fetches skip segments for `video_id`. A 404 means "no segments" and returns an empty list.
    pub async fn skip_ranges(&self, video_id: &str) -> Result<Vec<TimeRange>, String> {
        if video_id.trim().is_empty() {
            return Ok(Vec::new());
        }
        let categories_json = serde_json::to_string(&self.categories).unwrap_or_default();
        let url = format!(
            "{}/api/skipSegments?videoID={}&categories={}",
            self.base_url,
            utf8_percent_encode(video_id, NON_ALPHANUMERIC),
            utf8_percent_encode(&categories_json, NON_ALPHANUMERIC)
        );
        match self.network.get_json(&url).await {
            Ok(value) => Ok(parse_skip_segments(&value)),
            Err(NetworkError::HttpStatus(404, _)) => Ok(Vec::new()),
            Err(err) => Err(err.to_string()),
        }
    }
}

/// Parses SponsorBlock skipSegments JSON (`[{ "segment": [start, end] }]`).
pub fn parse_skip_segments(value: &Value) -> Vec<TimeRange> {
    let mut ranges = Vec::new();
    let Some(items) = value.as_array() else {
        return ranges;
    };
    for item in items {
        let segment = item.get("segment").and_then(Value::as_array);
        let (Some(seg), Some(start)) = (segment, segment.and_then(|s| s.first())) else {
            continue;
        };
        let Some(end) = seg.get(1) else { continue };
        if let (Some(start_s), Some(end_s)) = (start.as_f64(), end.as_f64()) {
            if end_s > start_s && start_s >= 0.0 {
                ranges.push(TimeRange {
                    start_ms: (start_s * 1000.0).round() as u64,
                    end_ms: (end_s * 1000.0).round() as u64,
                });
            }
        }
    }
    ranges.sort_by_key(|r| r.start_ms);
    ranges
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn parses_real_sponsorblock_payload_shape() {
        let payload = json!([
            {"category": "intro", "actionType": "skip", "segment": [0.5, 12.25], "videoID": "abc"},
            {"category": "music_offtopic", "segment": [100, 112.5], "videoID": "abc"},
            {"category": "sponsor", "segment": [50, 75]}
        ]);
        let ranges = parse_skip_segments(&payload);
        assert_eq!(ranges.len(), 3);
        assert_eq!(
            ranges[0],
            TimeRange {
                start_ms: 500,
                end_ms: 12250
            }
        );
        assert_eq!(
            ranges[1],
            TimeRange {
                start_ms: 50000,
                end_ms: 75000
            }
        );
        assert_eq!(
            ranges[2],
            TimeRange {
                start_ms: 100000,
                end_ms: 112500
            }
        );
    }

    #[test]
    fn malformed_and_empty_payloads_are_ignored() {
        assert!(parse_skip_segments(&json!(null)).is_empty());
        assert!(parse_skip_segments(&json!([{"segment": [5]}])).is_empty());
        assert!(parse_skip_segments(&json!([{"segment": [10, 5]}])).is_empty());
    }
}
