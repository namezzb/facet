package com.facet.sdk

import org.junit.Assert.*
import org.junit.Test

class CollectorNodeIdsTest {
    @Test fun enginesWithTheSameLocalIdsCannotCollide() {
        val first = CollectorNodeIds(); val second = CollectorNodeIds()
        first.beginEpoch("a"); second.beginEpoch("a")
        val id = first.global(17)!!
        assertNotEquals(id, second.global(17))
        assertEquals(id, first.global(17))
        assertEquals(17, first.local(id))
        assertNull(second.local(id))
    }
    @Test fun restartAndPruningRejectOldIdsRatherThanRebindingThem() {
        val ids = CollectorNodeIds()
        assertNull(ids.global(17))
        ids.beginEpoch("one"); val old = ids.global(17)!!
        ids.beginEpoch("two"); assertNull(ids.local(old))
        val current = ids.global(17)!!; assertNotEquals(old, current)
        ids.retain(emptySet()); assertNull(ids.local(current))
        assertNotEquals(current, ids.global(17))
        ids.clear(); assertNull(ids.global(17))
    }
    @Test fun delayedReplyCannotAllocateIdsInANewEngineEpoch() {
        val ids = CollectorNodeIds()
        ids.beginEpoch("before")
        val old = ids.global(7, "before")!!
        val request = ids.resolve(old)!!
        assertEquals(7 to "before", request)
        ids.beginEpoch("after")
        assertNull(ids.resolve(old))
        assertNull(ids.global(request.first, request.second))
        val current = ids.global(7, "after")!!
        assertEquals(7 to "after", ids.resolve(current))
        assertNotEquals(old, current)
    }
}
