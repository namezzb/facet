package com.facet.sdk

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class DevicePluginInvokeResultTest {
    @Test
    fun sharedDevicePluginInvokeResultUnwrappingFixture() {
        val fixtures = JSONArray(loadFixtureFile().readText())
        for (index in 0 until fixtures.length()) {
            val row = fixtures.getJSONObject(index)
            val name = row.getString("name")
            val payload = row.getJSONObject("payload")
            val expected = row.getJSONObject("expected")

            val value = devicePluginInvokeResultValue(payload)
            assertTrue(name, (value as JSONObject).similar(expected))
        }
    }

    private fun loadFixtureFile(): File {
        val cwd = File(System.getProperty("user.dir") ?: ".")
        val candidates = listOf(
            File(cwd, "sdk/fixtures/device-plugin-invoke-result-unwrapping.json"),
            File(cwd, "../fixtures/device-plugin-invoke-result-unwrapping.json"),
            File(cwd, "../../fixtures/device-plugin-invoke-result-unwrapping.json"),
        )
        return candidates.firstOrNull { it.exists() }
            ?: error("fixture not found from cwd ${cwd.absolutePath}")
    }
}
