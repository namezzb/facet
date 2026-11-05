package com.facet.sdk.draw

import android.view.View
import java.util.concurrent.CopyOnWriteArraySet

/**
 * 录制 Canvas 采集清单。
 *
 * 只有注册在此清单内的 View 类，才会在 ViewTree 采集时走 [CustomDrawExtractor] 的
 * 录制 Canvas 路径（每个命中节点都要 view.draw 一次，有开销，故按类白名单控制）。
 *
 * 匹配规则：沿 View 类继承链按 simpleName 匹配，子类也会命中。
 *
 * 默认清单为空（零开销短路）。通用 SDK 不内置任何业务类；业务 App / plugin 在 onDraw
 * 里自定义绘制的 View，通过 `Facet.registerCustomDrawView(simpleName)` 增补。
 */
object CustomDrawRegistry {

    private val classNames = CopyOnWriteArraySet<String>()

    fun register(simpleClassName: String) {
        classNames.add(simpleClassName)
    }

    fun unregister(simpleClassName: String) {
        classNames.remove(simpleClassName)
    }

    fun matches(view: View): Boolean = matchesClass(view.javaClass)

    /** 沿类继承链按 simpleName 匹配（至 `android.*` 基类为止）。空清单直接短路。 */
    internal fun matchesClass(startClass: Class<*>?): Boolean {
        if (classNames.isEmpty()) return false
        var clazz: Class<*>? = startClass
        while (clazz != null) {
            if (classNames.contains(clazz.simpleName)) return true
            if (clazz.name.startsWith("android.")) break
            clazz = clazz.superclass
        }
        return false
    }
}
