package dev.thodstein.omnimusic.native

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar
import java.util.TimeZone

class NativeParsersTest {
    @Test
    fun eqConfigParsesMergesAndClamps() {
        val defaultJson =
            """
            {"replay_gain_enabled":false,"target_lufs":-14.0,"preamp_db":0.0,
             "eq_bands_db":[0,0,0,0,0,0,0,0,0,0],"drc_enabled":false}
            """.trimIndent()
        val parsed = EqDefaults.parseConfig("""{"eq_bands_db":[3,-2,0,0,0,0,0,0,0,99],"preamp_db":-6.5}""")
        assertEquals(3f, parsed.bandsDb[0], 0.01f)
        assertEquals(-2f, parsed.bandsDb[1], 0.01f)
        assertEquals(15f, parsed.bandsDb[9], 0.01f)
        assertEquals(-6.5f, parsed.preampDb, 0.01f)
        assertTrue(EqDefaults.isActive(parsed))
        assertFalse(EqDefaults.isActive(EqDefaults.flat()))

        val merged = EqDefaults.mergeIntoDspConfig(defaultJson, parsed)
        val obj = JSONObject(merged)
        assertTrue(obj.has("target_lufs"))
        assertFalse(obj.optBoolean("replay_gain_enabled", true))
        assertEquals(3.0, obj.getJSONArray("eq_bands_db").getDouble(0), 0.001)
        assertEquals(-6.5, obj.getDouble("preamp_db"), 0.001)

        val broken = EqDefaults.parseConfig("not json")
        assertEquals(10, broken.bandsDb.size)
        assertFalse(EqDefaults.isActive(broken))
    }

    @Test
    fun eqMapsTenBandsToFiveBandDevice() {
        val config = listOf(1f, 2f, 3f, 4f, 5f, 6f, 7f, 8f, 9f, 10f)
        val deviceFreqs = listOf(60f, 230f, 910f, 3600f, 14000f)
        val mapped = EqDefaults.mapToDeviceBands(config, deviceFreqs)
        assertEquals(listOf(2f, 4f, 6f, 8f, 10f), mapped)
        assertTrue(EqDefaults.mapToDeviceBands(emptyList(), deviceFreqs).isEmpty())
        assertEquals(7, EqDefaults.presets.size)
        assertEquals(
            10,
            EqDefaults.presets
                .first { it.id == "rock" }
                .bandsDb.size,
        )
    }

    @Test
    fun importReportParsesMatchedTracksAndErrors() {
        val json =
            """
            {
              "source": "spotify",
              "playlist_name": "Road Trip",
              "total": 3,
              "matched": 2,
              "source_errors": ["deezer timeout"],
              "items": [
                {
                  "score": 85,
                  "attempted_sources": ["itunes"],
                  "entry": {"artist": "A", "title": "One"},
                  "matched": {
                    "id": "uuid-1",
                    "title": "One",
                    "artists": ["A", "B"],
                    "album": "Album",
                    "duration_ms": 123456,
                    "isrc": "ISRC1",
                    "is_explicit": true,
                    "local_path": "/music/one.flac",
                    "source_hints": {"youtube": "vid123"}
                  }
                },
                {"score": 0, "entry": {"artist": "B", "title": "Two"}, "matched": null},
                {
                  "score": 41,
                  "entry": {"artist": "C", "title": "Three"},
                  "matched": {"id": "uuid-3", "title": "Three", "artists": ["C"], "duration_ms": 0}
                }
              ]
            }
            """.trimIndent()
        val report = parseImportReport(json)
        assertEquals("spotify", report.source)
        assertEquals("Road Trip", report.playlistName)
        assertEquals(3, report.total)
        assertEquals(2, report.matched)
        assertEquals(listOf("deezer timeout"), report.errors)
        assertEquals(2, report.tracks.size)
        val first = report.tracks[0]
        assertEquals("uuid-1", first.id)
        assertEquals(123456L, first.durationMs)
        assertEquals("vid123", first.youtubeId)
        assertEquals(85, first.score)
        assertTrue(first.isExplicit)
        assertEquals("/music/one.flac", first.localPath)
        assertEquals("Road Trip", report.suggestedPlaylistName())

        val fallback =
            parseImportReport(
                """{"source":"m3u","total":1,"matched":1,"items":[{"matched":{"title":"X","artists":[]}}]}""",
            )
        assertEquals("Import m3u", fallback.suggestedPlaylistName())
    }

    @Test
    fun canonicalTrackAuditJsonContainsAllRequiredFields() {
        val tracks =
            listOf(
                ImportedTrack(
                    id = "t1",
                    title = "Song",
                    artists = listOf("Artist"),
                    album = "Album",
                    durationMs = 5000,
                    isrc = "ISRC",
                    youtubeId = "abc",
                    localPath = "/m/song.mp3",
                ),
            )
        val raw = buildCanonicalTracksJson(tracks)
        val obj = org.json.JSONArray(raw).getJSONObject(0)
        for (
        key in
        listOf(
            "id",
            "title",
            "artists",
            "album",
            "year",
            "track_number",
            "duration_ms",
            "isrc",
            "is_explicit",
            "has_clean_version",
            "cover_url",
            "local_cover_path",
            "local_path",
            "cache_status",
            "bitrate_kbps",
            "container",
            "codec",
            "added_at_ms",
            "source_hints",
            "cue",
        )
        ) {
            assertTrue("missing $key", obj.has(key))
        }
        assertEquals("abc", obj.getJSONObject("source_hints").getString("youtube"))

        val subsonic =
            parseCanonicalTrackList(
                """[{"id":"s1","title":"Sub","artists":["S"],"duration_ms":10,"is_explicit":false,"source_hints":{}}]""",
            )
        assertEquals(1, subsonic.size)
        assertEquals("Sub", subsonic[0].title)
    }

    @Test
    fun lyricsBundleParsesSyncedAndTranslationLines() {
        val json =
            """
            {
              "lyrics": {
                "provider": "lrclib",
                "plain": "line one\nline two",
                "language": "en",
                "synced": [
                  {"timestamp_ms": 1000, "text": "line one"},
                  {"timestamp_ms": 2500, "text": "line two"}
                ]
              },
              "translation": {
                "provider": "net_ease",
                "plain": null,
                "synced": [{"timestamp_ms": 1000, "text": "строка"}]
              },
              "attempts": []
            }
            """.trimIndent()
        val data = parseLyricsBundle(json)
        assertNotNull(data)
        assertEquals("lrclib", data!!.provider)
        assertEquals(2, data.lines.size)
        assertEquals(2500L, data.lines[1].timestampMs)
        assertEquals("line one", data.plain?.lineSequence()?.first())
        assertEquals(1, data.translationLines.size)
        assertEquals("строка", data.translationLines[0].text)
        assertNull(parseLyricsBundle("{}"))
        assertEquals("1:02", formatLyricTimestamp(62_000))
        assertEquals("0:00", formatLyricTimestamp(-10))
    }

    @Test
    fun chordSheetParsesDiagrams() {
        val sheet =
            parseChordSheet(
                """
                {"title":"Song","artist":"Band","original_key":"Am","content":"[Am]Hello",
                 "format":"chordpro","source":"amdm","diagrams":[{"name":"Am","frets":[-1,0,2,2,1,0],"base_fret":1}]}
                """.trimIndent(),
            )
        assertNotNull(sheet)
        assertEquals("Am", sheet!!.originalKey)
        assertEquals(listOf("Am"), sheet.diagrams)
        assertNull(parseChordSheet("not-json"))
    }

    @Test
    fun storageAuditDownloadAndUpdaterReportsParse() {
        val outcome =
            parseDownloadOutcome(
                """{"output_path":"/d/a.opus","bytes":1024,"codec":"opus","bitrate_kbps":160,"source_id":"youtube"}""",
            )
        assertNotNull(outcome)
        assertEquals("/d/a.opus", outcome!!.outputPath)
        assertEquals(1024L, outcome.bytes)
        assertEquals(160, outcome.bitrateKbps)

        val storage =
            parseStorageReport(
                """{"cache_bytes":1,"downloads_bytes":2,"recordings_bytes":3,"covers_bytes":4,"db_bytes":5,"quota_bytes":6,"entries":[{}]}""",
            )
        assertEquals(2L, storage.downloadsBytes)
        assertEquals(1, storage.entryCount)

        val audit =
            parseAuditReport(
                """{"total_tracks":3,"duplicates":[{"reason":"same_isrc","track_ids":["a","b"]}],"issues":[{"track_id":"x","issue":"missing_cover"}]}""",
            )
        assertEquals(3, audit.totalTracks)
        assertEquals("same_isrc (2)", audit.duplicateGroups[0])
        assertEquals("missing_cover: x", audit.issueLines[0])

        val check =
            parseUpdateCheck(
                """{"update_available":true,"detail":"ok","platform_asset_url":"https://x/a.apk",
                    "platform_sha256":"abc","latest":{"version":"1.2.3","tag":"v1.2.3","changelog":"notes"}}""",
            )
        assertTrue(check.updateAvailable)
        assertEquals("1.2.3", check.latestVersion)
        assertEquals("https://x/a.apk", check.assetUrl)
        assertEquals("abc", check.assetSha256)

        val downloaded = parseUpdateDownload("""{"path":"/tmp/a.apk","bytes":10,"sha256":"abc","verified":true}""")
        assertTrue(downloaded!!.verified)
        assertNull(parseUpdateDownload("bad"))
    }

    @Test
    fun syncDocumentsBuildAndParseRoundTrip() {
        val favorites =
            """
            [{"mediaId":"local:1","title":"One","artist":"A","album":"Alb","durationMs":1000},
             {"mediaId":"ytm:vid","title":"Two","artist":"B"}]
            """.trimIndent()
        val docs = buildFavoriteSyncDocuments(favorites, 123456L)
        assertEquals(2, docs.size)
        assertEquals("favorites", docs[0].collection)
        assertEquals("local:1", docs[0].entityId)
        val encoded = buildSyncDocumentsJson(docs)
        val decoded = parseSyncDocuments(encoded)
        assertEquals(2, decoded.size)
        assertEquals("B", JSONObject(decoded[1].payloadJson).getString("artist"))

        val session =
            parseSyncSession(
                """{"username":"u","token":"t","server_url":"https://s","expires_at_ms":null}""",
            )
        assertTrue(session!!.isValid)
        assertNull(session.expiresAtMs)
        assertNull(parseSyncSession("""{"username":"u","token":""}"""))

        val keys = parseSyncKeys("""{"auth_hash_hex":"aa","encryption_key_hex":"bb"}""")
        assertEquals("bb", keys!!.encryptionKeyHex)
    }

    @Test
    fun icyRecordingFeaturesAndQrParse() {
        val icy =
            parseIcyEvent(
                """{"raw_title":"Artist - Track","parsed_artist":"Artist","parsed_track":"Track","timestamp_ms":5}""",
            )
        assertEquals("Track", icy!!.track)
        assertEquals("Artist", icy.artist)
        assertNull(parseIcyEvent("{}"))

        val rec = parseRecordingStatus("""{"station_id":"s1","path":"/r/a","bytes":42,"active":true}""")
        assertEquals("s1", rec!!.stationId)
        assertTrue(rec.active)
        assertNull(parseRecordingStatus("null"))

        val features = parseTrackFeatures("""{"bpm":128.5,"camelot":"8A","energy":0.82}""")
        assertEquals(128.5f, features.bpm!!, 0.01f)
        assertEquals("8A", features.camelot)

        val qr = parseQrMatrix("""{"size":2,"modules":[1,0,0,1]}""")
        assertTrue(qr!!.isDark(0, 0))
        assertFalse(qr.isDark(1, 0))
        assertFalse(qr.isDark(5, 5))
    }

    @Test
    fun alarmTriggerRespectsDaysMask() {
        val utc = TimeZone.getTimeZone("UTC")

        fun ms(
            year: Int,
            month: Int,
            day: Int,
            hour: Int,
            minute: Int,
        ): Long =
            Calendar
                .getInstance(utc)
                .apply {
                    set(year, month - 1, day, hour, minute, 0)
                    set(Calendar.MILLISECOND, 0)
                }.timeInMillis
        // 2026-01-05 is a Monday.
        val monday0600 = ms(2026, 1, 5, 6, 0)
        val sameDay = nextAlarmTriggerMs(7, 0, 1 shl 0, monday0600, utc)
        assertEquals(ms(2026, 1, 5, 7, 0), sameDay)
        val nextWeek = nextAlarmTriggerMs(7, 0, 1 shl 0, ms(2026, 1, 5, 8, 0), utc)
        assertEquals(ms(2026, 1, 12, 7, 0), nextWeek)
        val nextDayAny = nextAlarmTriggerMs(7, 0, 0x7F, ms(2026, 1, 5, 8, 0), utc)
        assertEquals(ms(2026, 1, 6, 7, 0), nextDayAny)
        assertNull(nextAlarmTriggerMs(7, 0, 0, monday0600, utc))
        assertNull(nextAlarmTriggerMs(25, 0, 0x7F, monday0600, utc))
    }

    @Test
    fun byteFormattingHandlesUnits() {
        assertEquals("0 Б", formatBytes(-1))
        assertEquals("512 Б", formatBytes(512))
        assertEquals("1.5 КБ", formatBytes(1536))
        assertEquals("2.0 МБ", formatBytes(2L * 1024L * 1024L))
    }
}
