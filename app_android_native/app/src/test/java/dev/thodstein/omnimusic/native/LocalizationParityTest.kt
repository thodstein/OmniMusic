package dev.thodstein.omnimusic.native

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/**
 * Guards the native Android resources: every `values/strings*.xml` file must have a matching
 * `values-en/strings*.xml` with the exact same keys and identical printf placeholders
 * (`%s`, `%d`, `%1$s`, `%2$d`, ...), so English users never see missing or crashing resources.
 */
class LocalizationParityTest {
    private val placeholderRegex = Regex("""%(?:\d+\$)?[sd]""")

    private fun resDir(): File {
        val candidates = listOf(File("src/main/res"), File("app/src/main/res"))
        return candidates.firstOrNull { it.isDirectory }
            ?: error("Android resources not found from ${File(".").absolutePath}")
    }

    private fun stringFiles(localeDir: File): List<File> =
        localeDir
            .listFiles { file -> file.isFile && file.name.startsWith("strings") && file.name.endsWith(".xml") }
            ?.sortedBy { it.name }
            .orEmpty()

    private fun parseStrings(file: File): Map<String, String> {
        val factory = DocumentBuilderFactory.newInstance()
        factory.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
        factory.setFeature("http://xml.org/sax/features/external-general-entities", false)
        factory.setFeature("http://xml.org/sax/features/external-parameter-entities", false)
        factory.setFeature("http://apache.org/xml/features/nonvalidating/load-external-dtd", false)
        factory.isXIncludeAware = false
        factory.isExpandEntityReferences = false
        val document = factory.newDocumentBuilder().parse(file)
        val nodes = document.getElementsByTagName("string")
        val out = LinkedHashMap<String, String>()
        for (index in 0 until nodes.length) {
            val element = nodes.item(index) as? Element ?: continue
            val name = element.getAttribute("name").trim()
            if (name.isEmpty()) continue
            val previous = out.put(name, element.textContent.orEmpty())
            assertTrue("Duplicate string name '$name' in ${file.name}", previous == null)
        }
        return out
    }

    private fun placeholders(value: String): List<String> =
        placeholderRegex
            .findAll(value)
            .map {
                it.value
            }.sorted()
            .toList()

    @Test
    fun englishResourcesMirrorEveryRussianStringAndPlaceholder() {
        val res = resDir()
        val baseDir = File(res, "values")
        val englishDir = File(res, "values-en")
        assertTrue("values-en directory is missing", englishDir.isDirectory)
        val baseFiles = stringFiles(baseDir)
        assertTrue("No strings*.xml files found in $baseDir", baseFiles.isNotEmpty())
        for (baseFile in baseFiles) {
            val englishFile = File(englishDir, baseFile.name)
            assertTrue("Missing English translation file ${englishFile.path}", englishFile.isFile)
            val baseStrings = parseStrings(baseFile)
            val englishStrings = parseStrings(englishFile)
            assertTrue("${baseFile.name} defines no strings", baseStrings.isNotEmpty())
            assertEquals("String key set differs in ${baseFile.name}", baseStrings.keys, englishStrings.keys)
            for ((name, baseValue) in baseStrings) {
                val englishValue = englishStrings.getValue(name)
                assertTrue("Empty English translation for '$name' in ${englishFile.name}", englishValue.isNotBlank())
                assertEquals(
                    "Placeholder mismatch for '$name' in ${englishFile.name}",
                    placeholders(baseValue),
                    placeholders(englishValue),
                )
            }
        }
        val orphanEnglishFiles = stringFiles(englishDir).filter { File(baseDir, it.name) !in baseFiles }
        assertTrue(
            "values-en contains files with no base counterpart: ${orphanEnglishFiles.map { it.name }}",
            orphanEnglishFiles.isEmpty(),
        )
    }

    @Test
    fun englishTranslationsDoNotLeaveRussianTextBehind() {
        val res = resDir()
        val baseDir = File(res, "values")
        val englishDir = File(res, "values-en")
        val untranslated = ArrayList<String>()
        for (baseFile in stringFiles(baseDir)) {
            val englishFile = File(englishDir, baseFile.name)
            if (!englishFile.isFile) continue
            val baseStrings = parseStrings(baseFile)
            val englishStrings = parseStrings(englishFile)
            for ((name, baseValue) in baseStrings) {
                val englishValue = englishStrings[name] ?: continue
                val hasCyrillic = baseValue.any { it in 'А'..'я' || it == 'Ё' || it == 'ё' }
                if (hasCyrillic && baseValue == englishValue) {
                    untranslated.add("${baseFile.name}:$name")
                }
                if (englishValue.any { it in 'А'..'я' || it == 'Ё' || it == 'ё' }) {
                    untranslated.add("${englishFile.name}:$name")
                }
            }
        }
        assertTrue("Untranslated Russian strings: $untranslated", untranslated.isEmpty())
    }

    @Test
    fun alarmAndTileStringsAreLocalizedInBothLocales() {
        val res = resDir()
        val expected =
            setOf(
                "alarm_default_label",
                "alarm_notification_channel_name",
                "alarm_notification_channel_description",
                "alarm_notification_text",
                "alarm_playback_failed",
                "alarm_exact_alarm_permission_hint",
                "tile_label",
                "tile_subtitle_playing",
                "tile_subtitle_paused",
                "tile_play",
                "tile_pause",
                "playback_notification_channel_name",
                "playback_notification_channel_description",
                "playback_notification_text",
                "widget_label",
                "widget_description",
                "widget_no_track",
                "widget_idle_subtitle",
                "widget_play",
                "widget_pause",
                "widget_prev",
                "widget_next",
            )
        for (localeDir in listOf("values", "values-en")) {
            val keys = stringFiles(File(res, localeDir)).flatMap { parseStrings(it).keys }.toSet()
            val missing = expected.filterNot { it in keys }
            assertTrue("Missing localized keys in $localeDir: $missing", missing.isEmpty())
        }
    }
}
