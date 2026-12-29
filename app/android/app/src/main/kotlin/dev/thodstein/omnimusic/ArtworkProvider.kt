package dev.thodstein.omnimusic

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileNotFoundException

/** Serves locally cached artwork to MediaSession / Android Auto via content:// URIs. */
class ArtworkProvider : ContentProvider() {
    companion object {
        const val AUTHORITY = "dev.thodstein.omnimusic.artwork"
    }

    override fun onCreate(): Boolean = true

    private fun fileFor(uri: Uri): File {
        val name = uri.lastPathSegment ?: throw FileNotFoundException("missing artwork id")
        if (name.contains("..") || name.contains('/') || name.contains('\\')) {
            throw FileNotFoundException("invalid artwork id")
        }
        val ctx = context ?: throw FileNotFoundException("no context")
        val file = File(File(ctx.filesDir, "artwork"), name)
        if (!file.isFile) throw FileNotFoundException("artwork not found: $name")
        return file
    }

    override fun openFile(
        uri: Uri,
        mode: String,
    ): ParcelFileDescriptor = ParcelFileDescriptor.open(fileFor(uri), ParcelFileDescriptor.MODE_READ_ONLY)

    override fun getType(uri: Uri): String =
        try {
            val name = fileFor(uri).name.lowercase()
            when {
                name.endsWith(".png") -> "image/png"
                name.endsWith(".webp") -> "image/webp"
                else -> "image/jpeg"
            }
        } catch (_: Exception) {
            "image/jpeg"
        }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? = null

    override fun insert(
        uri: Uri,
        values: ContentValues?,
    ): Uri? = null

    override fun delete(
        uri: Uri,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0
}
