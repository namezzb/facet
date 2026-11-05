package com.facet.sdk

internal object AndroidDeviceIdentity {
    fun displayModel(model: String?): String =
        clean(model) ?: "Android"

    fun modelIdentifier(
        manufacturer: String?,
        product: String?,
        device: String?,
    ): String? =
        listOfNotNull(
            clean(manufacturer),
            clean(product),
            clean(device),
        ).joinToString("/").takeIf { it.isNotBlank() }

    private fun clean(value: String?): String? =
        value?.trim()?.takeIf { it.isNotEmpty() }
}
