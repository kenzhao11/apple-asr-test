package com.kenzhao.facetranslate.test

import java.util.Locale
import kotlin.math.ceil
import kotlin.math.log10
import kotlin.math.sqrt

const val E2E_HEADER = "id,wav,mic_mode,silence_ms,lang,asr_text,tr_text,seg_audio_s,queue_wait_s,asr_s,tr_first_s,tr_full_s,tts_start_s,e2e_text_s,e2e_first_char_s,e2e_voice_s,mem_mb,error,wall_end_s,audio_clock_s,seg_peak,seg_p95_db,noise_floor_db"
const val CSV_HEADER = "$E2E_HEADER,seg_start_wall_s,tts_overlap_s,tts_route,keep_listening"

fun shouldPauseForTts(keepListening: Boolean) = !keepListening

const val REALTIME_CSV_HEADER = "$CSV_HEADER,tts_rate,tts_backlog"
const val CATCH_UP_TTS_RATE = 1.2f
const val MAX_TTS_RATE = 1.4f

fun ttsRate(backlog: Int): Float = when {
    backlog >= 2 -> MAX_TTS_RATE
    backlog == 1 -> CATCH_UP_TTS_RATE
    else -> 1.0f
}

fun ttsTimeoutMs(text: String): Long = maxOf(30_000L, 10_000L + 400L * text.codePointCount(0, text.length))

internal class EvidenceCsvWriter(private val append: (String) -> Unit, private val onError: (String) -> Unit) {
    fun write(line: String) {
        try {
            append(line)
        } catch (error: Exception) {
            onError("csv write failed: $error")
        }
    }
}

internal fun ttsOverlapSeconds(start: Double?, end: Double?, intervals: List<TtsInterval>, elapsed: Double): Double? =
    overlapSeconds(start, end, intervals.mapNotNull { interval ->
        interval.start?.let { it to (interval.end ?: elapsed) }
    })

internal fun applyQueuedVoice(fields: Array<String>, spoken: Spoken, segmentEnd: Double, rate: Float, backlog: Int) {
    fields[12] = spoken.start?.minus(spoken.call)?.seconds().orEmpty()
    fields[15] = spoken.start?.minus(segmentEnd)?.seconds().orEmpty()
    fields[27] = if (spoken.start == null) "" else rate.toString()
    fields[28] = backlog.toString()
    if (spoken.error.isNotEmpty()) fields[17] = appendError(fields[17], spoken.error)
}

fun overlapSeconds(start: Double?, end: Double?, intervals: List<Pair<Double, Double>>): Double? {
    if (start == null || end == null) return null
    if (end <= start) return 0.0
    return intervals.sumOf { (voiceStart, voiceEnd) ->
        (minOf(end, voiceEnd) - maxOf(start, voiceStart)).coerceAtLeast(0.0)
    }
}

fun e2eEnd(sessionStart: Double, wall: Double?, audioEnd: Double): Pair<Double, Boolean> =
    if (wall == null) sessionStart + audioEnd to true else sessionStart + wall to false

fun isSilenceText(text: String): Boolean {
    val normalized = text.trim().lowercase(Locale.ROOT)
    if (normalized.replace(Regex("[\\p{P}\\p{S}\\s]"), "").isEmpty()) return true
    return Regex("[\\s\\p{P}\\p{S}]*(?:/\\s*sil|sil)(?:[\\s\\p{P}\\p{S}]+(?:/\\s*sil|sil))*[\\s\\p{P}\\p{S}]*")
        .matches(normalized)
}

private val repeatSeparators = Regex("""[\p{P}\p{Z}\s]""")
internal const val ECHO_SUSPECT = "echo_suspect"
private const val ECHO_SUBTITLE = "疑似回声"

fun isRepeatHallucination(text: String): Boolean {
    if (isSilenceText(text)) return false
    val symbols = text.lowercase(Locale.ROOT).replace(repeatSeparators, "").codePoints().toArray()
    val length = symbols.size
    for (unit in 2..minOf(20, length / 2)) {
        if (length % unit == 0 && (unit until length).all { symbols[it] == symbols[it % unit] }) return true
    }
    val minimumCoverage = length / 2 + length % 2
    for (unit in 1..minOf(12, length / 3)) {
        val requiredCopies = maxOf(3, (minimumCoverage + unit - 1) / unit)
        val repeatedLength = unit * requiredCopies
        var matching = 0
        for (index in unit until length) {
            matching = if (symbols[index] == symbols[index - unit]) matching + 1 else 0
            if (matching >= repeatedLength - unit) return true
        }
    }
    return false
}

internal suspend fun routeRecognizedText(
    fields: Array<String>,
    keepListening: Boolean,
    overlapSeconds: Double?,
    showSubtitles: (String, String) -> Unit,
    translate: suspend () -> TtsRequest?,
): TtsRequest? {
    val text = fields[5]
    when {
        text.isBlank() -> fields[17] = "empty_asr"
        isSilenceText(text) -> fields[17] = "silence_token"
        keepListening && (overlapSeconds ?: 0.0) > 0.0 && isRepeatHallucination(text) -> {
            fields[17] = ECHO_SUSPECT
            showSubtitles(text, ECHO_SUBTITLE)
        }
        else -> return translate()
    }
    return null
}

internal fun finishImmediateRow(fields: Array<String>, fail: (String) -> Unit, write: (Array<String>) -> Unit) {
    val error = fields[17]
    if (error.isNotEmpty() && error !in nonFailingAsrStatuses && !error.split(';').contains("e2e_clock_fallback")) {
        fail(error)
    }
    write(fields)
}

private val nonFailingAsrStatuses = setOf("empty_asr", "silence_token", ECHO_SUSPECT)

data class SegmentFeatures(val peak: Double, val p95Db: Double)

fun segmentFeatures(samples: FloatArray): SegmentFeatures {
    var peak = 0.0
    for (sample in samples) peak = maxOf(peak, kotlin.math.abs(sample.toDouble()))
    val levels = samples.asList().chunked(320).filter { it.size == 320 }.map { frame ->
        var energy = 0.0
        for (sample in frame) energy += sample.toDouble() * sample
        20.0 * log10(maxOf(sqrt(energy / 320), 1e-5))
    }.sorted()
    val p95 = if (levels.isEmpty()) Double.NaN else levels[(ceil(0.95 * levels.size).toInt() - 1).coerceIn(levels.indices)]
    return SegmentFeatures(peak, p95)
}

fun diagnosticNumber(value: Double): String = if (value.isNaN()) "" else String.format(Locale.US, "%.3f", value)

fun appendError(current: String, next: String): String =
    if (current.isEmpty()) next else "$current;$next"
