package dev.thodstein.omnimusic.native

import android.content.SharedPreferences
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** In-memory [SharedPreferences] so the widget state mapping is testable on the JVM. */
private class FakeSharedPreferences : SharedPreferences {
    private val values = LinkedHashMap<String, Any?>()

    override fun getAll(): MutableMap<String, *> = LinkedHashMap(values)

    override fun getString(
        key: String,
        defValue: String?,
    ): String? = values[key] as? String ?: defValue

    @Suppress("UNCHECKED_CAST")
    override fun getStringSet(
        key: String,
        defValues: MutableSet<String>?,
    ): MutableSet<String>? = (values[key] as? Set<String>)?.toMutableSet() ?: defValues

    override fun getInt(
        key: String,
        defValue: Int,
    ): Int = values[key] as? Int ?: defValue

    override fun getLong(
        key: String,
        defValue: Long,
    ): Long = values[key] as? Long ?: defValue

    override fun getFloat(
        key: String,
        defValue: Float,
    ): Float = values[key] as? Float ?: defValue

    override fun getBoolean(
        key: String,
        defValue: Boolean,
    ): Boolean = values[key] as? Boolean ?: defValue

    override fun contains(key: String): Boolean = values.containsKey(key)

    override fun edit(): SharedPreferences.Editor = FakeEditor(values)

    override fun registerOnSharedPreferenceChangeListener(
        listener: SharedPreferences.OnSharedPreferenceChangeListener?,
    ) = Unit

    override fun unregisterOnSharedPreferenceChangeListener(
        listener: SharedPreferences.OnSharedPreferenceChangeListener?,
    ) = Unit

    private class FakeEditor(
        private val values: LinkedHashMap<String, Any?>,
    ) : SharedPreferences.Editor {
        private val pending = LinkedHashMap<String, Any?>()
        private val removals = HashSet<String>()

        override fun putString(
            key: String,
            value: String?,
        ): SharedPreferences.Editor =
            apply {
                if (value == null) {
                    removals.add(key)
                    pending.remove(key)
                } else {
                    removals.remove(key)
                    pending[key] = value
                }
            }

        override fun putStringSet(
            key: String,
            values: MutableSet<String>?,
        ): SharedPreferences.Editor =
            apply {
                if (values == null) removals.add(key) else pending[key] = values.toSet()
            }

        override fun putInt(
            key: String,
            value: Int,
        ): SharedPreferences.Editor =
            apply {
                removals.remove(key)
                pending[key] = value
            }

        override fun putLong(
            key: String,
            value: Long,
        ): SharedPreferences.Editor =
            apply {
                removals.remove(key)
                pending[key] = value
            }

        override fun putFloat(
            key: String,
            value: Float,
        ): SharedPreferences.Editor =
            apply {
                removals.remove(key)
                pending[key] = value
            }

        override fun putBoolean(
            key: String,
            value: Boolean,
        ): SharedPreferences.Editor =
            apply {
                removals.remove(key)
                pending[key] = value
            }

        override fun remove(key: String): SharedPreferences.Editor =
            apply {
                pending.remove(key)
                removals.add(key)
            }

        override fun clear(): SharedPreferences.Editor =
            apply {
                pending.clear()
                removals.clear()
                values.clear()
            }

        override fun commit(): Boolean {
            apply()
            return true
        }

        override fun apply() {
            removals.forEach { values.remove(it) }
            removals.clear()
            values.putAll(pending)
            pending.clear()
        }
    }
}

class OmniWidgetStateTest {
    @Test
    fun writeAndReadRoundTripKeepsTrimmedMetadataAndPlayingFlag() {
        val prefs = FakeSharedPreferences()
        OmniWidgetState.write(prefs, "  Title  ", " Artist ", isPlaying = true)
        val snapshot = OmniWidgetState.read(prefs)
        assertEquals("Title", snapshot.title)
        assertEquals("Artist", snapshot.artist)
        assertTrue(snapshot.isPlaying)
        assertEquals("Title", prefs.getString(OmniWidgetState.KEY_TITLE, null))
        assertEquals("Artist", prefs.getString(OmniWidgetState.KEY_ARTIST, null))
        assertTrue(prefs.getBoolean(OmniWidgetState.KEY_IS_PLAYING, false))

        OmniWidgetState.write(prefs, "Title", "Artist", isPlaying = false)
        assertFalse(OmniWidgetState.read(prefs).isPlaying)
    }

    @Test
    fun blankMetadataClearsKeysSoWidgetFallsBackToPlaceholders() {
        val prefs = FakeSharedPreferences()
        OmniWidgetState.write(prefs, "Title", "Artist", isPlaying = true)
        OmniWidgetState.write(prefs, "   ", "", isPlaying = false)
        val snapshot = OmniWidgetState.read(prefs)
        assertNull(snapshot.title)
        assertNull(snapshot.artist)
        assertFalse(snapshot.isPlaying)
        assertFalse(prefs.contains(OmniWidgetState.KEY_TITLE))
        assertFalse(prefs.contains(OmniWidgetState.KEY_ARTIST))
    }

    @Test
    fun displayHelpersUseFallbackForMissingValues() {
        assertEquals("Nothing playing", OmniWidgetState.displayTitle(null, "Nothing playing"))
        assertEquals("Nothing playing", OmniWidgetState.displayTitle("   ", "Nothing playing"))
        assertEquals("Song", OmniWidgetState.displayTitle(" Song ", "Nothing playing"))
        assertEquals("Tap play", OmniWidgetState.displayArtist(null, "Tap play"))
        assertEquals("Artist", OmniWidgetState.displayArtist(" Artist ", "Tap play"))
    }

    @Test
    fun defaultPreferencesAreIdle() {
        val snapshot = OmniWidgetState.read(FakeSharedPreferences())
        assertNull(snapshot.title)
        assertNull(snapshot.artist)
        assertFalse(snapshot.isPlaying)
    }

    @Test
    fun trustedWidgetActionsRequireOwnPackageAndKnownTransportAction() {
        val own = "dev.thodstein.omnimusic.native"
        assertTrue(isTrustedWidgetAction(own, own, PlaybackService.ACTION_WIDGET_PREV))
        assertTrue(isTrustedWidgetAction(own, own, PlaybackService.ACTION_WIDGET_TOGGLE))
        assertTrue(isTrustedWidgetAction(own, own, PlaybackService.ACTION_WIDGET_NEXT))

        // Foreign components and implicit broadcasts (no component package) are rejected.
        assertFalse(isTrustedWidgetAction("com.example.other", own, PlaybackService.ACTION_WIDGET_TOGGLE))
        assertFalse(isTrustedWidgetAction(null, own, PlaybackService.ACTION_WIDGET_TOGGLE))
        assertFalse(
            isTrustedWidgetAction("dev.thodstein.omnimusic.native.other", own, PlaybackService.ACTION_WIDGET_NEXT),
        )
        assertFalse(isTrustedWidgetAction(" ", own, PlaybackService.ACTION_WIDGET_PREV))
        assertFalse(isTrustedWidgetAction(own, null, PlaybackService.ACTION_WIDGET_PREV))
        assertFalse(isTrustedWidgetAction(own, "", PlaybackService.ACTION_WIDGET_PREV))

        // System/non-transport actions are not trusted transport actions (handled by super).
        assertFalse(isTrustedWidgetAction(own, own, "android.appwidget.action.APPWIDGET_UPDATE"))
        assertFalse(isTrustedWidgetAction(own, own, null))
        assertFalse(isTrustedWidgetAction(own, own, ""))
    }

    @Test
    fun transportWidgetActionDetectionOnlyMatchesWidgetActions() {
        assertTrue(isTransportWidgetAction(PlaybackService.ACTION_WIDGET_PREV))
        assertTrue(isTransportWidgetAction(PlaybackService.ACTION_WIDGET_TOGGLE))
        assertTrue(isTransportWidgetAction(PlaybackService.ACTION_WIDGET_NEXT))
        assertFalse(isTransportWidgetAction("android.appwidget.action.APPWIDGET_UPDATE"))
        assertFalse(isTransportWidgetAction(null))
        assertFalse(isTransportWidgetAction(""))
    }
}
