package com.facet.sdk

/**
 * 让防录屏绕过只在 Facet 控制通道存活时生效。
 *
 * [requested] 的进程内初值是 `true`：首次连上 Facet 即默认开启。显式 RPC 可以把它改成
 * `false`，且网络抖动/重连不会把这个人工选择静默覆盖。真正作用到平台的 [effective] 还要
 * 求交「至少一条连接存活」；最后一条连接断开时恒为 `false`，由平台 guard 负责恢复保护。
 *
 * 连接按 source 去重，而不是用一颗布尔值：本地 adb-forward 与 remote relay 可以短暂并存，
 * 任意一条先断都不能误关仍被另一条使用的调试会话。
 */
internal class ConnectionBoundScreenCaptureBypassState(
    initialRequested: Boolean = true,
    private val onEffectiveChange: (Boolean) -> Unit,
) {
    data class Snapshot(
        val requested: Boolean,
        val effective: Boolean,
        val connectionCount: Int,
    )

    private val connectedSources = linkedSetOf<String>()
    private var requested = initialRequested
    private var effective = false

    @Synchronized
    fun setConnection(source: String, connected: Boolean): Snapshot {
        require(source.isNotBlank()) { "connection source must not be blank" }
        if (connected) connectedSources.add(source) else connectedSources.remove(source)
        reconcile()
        return snapshotLocked()
    }

    @Synchronized
    fun setRequested(enabled: Boolean): Snapshot {
        requested = enabled
        reconcile()
        return snapshotLocked()
    }

    @Synchronized
    fun snapshot(): Snapshot = snapshotLocked()

    private fun reconcile() {
        val next = requested && connectedSources.isNotEmpty()
        if (next == effective) return
        effective = next
        onEffectiveChange(next)
    }

    private fun snapshotLocked(): Snapshot = Snapshot(
        requested = requested,
        effective = effective,
        connectionCount = connectedSources.size,
    )
}
