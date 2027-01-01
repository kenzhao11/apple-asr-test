package com.kenzhao.facetranslate.test

import kotlin.math.*

private const val INTERVIEW_MIN_S = 6.0
private const val INTERVIEW_MAX_S = 12.0
private const val INTERVIEW_WINDOW_MS = 300

data class Segment(
    val samples: FloatArray,
    val startTime: Double,
    val endTime: Double,
    val tooShort: Boolean,
    val noiseFloorDb: Double = Double.NaN,
)

class SegmenterCore {
    var interviewCut = false
    var elapsedSamples = 0L
        private set
    private val noiseFrames = mutableListOf<Double>()
    private val preRoll = ArrayDeque<Float>()
    private val active = ArrayList<Float>()
    private var opened = false
    private var openedNoiseFloor = Double.NaN
    private var highFrames = 0
    private var startTime = 0.0
    private var lastVoicedEnd = 0.0
    private var silenceStart: Double? = null
    private val referenceBins = IntArray(241)
    private var referenceFrameCount = 0
    private var voicedRun = 0
    private val voiceMarginDb = 30.0
    private val voicedRunRequired = 3
    private var warmupCount = 0
    private var noiseReady = false
    private var paused = false
    private val frameSize = 320
    private val preRollSize = 7_360
    private val maxSize = 240_000
    private val activeFrameHistory = ArrayDeque<Double>()

    fun reset() {
        elapsedSamples = 0
        noiseFrames.clear()
        preRoll.clear()
        active.clear()
        opened = false
        highFrames = 0
        startTime = 0.0
        lastVoicedEnd = 0.0
        silenceStart = null
        referenceBins.fill(0)
        referenceFrameCount = 0
        voicedRun = 0
        activeFrameHistory.clear()
        warmupCount = 0
        noiseReady = false
        paused = false
    }
    fun pause() {
        paused = true
        preRoll.clear()
        active.clear()
        opened = false
        highFrames = 0
        silenceStart = null
        activeFrameHistory.clear()
        referenceBins.fill(0)
        referenceFrameCount = 0
        voicedRun = 0
    }
    fun resume() {
        paused = false
        preRoll.clear()
        active.clear()
        opened = false
        highFrames = 0
        silenceStart = null
        activeFrameHistory.clear()
        referenceBins.fill(0)
        referenceFrameCount = 0
        voicedRun = 0
    }

    fun ingest(input: FloatArray, silenceMs: Int): List<Segment> {
        val result = mutableListOf<Segment>()
        var offset = 0
        while (offset < input.size) {
            val n = min(frameSize, input.size - offset)
            val frame = input.copyOfRange(offset, offset + n)
            offset += n
            elapsedSamples += n
            val frameStart = (elapsedSamples - n) / 16000.0
            val frameEnd = elapsedSamples / 16000.0
            if (paused) continue
            var sum = 0.0
            for (sample in frame) sum += (sample * sample).toDouble()
            val rms = sqrt(sum / max(1, n))
            val db = 20 * log10(max(rms, 0.00001))
            if (!opened) {
                if (!noiseReady) {
                    noiseFrames.add(db)
                    warmupCount++
                    if (warmupCount >= 50) noiseReady = true
                } else if (db < noiseFloor + 6) addNoise(db)
                preRoll.addAll(frame.toList())
                while (preRoll.size > preRollSize) preRoll.removeFirst()
                if (db >= noiseFloor + 10) {
                    highFrames++
                    activeFrameHistory.addLast(db)
                    while (activeFrameHistory.size > 8) activeFrameHistory.removeFirst()
                    if (highFrames >= 8) {
                        opened = true
                        openedNoiseFloor = noiseFloor
                        referenceBins.fill(0)
                        referenceFrameCount = 0
                        voicedRun = 0
                        activeFrameHistory.forEach(::addReference)
                        active.addAll(preRoll)
                        startTime = max(0.0, frameEnd - preRoll.size / 16000.0)
                        preRoll.clear()
                        lastVoicedEnd = frameEnd
                        silenceStart = null
                    }
                } else {
                    highFrames = 0
                    activeFrameHistory.clear()
                }
                continue
            }
            active.addAll(frame.toList())
            addReference(db)
            val voiced = db >= max(noiseFloor + 6, referenceLevel - voiceMarginDb)
            if (voiced) voicedRun++ else voicedRun = 0
            if (voicedRun >= voicedRunRequired) {
                lastVoicedEnd = frameEnd
                silenceStart = null
            } else if (silenceStart == null) silenceStart = frameStart
            if (frameEnd - lastVoicedEnd >= silenceMs / 1000.0) {
                result += finish(lastVoicedEnd)
                continue
            }
            if (interviewCut && active.size >= (INTERVIEW_MAX_S * 16000).toInt()) {
                result += cutAtQuietWindow()
            } else if (active.size >= maxSize) result += finish(frameStart)
        }
        return result
    }

    fun finishPending(): List<Segment> = if (opened && active.isNotEmpty()) {
        val end = if (interviewCut) elapsedSamples / 16000.0 else lastVoicedEnd
        listOf(finish(end))
    } else emptyList()

    private fun cutAtQuietWindow(): Segment {
        val firstSample = (INTERVIEW_MIN_S * 16000).toInt()
        val lastSample = (INTERVIEW_MAX_S * 16000).toInt()
        val windowFrames = INTERVIEW_WINDOW_MS * 16 / frameSize
        val levels = DoubleArray((lastSample - firstSample) / frameSize) { index ->
            val offset = firstSample + index * frameSize
            var energy = 0.0
            for (sample in offset until offset + frameSize) energy += (active[sample] * active[sample]).toDouble()
            20.0 * log10(max(sqrt(energy / frameSize), 0.00001))
        }
        var quietest = 0
        var lowest = Double.POSITIVE_INFINITY
        for (start in 0..levels.size - windowFrames) {
            var total = 0.0
            for (index in start until start + windowFrames) total += levels[index]
            if (total < lowest) {
                lowest = total
                quietest = start
            }
        }
        val cut = firstSample + quietest * frameSize + windowFrames * frameSize / 2
        val cutTime = ((startTime * 16000).roundToLong() + cut) / 16000.0
        val output = Segment(FloatArray(cut) { active[it] }, startTime, cutTime, false, openedNoiseFloor)
        active.subList(0, cut).clear()
        startTime = cutTime
        lastVoicedEnd = max(lastVoicedEnd, cutTime)
        return output
    }
    private val referenceLevel: Double
        get() {
            if (referenceFrameCount == 0) return -50.0
            val target = ceil(referenceFrameCount * 0.95).toInt()
            var total = 0
            for (index in referenceBins.indices) {
                total += referenceBins[index]
                if (total >= target) return index * 0.5 - 120
            }
            return 0.0
        }
    private fun addReference(db: Double) {
        val index = min(240, max(0, ((db + 120) * 2).roundToInt()))
        referenceBins[index]++
        referenceFrameCount++
    }
    private val noiseFloor: Double
        get() {
            if (noiseFrames.isEmpty()) return -50.0
            val sorted = noiseFrames.sorted()
            return sorted[min(sorted.size - 1, sorted.size / 5)]
        }
    private fun addNoise(value: Double) {
        noiseFrames.add(value)
        if (noiseFrames.size > 150) noiseFrames.removeAt(0)
    }
    private fun finish(end: Double): Segment {
        val samples = active.toFloatArray()
        val trailing = max(0, ((samples.size / 16000.0 - max(0.0, end - startTime)) * 16000).toInt())
        val trimmed = if (trailing > 0 && trailing < samples.size) samples.copyOf(samples.size - trailing) else samples
        val duration = max(0.0, end - startTime)
        val output = Segment(trimmed, startTime, end, duration < 0.3, openedNoiseFloor)
        opened = false
        openedNoiseFloor = Double.NaN
        active.clear()
        preRoll.clear()
        highFrames = 0
        silenceStart = null
        startTime = 0.0
        referenceBins.fill(0)
        referenceFrameCount = 0
        voicedRun = 0
        openedNoiseFloor = Double.NaN
        return output
    }
}
