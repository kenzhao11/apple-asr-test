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
