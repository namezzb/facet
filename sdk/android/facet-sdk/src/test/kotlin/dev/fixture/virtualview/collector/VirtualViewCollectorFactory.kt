package dev.fixture.virtualview.collector

import com.facet.sdk.virtualview.VirtualViewCollector

object VirtualViewCollectorFactory {
    @JvmStatic
    var collectors: List<VirtualViewCollector> = emptyList()

    @JvmStatic
    fun createAll(): List<VirtualViewCollector> = collectors
}
