package com.facet.sdk

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.IBinder
import android.util.Log
import android.view.Surface

internal class LiveViewForegroundService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, 0)
                val resultData = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(EXTRA_RESULT_DATA)
                }
                if (resultData == null) {
                    Log.w(TAG, "Missing projection result data")
                    stopSelf()
                    return START_NOT_STICKY
                }
                startForegroundWithNotification()
                startProjection(resultCode, resultData)
            }
            ACTION_STOP -> {
                stopProjection()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                } else {
                    @Suppress("DEPRECATION")
                    stopForeground(true)
                }
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        super.onDestroy()
        stopProjection()
        onProjectionReady = null
        onProjectionStopped = null
    }

    private fun startForegroundWithNotification() {
        val channelId = "facet_liveview"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId, "LiveView Screen Capture", NotificationManager.IMPORTANCE_LOW,
            )
            channel.setShowBadge(false)
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .createNotificationChannel(channel)
        }
        val notification = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
            .setSmallIcon(android.R.drawable.ic_menu_camera)
            .setContentTitle("Facet LiveView")
            .setContentText("Screen capture active")
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun startProjection(resultCode: Int, resultData: Intent) {
        val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
        if (manager == null) {
            Log.w(TAG, "MediaProjectionManager not available")
            return
        }
        val projection = manager.getMediaProjection(resultCode, resultData)
        if (projection == null) {
            Log.w(TAG, "Failed to get MediaProjection")
            return
        }
        activeProjection = projection
        projection.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                Log.i(TAG, "MediaProjection stopped by system")
                synchronized(projectionLock) {
                    activeProjection = null
                }
                onProjectionStopped?.invoke()
            }
        }, null)
        onProjectionReady?.invoke(projection)
    }

    private fun stopProjection() {
        synchronized(projectionLock) {
            activeProjection?.stop()
            activeProjection = null
        }
    }

    companion object {
        private const val TAG = "FacetSDK"
        private val projectionLock = Any()
        private const val NOTIFICATION_ID = 9275
        private const val ACTION_START = "com.facet.sdk.LIVEVIEW_START"
        private const val ACTION_STOP = "com.facet.sdk.LIVEVIEW_STOP"
        private const val EXTRA_RESULT_CODE = "resultCode"
        private const val EXTRA_RESULT_DATA = "resultData"

        @Volatile var activeProjection: MediaProjection? = null
            private set
        @Volatile var onProjectionReady: ((MediaProjection) -> Unit)? = null
        @Volatile var onProjectionStopped: (() -> Unit)? = null

        fun start(context: Context, resultCode: Int, resultData: Intent) {
            val intent = Intent(context, LiveViewForegroundService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_RESULT_CODE, resultCode)
                putExtra(EXTRA_RESULT_DATA, resultData)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            val intent = Intent(context, LiveViewForegroundService::class.java).apply {
                action = ACTION_STOP
            }
            context.startService(intent)
        }

        fun createVirtualDisplay(
            projection: MediaProjection,
            name: String,
            width: Int,
            height: Int,
            dpi: Int,
            surface: Surface,
        ): VirtualDisplay {
            return projection.createVirtualDisplay(
                name, width, height, dpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                surface, null, null,
            )
        }
    }
}
