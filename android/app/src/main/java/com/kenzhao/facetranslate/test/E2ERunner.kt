package com.kenzhao.facetranslate.test

import android.view.WindowManager
import android.media.AudioManager
import android.media.AudioDeviceInfo
import android.os.Build
import androidx.compose.runtime.*
import java.io.File
import java.util.Locale
import kotlinx.coroutines.*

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
    private var xcheckEngine: AsrEngine? = null
    private var xcheckModel: Deferred<Boolean>? = null
    private var xcheckLoadFailed = false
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
    private val ttsIntervals = mutableListOf<TtsInterval>()
    private val ttsReferences = mutableListOf<TtsReference>()
    private var ttsReferenceSequence = 0
    private var rawWriter: Pcm16WavWriter? = null
    private var originalAudioMode = AudioManager.MODE_NORMAL
    private var originalSpeakerOn = false
    private var audioManagerForRoute: AudioManager? = null
    private var routedThisSession = false
    private var speaking: TtsQueue? = null
    private lateinit var evidenceCsvWriter: EvidenceCsvWriter

    private val logLock = Any()
    private fun record(message: String) { synchronized(logLock) { log = log + message + "\n" } }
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
            csv.writeText(realtimeCsvHeader(keepListening) + "\n")
            evidenceCsvWriter = EvidenceCsvWriter({ csv.appendText(it) }, ::fail)
        } catch (e: Exception) {
            fail(e.toString())
            return
        }
        core.reset()
        core.interviewCut = keepListening
        id = 0
        pending = null
        sessionStart = 0.0
        lastReport = 0.0
        wallClockByAudioSample.clear()
        rows.clear()
        speaking = if (keepListening) TtsQueue(scope, ::fail, ::speakQueued) else null
        ttsIntervals.clear()
        ttsReferences.clear()
        ttsReferenceSequence = 0
        record(sessionOptionsLine(mode, silence, readAloud, keepListening, ttsRoute))
        speech.setRoute(ttsRoute)
        transcript = ""
        translation = ""
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val audioManager = activity.getSystemService(AudioManager::class.java)
        audioManagerForRoute = audioManager
        originalAudioMode = audioManager.mode
        originalSpeakerOn = audioManager.isSpeakerphoneOn
        routedThisSession = ttsRoute == "通话"
        if (routedThisSession) {
            audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
            configureSpeakerRoute(audioManager)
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
        xcheckLoadFailed = false
        xcheckEngine = if (keepListening) SherpaAsrEngine(activity, "SV") else null
        xcheckModel = xcheckEngine?.let { sv ->
            scope.async {
                val result = withContext(Dispatchers.IO) { runCatching { sv.load() } }
                result.exceptionOrNull()?.let {
                    xcheckLoadFailed = true
                    record("xcheck_off: SenseVoice load failed: $it")
                    withContext(Dispatchers.IO) { runCatching { sv.unload() } }
                }
                result.isSuccess
            }
        }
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
                if (!keepListening) restoreRoute()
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
                process(number, wav, segment, queued, wall, startWall, error)
            } catch (e: Exception) {
                ensureActive()
                fail(e.toString())
                if (keepListening) {
                    xcheckModel?.await()
                    writeCsvRow(realtimeCsvFields(true).also {
                        it[0] = number.toString()
                        it[17] = "segment_error: $e"
                    })
                }
            }
        }
    }

    private suspend fun process(number: Int, wav: File, segment: Segment, queued: Double, wall: Double?, startWall: Double?, initial: String) {
        val fields = realtimeCsvFields(keepListening)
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
        fields[24] = overlapForSegment(startWall, wall)
        fields[25] = ttsRoute
        fields[26] = if (keepListening) "1" else "0"
        val (end, fallback) = e2eEnd(sessionStart, wall, segment.endTime)
        var request: TtsRequest? = null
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
                val overlap = if (keepListening) rawOverlapForSegment(startWall, wall) else null
                val svLoaded = xcheckModel?.await() == true
                val crossCheck: (suspend () -> String?)? = if (keepListening) {
                    {
                        if (!svLoaded) null else withContext(Dispatchers.IO) {
                            try {
                                checkNotNull(xcheckEngine).recognize(segment.samples, 16000)
                            } catch (failure: LinkageError) {
                                xcheckLoadFailed = true
                                record("xcheck_error: SenseVoice unavailable: $failure")
                                null
                            }
                        }
                    }
                } else null
                request = routeRecognizedText(fields, keepListening, overlap, { original, label ->
                    transcript = original
                    translation = label
                }, crossCheck) {
                    val translated = translateAndSpeak(fields, end)
                    if (fallback) fields[17] = appendError(fields[17], "e2e_clock_fallback")
                    translated
                }
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                fields[17] = appendError(fields[17], "asr_error: $e")
                request = null
            } catch (e: LinkageError) {
                currentCoroutineContext().ensureActive()
                fields[17] = appendError(fields[17], "asr_error: $e")
            }
        }
        val voice = request
        if (voice == null) {
            xcheckModel?.await()
            if (keepListening) fields[24] = overlapForSegment(startWall, wall)
            finishImmediateRow(fields, ::fail, ::writeCsvRow)
            return
        }
        val interval = TtsInterval()
        checkNotNull(speaking).enqueue(voice, onStarted = { start ->
            interval.start = start - sessionStart
            ttsIntervals.add(interval)
        }) { spoken, rate, backlog ->
            interval.end = (spoken.end ?: now()) - sessionStart
            applyQueuedVoice(fields, spoken, end, rate, backlog)
            fields[24] = overlapForSegment(startWall, wall)
            if (spoken.error.isNotEmpty()) fail(spoken.error)
            writeCsvRow(fields)
        }
    }

    private suspend fun translateAndSpeak(fields: Array<String>, end: Double): TtsRequest? {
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
            return null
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
            val voiceRequest = TtsRequest(result.text, if (chinese) Locale.US else Locale.SIMPLIFIED_CHINESE)
            if (!shouldPauseForTts(keepListening)) return voiceRequest
            core.pause()
            try {
                val reference = beginTtsReference(voiceRequest, 1.0f)
                val voice = speech.say(voiceRequest.text, voiceRequest.locale)
                finishTtsReference(reference, voice)
                fields[17] = voice.error
                voice.start?.let {
                    fields[12] = (it - voice.call).seconds()
                    fields[15] = (it - end).seconds()
                    ttsIntervals.add(TtsInterval(it - sessionStart, (voice.end ?: now()) - sessionStart))
                }
            } finally {
                delay(200)
                core.resume()
            }
        }
        return null
    }

    private suspend fun speakQueued(request: TtsRequest, rate: Float, onStarted: (Double) -> Unit): Spoken {
        val reference = beginTtsReference(request, rate)
        val spoken = speech.say(request.text, request.locale, rate) { started ->
            updateTtsReferenceStart(reference, started)
            record("tts_reference n=$reference event=onStart session_s=${(started - sessionStart).seconds()}")
            onStarted(started)
        }
        finishTtsReference(reference, spoken)
        record("tts_reference n=$reference event=onDone session_s=${(spoken.end?.minus(sessionStart) ?: Double.NaN).seconds()} error=${spoken.error}")
        return spoken
    }

    private fun beginTtsReference(request: TtsRequest, rate: Float): Int {
        val number = ++ttsReferenceSequence
        ttsReferences += TtsReference(number, request.text, request.locale.toLanguageTag(), rate, Double.NaN, Double.NaN)
        return number
    }

    private fun updateTtsReferenceStart(number: Int, started: Double) {
        val index = ttsReferences.indexOfFirst { it.n == number }
        if (index >= 0) ttsReferences[index] = ttsReferences[index].copy(start = started - sessionStart)
    }

    private fun finishTtsReference(number: Int, spoken: Spoken) {
        val index = ttsReferences.indexOfFirst { it.n == number }
        if (index >= 0) {
            val current = ttsReferences[index]
            val start = spoken.start?.minus(sessionStart) ?: current.start
            val end = spoken.end?.takeIf { spoken.error.isEmpty() || spoken.error == "tts_no_audio" }
                ?.minus(sessionStart) ?: Double.NaN
            ttsReferences[index] = current.copy(start = start, end = end)
        }
    }

    private fun configureSpeakerRoute(audioManager: AudioManager) {
        if (Build.VERSION.SDK_INT >= 31) {
            val devices = audioManager.availableCommunicationDevices
            val speaker = speakerDeviceType(devices.map { it.type })?.let { type ->
                devices.firstOrNull { it.type == type }
            }
            val selected = speaker?.let(audioManager::setCommunicationDevice) ?: false
            val active = audioManager.communicationDevice?.type
            record("tts_route=通话 setCommunicationDevice=$selected active_type=$active mode=${audioManager.mode}")
            if (!selected || active != AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) record("speaker_route_failed")
        } else {
            audioManager.isSpeakerphoneOn = true
            record("tts_route=通话 communication_device_api=legacy_speakerphone isSpeakerphoneOn=${audioManager.isSpeakerphoneOn} mode=${audioManager.mode}")
            if (!audioManager.isSpeakerphoneOn) record("speaker_route_failed")
        }
    }

    private fun displayRow(fields: Array<String>) {
        rows.add(0, "#${fields[0]} · ${fields[4]} · seg_audio_s ${fields[7]} · e2e_voice_s ${fields[15]}\n原文：${fields[5]}\n译文：${fields[6]}\n${fields[17]}")
        if (rows.size > 20) rows.removeAt(20)
    }

    private fun rawOverlapForSegment(start: Double?, end: Double?): Double? =
        ttsOverlapSeconds(start, end, ttsIntervals, now() - sessionStart)

    private fun overlapForSegment(start: Double?, end: Double?): String =
        rawOverlapForSegment(start, end)?.let(::diagnosticNumber).orEmpty()

    private fun writeCsvRow(fields: Array<String>) {
        if (xcheckLoadFailed && "xcheck_off" !in fields[17].split(';')) {
            fields[17] = appendError(fields[17], "xcheck_off")
        }
        evidenceCsvWriter.write(csvLine(*fields))
        displayRow(fields)
    }

    private fun restoreRoute() {
        if (routedThisSession) {
            val audioManager = checkNotNull(audioManagerForRoute)
            if (Build.VERSION.SDK_INT >= 31) audioManager.clearCommunicationDevice()
            else audioManager.isSpeakerphoneOn = originalSpeakerOn
            audioManager.mode = originalAudioMode
            record("tts_audio_restored music_volume=${audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)} voice_call_volume=${audioManager.getStreamVolume(AudioManager.STREAM_VOICE_CALL)}")
            record("tts_route restored audio_mode=${audioManager.mode} speaker_on=${if (Build.VERSION.SDK_INT < 31) audioManager.isSpeakerphoneOn else audioManager.communicationDevice?.type}")
            routedThisSession = false
        }
    }

    fun stop() {
        if (!running) return
        processing = true
        running = false
        activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        status = "停止收音，处理队列…"
        if (!keepListening) restoreRoute()
        scope.launch {
            try {
                try {
                    input?.cancelAndJoin()
                    core.finishPending().forEach(::enqueue)
                    pending?.join()
                    speaking?.drain { if (routedThisSession) restoreRoute() }
                } finally {
                    withContext(NonCancellable + Dispatchers.IO) {
                        pending?.join()
                        model.join()
                        xcheckModel?.join()
                        unloadModels()
                    }
                }
                if (routedThisSession) restoreRoute()
                persistSessionEvidence()
                withContext(Dispatchers.IO) { zipWavs(directory, zip) }
                canUpload = true
                status = failure.ifEmpty { "已停止，可上传 CSV 和 WAV ZIP" }
            } catch (e: Exception) {
                fail(e.toString())
            } finally {
                try { restoreRoute() } finally { processing = false }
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
                val audioManager = if (ttsRoute == "通话") activity.getSystemService(AudioManager::class.java) else null
                val originalMode = audioManager?.mode
                val originalSpeaker = audioManager?.takeIf { Build.VERSION.SDK_INT < 31 }?.isSpeakerphoneOn
                speech.setRoute(ttsRoute)
                if (audioManager == null) {
                    val mediaAudio = activity.getSystemService(AudioManager::class.java)
                    record("tts_route=媒体 audio_mode=${mediaAudio.mode} speaker_on=${mediaAudio.isSpeakerphoneOn}")
                }
                try {
                    if (audioManager != null) {
                        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
                        configureSpeakerRoute(audioManager)
                    }
                    for ((text, locale) in listOf("你好，这是朗读测试。" to Locale.SIMPLIFIED_CHINESE,
                        "Hello, this is a speech test." to Locale.US)) {
                        val result = speech.say(text, locale)
                        if (result.error.isNotEmpty()) fail(result.error)
                    }
                } finally {
                    if (audioManager != null && originalMode != null) {
                        if (Build.VERSION.SDK_INT >= 31) audioManager.clearCommunicationDevice()
                        else if (originalSpeaker != null) audioManager.isSpeakerphoneOn = originalSpeaker
                        audioManager.mode = originalMode
                        record("tts_audio_restored music_volume=${audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)} voice_call_volume=${audioManager.getStreamVolume(AudioManager.STREAM_VOICE_CALL)}")
                    }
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
        restoreRoute()
        speech.close()
        scope.coroutineContext.job.invokeOnCompletion { unloadModels() }
    }

    private fun unloadModels() {
        try { engine.unload() } finally { xcheckEngine?.unload() }
    }

    private suspend fun persistSessionEvidence() {
        val synthesisErrors = withContext(Dispatchers.IO) {
            val ttsDirectory = File(directory, "tts").apply { mkdirs() }
            val rows = mutableListOf(ttsLogHeader())
            val errors = mutableListOf<Pair<Int, String>>()
            for (reference in ttsReferences) {
                val wav = File(ttsDirectory, reference.n.toString() + ".wav")
                val error = speech.synthesizeToFile(reference.text, Locale.forLanguageTag(reference.locale), reference.rate, wav)
                val fileName = if (error.isEmpty()) "tts/" + reference.n + ".wav" else ""
                if (error.isNotEmpty()) {
                    wav.delete()
                    errors += reference.n to error
                }
                rows += ttsLogRow(reference, fileName)
            }
            File(directory, "tts_log.csv").writeText(rows.joinToString(System.lineSeparator(), postfix = System.lineSeparator()), Charsets.UTF_8)
            errors
        }
        synthesisErrors.forEach { failure ->
            record("tts reference " + failure.first + " synthesis failed: " + failure.second)
        }
        val completedLog = synchronized(logLock) { log.toString() }
        withContext(Dispatchers.IO) { File(directory, "log.txt").writeText(completedLog, Charsets.UTF_8) }
    }
}
