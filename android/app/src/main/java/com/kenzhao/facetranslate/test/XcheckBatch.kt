package com.kenzhao.facetranslate.test

import java.io.File
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

internal const val XCHECK_BATCH_HEADER = "file,nano_text,sv_text,score,decision,nano_s,sv_s,error"

internal fun xcheckWavFiles(folder: File?): List<File> = folder
    ?.listFiles { file -> file.isFile && file.extension.equals("wav", ignoreCase = true) }
    ?.sortedBy { it.name }.orEmpty()

internal suspend fun runXcheckBatch(
    files: List<File>,
    output: File,
    nano: AsrEngine,
    sv: AsrEngine,
    report: (Int, Int, File) -> Unit,
) {
    try {
        nano.load()
        sv.load()
        output.bufferedWriter(Charsets.UTF_8).use { writer ->
            writer.write(XCHECK_BATCH_HEADER)
            writer.newLine()
            for ((index, file) in files.withIndex()) {
                currentCoroutineContext().ensureActive()
                report(index + 1, files.size, file)
                writer.write(xcheckFileRow(file, nano, sv))
                writer.flush()
            }
        }
    } finally {
        try { sv.unload() } finally { nano.unload() }
    }
}

private suspend fun xcheckFileRow(file: File, nano: AsrEngine, sv: AsrEngine): String {
    var nanoText = ""
    var svText = ""
    var nanoSeconds = ""
    var svSeconds = ""
    var score = ""
    var decision = ""
    var error = ""
    try {
        val wave = readDiagWave(file)
        var began = System.nanoTime()
        nanoText = nano.recognize(wave.samples, wave.sampleRate)
        nanoSeconds = diagnosticNumber((System.nanoTime() - began) / 1e9)
        currentCoroutineContext().ensureActive()
        began = System.nanoTime()
        svText = sv.recognize(wave.samples, wave.sampleRate)
        svSeconds = diagnosticNumber((System.nanoTime() - began) / 1e9)
        decision = xcheckBatchDecision(nanoText, svText).also { value ->
            if (value in setOf("xcheck_reject", "keep")) {
                score = diagnosticNumber(xcheckScore(nanoText, svText))
            }
        }
    } catch (failure: Exception) {
        currentCoroutineContext().ensureActive()
        if (failure is kotlinx.coroutines.CancellationException) throw failure
        error = (failure as? DiagWaveFormatException)?.code ?: failure.toString()
    } catch (failure: LinkageError) {
        error = failure.toString()
    } catch (failure: Throwable) {
        currentCoroutineContext().ensureActive()
        error = failure.toString()
    }
    return csvLine(file.name, nanoText, svText, score, decision, nanoSeconds, svSeconds, error)
}

internal fun xcheckBatchDecision(nano: String, sv: String): String = when {
    nano.isBlank() -> "empty"
    isSilenceText(nano) && isFillerOnly(sv) -> "filler"
    isSilenceText(nano) && !isSilenceText(sv) -> "xcheck_reject"
    isSilenceText(nano) -> "silence"
    isFillerOnly(nano) -> "filler"
    xcheckScore(nano, sv) < XCHECK_MIN_SCORE -> "xcheck_reject"
    else -> "keep"
}
