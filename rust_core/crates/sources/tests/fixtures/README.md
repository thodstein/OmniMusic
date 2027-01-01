# YTM InnerTube fixtures

- `ytm_search_response.json` — trimmed WEB_REMIX `/youtubei/v1/search` response shaped after the
  public YouTube Music search payload (`musicResponsiveListItemRenderer` rows).
- `ytm_album_response.json` — trimmed real album-shelf excerpt from Metrolist's recorded
  `youtube/greyed-album.json` fixture (donor is git-ignored; only the two item renderers kept).
- `ytm_player_response.json` — `/youtubei/v1/player` response with direct adaptive audio URLs
  (Opus 251 + AAC 140) and one video format.
- `ytm_player_ciphered.json` — player response with `signatureCipher` only; used to assert an
  explicit error instead of a fake stream.
- `ytm_piped_streams.json` — trimmed Piped `/streams/{id}` response (`audioStreams` with Opus
  251/160 kbps, AAC 140/128 kbps and Opus 249/48 kbps).
- `ytm_invidious_video.json` — trimmed Invidious `/api/v1/videos/{id}?fields=adaptiveFormats,
title,lengthSeconds` response: itag 140 with absolute URL, itag 251 without `url` (exercises
  `latest_version?...&local=true`), one video-only format (must be skipped) and one audio format.

Fixture URLs use `*.googlevideo.com` test hostnames and `expire=2000000000`; no real tokens are stored.

# Charts, YouTube RSS and service playlist import fixtures

`tests/fixtures/import/`:

- `apple_chart.json` — trimmed Apple Marketing Tools `most-played` songs RSS shape (`feed.results`
  with `name`, `artistName`, `id`, `artworkUrl100`, `url`; malformed entries included).
- `deezer_chart.json` — trimmed Deezer `/chart/0/tracks` payload (`data[]` with numeric `id`,
  duration seconds, `explicit_lyrics`, nested `artist`/`album`; malformed entries included).
- `youtube_feed.xml` — synthetic Atom + `yt:`/`media:` namespace YouTube channel feed with one
  malformed entry (missing `yt:videoId`) and two valid entries.
- `youtube_channel.html`, `youtube_channel_json_only.html` — sanitized channel pages used to test
  `@handle` / vanity URL resolution fallbacks (`canonical`, `itemprop`, `"channelId"`).
- `spotify_embed.html` — reduced Spotify embed `__NEXT_DATA__` state (playlist entity, cover,
  owner, track list with duration and explicitness).
- `apple_playlist_meta.json`, `apple_playlist_tracks_page1.json`,
  `apple_playlist_tracks_page2.json`, `apple_album.json`, `apple_album_page2.json` — reduced Apple
  Music catalog playlist/album/song responses with relative `next` pagination links.
- `amazon_embed.html` — reduced Amazon Music embed HTML from Metrolist's
  `UniversalPlaylistParserTest.AMAZON_EMBED` fixture (cover, content title, two tracks with
  explicit flag and HTML entities).
- `tidal/album-1550545.html`, `tidal/playlist-avicii.html`, `tidal/track-112126943.html` — copied
  unmodified from `reference/metrolist/shared/src/desktopTest/resources/tidal/` (reduced public
  Tidal embed responses, including the Russian track metadata fixture).

No credentials, tokens or playback URLs are stored in these fixtures.
