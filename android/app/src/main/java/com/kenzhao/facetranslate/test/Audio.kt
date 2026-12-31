package com.kenzhao.facetranslate.test

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder.AudioSource
import android.os.SystemClock
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlinx.coroutines.*

fun now() = SystemClock.elapsedRealtimeNanos() / 1e9

@SuppressLint("MissingPermission")
private fun recorder(mode: String, encoding: Int): AudioRecord {
    val source = when (mode) {
        "measurement" -> AudioSource.VOICE_RECOGNITION
        "voiceChat" -> AudioSource.VOICE_COMMUNICATION
        else -> AudioSource.MIC
    }
    val mono = AudioFormat.CHANNEL_IN_MONO
    val size = AudioRecord.getMinBufferSize(16000, mono, encoding)
    check(size > 0) { "AudioRecord.getMinBufferSize=$size encoding=$encoding" }
    val record = AudioRecord(source, 16000, mono, encoding, maxOf(size, 32000))
    try {
        record.startRecording()
        check(record.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "AudioRecord state=${record.recordingState}" }
        return record
    } catch (e: Exception) {
        record.release()
        throw e
    }
}

suspend fun capture(mode: String, log: (String) -> Unit, accept: (FloatArray, Double) -> Unit) = withContext(Dispatchers.IO) {
    val record = try {
        recorder(mode, AudioFormat.ENCODING_PCM_FLOAT)
    } catch (e: Exception) {
        try {
            recorder(mode, AudioFormat.ENCODING_PCM_16BIT)
        } catch (fallback: Exception) {
            error("PCM_FLOAT $e, PCM_16 $fallback")
        }
    }
    try {
        val format = record.audioFormat
        withContext(Dispatchers.Main) {
            log("audioSource=${record.audioSource} sampleRate=${record.sampleRate} recordingState=${record.recordingState} format=$format")
        }
        val shorts = ShortArray(1600)
        while (isActive) {
            val samples = FloatArray(1600)
            val count = if (format == AudioFormat.ENCODING_PCM_FLOAT) {
                record.read(samples, 0, 1600, AudioRecord.READ_BLOCKING)
            } else {
                record.read(shorts, 0, 1600, AudioRecord.READ_BLOCKING)
            }
            val wall = now()
            check(count > 0) { "AudioRecord.read=$count" }
            if (format == AudioFormat.ENCODING_PCM_16BIT) {
                for (i in 0 until count) samples[i] = shorts[i] / 32768f
            }
            withContext(Dispatchers.Main) { accept(if (count == 1600) samples else samples.copyOf(count), wall) }
        }
    } finally {
        try { record.stop() } finally { record.release() }
    }
}

fun writeWav(file: File, samples: FloatArray) {
    val size = samples.size * 4
    val buffer = ByteBuffer.allocate(44 + size).order(ByteOrder.LITTLE_ENDIAN)
    buffer.put("RIFF".toByteArray()).putInt(36 + size).put("WAVEfmt ".toByteArray())
    buffer.putInt(16).putShort(3).putShort(1).putInt(16000).putInt(64000).putShort(4).putShort(32)
    buffer.put("data".toByteArray()).putInt(size)
    buffer.asFloatBuffer().put(samples)
    file.writeBytes(buffer.array())
}

fun zipWavs(directory: File, zip: File) {
    ZipOutputStream(zip.outputStream().buffered()).use { output ->
        for (file in checkNotNull(directory.listFiles()).filter { it.extension == "wav" }) {
            output.putNextEntry(ZipEntry(file.name))
            file.inputStream().use { it.copyTo(output) }
            output.closeEntry()
        }
    }
}
