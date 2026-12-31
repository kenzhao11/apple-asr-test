package com.kenzhao.facetranslate.test

import java.net.HttpURLConnection
import java.net.URL

fun post(url: String, type: String, data: ByteArray, consume: (java.io.InputStream) -> Unit) {
    val connection = URL(url).openConnection() as HttpURLConnection
    try {
        connection.connectTimeout = 90000
        connection.readTimeout = 90000
        connection.requestMethod = "POST"
        connection.doOutput = true
        connection.setRequestProperty("Content-Type", type)
        connection.setFixedLengthStreamingMode(data.size)
        connection.outputStream.use { it.write(data) }
        val code = connection.responseCode
        check(code in 200..299) { "HTTP $code ${connection.errorStream?.bufferedReader()?.use { it.readText() }}" }
        connection.inputStream.use(consume)
    } finally {
        connection.disconnect()
    }
}

fun upload(tag: String, filename: String, bytes: ByteArray) {
    val boundary = "----FaceTranslate$tag"
    val type = if (filename.endsWith(".csv")) "text/csv; charset=utf-8" else "application/zip"
    val prefix = "--$boundary\r\nContent-Disposition: form-data; name=\"n\"\r\n\r\n$tag\r\n" +
        "--$boundary\r\nContent-Disposition: form-data; name=\"f\"; filename=\"$filename\"\r\nContent-Type: $type\r\n\r\n"
    post("http://192.168.0.4:8765/", "multipart/form-data; boundary=$boundary",
        prefix.toByteArray() + bytes + "\r\n--$boundary--\r\n".toByteArray()) { it.readBytes() }
}

data class Translation(val text: String, val first: Double, val full: Double)

fun translate(url: String, original: String, target: String, update: (String) -> Unit): Translation {
    val body = org.json.JSONObject().put("text", original).put("target", target).toString().toByteArray()
    val decoder = UTF8StreamDecoder()
    var first: Double? = null
    val begin = now()
    post(url, "application/json; charset=utf-8", body) { input ->
        val bytes = ByteArray(2048)
        var visible = ""
        while (true) {
            val count = input.read(bytes)
            if (count < 0) break
            if (first == null) first = now() - begin
            val decoded = decoder.append(bytes.copyOf(count))
            if (decoded != visible) {
                visible = decoded
                update(visible)
            }
        }
    }
    val value = checkNotNull(decoder.finish()) { "incomplete UTF-8" }
    return Translation(value, first ?: 0.0, now() - begin)
}
