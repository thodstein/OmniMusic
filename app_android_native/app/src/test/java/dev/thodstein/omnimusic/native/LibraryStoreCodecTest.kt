package dev.thodstein.omnimusic.native

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LibraryStoreCodecTest {
    @Test
    fun encodeNeverPersistsHttpStreamUrlButKeepsYoutubeHint() {
        val encoded =
            LibraryItemCodec.encode(
                StoredMediaItem(
                    mediaId = "ytm:dQw4w9WgXcQ",
                    title = "Never Gonna Give You Up",
                    artist = "Rick Astley",
                    album = "Whenever You Need Somebody",
                    durationMs = 213_000L,
                    artworkUri = "content://dev.thodstein.omnimusic.native.covers/covers/abc",
                    explicit = false,
                    uri = "https://rr1---sn.googlevideo.com/videoplayback?expire=123",
                    isrc = "GBARL9300135",
                ),
            )
        val raw = encoded.toString()
        assertFalse(raw.contains("googlevideo"))
        assertFalse(raw.contains("https://"))
        assertFalse(encoded.has("uri"))
        assertEquals("dQw4w9WgXcQ", encoded.optString("youtubeId"))
        assertEquals("GBARL9300135", encoded.optString("isrc"))
        assertEquals(213_000L, encoded.optLong("durationMs"))
        assertEquals(
            "content://dev.thodstein.omnimusic.native.covers/covers/abc",
            encoded.optString("artworkUri"),
        )
    }

    @Test
    fun encodeKeepsLocalFileUriAndDecodeDropsLegacyHttpUri() {
        val local =
            LibraryItemCodec.encode(
                StoredMediaItem(
                    mediaId = "local:track-1",
                    title = "Local Song",
                    artist = "Artist",
                    uri = "file:///storage/emulated/0/Music/song.flac",
                ),
            )
        assertEquals("file:///storage/emulated/0/Music/song.flac", local.optString("uri"))
        val decodedLocal = LibraryItemCodec.decode(local)
        assertEquals("file:///storage/emulated/0/Music/song.flac", decodedLocal?.uri)
        assertEquals("local:track-1", decodedLocal?.mediaId)

        val legacy =
            JSONObject()
                .put("mediaId", "ytm:abc123")
                .put("title", "Legacy")
                .put("artist", "Old Artist")
                .put("uri", "https://rr.googlevideo.com/videoplayback?expire=1")
                .put("youtubeId", "abc123")
        val decodedLegacy = LibraryItemCodec.decode(legacy)
        assertNull(decodedLegacy?.uri)
        assertEquals("abc123", decodedLegacy?.youtubeId)
        assertEquals("ytm:abc123", decodedLegacy?.mediaId)

        val legacyNoYoutubeField =
            JSONObject()
                .put("mediaId", "ytm:xyz789")
                .put("title", "Legacy 2")
                .put("uri", "http://example.invalid/stream")
        val decodedFallback = LibraryItemCodec.decode(legacyNoYoutubeField)
        assertNull(decodedFallback?.uri)
        assertEquals("xyz789", decodedFallback?.youtubeId)
    }

    @Test
    fun encodeDecodeRoundTripPreservesYoutubeHintWithoutStreamUrl() {
        val items =
            listOf(
                StoredMediaItem(
                    mediaId = "ytm:vid999",
                    title = "Track",
                    artist = "A, B",
                    album = "Album",
                    durationMs = 1_000L,
                    explicit = true,
                    uri = "https://example.invalid/signed-stream",
                    youtubeId = "vid999",
                    isrc = "ISRC1",
                ),
                StoredMediaItem(
                    mediaId = "local:l1",
                    title = "Local",
                    uri = "file:///music/l1.mp3",
                ),
            )
        val encoded = LibraryItemCodec.encodeItems(items)
        assertFalse(encoded.contains("example.invalid"))
        assertFalse(encoded.contains("https://"))
        val decoded = LibraryItemCodec.decodeItems(encoded)
        assertEquals(2, decoded.size)
        val remote = decoded[0]
        assertEquals("ytm:vid999", remote.mediaId)
        assertNull(remote.uri)
        assertEquals("vid999", remote.youtubeId)
        assertEquals("ISRC1", remote.isrc)
        assertTrue(remote.explicit)
        assertEquals("A, B", remote.artist)
        val local = decoded[1]
        assertEquals("file:///music/l1.mp3", local.uri)
    }

    @Test
    fun encodeDecodeRoundTripPreservesSourceHintsWithoutUrls() {
        val item =
            StoredMediaItem(
                mediaId = "catalog:deezer:123",
                title = "Track",
                artist = "Artist",
                sourceHints =
                    mapOf(
                        "deezer" to "12345",
                        "qobuz" to "67890",
                        "bad" to "https://stream.invalid/x",
                    ),
            )
        val encoded = LibraryItemCodec.encode(item)
        assertFalse(encoded.toString().contains("stream.invalid"))
        val decoded = LibraryItemCodec.decode(encoded)
        assertEquals(mapOf("deezer" to "12345", "qobuz" to "67890"), decoded?.sourceHints)

        val hintJson = encodeSourceHints(mapOf("jiosaavn" to "saavn-1", "empty" to " "))
        assertTrue(hintJson != null && hintJson.contains("jiosaavn"))
        assertEquals(mapOf("jiosaavn" to "saavn-1"), parseSourceHints(hintJson))
        assertNull(encodeSourceHints(emptyMap()))
        assertTrue(parseSourceHints("not-json").isEmpty())
    }

    @Test
    fun trackRecordLocalPathOnlyForFileUris() {
        val remote =
            trackRecordFromMediaFields(
                mediaId = "ytm:dQw4w9WgXcQ",
                title = "Song",
                artist = "Artist",
                album = "Album",
                durationMs = 200_000L,
                explicit = false,
                uri = "https://rr1---sn.googlevideo.com/videoplayback",
                isrc = "ISRC9",
            )
        assertNull(remote.localPath)
        assertEquals(mapOf("youtube" to "dQw4w9WgXcQ"), remote.sourceHints)
        assertEquals("ISRC9", remote.isrc)
        assertEquals(listOf("Artist"), remote.artists)

        val content =
            trackRecordFromMediaFields(
                mediaId = "local:x",
                title = "Content",
                artist = "Artist",
                album = null,
                durationMs = 0L,
                explicit = false,
                uri = "content://dev.thodstein.omnimusic.native.covers/covers/x",
            )
        assertNull(content.localPath)

        val local =
            trackRecordFromMediaFields(
                mediaId = "local:track-1",
                title = "Local",
                artist = "Artist",
                album = null,
                durationMs = 123L,
                explicit = true,
                uri = "file:///storage/emulated/0/Music/a%20b.flac",
                youtubeId = null,
            )
        assertEquals("/storage/emulated/0/Music/a b.flac", local.localPath)
        assertTrue(local.isExplicit)

        val youtubeHint =
            trackRecordFromMediaFields(
                mediaId = "catalog:key-1",
                title = "Catalog",
                artist = "Artist",
                album = null,
                durationMs = 0L,
                explicit = false,
                uri = null,
                youtubeId = "hint123",
            )
        assertEquals(mapOf("youtube" to "hint123"), youtubeHint.sourceHints)
        assertNull(youtubeHint.localPath)

        val urlLikeHint =
            trackRecordFromMediaFields(
                mediaId = "catalog:key-2",
                title = "Catalog",
                artist = "Artist",
                album = null,
                durationMs = 0L,
                explicit = false,
                uri = null,
                youtubeId = "https://evil.invalid/x",
            )
        assertTrue(urlLikeHint.sourceHints.isEmpty())
    }

    @Test
    fun localUriPolicyClassifiesSchemes() {
        assertTrue(LocalUriPolicy.isLocalFileUri("file:///storage/a.mp3"))
        assertTrue(LocalUriPolicy.isContentUri("content://provider/a"))
        assertFalse(LocalUriPolicy.isLocalFileUri("content://provider/a"))
        assertFalse(LocalUriPolicy.isLocalFileUri("https://example.invalid/a.mp3"))
        assertFalse(LocalUriPolicy.isLocalFileUri(null))
        assertFalse(LocalUriPolicy.isLocalFileUri(""))
        assertEquals("/storage/a.mp3", LocalUriPolicy.localPathFromFileUri("file:///storage/a.mp3"))
        assertNull(LocalUriPolicy.localPathFromFileUri("https://example.invalid/storage/a.mp3"))
        assertTrue(PlaybackRequestBuilder.isRemoteHttpUri("https://example.invalid/a"))
        assertTrue(PlaybackRequestBuilder.isRemoteHttpUri("HTTP://example.invalid/a"))
        assertFalse(PlaybackRequestBuilder.isRemoteHttpUri("file:///storage/a"))
        assertFalse(PlaybackRequestBuilder.isRemoteHttpUri(null))
        assertEquals("catalog:key", MediaIds.catalogTrack("key"))
        assertEquals("key", MediaIds.catalogTrackKey("catalog:key"))
        assertNull(MediaIds.catalogTrackKey("ytm:key"))
    }

    @Test
    fun podcastShowsJsonDeduplicatesAndIncludesRequiredFields() {
        val subs =
            listOf(
                JSONObject()
                    .put("feed_url", "https://example.invalid/feed.xml")
                    .put("title", "Show")
                    .put("author", "Author")
                    .put("artwork_url", "https://example.invalid/art.jpg")
                    .put("description", "Desc"),
                JSONObject()
                    .put("feed_url", "https://example.invalid/feed.xml")
                    .put("title", "Duplicate"),
                JSONObject()
                    .put("feed_url", "")
                    .put("title", "Empty"),
            )
        val json = buildPodcastShowsJson(subs)
        val array = org.json.JSONArray(json)
        assertEquals(1, array.length())
        val show = array.getJSONObject(0)
        assertEquals("https://example.invalid/feed.xml", show.getString("feed_url"))
        assertEquals("Show", show.getString("title"))
        assertEquals("Author", show.getString("author"))
        assertEquals("https://example.invalid/art.jpg", show.getString("artwork_url"))
        assertTrue(show.has("id"))
        assertEquals(0, show.getInt("episode_count"))
    }
}
