package com.kenzhao.facetranslate.test

import org.junit.Assert.*
import org.junit.Test
import java.io.File

class BatchTest {
    @Test fun baselineRows() {
        var calls = 0
        val engine = object : AsrEngine {
            override fun load() {}
            override fun unload() {}
            override fun recognize(samples: FloatArray, sampleRate: Int) = when (++calls) {
                1 -> "打开世界".repeat(5)
                2 -> "打开世界".repeat(4)
                else -> "hi, \"there\""
            }
        }
        val lines = batch(engine, "NANO", {
            val asset = File("src/main/assets/recordings/$it")
            assertArrayEquals(File("../../Resources/recordings/$it").readBytes(), asset.readBytes())
            floatArrayOf(0f)
        }, { 10.0 }, {}).trimEnd().lines()
        assertEquals(62, lines.size)
        assertTrue(lines[1].startsWith("__load__,NANO,"))
        assertTrue(lines[2].startsWith("1m/en_01.wav,NANO,"))
        assertTrue(lines[2].endsWith(",repeat_loop"))
        assertTrue(lines[3].contains("打开世界".repeat(4)))
        assertTrue(lines[3].endsWith(","))
        assertTrue(lines[61].startsWith("2m/zh_15.wav,NANO,"))
        assertTrue(lines.last().startsWith("2m/zh_15.wav,NANO,\"hi, \"\"there\"\"\""))
        assertEquals(60, calls)
    }
}
