package com.rexhep.inkandecho

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Binder
import android.os.ParcelFileDescriptor
import android.os.Process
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
        val uid = Binder.getCallingUid()
        if (uid != Process.myUid() && uid != Process.SYSTEM_UID &&
            callingPackage != "com.google.android.projection.gearhead"
        ) {
            throw SecurityException("Audiobook covers are available to Android Auto")
        }

        // LibraryStorage writes imported covers at files/Books/<bookId>/cover.
        val id = uri.pathSegments.singleOrNull() ?: return null
        if (!bookIdPattern.matches(id)) return null
        val file = File(app.filesDir, "Books/$id/cover")
        return try {
            file.takeIf { it.canonicalFile == it.absoluteFile && it.isFile }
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
    ): Cursor? = null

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
