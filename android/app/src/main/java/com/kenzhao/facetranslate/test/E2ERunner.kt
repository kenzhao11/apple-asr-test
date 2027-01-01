package com.kenzhao.facetranslate.test

import android.view.WindowManager
import android.media.AudioManager
import androidx.compose.runtime.*
import java.io.File
import java.util.Locale
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import java.util.concurrent.ConcurrentHashMap

private const val HEADER = CSV_HEADER

class E2ERunner(private val activity: MainActivity, private val scope: CoroutineScope) {
    var mode by mutableStateOf("measurement")
    var silence by mutableIntStateOf(1000)
    var relay by mutableStateOf("http://192.168.0.4:8766/tr")
    var readAloud by mutableStateOf(true)
    var keepListening by mutableStateOf(false)
    var ttsRoute by mutableStateOf("媒体")
    var running by mutableStateOf(false)
    var processing by mutableStateOf(false)
    var speechTesting by mutableStateOf(false)
    val busy get() = running || processing || speechTesting
    var status by mutableStateOf("未开始")
    var transcript by mutableStateOf("")
    var translation by mutableStateOf("")
    var log by mutableStateOf("")
    val rows = mutableStateListOf<String>()
    private val speech = Speech(activity, ::record)
    private val engine: AsrEngine = SherpaAsrEngine(activity, DEFAULT_ENGINE)
    private val core = SegmenterCore()
    private var input: Job? = null
    private var pending: Job? = null
    private lateinit var model: Deferred<Result<Unit>>
    private var sessionStart = 0.0
    private var lastReport = 0.0
    private val wallClockByAudioSample = java.util.TreeMap<Long, Double>()
    private var id = 0
    private var tag = ""
    private lateinit var directory: File
    private lateinit var csv: File
    private lateinit var zip: File
    var canUpload by mutableStateOf(false)
    private var failure = ""
    private val ttsIntervals = mutableListOf<Pair<Double, Double>>()
    private var rawWriter: Pcm16WavWriter? = null
    private var originalAudioMode = AudioManager.MODE_NORMAL
    private var originalSpeakerOn = false
    private var routedThisSession = false
    private var speaking: TtsQueue? = null
    private val spokenResults = ConcurrentHashMap<Int, CompletableDeferred<Spoken>>()
    private var csvRows: Channel<CompletableDeferred<Deferred<Array<String>>>>? = null
    private var csvWriter: Job? = null

    private fun record(message: String) { log += "$message\n" }
    fun fail(message: String) {
        failure = message
        status = message
        record(message)
    }

    fun start(files: Boolean) {
        if (busy) return
        log = ""
        failure = ""
        tag = "e2e5_android_" + (if (files) "file_" else "") + timestamp()
        directory = File(activity.filesDir, tag)
        csv = File(activity.filesDir, "$tag.csv")
        zip = File(activity.filesDir, "$tag.zip")
        canUpload = false
        try {
            check(directory.mkdir()) { "结果目录创建失败 $directory" }
            csv.writeText((if (keepListening) REALTIME_CSV_HEADER else HEADER) + "\n")
        } catch (e: Exception) {
            fail(e.toString())
            return
        }
        core.reset()
        id = 0
        pending = null
        sessionStart = 0.0
        lastReport = 0.0
        wallClockByAudioSample.clear()
        rows.clear()
        spokenResults.clear()
        speaking = if (keepListening) TtsQueue(scope, ::speakQueued) else null
        csvRows = Channel(Channel.UNLIMITED)
        csvWriter = scope.launch {
            for (row in checkNotNull(csvRows)) {
                val fields = row.await().await()
                csv.appendText(csvLine(*fields) + "\n")
                displayRow(fields)
            }
        }
        ttsIntervals.clear()
        speech.setRoute(ttsRoute)
        transcript = ""
        translation = ""
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val audioManager = activity.getSystemService(AudioManager::class.java)
        originalAudioMode = audioManager.mode
        originalSpeakerOn = audioManager.isSpeakerphoneOn
        routedThisSession = ttsRoute == "通话"
        if (routedThisSession) {
            audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
            audioManager.isSpeakerphoneOn = true
            record("tts_route=通话 communication_device_api=legacy_speakerphone isSpeakerphoneOn=${audioManager.isSpeakerphoneOn}")
        } else record("tts_route=媒体 audio_mode=${audioManager.mode} speaker_on=${audioManager.isSpeakerphoneOn}")
        if (!files) {
            try {
                rawWriter = Pcm16WavWriter(File(directory, "session_raw.wav")) { message ->
                    activity.runOnUiThread { record(message) }
                }
            }
            catch (e: Exception) { rawWriter = null; record("session_raw.wav open failed: $e") }
        } else rawWriter = null
        running = true
        status = "加载 $DEFAULT_ENGINE 模型"
        model = scope.async(Dispatchers.IO) { runCatching { engine.load() } }
        input = scope.launch {
            try {
                if (files) feedRecordedFiles() else capture(mode, ::record, ::accept, rawWriter,
                    { "audio_mode=${audioManager.mode} speaker_on=${audioManager.isSpeakerphoneOn} music_volume=${audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)} voice_call_volume=${audioManager.getStreamVolume(AudioManager.STREAM_VOICE_CALL)}" },
                    ttsRoute, keepListening)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                fail(e.toString())
            } finally {
                try { rawWriter?.close() } catch (e: Exception) { record("session_raw.wav close failed: $e") }
                rawWriter = null
                restoreRoute()
                if (running) stop()
            }
        }
        val loading = model
        scope.launch {
            val result = loading.await()
            if (model !== loading || !running) return@launch
            val error = result.exceptionOrNull()
            if (error != null) {
                fail("模型加载失败 $error")
                stop()
            } else status = if (files) "录音文件测试中" else "收音中（$mode，静音${silence}ms）"
        }
    }

    private suspend fun feedRecordedFiles() {
        record("file_test_start")
        val noise = Noise()
        fun background(count: Int) = noise.generate(count, scale = 1.7320508)
        suspend fun feed(samples: FloatArray) {
            for (offset in samples.indices step 1600) {
                delay(100)
                accept(samples.copyOfRange(offset, minOf(offset + 1600, samples.size)), now())
            }
        }
        feed(background(24000))
        for (name in listOf("zh_01", "en_01", "zh_02", "en_02", "zh_03", "en_03")) {
            val samples = try {
                withContext(Dispatchers.IO) { activity.readRecording("1m/$name.wav") }
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                fail("file_test_read_error $name $e")
                continue
            }
            record("file_test_feed $name.wav ${(samples.size / 16000.0).seconds()}s")
            feed(background(32000) + samples + background(32000))
            // accept runs synchronously on Main, so the last block has already been consumed.
            pending?.join()
            delay(500)
        }
        record("file_test_complete")
    }

    private fun accept(samples: FloatArray, wall: Double) {
        if (!running) return
        if (sessionStart == 0.0) {
            sessionStart = wall
            lastReport = wall
        }
        val inputCount = core.elapsedSamples + samples.size
        val segments = core.ingest(samples, silence)
        wallClockByAudioSample[core.elapsedSamples] = wall - sessionStart
        if (wall - lastReport >= 10) {
            lastReport = wall
            record("audio_clock input=${(inputCount / 16000.0).seconds()}s output=${(core.elapsedSamples / 16000.0).seconds()}s wall=${(wall - sessionStart).seconds()}s")
        }
        segments.forEach(::enqueue)
    }

    private fun enqueue(segment: Segment) {
        val number = ++id
        val predecessor = pending
        val wall = wallClockByAudioSample.ceilingEntry(kotlin.math.round(segment.endTime * 16000).toLong())?.value
        val startWall = wallClockByAudioSample.ceilingEntry(kotlin.math.round(segment.startTime * 16000).toLong())?.value
        val output = CompletableDeferred<Deferred<Array<String>>>()
        checkNotNull(csvRows).trySend(output).getOrThrow()
        pending = scope.launch {
            val wav = File(directory, "$number.wav")
            var error = if (segment.tooShort) "too_short" else ""
            if (!segment.tooShort) {
                try {
                    withContext(Dispatchers.IO) { writeWav(wav, segment.samples) }
                } catch (e: Exception) {
                    ensureActive()
                    error = "wav_write: $e"
                }
            }
            val queued = now()
            predecessor?.join()
            try {
                process(number, wav, segment, queued, wall, startWall, error, output)
            } catch (e: Exception) {
                ensureActive()
                fail(e.toString())
            }
        }
    }

    private suspend fun process(number: Int, wav: File, segment: Segment, queued: Double, wall: Double?, startWall: Double?, initial: String, output: CompletableDeferred<Deferred<Array<String>>>) {
        val fields = Array(if (keepListening) 29 else 27) { "" }
        fields[0] = number.toString()
        fields[1] = if (segment.tooShort) "" else wav.name
        fields[2] = mode
        fields[3] = silence.toString()
        fields[7] = (segment.samples.size / 16000.0).seconds()
        fields[17] = initial
        val features = segmentFeatures(segment.samples)
        fields[20] = diagnosticNumber(features.peak)
        fields[21] = diagnosticNumber(features.p95Db)
        fields[22] = diagnosticNumber(segment.noiseFloorDb)
        fields[23] = startWall?.seconds().orEmpty()
        fields[24] = overlapSeconds(startWall, wall, ttsIntervals)?.let(::diagnosticNumber).orEmpty()
        fields[25] = ttsRoute
        fields[26] = if (keepListening) "1" else "0"
        if (initial.isEmpty()) {
            fields[8] = (now() - queued).seconds()
            fields[18] = wall?.seconds().orEmpty()
            fields[19] = segment.endTime.seconds()
            try {
                model.await().getOrThrow()
                val began = now()
                fields[5] = withContext(Dispatchers.IO) { engine.recognize(segment.samples, 16000) }
                fields[9] = (now() - began).seconds()
                fields[16] = pss().seconds()
                when {
                    fields[5].isBlank() -> fields[17] = "empty_asr"
                    isSilenceText(fields[5]) -> fields[17] = "silence_token"
                    else -> {
                        val (end, fallback) = e2eEnd(sessionStart, wall, segment.endTime)
                        translateAndSpeak(number, fields, end)
                        if (fallback) fields[17] = appendError(fields[17], "e2e_clock_fallback")
                    }
                }
            } catch (e: Throwable) {
                currentCoroutineContext().ensureActive()
                fields[17] = "asr_error: $e"
            }
        }
        if (fields[17].isNotEmpty() && fields[17] != "empty_asr" && fields[17] != "silence_token" && !fields[17].split(';').contains("e2e_clock_fallback")) fail(fields[17])
        val completion = spokenResults.remove(number)
        val row = if (completion == null) CompletableDeferred(fields) else scope.async {
            val spoken = completion.await()
            fields[12] = spoken.start?.minus(spoken.call)?.seconds().orEmpty()
            fields[15] = spoken.start?.minus(e2eEnd(sessionStart, wall, segment.endTime).first)?.seconds().orEmpty()
            fields[24] = overlapSeconds(fields[23].toDoubleOrNull(), fields[18].toDoubleOrNull(),
                synchronized(ttsIntervals) { ttsIntervals.toList() })?.let(::diagnosticNumber).orEmpty()
            if (spoken.error.isNotEmpty()) {
                fields[17] = appendError(fields[17], spoken.error)
                activity.runOnUiThread { fail(spoken.error) }
            }
            fields
        }
        output.complete(row)
    }

    private suspend fun translateAndSpeak(number: Int, fields: Array<String>, end: Double) {
        transcript = fields[5]
        translation = ""
        val chinese = transcript.count { it in '一'..'\u9fff' } * 10 >= transcript.count { !it.isWhitespace() } * 3
        fields[4] = if (chinese) "zh" else "en"
        val result = try {
            withContext(Dispatchers.IO) {
                translate(relay, fields[5], if (chinese) "英文" else "中文") { value ->
                    activity.runOnUiThread { translation = value }
                }
            }
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            fields[17] = "translation_error: $e"
            return
        }
        translation = result.text
        fields[6] = result.text
        fields[10] = result.first.seconds()
        fields[11] = result.full.seconds()
        val elapsed = now() - end
        fields[13] = elapsed.coerceAtLeast(0.0).seconds()
        fields[14] = (elapsed - result.full + result.first).coerceAtLeast(0.0).seconds()
        if (result.text.isBlank()) fields[17] = "empty_translation"
        else if (readAloud) {
            val pauseForTts = shouldPauseForTts(keepListening)
            if (!pauseForTts) {
                val completion = CompletableDeferred<Spoken>()
                spokenResults[number] = completion
                val queue = checkNotNull(speaking)
                queue.enqueue(TtsRequest(result.text, if (chinese) Locale.US else Locale.SIMPLIFIED_CHINESE)) { spoken, rate, backlog ->
                    fields[27] = rate.toString()
                    fields[28] = backlog.toString()
                    spoken.start?.let { start ->
                        synchronized(ttsIntervals) { ttsIntervals += (start - sessionStart) to ((spoken.end ?: now()) - sessionStart) }
                    }
                    completion.complete(spoken)
                }
                return
            }
            if (pauseForTts) core.pause()
            try {
                val voice = speech.say(result.text, if (chinese) Locale.US else Locale.SIMPLIFIED_CHINESE)
                fields[17] = voice.error
                voice.start?.let {
                    fields[12] = (it - voice.call).seconds()
                    fields[15] = (it - end).seconds()
                    synchronized(ttsIntervals) { ttsIntervals += (it - sessionStart) to ((voice.end ?: now()) - sessionStart) }
                }
            } finally {
                if (pauseForTts) {
                    delay(200)
                    core.resume()
                }
            }
        }
    }

    private suspend fun speakQueued(request: TtsRequest, rate: Float): Spoken =
        speech.say(request.text, request.locale, rate)

    private fun displayRow(fields: Array<String>) {
        rows.add(0, "#${fields[0]} · ${fields[4]} · seg_audio_s ${fields[7]} · e2e_voice_s ${fields[15]}\n原文：${fields[5]}\n译文：${fields[6]}\n${fields[17]}")
        if (rows.size > 20) rows.removeAt(20)
    }

    private fun restoreRoute() {
        if (routedThisSession) {
            val audioManager = activity.getSystemService(AudioManager::class.java)
            audioManager.isSpeakerphoneOn = originalSpeakerOn
            audioManager.mode = originalAudioMode
            record("tts_route restored audio_mode=${audioManager.mode} speaker_on=${audioManager.isSpeakerphoneOn}")
            routedThisSession = false
        }
    }

    fun stop() {
        if (!running) return
        processing = true
        running = false
        activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        status = "停止收音，处理队列…"
        restoreRoute()
        scope.launch {
            try {
                input?.cancelAndJoin()
                restoreRoute()
                core.finishPending().forEach(::enqueue)
                pending?.join()
                speaking?.drain()
                csvRows?.close()
                csvWriter?.join()
                model.await()
                withContext(Dispatchers.IO) {
                    engine.unload()
                    zipWavs(directory, zip)
                }
                canUpload = true
                status = failure.ifEmpty { "已停止，可上传 CSV 和 WAV ZIP" }
            } catch (e: Exception) {
                fail(e.toString())
            } finally {
                processing = false
            }
        }
    }

    fun speechTest() {
        if (busy) return
        speechTesting = true
        status = "朗读测试中"
        failure = ""
        scope.launch {
            try {
                for ((text, locale) in listOf("你好，这是朗读测试。" to Locale.SIMPLIFIED_CHINESE,
                    "Hello, this is a speech test." to Locale.US)) {
                    val result = speech.say(text, locale)
                    if (result.error.isNotEmpty()) fail(result.error)
                }
                status = failure.ifEmpty { "朗读测试完成" }
            } finally {
                speechTesting = false
            }
        }
    }

    fun uploadResults() {
        if (busy || !canUpload) return
        processing = true
        scope.launch {
            try {
                for (file in listOf(csv, zip)) {
                    status = "上传 ${file.name}"
                    withContext(Dispatchers.IO) { upload(tag, file.name, file.readBytes()) }
                }
                status = "上传完成 $tag"
            } catch (e: Exception) {
                fail(e.toString())
            } finally {
                processing = false
            }
        }
    }

    fun close() {
        speech.close()
        scope.coroutineContext.job.invokeOnCompletion { engine.unload() }
    }
}
