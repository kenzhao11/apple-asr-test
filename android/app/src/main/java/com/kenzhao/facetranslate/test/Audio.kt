package com.kenzhao.facetranslate.test

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.media.MediaRecorder.AudioSource
import android.os.SystemClock
import java.io.File
import java.io.RandomAccessFile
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

suspend fun capture(mode: String, log: (String) -> Unit, accept: (FloatArray, Double) -> Unit,
    rawWriter: Pcm16WavWriter?, diagnostics: () -> String, route: String, keepListening: Boolean) = withContext(Dispatchers.IO) {
    val record = try {
        recorder(mode, AudioFormat.ENCODING_PCM_FLOAT)
    } catch (e: Exception) {
        try {
            recorder(mode, AudioFormat.ENCODING_PCM_16BIT)
        } catch (fallback: Exception) {
            error("PCM_FLOAT $e, PCM_16 $fallback")
        }
    }
    var aec: AcousticEchoCanceler? = null
    var ns: NoiseSuppressor? = null
    var agc: AutomaticGainControl? = null
    try {
        if (mode == "voiceChat") {
            val aecAvailable = AcousticEchoCanceler.isAvailable()
            aec = if (aecAvailable) AcousticEchoCanceler.create(record.audioSessionId) else null
            if (aec != null) aec.enabled = true
            val nsAvailable = NoiseSuppressor.isAvailable()
            ns = if (nsAvailable) NoiseSuppressor.create(record.audioSessionId) else null
            val agcAvailable = AutomaticGainControl.isAvailable()
            agc = if (agcAvailable) AutomaticGainControl.create(record.audioSessionId) else null
            withContext(Dispatchers.Main) { log("audioSource=${record.audioSource} aec_available=$aecAvailable aec_enabled=${aec?.enabled ?: false} ns_available=$nsAvailable ns_enabled=${ns?.enabled ?: false} agc_available=$agcAvailable agc_enabled=${agc?.enabled ?: false} tts_route=$route keep_listening=$keepListening ${diagnostics()}") }
        } else withContext(Dispatchers.Main) {
            log("audioSource=${record.audioSource} aec_available=${AcousticEchoCanceler.isAvailable()} aec_enabled=false ns_available=${NoiseSuppressor.isAvailable()} ns_enabled=false agc_available=${AutomaticGainControl.isAvailable()} agc_enabled=false tts_route=$route keep_listening=$keepListening ${diagnostics()}")
        }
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
            rawWriter?.write(samples.copyOf(count))
            withContext(Dispatchers.Main) { accept(if (count == 1600) samples else samples.copyOf(count), wall) }
        }
    } finally {
        aec?.release()
        ns?.release()
        agc?.release()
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

class Pcm16WavWriter(file: File, private val onError: (String) -> Unit = {}) : AutoCloseable {
    private val output = RandomAccessFile(file, "rw")
    private var count = 0L
    private var failed = false
    private var closed = false
    init {
        output.setLength(0)
        output.write(ByteArray(44))
    }
    @Synchronized fun write(samples: FloatArray) {
        try {
            val bytes = ByteArray(samples.size * 2)
            for (index in samples.indices) {
                val sample = (samples[index].coerceIn(-1f, 1f) * 32767f).toInt().toShort().toInt()
                bytes[index * 2] = sample.toByte()
                bytes[index * 2 + 1] = (sample shr 8).toByte()
            }
            output.seek(44 + count * 2)
            output.write(bytes)
            count += samples.size
        } catch (error: Exception) {
            failed = true
            onError("session_raw.wav write failed: $error")
            try { output.close() } catch (_: Exception) { }
        }
    }
    @Synchronized override fun close() {
        if (closed) return
        closed = true
        if (failed) return
        val dataBytes = (count * 2).coerceAtMost(0xffffffffL).toInt()
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray()).putInt(36 + dataBytes).put("WAVEfmt ".toByteArray())
        header.putInt(16).putShort(1).putShort(1).putInt(16000).putInt(32000).putShort(2).putShort(16)
        header.put("data".toByteArray()).putInt(dataBytes)
        output.seek(0)
        output.write(header.array())
        output.close()
    }
}

fun zipWavs(directory: File, zip: File) {
    ZipOutputStream(zip.outputStream().buffered()).use { output ->
        fun addFiles(folder: File, prefix: String = "") {
            for (file in checkNotNull(folder.listFiles()).sortedBy { it.name }) {
                if (file.isDirectory) {
                    val path = "$prefix${file.name}/"
                    if (checkNotNull(file.list()).isEmpty()) {
                        output.putNextEntry(ZipEntry(path))
                        output.closeEntry()
                    } else addFiles(file, path)
                } else {
                    output.putNextEntry(ZipEntry(prefix + file.name))
                    file.inputStream().use { it.copyTo(output) }
                    output.closeEntry()
                }
            }
        }
        addFiles(directory)
    }
}
