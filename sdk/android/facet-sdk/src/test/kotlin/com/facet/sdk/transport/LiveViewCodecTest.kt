package com.facet.sdk.transport

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveViewCodecTest {

    @Test
    fun startLiveViewResult_serializesCodecAndCapabilities() {
        val result = StartLiveViewResult(
            ok = true,
            sessionId = "test-session-1",
            streamBackend = "android-view-draw",
            codec = "jpeg",
            capabilities = listOf("hotMaxSize"),
        )
        val json = MessageCodec.startLiveViewResultJson(result)

        assertTrue(json.getBoolean("ok"))
        assertEquals("test-session-1", json.getString("sessionId"))
        assertEquals("android-view-draw", json.getString("streamBackend"))
        assertEquals("jpeg", json.getString("codec"))
        val caps = json.getJSONArray("capabilities")
        assertEquals(1, caps.length())
        assertEquals("hotMaxSize", caps.getString(0))
    }

    @Test
    fun startLiveViewResult_omitsNullCodecAndCapabilities() {
        val result = StartLiveViewResult(
            ok = true,
            sessionId = "test-session-2",
            streamBackend = "scrcpy",
        )
        val json = MessageCodec.startLiveViewResultJson(result)

        assertTrue(json.getBoolean("ok"))
        assertEquals("scrcpy", json.getString("streamBackend"))
        assertTrue(!json.has("codec"))
        assertTrue(!json.has("capabilities"))
    }

    @Test
    fun startLiveViewResult_multipleCapabilities() {
        val result = StartLiveViewResult(
            ok = true,
            sessionId = "test-session-3",
            streamBackend = "android-view-draw",
            codec = "h264",
            capabilities = listOf("hotMaxSize", "hotBitrate"),
        )
        val json = MessageCodec.startLiveViewResultJson(result)

        assertEquals("h264", json.getString("codec"))
        val caps = json.getJSONArray("capabilities")
        assertEquals(2, caps.length())
        assertEquals("hotMaxSize", caps.getString(0))
        assertEquals("hotBitrate", caps.getString(1))
    }

    @Test
    fun stopLiveViewResult_serializesFramesSent() {
        val result = StopLiveViewResult(ok = true, framesSent = 42)
        val json = MessageCodec.stopLiveViewResultJson(result)

        assertTrue(json.getBoolean("ok"))
        assertEquals(42, json.getInt("framesSent"))
    }

    @Test
    fun startLiveViewResult_fullResponse_wireFormat() {
        val result = StartLiveViewResult(
            ok = true,
            sessionId = "abc-123",
            streamBackend = "android-view-draw",
            codec = "jpeg",
            capabilities = listOf("hotMaxSize"),
        )
        val response = JSONObject(
            MessageCodec.encodeResponse(1, MessageCodec.startLiveViewResultJson(result))
        )

        assertEquals("response", response.getString("type"))
        assertEquals(1, response.getInt("tag"))
        val r = response.getJSONObject("result")
        assertEquals("abc-123", r.getString("sessionId"))
        assertEquals("jpeg", r.getString("codec"))
    }

    @Test
    fun requestKeyframe_encodesAsResponse() {
        val response = JSONObject(
            MessageCodec.encodeResponse(7, JSONObject().put("ok", true))
        )

        assertEquals("response", response.getString("type"))
        assertEquals(7, response.getInt("tag"))
        assertTrue(response.getJSONObject("result").getBoolean("ok"))
    }

    @Test
    fun updateLiveView_encodesAsResponse() {
        val response = JSONObject(
            MessageCodec.encodeResponse(8, JSONObject().put("ok", true))
        )

        assertEquals("response", response.getString("type"))
        assertEquals(8, response.getInt("tag"))
        assertTrue(response.getJSONObject("result").getBoolean("ok"))
    }
}
