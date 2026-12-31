package com.kenzhao.facetranslate.test

import java.io.ByteArrayOutputStream

class UTF8StreamDecoder {
    private val text = StringBuilder()
    private val pending = ByteArrayOutputStream()

    fun append(bytes: ByteArray): String {
        pending.write(bytes)
        val data = pending.toByteArray()
        var cursor = 0
        var validEnd = 0
        while (cursor < data.size) {
            val first = data[cursor].toInt() and 0xff
            val length = when {
                first < 0x80 -> 1
                first in 0xC2..0xDF -> 2
                first in 0xE0..0xEF -> 3
                first in 0xF0..0xF4 -> 4
                else -> { cursor++; validEnd = cursor; continue }
            }
            if (cursor + length > data.size) break
            val chunk = data.copyOfRange(cursor, cursor + length)
            val decoded = runCatching { Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(chunk)).toString() }.getOrNull()
            if (decoded != null) { text.append(decoded); cursor += length; validEnd = cursor }
            else { cursor++; validEnd = cursor }
        }
        pending.reset()
        if (validEnd < data.size) pending.write(data, validEnd, data.size - validEnd)
        return text.toString()
    }

    fun finish(): String? = if (pending.size() == 0) text.toString() else null
}
