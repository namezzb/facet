package com.facet.sdk

/**
 * Keeps a resumed target observed while [enabled], clearing its secure flag immediately and
 * before every draw. The Android adapter lives in [ActivityTracker]; this state machine stays
 * platform-independent so lifecycle and re-attachment behavior can be unit tested.
 *
 * **停止时必须把 flag 还回去。** 清除是 `clearFlags` 这种一次性动作，停止观察只是不再清，
 * 已经被抹掉的 `FLAG_SECURE` 不会自己回来——而业务方通常只在进入页面时置位一次。所以早期
 * 版本关掉开关后 API 报「未在绕过」，画面却仍然对所有截屏/录屏敞开（2026-08-04 端到端实测）。
 * 只还**自己清掉过**的那一个 target：宿主本来没置位的窗口不能凭空被加上 secure。
 */
internal class WindowSecureFlagGuard<T : Any, L : Any>(
    private val clearSecureFlag: (T) -> Boolean,
    private val restoreSecureFlag: (T) -> Unit,
    private val addBeforeDrawListener: (T, () -> Unit) -> L,
    private val removeBeforeDrawListener: (T, L) -> Unit,
) {
    private var enabled = false
    private var resumedTarget: T? = null
    private var observedTarget: T? = null
    private var beforeDrawListener: L? = null
    /** 是否曾为 [observedTarget] 真的清掉过 flag——决定 detach 时要不要还。 */
    private var clearedObservedTarget = false

    fun setEnabled(value: Boolean) {
        enabled = value
        if (!value) {
            detach()
            return
        }
        resumedTarget?.let(::attach)
    }

    fun onResumed(target: T) {
        resumedTarget = target
        if (enabled) attach(target)
    }

    fun onPaused(target: T) {
        if (resumedTarget === target) resumedTarget = null
        if (observedTarget === target) detach()
    }

    fun onDestroyed(target: T) {
        onPaused(target)
    }

    private fun attach(target: T) {
        if (observedTarget === target && beforeDrawListener != null) {
            if (clearSecureFlag(target)) clearedObservedTarget = true
            return
        }
        detach()
        observedTarget = target
        clearedObservedTarget = clearSecureFlag(target)
        beforeDrawListener = addBeforeDrawListener(target) {
            if (enabled && resumedTarget === target) {
                if (clearSecureFlag(target)) clearedObservedTarget = true
            }
        }
    }

    private fun detach() {
        val target = observedTarget
        val listener = beforeDrawListener
        val shouldRestore = clearedObservedTarget
        observedTarget = null
        beforeDrawListener = null
        clearedObservedTarget = false
        if (target != null && listener != null) removeBeforeDrawListener(target, listener)
        // 先摘监听再还 flag：反过来会被这一帧的 preDraw 立刻清掉。
        if (target != null && shouldRestore) restoreSecureFlag(target)
    }
}
