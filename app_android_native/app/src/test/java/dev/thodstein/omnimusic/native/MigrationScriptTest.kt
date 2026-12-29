package dev.thodstein.omnimusic.native

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class MigrationScriptTest {
    private fun migration(name: String): String {
        val candidates =
            listOf(
                File("../../shared/db_migrations/$name"),
                File("../../../shared/db_migrations/$name"),
                File("../shared/db_migrations/$name"),
            )
        val file =
            candidates.firstOrNull { it.isFile }
                ?: error("migration $name not found from ${File(".").absolutePath}")
        return file.readText(Charsets.UTF_8)
    }

    @Test
    fun splitterKeepsTriggersIntactAndStripsComments() {
        val script =
            """
            -- comment line
            CREATE TABLE a (id TEXT);
            CREATE TRIGGER trg AFTER INSERT ON a BEGIN
                INSERT INTO a(id) VALUES (new.id);
                INSERT INTO a(id) VALUES ('x;y');
            END;
            INSERT INTO a(id) VALUES ('semi;colon');
            """.trimIndent()
        val statements = splitSqlStatements(script)
        assertEquals(3, statements.size)
        assertTrue(statements[0].startsWith("CREATE TABLE a"))
        assertTrue(statements[1].startsWith("CREATE TRIGGER trg"))
        assertTrue(statements[1].trimEnd().endsWith("END"))
        assertTrue(statements[2].contains("'semi;colon'"))
    }

    @Test
    fun sharedMigrationsProduceCompleteStatementsForV2() {
        val m1 = splitSqlStatements(migration("0001_initial.sql"))
        val m2 = splitSqlStatements(migration("0002_sprints_2_7.sql"))
        val m3 = splitSqlStatements(migration("0003_sprint_extensions.sql"))
        val m4 = splitSqlStatements(migration("0004_0_2_trackers_podcasts.sql"))
        val m5 = splitSqlStatements(migration("0005_0_3_podcast_state.sql"))
        assertTrue(m1.size > 20)
        assertTrue(m2.size > 20)
        assertTrue(m3.isNotEmpty())
        assertTrue(m4.any { it.contains("CREATE TABLE IF NOT EXISTS podcast_subscriptions") })
        assertTrue(m4.any { it.contains("idx_offline_queue_action") })
        assertFalse(m4.any { it.contains("audio_url") || it.contains("stream_url") })
        assertTrue(m5.any { it.contains("CREATE TABLE IF NOT EXISTS podcast_episode_state") })
        assertTrue(m5.any { it.contains("downloaded_path") })
        assertFalse(m5.any { it.contains("audio_url") || it.contains("stream_url") })
        assertTrue(m1.any { it.startsWith("CREATE TRIGGER IF NOT EXISTS tracks_ai") })
        assertTrue(m1.any { it.contains("CREATE VIRTUAL TABLE IF NOT EXISTS tracks_fts") })
        assertTrue(m2.any { it.contains("CREATE TABLE IF NOT EXISTS downloads") })
        assertTrue(m2.any { it.contains("CREATE TABLE IF NOT EXISTS sync_documents") })
        assertTrue(m3.any { it.contains("CREATE TABLE IF NOT EXISTS clips") })
        assertTrue(m1.none { it.isBlank() })
        assertTrue(m2.none { it.isBlank() })
        assertTrue(m3.none { it.isBlank() })
        assertFalse(m1.any { it.contains("--") })
        assertFalse(m3.any { it.contains("--") })
    }

    @Test
    fun nativeAssetMigrationsMatchRepositorySources() {
        val assetDirs =
            listOf(
                File("src/main/assets/db_migrations"),
                File("app/src/main/assets/db_migrations"),
            )
        val assetDir =
            assetDirs.firstOrNull { it.isDirectory }
                ?: error("db_migrations assets not found from ${File(".").absolutePath}")
        for (name in listOf(
            "0001_initial.sql",
            "0002_sprints_2_7.sql",
            "0003_sprint_extensions.sql",
            "0004_0_2_trackers_podcasts.sql",
            "0005_0_3_podcast_state.sql",
        )) {
            val repo = migration(name).replace("\r\n", "\n")
            val asset = File(assetDir, name).readText(Charsets.UTF_8).replace("\r\n", "\n")
            assertEquals("$name asset must match shared/db_migrations", repo, asset)
        }
    }
}
