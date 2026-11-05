package com.facet.sdk

internal object BinaryFrameCodec {
    const val HEADER_SIZE = 21

    fun writeUInt64BE(value: Long, buf: ByteArray, offset: Int) {
        buf[offset + 0] = (value ushr 56).toByte()
        buf[offset + 1] = (value ushr 48).toByte()
        buf[offset + 2] = (value ushr 40).toByte()
        buf[offset + 3] = (value ushr 32).toByte()
        buf[offset + 4] = (value ushr 24).toByte()
        buf[offset + 5] = (value ushr 16).toByte()
        buf[offset + 6] = (value ushr 8).toByte()
        buf[offset + 7] = value.toByte()
    }

    fun writeUInt32BE(value: Int, buf: ByteArray, offset: Int) {
        buf[offset + 0] = (value ushr 24).toByte()
        buf[offset + 1] = (value ushr 16).toByte()
        buf[offset + 2] = (value ushr 8).toByte()
        buf[offset + 3] = value.toByte()
    }

    fun buildBinaryFrame(
        keyframe: Boolean,
        ptsUs: Long,
        seq: Int,
        captureWallTsUs: Long,
        nalData: ByteArray,
        sps: ByteArray?,
        pps: ByteArray?,
    ): ByteArray {
        val spsData = if (keyframe) sps else null
        val ppsData = if (keyframe) pps else null
        val spsLen = spsData?.size ?: 0
        val ppsLen = ppsData?.size ?: 0
        val payload = ByteArray(HEADER_SIZE + spsLen + ppsLen + nalData.size)

        payload[0] = if (keyframe) 0x01 else 0x00
        writeUInt64BE(ptsUs, payload, 1)
        writeUInt32BE(seq, payload, 9)
        writeUInt64BE(captureWallTsUs, payload, 13)

        var offset = HEADER_SIZE
        if (spsData != null) {
            System.arraycopy(spsData, 0, payload, offset, spsData.size)
            offset += spsData.size
        }
        if (ppsData != null) {
            System.arraycopy(ppsData, 0, payload, offset, ppsData.size)
            offset += ppsData.size
        }
        System.arraycopy(nalData, 0, payload, offset, nalData.size)
        return payload
    }
}
