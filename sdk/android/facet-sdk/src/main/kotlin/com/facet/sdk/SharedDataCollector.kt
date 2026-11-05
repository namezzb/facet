package com.facet.sdk

/** Capture-local shared associatedData. The producer is evaluated only for a new key. */
class CaptureSharedDataStore {
    private val store = LinkedHashMap<String, Map<String, Any?>>()

    @Synchronized
    fun getOrPut(key: String, producer: () -> Map<String, Any?>): Map<String, Any?> {
        store[key]?.let { return it }
        return producer().also { store[key] = it }
    }

    @Synchronized
    fun snapshot(): Map<String, Map<String, Any?>>? =
        if (store.isEmpty()) null else LinkedHashMap(store)
}
