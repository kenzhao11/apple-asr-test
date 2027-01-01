package com.kenzhao.facetranslate.test

import java.util.Locale
import kotlin.math.roundToInt
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class InterviewTest {
    private val sampleRate = 16000
    private val warmupSamples = 2 * sampleRate

    private fun input(seconds: Int, notch: Boolean = false): FloatArray =
        FloatArray(warmupSamples + seconds * sampleRate) { index ->
            val voicedOffset = index - warmupSamples
            val polarity = if (index % 2 == 0) 1f else -1f
            val gain = when {
                voicedOffset < 0 -> 0.0001f
                notch && voicedOffset in 128000 until 132800 -> 0.001f
                else -> 0.08f + (index % 11) * 0.001f
            }
            polarity * gain
        }

    private fun segments(audio: FloatArray, interview: Boolean): Pair<List<Segment>, List<Segment>> {
        val core = SegmenterCore().apply { interviewCut = interview }
        val emitted = mutableListOf<Segment>()
        for (offset in audio.indices step 1600) {
            emitted.addAll(core.ingest(audio.copyOfRange(offset, minOf(offset + 1600, audio.size)), 1000))
        }
        return emitted to core.finishPending()
    }

    private fun assertConserved(audio: FloatArray, all: List<Segment>) {
        assertTrue(all.isNotEmpty())
        val first = (all.first().startTime * sampleRate).roundToInt()
        var offset = first
        for (segment in all) {
            assertEquals(offset, (segment.startTime * sampleRate).roundToInt())
            val end = (segment.endTime * sampleRate).roundToInt()
            assertEquals(end - offset, segment.samples.size)
            assertArrayEquals(audio.copyOfRange(offset, end), segment.samples, 0f)
            offset = end
        }
        assertEquals(audio.size, offset)
        assertEquals(audio.size - first, all.sumOf { it.samples.size })
    }

    @Test fun lookbackCutsAtQuietNotchAndKeepsEverySample() {
        val audio = input(14, notch = true)
        val (emitted, tail) = segments(audio, interview = true)
        assertEquals(1, emitted.size)
        assertEquals(10.15, emitted.first().endTime, 0.15)
        assertConserved(audio, emitted + tail)
    }

    @Test fun longContinuousSpeechCutsBetweenSixAndTwelveSeconds() {
        val audio = input(30)
        val (emitted, tail) = segments(audio, interview = true)
        assertTrue(emitted.size >= 2)
        assertTrue(emitted.all { it.samples.size in 96000..192000 })
        assertConserved(audio, emitted + tail)
    }

    @Test fun defaultModeStillHardCutsAtFifteenSeconds() {
        val (emitted, _) = segments(input(30), interview = false)
        assertTrue(emitted.isNotEmpty())
        assertEquals(14.980, emitted.first().endTime - emitted.first().startTime, 0.00001)
    }

    @Test fun normalSilenceCutTakesPriority() {
        val audio = input(10) + FloatArray(2 * sampleRate)
        val (emitted, _) = segments(audio, interview = true)
        assertEquals(1, emitted.size)
        assertEquals(12.0, emitted.single().endTime, 0.00001)
    }

    @Test fun detectsRepeatedHallucinationExamples() {
        for (text in listOf(
            "我听见你声音，我知道你爱我，我知道你爱我，我知道你爱我，我知道你爱我，我知道你爱我",
            "你你你你你你你你你。", "I love you. I love you.", "是吗？是吗？是吗？",
            "开头甲乙甲乙甲乙结尾上下",
        )) assertTrue(text, isRepeatHallucination(text))
    }

    @Test fun keepsNormalAndSilenceExamples() {
        for (text in listOf(
            "你好，请问从北京南站到上海虹桥的高铁二等座票价是五百五十三元吗？",
            "I booked two rooms at the Paris Milton for three nights under David Chin.",
            "谢谢。", "嗯。", "", "/sil", "/sil /SIL。", "甲乙甲乙甲乙这句话不构成半串",
        )) assertFalse(text, isRepeatHallucination(text))
    }

    @Test fun onlyOverlappingRepetitionSkipsTranslationAndWritesImmediately() = runBlocking {
        val repeated = "I love you. I love you."
        val interval = TtsInterval(2.0, null)
        for ((enabled, start, end, blocked) in listOf(
            EchoCase(true, 1.0, 2.0001, true),
            EchoCase(true, 1.0, 2.0, false),
            EchoCase(false, 1.0, 2.0001, false),
        )) {
            val fields = Array(29) { "" }.apply { this[5] = repeated }
            val subtitles = mutableListOf<Pair<String, String>>()
            val queued = mutableListOf<TtsRequest>()
            val csv = mutableListOf<String>()
            val failures = mutableListOf<String>()
            var translations = 0
            val overlap = ttsOverlapSeconds(start, end, listOf(interval), 3.0)
            val request = routeRecognizedText(fields, enabled, overlap, { original, translated ->
                subtitles.add(original to translated)
            }) {
                translations++
                TtsRequest("我爱你。", Locale.SIMPLIFIED_CHINESE)
            }
            if (request != null) queued.add(request) else {
                finishImmediateRow(fields, { failures.add(it) }, { csv.add(csvLine(*it)) })
            }
            assertTrue(failures.isEmpty())
            if (blocked) {
                assertEquals(0, translations)
                assertTrue(queued.isEmpty())
                assertEquals(listOf(repeated to "疑似回声"), subtitles)
                val row = csv.single().trimEnd().split(',')
                assertEquals(29, row.size)
                assertEquals(repeated, row[5])
                assertEquals("echo_suspect", row[17])
                assertEquals(listOf("", ""), row.takeLast(2))
            } else {
                assertEquals(1, translations)
                assertEquals("我爱你。", queued.single().text)
                assertTrue(csv.isEmpty())
                assertTrue(subtitles.isEmpty())
            }
        }
    }

    private data class EchoCase(val enabled: Boolean, val start: Double, val end: Double, val blocked: Boolean)
}
