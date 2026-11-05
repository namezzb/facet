package com.facet.sdk

data class FacetConfiguration(
    val portStart: Int = 47300,
    val portEnd: Int = 47309,
    val sdkVersion: Int = 1,
    /**
     * Business-side device identifier supplied by the integrating App, for example UTDID.
     * Facet never generates this value.
     */
    val applicationDeviceId: String? = null,
    val builtInPlugins: Set<FacetBuiltinPlugin> = FacetBuiltinPlugin.values().toSet(),
)
