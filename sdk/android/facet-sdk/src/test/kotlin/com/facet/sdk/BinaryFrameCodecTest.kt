package com.facet.sdk

import com.facet.sdk.BinaryFrameCodec.HEADER_SIZE
import com.facet.sdk.BinaryFrameCodec.buildBinaryFrame
import com.facet.sdk.BinaryFrameCodec.writeUInt32BE
import com.facet.sdk.BinaryFrameCodec.writeUInt64BE
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test
import java.nio.ByteBuffer

class BinaryFrameCodecTest {

    @Test
    fun writeUInt64BE_encodesCorrectly() {
        val buf = ByteArray(8)
        writeUInt64BE(0x0102030405060708L, buf, 0)
        assertArrayEquals(byteArrayOf(0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08), buf)
    }

    @Test
    fun writeUInt64BE_zero() {
        val buf = ByteArray(8)
        writeUInt64BE(0L, buf, 0)
        assertArrayEquals(ByteArray(8), buf)
    }

    @Test
    fun writeUInt64BE_maxValue() {
        val buf = ByteArray(8)
        writeUInt64BE(-1L, buf, 0) // 0xFFFFFFFFFFFFFFFF as unsigned
        assertArrayEquals(byteArrayOf(-1, -1, -1, -1, -1, -1, -1, -1), buf)
    }

    @Test
    fun writeUInt64BE_withOffset() {
        val buf = ByteArray(10)
        writeUInt64BE(0x00000000000003E8L, buf, 2) // 1000
        assertEquals(0.toByte(), buf[0])
        assertEquals(0.toByte(), buf[1])
        assertEquals(0x03.toByte(), buf[8])
        assertEquals(0xE8.toByte(), buf[9])
    }

    @Test
    fun writeUInt32BE_encodesCorrectly() {
        val buf = ByteArray(4)
        writeUInt32BE(0x01020304, buf, 0)
        assertArrayEquals(byteArrayOf(0x01, 0x02, 0x03, 0x04), buf)
    }

    @Test
    fun writeUInt32BE_zero() {
        val buf = ByteArray(4)
        writeUInt32BE(0, buf, 0)
        assertArrayEquals(ByteArray(4), buf)
    }

    @Test
    fun writeUInt32BE_withOffset() {
        val buf = ByteArray(6)
        writeUInt32BE(7, buf, 2)
        assertEquals(0.toByte(), buf[0])
        assertEquals(0.toByte(), buf[1])
        assertEquals(0.toByte(), buf[2])
        assertEquals(0.toByte(), buf[3])
        assertEquals(0.toByte(), buf[4])
        assertEquals(7.toByte(), buf[5])
    }

    @Test
    fun buildBinaryFrame_keyframe_withSpsPps() {
        val sps = byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x67, 0x42)
        val pps = byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x68, 0xCE.toByte())
        val nal = byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x65, 0xAA.toByte())
        val ptsUs = 1_000_000L
        val seq = 42
        val captureWallTsUs = 1718000000_000000L

        val frame = buildBinaryFrame(
            keyframe = true, ptsUs = ptsUs, seq = seq,
            captureWallTsUs = captureWallTsUs, nalData = nal,
            sps = sps, pps = pps,
        )

        assertEquals(HEADER_SIZE + sps.size + pps.size + nal.size, frame.size)

        // flags
        assertEquals(0x01, frame[0].toInt() and 0xFF)

        // ptsUs (big-endian uint64 at offset 1)
        val parsedPts = ByteBuffer.wrap(frame, 1, 8).long
        assertEquals(ptsUs, parsedPts)

        // seq (big-endian uint32 at offset 9)
        val parsedSeq = ByteBuffer.wrap(frame, 9, 4).int
        assertEquals(seq, parsedSeq)

        // captureWallTsUs (big-endian uint64 at offset 13)
        val parsedCapture = ByteBuffer.wrap(frame, 13, 8).long
        assertEquals(captureWallTsUs, parsedCapture)

        // SPS + PPS + NAL after header
        val data = frame.copyOfRange(HEADER_SIZE, frame.size)
        assertArrayEquals(sps + pps + nal, data)
    }

    @Test
    fun buildBinaryFrame_pFrame_noSpsPps() {
        val nal = byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x41, 0xBB.toByte())

        val frame = buildBinaryFrame(
            keyframe = false, ptsUs = 2_000_000L, seq = 100,
            captureWallTsUs = 1718000001_000000L, nalData = nal,
            sps = null, pps = null,
        )

        assertEquals(HEADER_SIZE + nal.size, frame.size)
        assertEquals(0x00, frame[0].toInt() and 0xFF)

        val data = frame.copyOfRange(HEADER_SIZE, frame.size)
        assertArrayEquals(nal, data)
    }

    @Test
    fun buildBinaryFrame_headerCompatibleWithServerParser() {
        // Server video-frame.ts parseVideoStreamFramePayload expects:
        // V2 (21 bytes): flags(1) + pts(8) + seq(4) + captureWallTsUs(8)
        val frame = buildBinaryFrame(
            keyframe = true, ptsUs = 12345678L, seq = 7,
            captureWallTsUs = 9876543210L,
            nalData = byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x65),
            sps = null, pps = null,
        )

        assertEquals(HEADER_SIZE + 5, frame.size)

        // Verify the header can be parsed the same way the server does
        val flags = frame[0].toInt() and 0xFF
        assertEquals(0x01, flags) // keyframe bit set

        // Server reads pts as readBigUInt64BE(buf, 1)
        val bb = ByteBuffer.wrap(frame)
        bb.position(1)
        assertEquals(12345678L, bb.long)

        // Server reads seq as readUInt32BE(buf, 9)
        bb.position(9)
        assertEquals(7, bb.int)

        // Server reads captureWallTsUs as readBigUInt64BE(buf, 13)
        bb.position(13)
        assertEquals(9876543210L, bb.long)
    }
}
