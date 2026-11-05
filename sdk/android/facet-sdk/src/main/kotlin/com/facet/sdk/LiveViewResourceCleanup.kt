package com.facet.sdk

/**
 * Releases a LiveView encoder generation in producer-to-consumer order.
 *
 * The Surface must be released before MediaCodec so HWUI can drain/destroy its
 * rendering context while the codec-owned BufferQueue is still alive.
 */
internal fun releaseLiveViewResources(
    releaseVirtualDisplay: (() -> Unit)?,
    releaseSurface: (() -> Unit)?,
    stopCodec: (() -> Unit)?,
    releaseCodec: (() -> Unit)?,
    onError: (step: String, error: Exception) -> Unit = { _, _ -> },
) {
    releaseStep("virtualDisplay", releaseVirtualDisplay, onError)
    releaseStep("surface", releaseSurface, onError)
    releaseStep("codec.stop", stopCodec, onError)
    releaseStep("codec.release", releaseCodec, onError)
}

private fun releaseStep(
    name: String,
    action: (() -> Unit)?,
    onError: (step: String, error: Exception) -> Unit,
) {
    if (action == null) return
    try {
        action()
    } catch (error: Exception) {
        onError(name, error)
    }
}
