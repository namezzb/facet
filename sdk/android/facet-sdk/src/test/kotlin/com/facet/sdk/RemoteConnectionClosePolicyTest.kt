package com.facet.sdk

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RemoteConnectionClosePolicyTest {
    @Test
    fun authenticationRejectionStopsReconnectAndClearsCredentials() {
        val code = RemoteConnectionClosePolicy.CLOSE_AUTHENTICATION_REJECTED

        assertFalse(RemoteConnectionClosePolicy.shouldReconnect(code))
        assertTrue(RemoteConnectionClosePolicy.shouldClearCredentials(code))
    }

    @Test
    fun localPreferredStopsReconnectWithoutClearingCredentials() {
        val code = RemoteConnectionClosePolicy.CLOSE_LOCAL_PREFERRED

        assertFalse(RemoteConnectionClosePolicy.shouldReconnect(code))
        assertFalse(RemoteConnectionClosePolicy.shouldClearCredentials(code))
    }

    @Test
    fun userDisconnectStopsReconnectAndClearsCredentials() {
        val code = RemoteConnectionClosePolicy.CLOSE_USER_DISCONNECTED

        assertFalse(RemoteConnectionClosePolicy.shouldReconnect(code))
        assertTrue(RemoteConnectionClosePolicy.shouldClearCredentials(code))
    }

    @Test
    fun transientAndHandshakeTimeoutClosuresRemainRetryable() {
        assertTrue(RemoteConnectionClosePolicy.shouldReconnect(1006))
        assertTrue(RemoteConnectionClosePolicy.shouldReconnect(4004))
        assertFalse(RemoteConnectionClosePolicy.shouldClearCredentials(1006))
        assertFalse(RemoteConnectionClosePolicy.shouldClearCredentials(4004))
    }
}
