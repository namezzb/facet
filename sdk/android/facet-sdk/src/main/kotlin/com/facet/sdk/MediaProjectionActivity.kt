package com.facet.sdk

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Bundle
import android.util.Log

internal class MediaProjectionActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) {
            deliverResult(RESULT_CANCELED, null)
            finish()
            return
        }
        val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
        if (manager == null) {
            Log.w(TAG, "MediaProjectionManager not available")
            deliverResult(RESULT_CANCELED, null)
            finish()
            return
        }
        @Suppress("DEPRECATION")
        startActivityForResult(manager.createScreenCaptureIntent(), REQUEST_CODE)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_CODE) {
            deliverResult(resultCode, data)
        }
        finish()
    }

    private fun deliverResult(resultCode: Int, data: Intent?) {
        val callback = pendingCallback
        pendingCallback = null
        callback?.invoke(resultCode, data)
    }

    companion object {
        private const val TAG = "FacetSDK"
        private const val REQUEST_CODE = 9274

        @Volatile
        private var pendingCallback: ((resultCode: Int, data: Intent?) -> Unit)? = null

        fun requestProjection(context: Context, callback: (resultCode: Int, data: Intent?) -> Unit) {
            pendingCallback?.invoke(Activity.RESULT_CANCELED, null)
            pendingCallback = callback
            val intent = Intent(context, MediaProjectionActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
        }
    }
}
