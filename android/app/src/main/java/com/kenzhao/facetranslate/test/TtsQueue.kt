package com.kenzhao.facetranslate.test

import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicInteger

internal data class TtsRequest(val text: String, val locale: Locale)
internal data class TtsInterval(var start: Double? = null, var end: Double? = null)

/** Enqueue and consume on the same single-threaded dispatcher. */
internal class TtsQueue(
    scope: CoroutineScope,
    onCompletionError: (String) -> Unit,
    say: suspend (TtsRequest, Float, (Double) -> Unit) -> Spoken,
) {
    private data class Task(
        val request: TtsRequest,
        val onStarted: (Double) -> Unit,
        val complete: (Spoken, Float, Int) -> Unit,
    )

    private val tasks = Channel<Task>(Channel.UNLIMITED)
    private val waiting = AtomicInteger()
    private val worker = scope.launch {
        for (task in tasks) {
            val backlog = waiting.decrementAndGet()
            val rate = ttsRate(backlog)
            val result = try {
                say(task.request, rate, task.onStarted)
            } catch (e: Exception) {
                ensureActive()
                Spoken(0.0, null, null, "tts_play_exception: $e")
            }
            try {
                task.complete(result, rate, backlog)
            } catch (e: Exception) {
                ensureActive()
                onCompletionError("tts evidence failed: $e")
            }
        }
    }

    fun enqueue(
        request: TtsRequest,
        onStarted: (Double) -> Unit,
        complete: (Spoken, Float, Int) -> Unit,
    ) {
        waiting.incrementAndGet()
        val sent = tasks.trySend(Task(request, onStarted, complete))
        if (sent.isFailure) {
            waiting.decrementAndGet()
            throw IllegalStateException("tts_queue_closed", sent.exceptionOrNull())
        }
    }

    suspend fun drain(afterPlayback: () -> Unit = {}) {
        tasks.close()
        worker.join()
        afterPlayback()
    }
}
