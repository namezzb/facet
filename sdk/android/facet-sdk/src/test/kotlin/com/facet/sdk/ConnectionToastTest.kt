package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ConnectionToastTest {
    @Test
    fun remoteFailureMessageIncludesEndpointAndRecoveryHint() {
        assertEquals(
            """Facet 远程连接失败
设备: Mi 9 Pro 5G
ID: device-123
Server: relay.example.test
请检查网络、企业 VPN 或二维码后重试""",
            ConnectionToast.remoteFailureMessage(
                deviceModel = "Mi 9 Pro 5G",
                stableDeviceId = "device-123",
                remoteHost = "relay.example.test",
            ),
        )
    }

    @Test
    fun remoteFailureMessageOmitsBlankEndpoint() {
        assertEquals(
            """Facet 远程连接失败
设备: Android
ID: device-123
请检查网络、企业 VPN 或二维码后重试""",
            ConnectionToast.remoteFailureMessage(
                deviceModel = "Android",
                stableDeviceId = "device-123",
                remoteHost = " ",
            ),
        )
    }

    // 断开按钮出现的条件（与 iOS 侧 connectionToastAction 同一套判定）

    @Test
    fun remoteConnectedOffersDisconnect() {
        assertTrue(ConnectionToast.shouldOfferDisconnect(connected = true, mode = ConnectionToast.Mode.REMOTE))
    }

    @Test
    fun localConnectionHasNoDisconnect() {
        // 本地连接（USB / 局域网直连）不经 relay，给了是死键。
        assertFalse(ConnectionToast.shouldOfferDisconnect(connected = true, mode = ConnectionToast.Mode.LOCAL))
    }

    @Test
    fun disconnectedRemoteHasNoDisconnect() {
        // 已经断开了，再给「断开」没有意义。
        assertFalse(ConnectionToast.shouldOfferDisconnect(connected = false, mode = ConnectionToast.Mode.REMOTE))
    }

    @Test
    fun actionableOverlayStaysLongerThanSystemToast() {
        // 系统 Toast 的 LENGTH_LONG 约 3.5s，不够「看到按钮 → 决定 → 抬手点下去」。
        assertTrue(ConnectionToast.ACTIONABLE_DURATION_MS > 3_500L)
    }
}
