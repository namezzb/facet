package com.facet.sdk

/**
 * 本地 WebSocket 服务的起停记进 [EventStore]（`getEvents` 取得到）。
 *
 * logcat 不可靠：优酷这类日志量大的宿主，2MB 的环形缓冲几分钟就冲掉了。服务回前台没起来时，
 * 事后只能靠 SDK 自己记的这几条判断卡在哪一步 —— 恢复被跳过（以及当时那个 socket 关没关）、
 * 绑端口失败、还是 accept 循环提前退出。
 */
internal object ServerLifecycleEvents {
    const val LISTENING = "facet.server.listening"
    const val BIND_FAILED = "facet.server.bindFailed"
    const val ACCEPT_LOOP_EXITED = "facet.server.acceptLoopExited"
    const val SUSPENDED = "facet.server.suspended"
    const val RESUME = "facet.server.resume"
    const val START_SKIPPED = "facet.server.startSkipped"

    fun listening(port: Int) = EventStore.record(LISTENING, mapOf("port" to port))

    fun bindFailed(portStart: Int, portEnd: Int, error: Throwable) = EventStore.record(
        BIND_FAILED,
        mapOf("portStart" to portStart, "portEnd" to portEnd, "error" to describe(error)),
    )

    /** accept 循环退出。回后台关 socket 也会走到这里（`socketClosed` 为 true），不一定是故障。 */
    fun acceptLoopExited(port: Int?, stopped: Boolean, socketClosed: Boolean?, error: Throwable?) = EventStore.record(
        ACCEPT_LOOP_EXITED,
        mapOf("port" to port, "stopped" to stopped, "socketClosed" to socketClosed, "error" to error?.let(::describe)),
    )

    fun suspended(port: Int?) = EventStore.record(SUSPENDED, mapOf("port" to port, "hadSocket" to (port != null)))

    /**
     * 回前台的恢复：`starting` 是真去重起；`skipped` 是认为服务还在而没动，同时记下那个 socket 的端口与关没关 ——
     * 关了还被当成在，就是恢复不起来的原因。
     */
    fun resume(starting: Boolean, port: Int?, socketClosed: Boolean?) = EventStore.record(
        RESUME,
        mapOf("action" to if (starting) "starting" else "skipped", "port" to port, "socketClosed" to socketClosed),
    )

    fun startSkipped(reason: String) = EventStore.record(START_SKIPPED, mapOf("reason" to reason))

    private fun describe(error: Throwable): String = "${error.javaClass.simpleName}: ${error.message}"
}
