package dev.blasto.vibe_app

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri

class BlastoAccountsProvider : ContentProvider() {
    override fun onCreate(): Boolean = true

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor {
        val json = BlastoAccountsStore.read(context!!)
        return MatrixCursor(arrayOf("json")).apply { addRow(arrayOf(json)) }
    }

    override fun getType(uri: Uri): String = "vnd.android.cursor.item/vnd.dev.blasto.accounts"

    override fun insert(uri: Uri, values: ContentValues?): Uri? {
        write(values)
        return uri
    }

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int {
        write(values)
        return 1
    }

    override fun delete(
        uri: Uri,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int {
        BlastoAccountsStore.write(context!!, "")
        return 1
    }

    private fun write(values: ContentValues?) {
        val json = values?.getAsString("json") ?: values?.getAsString(BlastoAccountsStore.KEY) ?: return
        BlastoAccountsStore.write(context!!, json)
    }
}
