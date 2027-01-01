package com.kenzhao.facetranslate.test

import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

class DiagAsrTest {
    private fun wave(format: Int, bits: Int, payload: ByteArray, rate: Int = 16000): File {
        val formatChunk = ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN)
            .putShort(format.toShort()).putShort(1).putInt(rate).putInt(rate * bits / 8)
            .putShort((bits / 8).toShort()).putShort(bits.toShort()).array()
        fun chunk(id: String, bytes: ByteArray): ByteArray = ByteArrayOutputStream().apply {
            write(id.toByteArray(Charsets.US_ASCII))
            write(ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(bytes.size).array())
            write(bytes)
            if (bytes.size % 2 == 1) write(0)
        }.toByteArray()
        val body = "WAVE".toByteArray(Charsets.US_ASCII) + chunk("fmt ", formatChunk) + chunk("data", payload)
        val bytes = "RIFF".toByteArray(Charsets.US_ASCII) + ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(body.size).array() + body
        return File.createTempFile("diag-wave-", ".wav").apply { writeBytes(bytes) }
    }

    @Test fun readsPcm16Samples() {
        val file = wave(1, 16, ByteBuffer.allocate(6).order(ByteOrder.LITTLE_ENDIAN).putShort(0).putShort(16384).putShort((-16384).toShort()).array())
        try {
            val actual = readDiagWave(file)
            assertEquals(16000, actual.sampleRate)
            assertArrayEquals(floatArrayOf(0f, 0.5f, -0.5f), actual.samples, 0.00001f)
        } finally { file.delete() }
    }

    @Test fun readsFloat32Samples() {
        val file = wave(3, 32, ByteBuffer.allocate(12).order(ByteOrder.LITTLE_ENDIAN).putFloat(0f).putFloat(0.25f).putFloat(-0.75f).array())
        try {
            val actual = readDiagWave(file)
            assertEquals(16000, actual.sampleRate)
            assertArrayEquals(floatArrayOf(0f, 0.25f, -0.75f), actual.samples, 0.00001f)
        } finally { file.delete() }
    }

    @Test fun rejectsOtherWaveFormats() {
        for (input in listOf(wave(1, 8, byteArrayOf(0, 1)), wave(3, 32, ByteArray(8), rate = 8000))) {
            try {
                try {
                    readDiagWave(input)
                    fail("expected unsupported_format")
                } catch (error: DiagWaveFormatException) {
                    assertEquals("unsupported_format", error.code)
                }
            } finally { input.delete() }
        }
    }

    @Test fun diagCsvColumnsKeepRequestedOrder() {
        assertEquals(listOf("file", "config", "run", "samples", "audio_s", "asr_s", "chars", "text", "repeat_loop", "error"), DIAG_CSV_HEADER.split(','))
    }

    @Test fun runsThreeTimesPerFileForBothSequentialConfigs() {
        val directory = createTempDir(prefix = "diag-test-")
        val first = File(directory, "b.wav").apply { writeText("b") }
        val second = File(directory, "a.wav").apply { writeText("a") }
        val output = File(directory, "diag.csv")
        val created = mutableListOf<Int>()
        val events = mutableListOf<String>()
        val progress = mutableListOf<String>()
        try {
            runDiagRecognition(listOf(first, second), output, { tokenLimit ->
                created.add(tokenLimit)
                events.add("load:" + tokenLimit)
                object : AsrEngine {
                    private var calls = 0
                    override fun load() = Unit
                    override fun unload() { events.add("unload:" + tokenLimit) }
                    override fun recognize(samples: FloatArray, sampleRate: Int): String {
                        calls++
                        return tokenLimit.toString() + "-" + calls
                    }
                }
            }, { _ -> DiagWave(floatArrayOf(0.25f, -0.25f), 16000) }) { config, current, total, currentFile ->
                progress.add(config + ":" + current.toString() + "/" + total + ":" + currentFile.name)
            }
            val rows = output.readLines()
            assertEquals(DIAG_CSV_HEADER, rows.first())
            assertEquals(13, rows.size)
            assertEquals(listOf(128, 512), created)
            assertEquals(listOf("load:128", "unload:128", "load:512", "unload:512"), events)
            assertEquals(listOf("a.wav", "a.wav", "a.wav", "b.wav", "b.wav", "b.wav", "a.wav", "a.wav", "a.wav", "b.wav", "b.wav", "b.wav"), rows.drop(1).map { it.substringBefore(',') })
            assertEquals(listOf("A:1/2:a.wav", "A:2/2:b.wav", "B:1/2:a.wav", "B:2/2:b.wav"), progress)
        } finally { directory.deleteRecursively() }
    }

    @Test fun unsupportedFileWritesErrorsAndNextFileRuns() {
        val directory = createTempDir(prefix = "diag-errors-")
        val unsupported = File(directory, "a.wav").apply { writeText("unsupported") }
        val valid = File(directory, "b.wav").apply { writeText("valid") }
        val output = File(directory, "diag.csv")
        var recognitionCalls = 0
        try {
            runDiagRecognition(listOf(unsupported, valid), output, { _ ->
                object : AsrEngine {
                    override fun load() = Unit
                    override fun unload() = Unit
                    override fun recognize(samples: FloatArray, sampleRate: Int): String {
                        recognitionCalls++
                        return "recognized"
                    }
                }
            }, { file ->
                if (file == unsupported) throw DiagWaveFormatException("unsupported_format")
                DiagWave(floatArrayOf(0f, 0.5f), 16000)
            }) { _, _, _, _ -> }
            val rows = output.readLines().drop(1)
            assertEquals(12, rows.size)
            assertEquals(3, rows.take(3).count { it.endsWith(",unsupported_format") })
            assertEquals(6, recognitionCalls)
            assertEquals(3, rows.drop(6).count { it.endsWith(",unsupported_format") })
            assertTrue(rows.filter { it.startsWith("b.wav,") }.all { it.contains(",recognized,0,") })
        } finally { directory.deleteRecursively() }
    }
}
