package com.kenzhao.facetranslate.test

import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

internal const val DIAG_CSV_HEADER = "file,config,run,samples,audio_s,asr_s,chars,text,repeat_loop,error"

internal data class DiagWave(val samples: FloatArray, val sampleRate: Int)

internal class DiagWaveFormatException(val code: String) : Exception(code)

internal fun readDiagWave(file: File): DiagWave {
    RandomAccessFile(file, "r").use { input ->
        if (input.length() < 12) throw DiagWaveFormatException("unsupported_format")
        fun readText(size: Int): String = ByteArray(size).also(input::readFully).toString(Charsets.US_ASCII)
        fun u16(): Int = input.readUnsignedByte() or (input.readUnsignedByte() shl 8)
        fun u32(): Long = (u16().toLong() or (u16().toLong() shl 16))
        if (readText(4) != "RIFF") throw DiagWaveFormatException("unsupported_format")
        u32()
        if (readText(4) != "WAVE") throw DiagWaveFormatException("unsupported_format")

        var encoding: Int? = null
        var channels: Int? = null
        var sampleRate: Int? = null
        var bitsPerSample: Int? = null
        var audio: ByteArray? = null
        while (input.filePointer + 8 <= input.length()) {
            val kind = readText(4)
            val length = u32()
            val dataStart = input.filePointer
            if (length > input.length() - dataStart) throw DiagWaveFormatException("unsupported_format")
            when (kind) {
                "fmt " -> {
                    if (length < 16) throw DiagWaveFormatException("unsupported_format")
                    encoding = u16()
                    channels = u16()
                    sampleRate = u32().takeIf { it <= Int.MAX_VALUE }?.toInt()
                    u32()
                    u16()
                    bitsPerSample = u16()
                }
                "data" -> {
                    if (length > Int.MAX_VALUE) throw DiagWaveFormatException("unsupported_format")
                    audio = ByteArray(length.toInt()).also(input::readFully)
                }
            }
            input.seek(dataStart + length + (length and 1L))
        }

        val rate = sampleRate
        val width = bitsPerSample
        val bytes = audio
        if (encoding !in setOf(1, 3) || channels != 1 || rate != 16000 ||
            (encoding == 1 && width != 16) || (encoding == 3 && width != 32) ||
            width == null || bytes == null || bytes.size % (width / 8) != 0) {
            throw DiagWaveFormatException("unsupported_format")
        }
        val samples = FloatArray(bytes.size / (width / 8))
        val data = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        for (index in samples.indices) {
            samples[index] = if (encoding == 1) data.short / 32768.0f else data.float
        }
        return DiagWave(samples, rate)
    }
}

internal fun runDiagRecognition(
    files: List<File>,
    output: File,
    createEngine: (Int) -> AsrEngine,
    readWave: (File) -> DiagWave,
    report: (String, Int, Int, File) -> Unit,
) {
    output.bufferedWriter(Charsets.UTF_8).use { writer ->
        writer.write(DIAG_CSV_HEADER)
        writer.newLine()
        val ordered = files.sortedBy { it.name }
        for ((config, tokenLimit) in listOf("A" to 128, "B" to 512)) {
            var engine: AsrEngine? = null
            var loadError = ""
            try {
                engine = createEngine(tokenLimit)
                engine.load()
            } catch (error: Exception) {
                loadError = "model_load: $error"
            }
            try {
                for ((fileIndex, file) in ordered.withIndex()) {
                    report(config, fileIndex + 1, ordered.size, file)
                    val (wave, waveError) = try {
                        readWave(file).also {
                            if (it.sampleRate != 16000) throw DiagWaveFormatException("unsupported_format")
                        } to ""
                    } catch (error: Exception) {
                        null to ((error as? DiagWaveFormatException)?.code ?: "wav_read: $error")
                    }
                    repeat(3) { repeatIndex ->
                        var text = ""
                        var error = waveError.ifEmpty { loadError }
                        var elapsed = 0.0
                        val samples = wave?.samples
                        if (error.isEmpty() && samples != null) {
                            val begin = System.nanoTime()
                            try {
                                text = checkNotNull(engine).recognize(samples, 16000)
                            } catch (failure: Exception) {
                                error = "asr_error: $failure"
                            } finally {
                                elapsed = (System.nanoTime() - begin) / 1e9
                            }
                        }
                        val repeatLoop = loop.containsMatchIn(text)
                        writer.write(csvLine(
                            file.name, config, repeatIndex + 1,
                            samples?.size ?: 0,
                            if (samples == null) "" else (samples.size / 16000.0).seconds(),
                            elapsed.seconds(), text.codePointCount(0, text.length),
                            text, if (repeatLoop) 1 else 0, error,
                        ))
                        writer.flush()
                    }
                }
            } finally {
                engine?.unload()
            }
        }
    }
}
