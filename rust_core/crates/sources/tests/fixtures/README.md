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
