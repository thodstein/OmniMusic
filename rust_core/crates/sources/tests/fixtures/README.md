# YTM InnerTube fixtures

- `ytm_search_response.json` — trimmed WEB_REMIX `/youtubei/v1/search` response shaped after the
  public YouTube Music search payload (`musicResponsiveListItemRenderer` rows).
- `ytm_album_response.json` — trimmed real album-shelf excerpt from Metrolist's recorded
  `youtube/greyed-album.json` fixture (donor is git-ignored; only the two item renderers kept).
- `ytm_player_response.json` — `/youtubei/v1/player` response with direct adaptive audio URLs
  (Opus 251 + AAC 140) and one video format.
- `ytm_player_ciphered.json` — player response with `signatureCipher` only; used to assert an
  explicit error instead of a fake stream.

Fixture URLs use `*.googlevideo.com` test hostnames and `expire=2000000000`; no real tokens are stored.
