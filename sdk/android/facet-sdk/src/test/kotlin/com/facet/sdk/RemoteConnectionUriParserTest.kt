package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertNotNull
import org.junit.Test

class RemoteConnectionUriParserTest {
    private val now = 1_000_000L

    @Test
    fun parsesCanonicalRemoteLaunchRoute() {
        val config = parseRemoteConnectionUri(values(scheme = "facet", routeHost = "connect"), now)

        assertNotNull(config)
        assertEquals("example.com", config?.host)
        assertEquals(443, config?.port)
        assertEquals("ABC234", config?.pairCode)
        assertEquals(now + 3_600_000, config?.expiresAt)
        assertEquals("wss", config?.wsScheme)
        assertEquals("/ws", config?.basePath)
    }

    @Test
    fun parsesIntegratingAppCustomSchemeRoute() {
        val config = parseRemoteConnectionUri(
            values(
                scheme = "youku",
                routeHost = "facet",
                host = "facet.example.test",
                pairCode = "DEF345",
            ),
            now,
        )

        assertNotNull(config)
        assertEquals("facet.example.test", config?.host)
        assertEquals("DEF345", config?.pairCode)
    }

    @Test
    fun rejectsMissingConnectionParametersAndInvalidRanges() {
        assertNull(parseRemoteConnectionUri(values(pairCode = null), now))
        assertNull(parseRemoteConnectionUri(values(port = "70000"), now))
        assertNull(parseRemoteConnectionUri(values(ttl = "0"), now))
        assertNull(parseRemoteConnectionUri(values(scheme = null), now))
    }

    private fun values(
        scheme: String? = "facet",
        routeHost: String? = "connect",
        host: String? = "example.com",
        port: String? = "443",
        pairCode: String? = "ABC234",
        ttl: String? = "3600",
    ) = RemoteConnectionUriValues(
        scheme = scheme,
        routeHost = routeHost,
        host = host,
        port = port,
        pairCode = pairCode,
        ttl = ttl,
        wsScheme = "wss",
        basePath = "/ws",
    )
}
