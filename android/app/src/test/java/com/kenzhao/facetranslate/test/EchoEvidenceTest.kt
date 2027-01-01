package com.kenzhao.facetranslate.test

import org.junit.Assert.*
import org.junit.Test

class EchoEvidenceTest {
    @Test fun overlapSecondsHandlesNullSingleAndMultipleIntervals() {
        assertEquals(0.0, overlapSeconds(1.0, 2.0, listOf(3.0 to 4.0))!!, 1e-9)
        assertEquals(1.0, overlapSeconds(1.0, 3.0, listOf(2.0 to 4.0))!!, 1e-9)
        assertEquals(2.0, overlapSeconds(0.0, 6.0, listOf(1.0 to 2.0, 4.0 to 5.0))!!, 1e-9)
        assertNull(overlapSeconds(null, 3.0, emptyList()))
        assertNull(overlapSeconds(1.0, null, emptyList()))
    }

    @Test fun headerAppendsFourEchoFieldsInOrder() {
        assertEquals(
            "id,wav,mic_mode,silence_ms,lang,asr_text,tr_text,seg_audio_s,queue_wait_s,asr_s,tr_first_s,tr_full_s,tts_start_s,e2e_text_s,e2e_first_char_s,e2e_voice_s,mem_mb,error,wall_end_s,audio_clock_s,seg_peak,seg_p95_db,noise_floor_db,seg_start_wall_s,tts_overlap_s,tts_route,keep_listening",
            CSV_HEADER,
        )
        assertEquals(27, CSV_HEADER.split(',').size)
    }

    @Test fun defaultTtsDecisionRetainsPauseAndResume() {
        assertTrue(shouldPauseForTts(false))
        assertFalse(shouldPauseForTts(true))
    }

    @Test fun ttsRouteSwitchBackToMediaRestoresMediaAttributes() {
        val applied = mutableListOf<Pair<Int, Int>>()
        val routes = TtsRouteController { usage, content -> applied += usage to content }

        routes.setRoute("媒体")
        routes.setRoute("通话")
        routes.setRoute("媒体")

        assertEquals(
            listOf(
                android.media.AudioAttributes.USAGE_MEDIA to android.media.AudioAttributes.CONTENT_TYPE_SPEECH,
                android.media.AudioAttributes.USAGE_VOICE_COMMUNICATION to android.media.AudioAttributes.CONTENT_TYPE_SPEECH,
                android.media.AudioAttributes.USAGE_MEDIA to android.media.AudioAttributes.CONTENT_TYPE_SPEECH,
            ),
            applied,
        )
    }

    @Test fun rawWavWriterProducesMono16KhzPcm16() {
        val file = java.io.File.createTempFile("session_raw", ".wav")
        try {
            Pcm16WavWriter(file).use { writer -> writer.write(floatArrayOf(-1f, 0f, 0.5f, 1f)) }
            val data = file.readBytes()
            assertEquals("RIFF", data.copyOfRange(0, 4).decodeToString())
            assertEquals("WAVE", data.copyOfRange(8, 12).decodeToString())
            val bytes = java.nio.ByteBuffer.wrap(data).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            assertEquals(16000, bytes.getInt(24))
            assertEquals(1, bytes.getShort(22).toInt())
            assertEquals(16, bytes.getShort(34).toInt())
            assertEquals(8, bytes.getInt(40))
        } finally { file.delete() }
    }

    @Test fun rawWavWriterIsIncludedInWavZip() {
        val directory = java.nio.file.Files.createTempDirectory("raw_wav_zip").toFile()
        val wav = java.io.File(directory, "session_raw.wav")
        val zip = java.io.File(directory.parentFile, "${directory.name}.zip")
        try {
            Pcm16WavWriter(wav).use { it.write(floatArrayOf(0.25f, -0.25f)) }
            zipWavs(directory, zip)
            java.util.zip.ZipFile(zip).use { entries ->
                val entry = entries.getEntry("session_raw.wav")
                assertNotNull(entry)
                entries.getInputStream(entry).use { input ->
                    val header = ByteArray(44)
                    assertEquals(44, input.read(header))
                    assertEquals("RIFF", header.copyOfRange(0, 4).decodeToString())
                    assertEquals(4, java.nio.ByteBuffer.wrap(header).order(java.nio.ByteOrder.LITTLE_ENDIAN).getInt(40))
                }
            }
        } finally {
            zip.delete()
            directory.deleteRecursively()
        }
    }
}
