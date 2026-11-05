package com.facet.sdk

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri

class FacetInitProvider : ContentProvider() {
    override fun onCreate(): Boolean {
        android.util.Log.i("FacetSDK", "FacetInitProvider.onCreate() called")
        context?.let { ctx ->
            android.util.Log.i("FacetSDK", "Initializing Facet SDK...")
            // Always start local mode (SDK is usable immediately).
            // If a persisted remote config exists, also try remote in parallel.
            // If remote connects within the timeout, it stops local mode.
            // If remote fails (timeout/unreachable), local mode keeps running.
            Facet.init(ctx)
            android.util.Log.i("FacetSDK", "Facet.init() completed, checking for persisted remote config...")
            RemoteConnectionManager.getInstance(ctx).checkAndReconnect()
            android.util.Log.i("FacetSDK", "FacetInitProvider.onCreate() completed")
        }
        return true
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
    override fun getType(uri: Uri): String? = null
}
