package com.kenzhao.facetranslate.test

import java.util.Locale

const val DEFAULT_ENGINE = "NANO"
val recordings = listOf("1m", "2m").flatMap { distance ->
    listOf("en", "zh").flatMap { language ->
        (1..15).map { "$distance/${language}_${it.toString().padStart(2, '0')}.wav" }
    }
}

fun csvLine(vararg values: Any): String = values.joinToString(",") {
    val value = it.toString()
    if (value.any { ch -> ch in ",\"\r\n" }) "\"" + value.replace("\"", "\"\"") + "\"" else value
} + "\n"

fun Double.seconds() = String.format(Locale.US, "%.3f", this)
internal val loop = Regex("""(.{4,}?)\1{4,}""", RegexOption.DOT_MATCHES_ALL)

fun batch(engine: AsrEngine, method: String, read: (String) -> FloatArray,
          memory: () -> Double, report: (String) -> Unit): String {
    val rows = StringBuilder("file,method,text,seconds,mem_mb,error\n")
    fun measure(name: String, action: () -> String): Boolean {
        val start = System.nanoTime()
        val result = runCatching(action)
        val elapsed = (System.nanoTime() - start) / 1e9
        val text = result.getOrDefault("")
        val error = result.exceptionOrNull()?.toString() ?: if (loop.containsMatchIn(text)) "repeat_loop" else ""
        rows.append(csvLine(name, method, text, elapsed.seconds(), memory().seconds(), error))
        if (error.isNotEmpty()) report("$name $error")
        return result.isSuccess
    }
    try {
        if (measure("__load__") { engine.load(); "" }) {
            recordings.forEachIndexed { index, name ->
                report("${index + 1}/60 $name")
                val samples = try { read(name) } catch (e: Exception) {
                    rows.append(csvLine(name, method, "", "0.000", memory().seconds(), e))
                    report("$name $e")
                    return@forEachIndexed
                }
                measure(name) { engine.recognize(samples, 16000) }
            }
        }
    } finally {
        engine.unload()
    }
    return rows.toString()
}
