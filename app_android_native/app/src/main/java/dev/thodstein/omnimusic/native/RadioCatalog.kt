package dev.thodstein.omnimusic.native

import android.content.Context
import org.json.JSONObject

data class RadioStation(
    val id: String,
    val name: String,
    val streamUrl: String,
    val homepage: String?,
    val faviconUrl: String?,
    val countryCode: String,
    val tags: List<String>,
    val codec: String,
    val bitrateKbps: Int,
    val regionRoute: String,
    val isCustom: Boolean,
)

/**
 * Parser for the shared radio fallback catalog (`assets/radio_stations_fallback.json`).
 * The asset is a byte-for-byte copy of the repository-level `assets/radio_stations_fallback.json`.
 */
object RadioCatalog {
    const val ASSET_NAME = "radio_stations_fallback.json"

    @Volatile
    private var cached: List<RadioStation>? = null

    fun load(context: Context): List<RadioStation> {
        cached?.let { return it }
        synchronized(this) {
            cached?.let { return it }
            val json =
                context.applicationContext.assets
                    .open(ASSET_NAME)
                    .bufferedReader(Charsets.UTF_8)
                    .use { it.readText() }
            val stations = parse(json)
            cached = stations
            return stations
        }
    }

    fun parse(json: String): List<RadioStation> {
        val root = JSONObject(json)
        val array = root.optJSONArray("stations") ?: return emptyList()
        val stations = ArrayList<RadioStation>(array.length())
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            parseStation(obj)?.let { stations.add(it) }
        }
        return stations
    }

    private fun parseStation(obj: JSONObject): RadioStation? {
        val id = obj.optString("id").trim()
        val streamUrl = obj.optString("stream_url").trim()
        if (id.isEmpty() || streamUrl.isEmpty()) return null
        val name = obj.optString("name").trim().ifEmpty { id }
        val tags = ArrayList<String>()
        obj.optJSONArray("tags")?.let { array ->
            for (i in 0 until array.length()) {
                val tag = array.optString(i).trim()
                if (tag.isNotEmpty()) tags.add(tag)
            }
        }
        return RadioStation(
            id = id,
            name = name,
            streamUrl = streamUrl,
            homepage = obj.optStringOrNull("homepage"),
            faviconUrl = obj.optStringOrNull("favicon_url"),
            countryCode = obj.optString("country_code").trim(),
            tags = tags,
            codec = obj.optString("codec").trim(),
            bitrateKbps = obj.optInt("bitrate_kbps", 0).coerceAtLeast(0),
            regionRoute = obj.optStringOrNull("region_route") ?: "Auto",
            isCustom = obj.optBoolean("is_custom", false),
        )
    }

    private fun JSONObject.optStringOrNull(key: String): String? =
        optString(key).trim().takeIf { it.isNotEmpty() && it != "null" }
}
