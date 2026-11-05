package com.facet.sdk

import android.content.Context
import android.provider.Settings
import java.util.UUID

/**
 * 生成并持久化稳定的设备标识符。
 * 同一台物理设备在本地模式和远程模式下返回相同的 ID。
 */
object StableDeviceId {
    private const val PREFS_NAME = "facet_stable_device_id"
    private const val KEY_ID = "stable_device_id"

    @Volatile
    private var cached: String? = null

    fun get(context: Context): String {
        cached?.let { return it }

        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val existing = prefs.getString(KEY_ID, null)
        if (existing != null) {
            cached = existing
            return existing
        }

        val newId = generateStableId(context)
        prefs.edit().putString(KEY_ID, newId).apply()
        cached = newId
        return newId
    }

    private fun generateStableId(context: Context): String {
        val androidId = Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID)
        return if (!androidId.isNullOrBlank()) {
            "facet-$androidId"
        } else {
            "facet-${UUID.randomUUID()}"
        }
    }
}
