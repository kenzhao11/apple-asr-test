package com.kenzhao.facetranslate.test

import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicInteger

internal data class TtsRequest(val text: String, val locale: Locale)

/** Enqueue and consume on the same single-threaded dispatcher. */
internal class TtsQueue(
    scope: CoroutineScope,
    say: suspend (TtsRequest, Float) -> Spoken,
) {
    private data class Task(
        val request: TtsRequest,
        val complete: (Spoken, Float, Int) -> Unit,
    )

    private val tasks = Channel<Task>(Channel.UNLIMITED)
    private val waiting = AtomicInteger()
    private val worker = scope.launch {
        for (task in tasks) {
            val backlog = waiting.decrementAndGet()
            val rate = ttsRate(backlog)
            val result = try {
                say(task.request, rate)
            } catch (e: Exception) {
                ensureActive()
                Spoken(0.0, null, null, "tts_play_exception: $e")
            }
            task.complete(result, rate, backlog)
        }
    }

    fun enqueue(request: TtsRequest, complete: (Spoken, Float, Int) -> Unit) {
        waiting.incrementAndGet()
        val sent = tasks.trySend(Task(request, complete))
        if (sent.isFailure) {
            waiting.decrementAndGet()
            throw IllegalStateException("tts_queue_closed", sent.exceptionOrNull())
        }
    }

    suspend fun drain() {
        tasks.close()
        worker.join()
    }
}
