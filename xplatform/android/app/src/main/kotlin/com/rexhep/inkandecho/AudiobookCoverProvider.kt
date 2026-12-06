package com.rexhep.inkandecho

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.MatrixCursor
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

/** Provides the local artwork referenced by Android Auto's media descriptions. */
class AudiobookCoverProvider : ContentProvider() {
    override fun onCreate() = true

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw FileNotFoundException("Covers are read-only")
        val file = coverFile(uri) ?: throw FileNotFoundException("Cover not found")
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun getType(uri: Uri): String? {
        val file = coverFile(uri) ?: return null
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, options)
        return options.outMimeType
    }

    private fun coverFile(uri: Uri): File? {
        val app = context ?: return null
        // LibraryStorage writes imported covers at files/Books/<bookId>/cover.
        // Resolve the private root first: Android may expose it through /data/user/0.
        val id = uri.pathSegments.singleOrNull() ?: return null
        if (!bookIdPattern.matches(id)) return null
        return try {
            val file = File(app.filesDir.canonicalFile, "Books/$id/cover")
            file.takeIf { it.canonicalFile == it && it.isFile }
        } catch (_: IOException) {
            null
        }
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor {
        val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        val cursor = MatrixCursor(columns)
        val file = coverFile(uri) ?: return cursor
        cursor.addRow(columns.map { column ->
            when (column) {
                OpenableColumns.DISPLAY_NAME -> file.name
                OpenableColumns.SIZE -> file.length()
                else -> null
            }
        })
        return cursor
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? =
        throw UnsupportedOperationException()

    override fun update(
        uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException()

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException()

    private companion object {
        val bookIdPattern = Regex("[A-Za-z0-9_-]+")
    }
}
