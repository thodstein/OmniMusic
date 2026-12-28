package dev.thodstein.omnimusic.native

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException

/**
 * Read-only provider for locally cached cover art.
 *
 * URI shape: `content://dev.thodstein.omnimusic.native.covers/covers/<id>`.
 * Files are served from `filesDir/covers/<id>.jpg|jpeg|png|webp` only; there is no network
 * access and no path traversal: `<id>` must match [SAFE_ID] and the canonical file must be a
 * direct child of the covers directory.
 */
class CoverArtProvider : ContentProvider() {
    override fun onCreate(): Boolean = true

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? {
        val ctx = context ?: return null
        val id = coverId(uri) ?: return null
        val file = resolveCoverFile(ctx, id) ?: return null
        val columns =
            projection?.takeIf { it.isNotEmpty() }?.map { it }?.toTypedArray()
                ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        val cursor = MatrixCursor(columns)
        val values: List<Any?> =
            columns.map { column ->
                when (column) {
                    OpenableColumns.DISPLAY_NAME -> file.name
                    OpenableColumns.SIZE -> file.length()
                    else -> null
                }
            }
        cursor.addRow(values.toTypedArray())
        return cursor
    }

    override fun getType(uri: Uri): String? {
        val ctx = context ?: return null
        val id = coverId(uri) ?: return null
        val file = resolveCoverFile(ctx, id) ?: return null
        return mimeTypeFor(file)
    }

    override fun openFile(
        uri: Uri,
        mode: String,
    ): ParcelFileDescriptor {
        if (mode != "r") {
            throw FileNotFoundException("Cover art is read-only")
        }
        val ctx = context ?: throw FileNotFoundException("Provider is not attached")
        val id = coverId(uri) ?: throw FileNotFoundException("Invalid cover id")
        val file = resolveCoverFile(ctx, id) ?: throw FileNotFoundException("Cover is not cached")
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun insert(
        uri: Uri,
        values: ContentValues?,
    ): Uri? = throw UnsupportedOperationException("CoverArtProvider is read-only")

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException("CoverArtProvider is read-only")

    override fun delete(
        uri: Uri,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException("CoverArtProvider is read-only")

    companion object {
        const val AUTHORITY = "dev.thodstein.omnimusic.native.covers"
        private const val COVERS_SEGMENT = "covers"
        private const val COVERS_DIR = "covers"

        private val SAFE_ID = Regex("^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
        private val EXTENSIONS = listOf("jpg", "jpeg", "png", "webp")
        private val MIME_TYPES =
            mapOf(
                "jpg" to "image/jpeg",
                "jpeg" to "image/jpeg",
                "png" to "image/png",
                "webp" to "image/webp",
            )

        fun isSafeCoverId(id: String): Boolean = id.isNotEmpty() && !id.contains("..") && SAFE_ID.matches(id)

        /** Builds the provider URI for a cover id; caller is responsible for checking existence. */
        fun coverUri(id: String): Uri =
            Uri
                .Builder()
                .scheme("content")
                .authority(AUTHORITY)
                .appendPath(COVERS_SEGMENT)
                .appendPath(id)
                .build()

        fun coversDir(context: Context): File = File(context.applicationContext.filesDir, COVERS_DIR)

        /**
         * Returns the cached cover file for [id], or `null` if it does not exist or the id is
         * invalid. Callers may use it to decide whether to attach a `content://` artwork URI.
         */
        fun resolveCoverFile(
            context: Context,
            id: String,
        ): File? {
            if (!isSafeCoverId(id)) return null
            val dir = coversDir(context)
            val canonicalDir =
                try {
                    dir.canonicalFile
                } catch (_: Exception) {
                    return null
                }
            for (extension in EXTENSIONS) {
                val candidate = File(dir, "$id.$extension")
                if (!candidate.isFile) continue
                val canonical =
                    try {
                        candidate.canonicalFile
                    } catch (_: Exception) {
                        continue
                    }
                if (canonical.parentFile == canonicalDir) {
                    return canonical
                }
            }
            return null
        }

        fun cachedCoverUri(
            context: Context,
            id: String,
        ): Uri? = if (resolveCoverFile(context, id) != null) coverUri(id) else null

        private fun coverId(uri: Uri): String? {
            if (uri.scheme != "content" || uri.authority != AUTHORITY) return null
            val segments = uri.pathSegments
            if (segments.size != 2 || segments[0] != COVERS_SEGMENT) return null
            val id = segments[1]
            return id.takeIf { isSafeCoverId(it) }
        }

        private fun mimeTypeFor(file: File): String =
            MIME_TYPES[file.extension.lowercase()] ?: "application/octet-stream"
    }
}
