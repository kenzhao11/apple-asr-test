package com.kenzhao.facetranslate.test

import android.content.Context
import android.media.AudioAttributes
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.os.Bundle
import java.io.File
import java.util.Locale
import kotlinx.coroutines.*

data class Spoken(val call: Double, val start: Double?, val end: Double?, val error: String)

class TtsRouteController(private val applyAttributes: (Int, Int) -> Unit) {
    var route: String = "媒体"
        private set

    fun setRoute(value: String) {
        route = value
        val usage = if (value == "通话") {
            AudioAttributes.USAGE_VOICE_COMMUNICATION
        } else {
            AudioAttributes.USAGE_MEDIA
        }
        applyAttributes(usage, AudioAttributes.CONTENT_TYPE_SPEECH)
    }
}

class Speech(context: Context, private val log: (String) -> Unit) {
    private val ready = CompletableDeferred<Int>()
    private val tts = TextToSpeech(context.applicationContext) { status -> ready.complete(status) }
    private var sequence = 0L
    private var appliedRate = 1.0f
    @Volatile private var active: String? = null
    private val routeController = TtsRouteController { usage, contentType ->
        tts.setAudioAttributes(AudioAttributes.Builder()
            .setUsage(usage)
            .setContentType(contentType)
            .build())
    }
    val route get() = routeController.route

    fun setRoute(value: String) {
        routeController.setRoute(value)
    }

    suspend fun synthesizeToFile(text: String, locale: Locale, rate: Float, file: File): String {
        val id = "reference-${++sequence}"
        val finished = CompletableDeferred<String>()
        return try {
            check(withTimeout(3000) { ready.await() } == TextToSpeech.SUCCESS) { "tts_init_failed" }
            if (tts.setLanguage(locale) < 0) error("voice_nil")
            check(tts.setSpeechRate(rate) == TextToSpeech.SUCCESS) { "tts_set_rate_failed" }
            appliedRate = rate
            tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String) = Unit
                override fun onDone(utteranceId: String) {
                    if (utteranceId == id) finished.complete("")
                }
                override fun onError(utteranceId: String) {
                    if (utteranceId == id) finished.complete("tts_synthesis_error")
                }
                override fun onError(utteranceId: String, errorCode: Int) {
                    if (utteranceId == id) finished.complete("tts_synthesis_error: ${errorCode}")
                }
                override fun onStop(utteranceId: String, interrupted: Boolean) {
                    if (utteranceId == id) finished.complete("tts_synthesis_stopped")
                }
            })
            val result = tts.synthesizeToFile(text, Bundle(), file, id)
            if (result != TextToSpeech.SUCCESS) "tts_synthesis_rejected: ${result}"
            else withTimeout(ttsTimeoutMs(text)) { finished.await() }
        } catch (error: TimeoutCancellationException) {
            currentCoroutineContext().ensureActive()
            tts.stop()
            error.toString()
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            currentCoroutineContext().ensureActive()
            error.toString()
        }
    }

    suspend fun say(
        text: String,
        locale: Locale,
        queuedRate: Float? = null,
        onStarted: (Double) -> Unit = {},
    ): Spoken {
        val id = (++sequence).toString()
        val started = CompletableDeferred<Double?>()
        val finished = CompletableDeferred<Pair<Double, String>>()
        var call = now()
        var start: Double? = null
        try {
            check(withTimeout(3000) { ready.await() } == TextToSpeech.SUCCESS) { "tts_init_failed" }
            if (tts.setLanguage(locale) < 0) return Spoken(call, null, null, "voice_nil")
            val rate = queuedRate ?: 1.0f
            if (queuedRate != null || appliedRate != rate) {
                check(tts.setSpeechRate(rate) == TextToSpeech.SUCCESS) { "tts_set_rate_failed" }
                appliedRate = rate
            }
            active = id
            tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String) {
                    if (active == utteranceId && utteranceId == id) started.complete(now())
                }
                private fun finish(utteranceId: String, error: String) {
                    if (active != id || id != utteranceId) return
                    finished.complete(now() to error)
                    started.complete(null)
                }
                override fun onDone(utteranceId: String) = finish(utteranceId, "")
                override fun onError(utteranceId: String) = finish(utteranceId, "tts_play_exception")
                override fun onError(utteranceId: String, errorCode: Int) = finish(utteranceId, "tts_play_exception: $errorCode")
                override fun onStop(utteranceId: String, interrupted: Boolean) = finish(utteranceId, "tts_cancelled")
            })
            call = now()
            return withTimeout(if (queuedRate == null) 30_000L else ttsTimeoutMs(text)) {
                check(tts.speak(text, TextToSpeech.QUEUE_FLUSH, null, id) == TextToSpeech.SUCCESS) { "speak failed" }
                start = withTimeout(3000) { started.await() }
                start?.let(onStarted)
                start?.let { log("tts $id $locale onStart=${it.seconds()}s") }
                val (time, error) = finished.await()
                val event = error.ifEmpty { "onDone" }
                log("tts $id $locale $event=${time.seconds()}s")
                Spoken(call, start, time, if (start == null && error.isEmpty()) "tts_no_audio" else error)
            }
        } catch (e: TimeoutCancellationException) {
            active = null
            tts.stop()
                return Spoken(call, start, null, "tts_timeout")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            return Spoken(call, start, null, "tts_play_exception: $e")
        } finally {
            active = null
        }
    }

    fun close() {
        active = null
        tts.stop()
        tts.shutdown()
    }
}
