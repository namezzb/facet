package com.facet.sdk

import org.junit.Assert.assertEquals
import org.junit.Test

class LocalConfigurationStateTest {
    @Test
    fun defaultsToStandardLocalConfiguration() {
        assertEquals(FacetConfiguration(), LocalConfigurationState().current())
    }

    @Test
    fun keepsMostRecentlyRequestedLocalConfiguration() {
        val state = LocalConfigurationState()
        val custom = FacetConfiguration(
            portStart = 48_000,
            portEnd = 48_009,
            sdkVersion = 7,
            applicationDeviceId = "UTDID-ANDROID-1",
        )

        state.record(custom)

        assertEquals(custom, state.current())
    }

    /**
     * `Facet.init` 的 configuration 默认值取的就是 [LocalConfigurationState.current]，
     * 所以「无参 init」必须沿用宿主上一次的声明。宿主在 `attachBaseContext` 里先传配置、随后
     * `FacetInitProvider.onCreate()` 无参 init 一次，是真机上最常见的时序——取全新默认会把
     * `applicationDeviceId` 清成 null。
     */
    @Test
    fun aParameterlessReinitReusesTheHostConfigInsteadOfResettingIt() {
        val state = LocalConfigurationState()
        state.record(FacetConfiguration(applicationDeviceId = "UTDID-ANDROID-1"))

        // 模拟 FacetInitProvider 的无参 init：init(ctx) → configuration = current()
        state.record(state.current())

        assertEquals("UTDID-ANDROID-1", state.current().applicationDeviceId)
    }
}
