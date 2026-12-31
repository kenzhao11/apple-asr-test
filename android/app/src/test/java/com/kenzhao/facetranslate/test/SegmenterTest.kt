package com.kenzhao.facetranslate.test

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.roundToInt

class SegmenterTest {
    private fun pcm(file: String): FloatArray {
        val stream = requireNotNull(javaClass.getResourceAsStream("/$file"))
        val data = ByteBuffer.wrap(stream.use { it.readBytes() }).order(ByteOrder.LITTLE_ENDIAN)
        fun tag() = String(ByteArray(4).also { data.get(it) })
        assertEquals("RIFF", tag())
        data.int
        assertEquals("WAVE", tag())
        var pcm: FloatArray? = null
        var format = false
        while (data.remaining() >= 8) {
            val chunk = tag()
            val size = data.int
            val next = data.position() + size + (size and 1)
            when (chunk) {
                "fmt " -> {
                    assertEquals(1, data.short.toInt())
                    assertEquals(1, data.short.toInt())
                    assertEquals(16000, data.int)
                    data.int
                    data.short
                    assertEquals(16, data.short.toInt())
                    format = true
                }
                "data" -> {
                    assertEquals(0, size % 2)
                    pcm = FloatArray(size / 2) { data.short / 32768f }
                }
            }
            data.position(next)
        }
        assertTrue(format)
        return requireNotNull(pcm)
    }

    private fun noise(count: Int) = Noise().generate(count, 0.00316227766)

    private fun checkSentence(title: String, sentence: FloatArray, range: ClosedFloatingPointRange<Double>,
                              end: Double, count: Int) {
        val base = FloatArray(24000) + sentence + FloatArray(8000) + sentence
        val source = base + FloatArray(32000)
        noise(24000).copyInto(source)
        val core = SegmenterCore()
        val parts = core.ingest(source, 1000).ifEmpty { core.finishPending() }
        assertTrue(parts.single().startTime in 1.28..1.32)
        assertTrue(parts.single().endTime in range)
        verify("31db372 $title 1000ms", parts, source, 1.3, end, count)
        for (ms in listOf(600, 800)) {
            val probe = SegmenterCore()
            val cuts = probe.ingest(source, ms).ifEmpty { probe.finishPending() }
            val summary = cuts.joinToString(";") {
                "start=${it.startTime.seconds()},end=${it.endTime.seconds()},samples=${it.samples.size}"
            }
            println("Segmenter OBSERVE $title ${ms}ms: count=${cuts.size}, cuts=[$summary]")
        }
        val room = base + FloatArray(48000)
        val noise = Noise()
        fun add(start: Int, size: Int, amplitude: Double) {
            noise.generate(size, amplitude, 1.7320508).forEachIndexed { index, value -> room[start + index] += value }
        }
        add(0, room.size, 0.0005011872)
        for (i in room.indices step 11200) add(i, minOf(640, room.size - i), 0.0012589254)
        val roomCore = SegmenterCore()
        val auto = roomCore.ingest(room, 1000)
        assertEquals(1, auto.size)
        assertTrue(roomCore.finishPending().isEmpty())
        val segment = auto.single()
        val expected = base.size / 16000.0
        assertTrue(segment.endTime - segment.startTime < 15)
        assertTrue(segment.endTime in (expected - 0.5)..(expected + 0.3))
        println("Segmenter PASS $title room-noise 1000ms: count=${auto.size}, expected_sentence_end=${expected.seconds()}s, end=${segment.endTime.seconds()}s")
    }

    private fun verify(title: String, parts: List<Segment>, source: FloatArray, start: Double, end: Double, count: Int) {
        assertEquals(1, parts.size)
        val segment = parts.single()
        val offset = (segment.startTime * 16000).roundToInt()
        assertTrue(offset >= 0 && offset + segment.samples.size <= source.size)
        assertTrue(segment.samples.indices.all { segment.samples[it].toRawBits() == source[offset + it].toRawBits() })
        assertEquals(start, segment.startTime, 1e-9)
        assertEquals(end, segment.endTime, 1e-9)
        assertEquals(count, segment.samples.size)
        val suffix = if (title.endsWith("pause")) ", paused_audio_excluded=true" else ""
        println("Segmenter PASS $title: count=${parts.size}, start=${segment.startTime.seconds()}s, end=${segment.endTime.seconds()}s, samples=${segment.samples.size}, contiguous=true$suffix")
    }

    @Test fun fixtures() {
        checkSentence("zh_01", pcm("zh_01_sentence_16k.wav"), 13.94..14.14, 14.02, 203520)
        checkSentence("en_01", pcm("en_01_sentence_16k.wav"), 11.48..11.68, 11.58, 164480)
    }

    @Test fun pauseExcludesSpeech() {
        val zh = pcm("zh_01_sentence_16k.wav")
        val core = SegmenterCore()
        val pre = noise(24000)
        val excluded = zh.copyOf(32000)
        val resume = noise(8000)
        val tail = zh + FloatArray(32000)
        core.ingest(pre, 1000)
        core.pause()
        core.ingest(excluded, 1000)
        core.resume()
        core.ingest(resume, 1000)
        val parts = core.ingest(tail, 1000).ifEmpty { core.finishPending() }
        assertTrue(parts.single().startTime in 3.78..3.82)
        verify("31db372 pause", parts, pre + excluded + resume + tail, 3.8, 10.00, 99200)
    }

    // Run 52684278826 used 6a8fb62, before the rolling p95 and voiced-run gate.
    // Replay that version only in tests, independently of the shipping segmenter.
    @Test fun december30Baseline() {
        println("iOS 6a8fb62 reference replay")
        fun replay(source: FloatArray, skipUntil: Int = 0): List<Segment> {
            val floor = mutableListOf<Double>()
            val result = mutableListOf<Segment>()
            var high = 0
            var start = -1
            var last = 0
            for (offset in source.indices step 320) {
                if (offset in 24000 until skipUntil) continue
                val frame = source.copyOfRange(offset, offset + 320)
                val rms = kotlin.math.sqrt(frame.sumOf { (it * it).toDouble() } / 320)
                val db = 20 * kotlin.math.log10(maxOf(rms, 0.00001))
                val end = offset + 320
                fun noiseFloor() = floor.sorted()[floor.size / 5]
                if (start < 0) {
                    if (floor.size < 50 || db < noiseFloor() + 6) floor.add(db)
                    if (floor.size > 150) floor.removeAt(0)
                    high = if (db >= noiseFloor() + 10) high + 1 else 0
                    if (high == 8) {
                        start = maxOf(skipUntil, end - 7360)
                        last = end
                    }
                } else if (db >= noiseFloor() + 6) {
                    last = end
                } else if (end - last >= 16000) {
                    result.add(Segment(source.copyOfRange(start, last), start / 16000.0, last / 16000.0, last - start < 4800))
                    start = -1
                    high = 0
                }
            }
            return result
        }
        val zh = pcm("zh_01_sentence_16k.wav")
        val en = pcm("en_01_sentence_16k.wav")
        fun pair(s: FloatArray) = noise(24000) + s + FloatArray(8000) + s + FloatArray(32000)
        val chinese = pair(zh)
        val english = pair(en)
        val paused = noise(24000) + zh.copyOf(32000) + noise(8000) + zh + FloatArray(32000)
        verify("zh_01 1000ms", replay(chinese), chinese, 1.3, 14.04, 203840)
        verify("en_01 1000ms", replay(english), english, 1.3, 11.58, 164480)
        verify("pause", replay(paused, 56000), paused, 3.8, 10.02, 99520)
    }

    @Test fun utf8ChunkBoundaries() {
        val value = "你好，could you help? 谢谢🙂"
        val bytes = value.toByteArray()
        var state = 0x12345678L
        for (fixed in listOf(1, 2, null)) {
            val decoder = UTF8StreamDecoder()
            var offset = 0
            while (offset < bytes.size) {
                state = state * 6364136223846793005L + 1
                val width = fixed ?: ((state ushr 32) % 4).toInt() + 1
                decoder.append(bytes.copyOfRange(offset, minOf(offset + width, bytes.size)))
                offset += width
            }
            assertEquals(value, decoder.finish())
            state = 0x12345678L
        }
        println("UTF8 PASS: 1-byte, 2-byte, random chunks -> $value")
    }
}
