package com.facet.sdk.transport

import java.io.EOFException
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets

data class WebSocketFrame(
    val opcode: Int,
    val payload: ByteArray,
) {
    val text: String
        get() = payload.toString(StandardCharsets.UTF_8)

    /** For close frames (opcode 0x8): extract the 2-byte close code. Returns -1 if no code. */
    val closeCode: Int
        get() = if (opcode == 0x8 && payload.size >= 2) {
            ((payload[0].toInt() and 0xff) shl 8) or (payload[1].toInt() and 0xff)
        } else -1
}

object WebSocketFrameCodec {
    private const val OPCODE_TEXT = 0x1
    private const val OPCODE_BINARY = 0x2
    private const val OPCODE_CLOSE = 0x8

    fun read(input: InputStream): WebSocketFrame? {
        val first = input.read()
        if (first < 0) return null
        val second = input.readRequired()
        val opcode = first and 0x0f

        val masked = (second and 0x80) != 0
        var length = (second and 0x7f).toLong()
        if (length == 126L) {
            length = ((input.readRequired() shl 8) or input.readRequired()).toLong()
        } else if (length == 127L) {
            val bytes = ByteArray(8)
            input.readFully(bytes)
            length = ByteBuffer.wrap(bytes).long
        }
        require(length <= Int.MAX_VALUE) { "payload too large: $length" }

        val mask = if (masked) ByteArray(4).also { input.readFully(it) } else null
        val payload = ByteArray(length.toInt()).also { input.readFully(it) }
        if (mask != null) {
            for (i in payload.indices) {
                payload[i] = (payload[i].toInt() xor mask[i % 4].toInt()).toByte()
            }
        }
        // Return close frame so caller can inspect close code
        return WebSocketFrame(opcode, payload)
    }

    fun text(message: String, mask: Boolean = false): ByteArray = encode(OPCODE_TEXT, message.toByteArray(StandardCharsets.UTF_8), mask)

    fun binary(payload: ByteArray, mask: Boolean = false): ByteArray = encode(OPCODE_BINARY, payload, mask)

    private fun encode(opcode: Int, payload: ByteArray, mask: Boolean = false): ByteArray {
        val header = ArrayList<Byte>(14)
        header.add((0x80 or opcode).toByte())

        val maskBit = if (mask) 0x80 else 0x00
        when {
            payload.size < 126 -> header.add((maskBit or payload.size).toByte())
            payload.size <= 0xffff -> {
                header.add((maskBit or 126).toByte())
                header.add(((payload.size shr 8) and 0xff).toByte())
                header.add((payload.size and 0xff).toByte())
            }
            else -> {
                header.add((maskBit or 127).toByte())
                val lengthBytes = ByteBuffer.allocate(8).putLong(payload.size.toLong()).array()
                lengthBytes.forEach { header.add(it) }
            }
        }

        if (mask) {
            // Generate random 4-byte masking key
            val maskKey = ByteArray(4).also { java.security.SecureRandom().nextBytes(it) }
            maskKey.forEach { header.add(it) }

            // Apply mask to payload
            val maskedPayload = ByteArray(payload.size)
            for (i in payload.indices) {
                maskedPayload[i] = (payload[i].toInt() xor maskKey[i % 4].toInt()).toByte()
            }
            return header.toByteArray() + maskedPayload
        }

        return header.toByteArray() + payload
    }

    private fun InputStream.readRequired(): Int {
        val value = read()
        if (value < 0) throw EOFException("unexpected end of WebSocket frame")
        return value
    }

    private fun InputStream.readFully(bytes: ByteArray) {
        var offset = 0
        while (offset < bytes.size) {
            val read = read(bytes, offset, bytes.size - offset)
            if (read < 0) throw EOFException("unexpected end of WebSocket frame")
            offset += read
        }
    }
}
