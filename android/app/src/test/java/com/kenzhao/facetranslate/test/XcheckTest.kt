package com.kenzhao.facetranslate.test

import java.util.Locale
import java.io.File
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class XcheckTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun scoresS20TranscriptsByCodePointFrequency() {
        val cases = listOf(
            Triple("明天惠州的天气怎么样？", "明天惠州的天气怎么样", 1.000),
            Triple("你不是说你不想去吗？", "嗯", 0.000),
            Triple("26800美元，这单请先付30%定金。对不起，这个样品有划痕。", "两万六千八百美元这单请先付百分之三十定金对不起这个样子有划痕", 0.692),
            Triple("入住三晚，每晚420元，还睡吗？", "入住三晚每晚四百二十元还睡吗", 0.769),
            Triple("Excuse me, does this bus go to Times Square or do I need to transfer at Central Station?",
                "EXCUSE ME DOES THIS BUS GO TO TIME SQUARE OR DO I NEED TO TRANSFER AT CENTRAL STATION", 0.986),
            Triple("有一天，我变红，你在我的梦里留下，那最幸福的画面。", "只有一天美后你在不到 I JUST NY", 0.238),
            Triple("the", "嗯嗯", 0.000),
            Triple("こんにちは。", "我就", 0.000),
            Triple("任意", "", 0.000),
            Triple("", "任意", 1.000),
            Triple("𠀀𠀀你。", "你𠀀💬", 2.0 / 3),
        )
        for ((nano, sv, expected) in cases) assertEquals(nano, expected, xcheckScore(nano, sv), 0.001)
    }

    @Test fun recognizesOnlyTheRequestedFillers() {
        for (text in listOf("嗯。", "啊。", "嗯嗯", "呃，", "额 唔 噢 哦")) assertTrue(text, isFillerOnly(text))
        for (text in listOf("嗯，就是说你你你", "嘘。", "好的", "", "/sil")) assertFalse(text, isFillerOnly(text))
    }

    @Test fun rejectsBelowThresholdEvenWithoutTtsOverlap() = runBlocking {
        val result = route("你不是说你不想去吗？", crossCheck = { "嗯" })
        assertNull(result.request)
        assertEquals(0, result.translations)
        assertEquals("xcheck_reject", result.fields[17])
        assertEquals("嗯", result.fields[29])
        assertEquals("0.000", result.fields[30])
        assertEquals("疑似幻觉（未朗读）", result.subtitle)
        assertTrue(result.failures.isEmpty())
        assertEquals(result.fields.toList(), result.written)
        assertEquals(listOf("", ""), result.fields.slice(27..28))
    }

    @Test fun routesAtThresholdAndWritesSenseVoiceEvidence() = runBlocking {
        val result = route("一二三四五", crossCheck = { "二一" })
        assertEquals(TtsRequest("translation", Locale.US), result.request)
        assertEquals(1, result.translations)
        assertEquals("", result.fields[17])
        assertEquals("二一", result.fields[29])
        assertEquals("0.400", result.fields[30])
        assertTrue(result.fields[31].matches(Regex("[0-9]+[.][0-9]{3}")))
    }

    @Test fun skipsSenseVoiceForEarlyExitsAndUsesExistingEchoPrecedence() = runBlocking {
        for ((text, expected) in listOf("" to "empty_asr", "/sil" to "silence_token", "嗯。" to "filler",
            "啊啊啊啊" to "echo_suspect")) {
            val result = route(text, overlap = 1.0, crossCheck = { throw AssertionError("unexpected SenseVoice") })
            assertNull(result.request)
            assertEquals(0, result.translations)
            assertEquals(expected, result.fields[17])
            assertEquals(listOf("", "", ""), result.fields.slice(29..31))
            assertTrue(result.failures.isEmpty())
            if (expected == "filler") assertEquals("语气词（不朗读）", result.subtitle)
        }
    }

    @Test fun missingOrThrowingSenseVoiceTranslatesAndKeepsWarning() = runBlocking {
        val missing = route("你好", crossCheck = { null })
        val throwing = route("你好", crossCheck = { error("recognizer") })
        for ((result, warning) in listOf(missing to "xcheck_off", throwing to "xcheck_error")) {
            assertEquals(warning, result.fields[17])
            assertEquals(1, result.translations)
            assertNotNull(result.request)
            assertTrue(result.failures.isEmpty())
            assertEquals(listOf("", "", ""), result.fields.slice(29..31))
        }
        val failedTranslation = route("你好", crossCheck = { null }, translationError = "translation_error")
        assertEquals("translation_error;xcheck_off", failedTranslation.fields[17])
        assertEquals(listOf(failedTranslation.fields[17]), failedTranslation.failures)
    }

    @Test fun realtimeCsvWidthMatchesBothHeadersAndDefaultHasNoFilter() = runBlocking {
        assertEquals(29, REALTIME_CSV_HEADER.split(',').size)
        assertEquals(32, XCHECK_CSV_HEADER.split(',').size)
        assertTrue(XCHECK_CSV_HEADER.endsWith(",xcheck_text,xcheck_score,xcheck_s"))
        val default = route("嗯。", keepListening = false)
        assertEquals(1, default.translations)
        assertEquals("", default.fields[17])
        assertEquals(27, csvLine(*default.fields).trimEnd().split(',').size)
        assertEquals(27, realtimeCsvHeader(false).split(',').size)
        val enabled = route("嗯。", crossCheck = { throw AssertionError("unexpected SenseVoice") })
        assertEquals(32, csvLine(*enabled.fields).trimEnd().split(',').size)
        assertEquals(XCHECK_CSV_HEADER, realtimeCsvHeader(true))
    }

    @Test fun batchSortsWavsRecordsDecisionsAndContinuesAfterBadFile() = runBlocking {
        val input = folder.newFolder()
        val output = folder.newFile("result.csv")
        writeWav(input.resolve("c.wav"), floatArrayOf(0.5f))
        writeWav(input.resolve("a.WAV"), floatArrayOf(0.25f))
        input.resolve("b.wav").writeText("invalid")
        input.resolve("labels.csv").writeText("ignore")
        val events = mutableListOf<String>()
        fun engine(name: String, result: (Float) -> String) = object : AsrEngine {
            override fun load() { events += "$name load" }
            override fun unload() { events += "$name unload" }
            override fun recognize(samples: FloatArray, sampleRate: Int): String {
                assertEquals(16000, sampleRate)
                events += "$name "+ samples.single()
                return result(samples.single())
            }
        }
        val nano = engine("nano") { if (it == 0.25f) "你好" else "the" }
        val sv = engine("sv") { if (it == 0.25f) "你好" else if (it == 0.5f) "嗯" else "/sil" }
        runXcheckBatch(xcheckWavFiles(input), output, nano, sv) { index, total, file ->
            events += "$index/$total " + file.name
        }
        val rows = output.readLines()
        assertEquals("file,nano_text,sv_text,score,decision,nano_s,sv_s,error", rows[0])
        assertEquals(4, rows.size)
        assertEquals(listOf("a.WAV", "你好", "你好", "1.000", "keep"), rows[1].split(',').take(5))
        assertEquals("b.wav,,,,,,,unsupported_format", rows[2])
        assertEquals(listOf("c.wav", "the", "嗯", "0.000", "xcheck_reject"), rows[3].split(',').take(5))
        assertEquals(listOf("nano load", "sv load", "1/3 a.WAV", "nano 0.25", "sv 0.25", "2/3 b.wav",
            "3/3 c.wav", "nano 0.5", "sv 0.5", "sv unload", "nano unload"), events)
    }

    @Test fun batchUsesSenseVoiceToResolveNanoSilenceAndFiller() {
        assertEquals("filler", xcheckBatchDecision("/sil", "嗯。"))
        assertEquals("filler", xcheckBatchDecision("/sil", "啊"))
        assertEquals("xcheck_reject", xcheckBatchDecision("/sil", "有词"))
        assertEquals("silence", xcheckBatchDecision("/sil", "/sil"))
        assertEquals("empty", xcheckBatchDecision("", "嗯"))
        assertEquals("keep", xcheckBatchDecision("普通句子", "普通句子"))
    }

    @Test fun routesEveryRecordedS20ComparisonAtTheRequiredThreshold() {
        val labels = File("C:/Users/kenzh/hark_tasks/xcheck/labels.csv")
        if (!labels.isFile) return
        val rows = labels.readLines(Charsets.UTF_8).drop(1).map(::parseCsvRow)
        assertEquals(146, rows.size)
        var keepFalseDrops = 0
        var hallucinationLeaks = 0
        val uniqueExpectations = rows.map { it[1] }.toSet()
        assertEquals(setOf("keep", "drop", "unknown", "silence"), uniqueExpectations)
        for (row in rows) {
            val fields = row
            val expected = fields[1]
            if (expected == "silence") continue
            val nano = fields[2]
            val sv = fields[3]
            val decision = when {
                nano.isBlank() -> "empty"
                isSilenceText(nano) -> "silence"
                isFillerOnly(nano) -> "filler"
                xcheckScore(nano, sv) < XCHECK_MIN_SCORE -> "xcheck_reject"
                else -> "keep"
            }
            if (expected == "keep" && decision != "keep") keepFalseDrops++
            if (expected == "drop" && decision !in setOf("filler", "xcheck_reject")) hallucinationLeaks++
        }
        assertEquals(0, keepFalseDrops)
        assertEquals(0, hallucinationLeaks)
    }

    private fun parseCsvRow(line: String): List<String> {
        val values = mutableListOf<String>()
        val value = StringBuilder()
        var quoted = false
        var index = 0
        while (index < line.length) {
            val character = line[index]
            when {
                character == '"' && quoted && index + 1 < line.length && line[index + 1] == '"' -> {
                    value.append('"')
                    index++
                }
                character == '"' -> quoted = !quoted
                character == ',' && !quoted -> {
                    values += value.toString()
                    value.setLength(0)
                }
                else -> value.append(character)
            }
            index++
        }
        values += value.toString()
        return values
    }

    private data class Routed(val fields: Array<String>, val request: TtsRequest?, val translations: Int,
        val subtitle: String, val written: List<String>, val failures: List<String>)

    private suspend fun route(
        text: String,
        overlap: Double = 0.0,
        keepListening: Boolean = true,
        crossCheck: (suspend () -> String?)? = null,
        translationError: String = "",
    ): Routed {
        val fields = realtimeCsvFields(keepListening)
        fields[5] = text
        var translations = 0
        var subtitle = ""
        val request = routeRecognizedText(fields, keepListening, overlap, { original, label ->
            assertEquals(text, original)
            subtitle = label
        }, crossCheck) {
            translations++
            fields[17] = translationError
            if (translationError.isEmpty() && keepListening) TtsRequest("translation", Locale.US) else null
        }
        val failures = mutableListOf<String>()
        var written = emptyList<String>()
        if (request == null) finishImmediateRow(fields, { failures += it }, { written = it.toList() })
        return Routed(fields, request, translations, subtitle, written, failures)
    }
}
