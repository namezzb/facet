package com.facet.sdk

import android.app.Activity
import android.os.SystemClock
import android.view.GestureDetector
import android.view.View
import android.view.ViewGroup
import java.lang.reflect.Field
import java.lang.reflect.Modifier
import java.util.IdentityHashMap

/**
 * 一条「谁持有这个对象」的溯源：`hostClassName.ivarName` 指向被采集的 view。
 * 只进 `DisplayItem.ivarTraces` → Server `ViewNode.debug.ivarTraces`，不参与 identity / selector。
 */
data class IvarTrace(
    val hostClassName: String,
    val ivarName: String,
    /** "superview" | ""。空串表示只知道持有关系、不知道层级关系（与旧 harness SDK 同义）。 */
    val relation: String,
    /** 声明字段的类的原始 Class.name；不替换展示名，不参与节点 identity / selector。 */
    val qualifiedHostClassName: String? = null,
)

/**
 * 字段反射溯源的采集范围。**内部类型**：宿主只看得到 [Facet.ivarTraceEnabled] 这个布尔开关，
 * 产品路径永远只在 [OFF] 与 [APP_CLASSES] 之间取值（planning/65 §3.3）。
 */
internal enum class IvarTraceScope(val wire: String) {
    OFF("off"),
    /** 宿主对象的类链进入平台 / 支持库（android.* / androidx.* / java.* / kotlin.*）即截止，只扫 App 自己的类。 */
    APP_CLASSES("appClasses"),
    /**
     * 一路扫到 Object，只跳过 `android.view.View*`（旧 harness SDK 的口径）。输出全是框架内部持有，
     * 只用来量成本上界（65 §4.2），**不对宿主开放**；要再测就改这里的调用方并自己出一版包。
     */
    ALL_CLASSES("allClasses");

    companion object {
        fun parse(value: String?): IvarTraceScope? = values().firstOrNull { it.wire == value }
    }
}

/** 一次 hierarchy capture 内的溯源索引。按对象身份查，capture 结束即丢弃，不往被观察对象上挂东西。 */
internal class IvarTraceIndex internal constructor() {
    private val traces = IdentityHashMap<Any, MutableList<IvarTrace>>()
    /** 被枚举过字段的宿主对象数（view + activity + fragment）。 */
    var hostCount: Int = 0
        internal set
    /** `Field.get` 读取次数，衡量的是反射量而不是节点数。 */
    var fieldReads: Int = 0
        internal set
    var elapsedMs: Long = 0
        internal set

    fun tracesFor(target: Any): List<IvarTrace>? = traces[target]
    val tracedObjectCount: Int get() = traces.size

    internal fun append(trace: IvarTrace, target: Any) {
        traces.getOrPut(target) { ArrayList(2) }.add(trace)
    }
}

/**
 * Java 字段反射的持有者溯源。与旧 harness SDK（FacetViewTreeCapture.markIvarTraces）同源，两处刻意不同：
 * 1. 不用 WeakHashMap 全局表，改成 capture 内的身份字典；
 * 2. 每个类的候选字段（非 static、声明类型是 View / Activity / Fragment / GestureDetector）只枚举一次并缓存，
 *    `setAccessible(true)` 也只做一次 —— `getDeclaredFields` + 可见性检查是每个宿主都要付的固定成本。
 *
 * 只在主线程调用（与 hierarchy 遍历同一段主线程时间）。
 */
internal object IvarTracer {
    /** 一个宿主类在某个 scope 下要读的全部字段：只保留有候选字段的那几层，按类链自下而上。 */
    private class ChainPlan(val layers: List<Pair<Class<*>, List<Field>>>)

    private val fieldCache = HashMap<Class<*>, List<Field>>()
    /** 按 (宿主类, scope) 缓存整条类链的计划：每个宿主只剩一次 HashMap 查找，不再逐层做前缀判断。 */
    private val chainCache = HashMap<Pair<Class<*>, IvarTraceScope>, ChainPlan>()
    private val supportFragmentClass: Class<*>? = try {
        Class.forName("androidx.fragment.app.Fragment")
    } catch (_: Throwable) { null }
    private val fragmentActivityClass: Class<*>? = try {
        Class.forName("androidx.fragment.app.FragmentActivity")
    } catch (_: Throwable) { null }
    private val getSupportFragmentManager = try { fragmentActivityClass?.getMethod("getSupportFragmentManager") } catch (_: Throwable) { null }

    /** APP_CLASSES 模式下类链在这些包前缀处截止。 */
    private val platformPrefixes = listOf("android.", "androidx.", "java.", "javax.", "kotlin.", "kotlinx.", "dalvik.", "com.google.android.material.")
    /** ALL_CLASSES 模式（旧口径）只在这些前缀处截止。 */
    private val legacyStopPrefixes = listOf("java.lang.Object", "android.view.View")

    fun trace(roots: List<View>, activity: Activity?, scope: IvarTraceScope): IvarTraceIndex {
        val index = IvarTraceIndex()
        if (scope == IvarTraceScope.OFF) return index
        val startedAt = SystemClock.elapsedRealtime()
        val interesting: (Any) -> Boolean = { it is View || it is Activity || it is GestureDetector || (supportFragmentClass?.isInstance(it) == true) }
        activity?.let { markFields(it, scope, interesting, index) }
        for (fragment in fragmentsOf(activity)) markFields(fragment, scope, interesting, index)
        for (root in roots) markViewTree(root, scope, interesting, index)
        index.elapsedMs = SystemClock.elapsedRealtime() - startedAt
        return index
    }

    private fun markViewTree(view: View, scope: IvarTraceScope, interesting: (Any) -> Boolean, index: IvarTraceIndex) {
        markFields(view, scope, interesting, index)
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) markViewTree(view.getChildAt(i), scope, interesting, index)
        }
    }

    /** 反射拿 supportFragmentManager 的全部 fragment（含嵌套 childFragmentManager）；每个 fragment 只扫一次。 */
    private fun fragmentsOf(activity: Activity?): List<Any> {
        if (activity == null) return emptyList()
        val fragmentActivity = fragmentActivityClass ?: return emptyList()
        val getManager = getSupportFragmentManager ?: return emptyList()
        return try {
            if (!fragmentActivity.isInstance(activity)) return emptyList()
            val manager = getManager.invoke(activity) ?: return emptyList()
            val collected = ArrayList<Any>()
            collectFragments(manager, collected, depth = 0)
            collected
        } catch (_: Throwable) { emptyList() }
    }

    private fun collectFragments(manager: Any, into: MutableList<Any>, depth: Int) {
        if (depth > 8) return
        val fragments = manager.javaClass.getMethod("getFragments").invoke(manager) as? List<*> ?: return
        for (fragment in fragments) {
            if (fragment == null) continue
            into.add(fragment)
            try {
                val child = fragment.javaClass.getMethod("getChildFragmentManager").invoke(fragment) ?: continue
                collectFragments(child, into, depth + 1)
            } catch (_: Throwable) { }
        }
    }

    /** 声明类型是 View / Activity / Fragment / GestureDetector 的字段才读值（与旧 SDK 一致）。 */
    private val declaredTypeIsInteresting: (Class<*>) -> Boolean = { type ->
        View::class.java.isAssignableFrom(type)
            || Activity::class.java.isAssignableFrom(type)
            || GestureDetector::class.java.isAssignableFrom(type)
            || (supportFragmentClass?.isAssignableFrom(type) == true)
    }

    /**
     * 枚举 [host] 类链上的候选字段并把值登记到 [index]。[interesting] 决定哪些值算持有目标，
     * [declaredType] 决定哪些字段值得读；拆成参数是为了让 JVM 单测不必依赖 android.view.View 的运行时行为。
     */
    internal fun markFields(
        host: Any,
        scope: IvarTraceScope,
        interesting: (Any) -> Boolean,
        index: IvarTraceIndex,
        declaredType: (Class<*>) -> Boolean = declaredTypeIsInteresting,
    ) {
        index.hostCount += 1
        val plan = chainPlan(host.javaClass, scope, declaredType)
        for ((cls, fields) in plan.layers) {
            index.fieldReads += fields.size
            for (field in fields) {
                val value = try { field.get(host) } catch (_: Throwable) { null } ?: continue
                if (value === host || !interesting(value)) continue
                index.append(IvarTrace(
                    hostClassName = displayName(cls), ivarName = field.name, relation = relation(host, value),
                    qualifiedHostClassName = cls.name,
                ), value)
            }
        }
    }

    private fun chainPlan(hostClass: Class<*>, scope: IvarTraceScope, declaredType: (Class<*>) -> Boolean): ChainPlan {
        val cacheable = declaredType === declaredTypeIsInteresting
        val key = hostClass to scope
        if (cacheable) chainCache[key]?.let { return it }
        val layers = ArrayList<Pair<Class<*>, List<Field>>>()
        var cls: Class<*>? = hostClass
        while (cls != null && cls != Any::class.java) {
            if (stopsAt(cls, scope)) break
            val fields = candidateFields(cls, declaredType)
            if (fields.isNotEmpty()) layers.add(cls to fields)
            cls = cls.superclass
        }
        val plan = ChainPlan(layers)
        if (cacheable) chainCache[key] = plan
        return plan
    }

    internal fun stopsAt(cls: Class<*>, scope: IvarTraceScope): Boolean {
        val name = cls.name
        return when (scope) {
            IvarTraceScope.OFF -> true
            IvarTraceScope.APP_CLASSES -> platformPrefixes.any { name.startsWith(it) }
            IvarTraceScope.ALL_CLASSES -> legacyStopPrefixes.any { name.startsWith(it) }
        }
    }

    private fun candidateFields(cls: Class<*>, declaredType: (Class<*>) -> Boolean): List<Field> {
        // 缓存只服务默认过滤器；单测注入的过滤器不落缓存，免得污染真实采集。
        val cacheable = declaredType === declaredTypeIsInteresting
        if (cacheable) fieldCache[cls]?.let { return it }
        val candidates = ArrayList<Field>()
        try {
            for (field in cls.declaredFields) {
                // 跳过 static：反射读静态字段会触发所在类的延迟初始化（含 native static initializer），
                // 旧 SDK 在这里踩过 SIGSEGV。
                if (Modifier.isStatic(field.modifiers)) continue
                if (!declaredType(field.type)) continue
                try { field.isAccessible = true } catch (_: Throwable) { continue }
                candidates.add(field)
            }
        } catch (_: Throwable) { /* 整类枚举失败（hidden API / 类加载）就当没有字段 */ }
        if (cacheable) fieldCache[cls] = candidates
        return candidates
    }

    private fun relation(host: Any, value: Any): String =
        if (host is View && value is View && value.parent === host) "superview" else ""

    private fun displayName(cls: Class<*>): String {
        val simple = cls.simpleName
        if (simple.isNotEmpty()) return simple
        return cls.name.substringAfterLast('.')
    }
}
