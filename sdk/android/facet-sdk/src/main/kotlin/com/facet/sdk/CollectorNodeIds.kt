package com.facet.sdk

import java.util.concurrent.atomic.AtomicInteger

/** Process-unique virtual IDs; an engine restart never rebinds an old snapshot ID. */
class CollectorNodeIds {
    companion object { private val nextId = AtomicInteger(0) }
    private var epoch: String? = null
    private val forward = mutableMapOf<Int, Int>()
    private val reverse = mutableMapOf<Int, Int>()

    @Synchronized fun beginEpoch(value: String) {
        if (epoch == value) return
        forward.clear(); reverse.clear(); epoch = value
    }
    @Synchronized fun global(local: Int, expectedEpoch: String? = null): Int? {
        if (epoch == null || (expectedEpoch != null && epoch != expectedEpoch)) return null
        return forward.getOrPut(local) {
            val id = nextId.incrementAndGet()
            check(id > 0) { "collector identity space exhausted" }
            reverse[id] = local
            id
        }
    }
    @Synchronized fun local(global: Int): Int? = reverse[global]
    @Synchronized fun resolve(global: Int): Pair<Int, String>? {
        val local = reverse[global] ?: return null
        return local to (epoch ?: return null)
    }
    @Synchronized fun retain(localIds: Set<Int>) {
        val removed = forward.keys.filter { it !in localIds }
        removed.forEach { local -> forward.remove(local)?.let(reverse::remove) }
    }
    @Synchronized fun clear() { forward.clear(); reverse.clear(); epoch = null }
}
