//! Public-API integration checks for charts, YouTube Atom feeds and service link detection.
//! Network paths are covered by mock-HTTP unit tests inside the source modules.

use serde_json::Value;
use sources::{
    detect_service_link, parse_apple_charts, parse_deezer_chart, parse_youtube_feed, ChartProvider,
    ImportService, ImportedServicePlaylist, ServiceLink, YoutubeChannelInfo,
};

const APPLE_CHART: &str = include_str!("fixtures/import/apple_chart.json");
const DEEZER_CHART: &str = include_str!("fixtures/import/deezer_chart.json");
const YOUTUBE_FEED: &str = include_str!("fixtures/import/youtube_feed.xml");

#[test]
fn public_chart_provider_and_parsers_work_from_crate_root() {
    assert_eq!(ChartProvider::Deezer.as_str(), "deezer");
    assert_eq!(ChartProvider::AppleMusic.as_str(), "apple");
    assert_eq!(
        ChartProvider::from_str("apple"),
        Some(ChartProvider::AppleMusic)
    );
    assert_eq!(
        "deezer".parse::<ChartProvider>().ok(),
        Some(ChartProvider::Deezer)
    );

    let apple: Value = serde_json::from_str(APPLE_CHART).unwrap();
    let apple_tracks = parse_apple_charts(&apple, 10);
    assert_eq!(apple_tracks.len(), 2);
    assert_eq!(apple_tracks[0].artists, vec!["Daft Punk"]);
    assert!(apple_tracks[0]
        .cover_url
        .as_deref()
        .unwrap()
        .contains("600x600"));
    assert!(!apple_tracks[0]
        .source_hints
        .values()
        .any(|value| value.contains("://")));

    let deezer: Value = serde_json::from_str(DEEZER_CHART).unwrap();
    let deezer_tracks = parse_deezer_chart(&deezer, 1);
    assert_eq!(deezer_tracks.len(), 1);
    assert_eq!(deezer_tracks[0].duration_ms, 320_000);
    assert_eq!(deezer_tracks[0].source_hints["deezer"], "3135556");
}

#[test]
fn public_youtube_feed_parser_maps_channel_and_tracks() {
    let (info, tracks) = parse_youtube_feed(YOUTUBE_FEED).unwrap();
    assert_eq!(info.channel_id, "UC_x5XG1OV2P6uZZ5FSM9Ttw");
    assert_eq!(info.title, "Example Music Channel");
    assert_eq!(info.author, "Example Music Channel");
    assert_eq!(tracks.len(), 2);
    assert_eq!(tracks[0].source_hints["youtube"], "dQw4w9WgXcQ");
    assert_eq!(tracks[0].album.as_deref(), Some("Example Music Channel"));
    assert!(tracks.iter().all(|track| !track
        .source_hints
        .values()
        .any(|value| value.contains("://"))));
}

#[test]
fn public_service_link_types_and_detection_are_exposed() {
    let link: ServiceLink =
        detect_service_link("https://music.apple.com/us/playlist/demo/pl.demo123").unwrap();
    assert_eq!(link.service, ImportService::AppleMusic);
    assert_eq!(link.kind, "playlist");
    assert_eq!(link.storefront.as_deref(), Some("us"));
    let serialized = serde_json::to_value(&link).unwrap();
    assert_eq!(serialized["service"], "apple_music");

    let playlist = ImportedServicePlaylist {
        service: ImportService::Tidal,
        kind: "playlist".into(),
        id: "demo".into(),
        name: "Demo".into(),
        owner: None,
        description: None,
        cover_url: None,
        tracks: Vec::new(),
    };
    let value = serde_json::to_value(&playlist).unwrap();
    assert_eq!(value["service"], "tidal");
    assert_eq!(value["tracks"], serde_json::json!([]));

    let channel = YoutubeChannelInfo {
        channel_id: "UC_x5XG1OV2P6uZZ5FSM9Ttw".into(),
        title: "Channel".into(),
        author: "Author".into(),
        published: "2020-01-01T00:00:00+00:00".into(),
        thumbnail_url: None,
    };
    let round_trip: YoutubeChannelInfo =
        serde_json::from_str(&serde_json::to_string(&channel).unwrap()).unwrap();
    assert_eq!(round_trip.channel_id, channel.channel_id);
}
