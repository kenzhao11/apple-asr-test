package com.kenzhao.facetranslate.test

import org.junit.Assert.*
import org.junit.Test
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import java.util.Locale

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

    @Test fun keepListeningSelectionDoesNotPauseSegmenterForQueuedSpeech() {
        val sentence = javaClass.getResourceAsStream("/zh_01_sentence_16k.wav")!!.use { bytes ->
            java.nio.ByteBuffer.wrap(bytes.readBytes()).order(java.nio.ByteOrder.LITTLE_ENDIAN).apply { position(44) }
                .let { buffer -> FloatArray(buffer.remaining() / 2) { buffer.short / 32768f } }
        }
        val core = SegmenterCore()
        val pauseForTts = shouldPauseForTts(keepListening = true)
        if (pauseForTts) core.pause()
        val parts = core.ingest(FloatArray(24000) + sentence + FloatArray(32000), 1000).ifEmpty { core.finishPending() }
        assertEquals(1, parts.size)
        assertTrue(parts.single().samples.size > 96000)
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

    @Test fun zipWavKeepsTtsSubdirectoryAndLog() {
        val directory = java.nio.file.Files.createTempDirectory("tts_zip").toFile()
        val nested = java.io.File(directory, "tts").apply { mkdirs() }
        java.io.File(nested, "1.wav").writeBytes(byteArrayOf(1, 2, 3))
        java.io.File(directory, "tts_log.csv").writeText("n,text\n1,hello\n")
        val zip = java.io.File(directory.parentFile, "tts_zip_test.zip")
        try {
            zipWavs(directory, zip)
            java.util.zip.ZipFile(zip).use { contents ->
                assertNotNull(contents.getEntry("tts/1.wav"))
                assertNotNull(contents.getEntry("tts_log.csv"))
            }
        } finally {
            zip.delete()
            directory.deleteRecursively()
        }
    }

    @Test fun catchUpRateUsesThreeTiers() {
        assertEquals(1.0f, ttsRate(0))
        assertEquals(1.2f, ttsRate(1))
        assertEquals(1.4f, ttsRate(2))
        assertEquals(1.4f, ttsRate(3))
        assertEquals(1.4f, ttsRate(10))
    }

    @Test fun timeoutScalesWithCodePointCount() {
        assertEquals(30_000L, ttsTimeoutMs(""))
        assertEquals(30_000L, ttsTimeoutMs("a".repeat(50)))
        assertEquals(50_000L, ttsTimeoutMs("a".repeat(100)))
        assertEquals(130_000L, ttsTimeoutMs("a".repeat(300)))
    }

    @Test fun fifoQueueReadsEveryRequestInOrder() = runBlocking { withTimeout(5_000) {
        val played = mutableListOf<String>()
        val rates = mutableListOf<Float>()
        val firstStarted = CompletableDeferred<Unit>()
        val releaseFirst = CompletableDeferred<Unit>()
        val interval = TtsInterval()
        val routeLog = mutableListOf<String>()
        val output = StringBuilder()
        val writer = EvidenceCsvWriter(output::append) { error(it) }
        val queue = TtsQueue(this, { error(it) }) { request, rate, onStarted ->
            onStarted(1.1)
            if (request.text == "utterance-0") {
                firstStarted.complete(Unit)
                releaseFirst.await()
            }
            assertTrue(routeLog.isEmpty())
            played += request.text
            rates += rate
            Spoken(1.0, 1.1, 1.2, "")
        }
        queue.enqueue(TtsRequest("utterance-0", Locale.US), { interval.start = it }) { spoken, _, _ ->
            interval.end = spoken.end
            writer.write(csvLine("utterance-0"))
        }
        firstStarted.await()
        repeat(4) { index ->
            queue.enqueue(TtsRequest("utterance-" + (index + 1), Locale.US), {}) { _, _, _ -> }
        }
        val overlap = ttsOverlapSeconds(1.0, 1.2, listOf(interval), 1.3)
        assertEquals(0.1, overlap!!, 1e-9)
        writer.write(csvLine("silence_token", diagnosticNumber(overlap)))
        assertEquals(csvLine("silence_token", "0.100"), output.toString())
        val stopping = launch { queue.drain { routeLog += "restored" } }
        releaseFirst.complete(Unit)
        stopping.join()
        assertEquals((0..4).map { "utterance-$it" }, played)
        assertEquals(5, played.size)
        assertEquals(listOf(1.0f, 1.4f, 1.4f, 1.2f, 1.0f), rates)
        assertEquals(listOf("restored"), routeLog)
        assertEquals(csvLine("silence_token", "0.100") + csvLine("utterance-0"), output.toString())
    } }

    @Test fun csvWritesExactlyOneLineAndReportsWriteFailure() {
        val output = StringBuilder()
        val errors = mutableListOf<String>()
        EvidenceCsvWriter(output::append, errors::add).write(csvLine("data"))
        EvidenceCsvWriter({ error("disk full") }, errors::add).write(csvLine("row"))
        assertEquals(csvLine("data"), output.toString())
        assertEquals(1, errors.size)
        assertTrue(errors.single().contains("disk full"))
    }

    @Test fun failedPlaybackLeavesRateBlankAndContinuesWriting() = runBlocking { withTimeout(5_000) {
        val rows = mutableListOf<Array<String>>()
        val queue = TtsQueue(this, { error(it) }) { request, _, onStarted ->
            if (request.text == "failed") error("engine down")
            onStarted(2.0)
            Spoken(1.9, 2.0, 3.0, "")
        }
        for (text in listOf("failed", "next")) {
            queue.enqueue(TtsRequest(text, Locale.US), {}) { spoken, rate, backlog ->
                rows.add(Array(29) { "" }.also { applyQueuedVoice(it, spoken, 1.5, rate, backlog) })
            }
        }
        queue.drain()
        assertEquals(2, rows.size)
        val (failed, played) = rows
        assertTrue(failed[17].contains("engine down"))
        assertEquals("", failed[12])
        assertEquals("", failed[15])
        assertEquals("", failed[27])
        assertEquals("1", failed[28])
        assertEquals("0.100", played[12])
        assertEquals("0.500", played[15])
        assertEquals("1.0", played[27])
        assertEquals("0", played[28])
    } }

    @Test fun realtimeHeaderAppendsRateAndBacklogAfterExistingFields() {
        assertEquals("tts_rate,tts_backlog", REALTIME_CSV_HEADER.split(',').takeLast(2).joinToString(","))
        assertEquals(29, REALTIME_CSV_HEADER.split(',').size)
        assertEquals("$CSV_HEADER,tts_rate,tts_backlog", REALTIME_CSV_HEADER)
    }

    @Test fun communicationSpeakerSelectionUsesBuiltinSpeakerType() {
        val types = listOf(android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE,
            android.media.AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
            android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
        assertEquals(android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER, speakerDeviceType(types))
        assertNull(speakerDeviceType(types.filterNot { it == android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }))
    }

    @Test fun sessionOptionsLogRecordsWhetherTranslatedSpeechIsEnabled() {
        assertEquals("session_options mode=voiceChat silence_ms=1000 read_aloud=true keep_listening=true tts_route=通话",
            sessionOptionsLine("voiceChat", 1000, true, true, "通话"))
        assertEquals("session_options mode=voiceChat silence_ms=1000 read_aloud=false keep_listening=true tts_route=通话",
            sessionOptionsLine("voiceChat", 1000, false, true, "通话"))
    }

    @Test fun ttsLogRowEscapesTranslationAndMatchesHeader() {
        val text = "\u4ed6\u8bf4 \"\u4f60\u597d,\u670b\u53cb\"\u3002"
        val reference = TtsReference(3, text, "zh-CN", 1.2f, 1.23456, 2.34567)
        assertEquals("n,text,locale,rate,start_s,end_s,file", ttsLogHeader())
        val expectedText = "\u4ed6\u8bf4 \"\"\u4f60\u597d,\u670b\u53cb\"\"\u3002"
        assertEquals("3,\"$expectedText\",zh-CN,1.2,1.235,2.346,tts/3.wav",
            ttsLogRow(reference, "tts/3.wav"))
    }
}
