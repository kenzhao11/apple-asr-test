package com.kenzhao.facetranslate.test

class Noise {
    private var state = 0x4f1bbcdcL
    fun generate(count: Int, amplitude: Double = 0.0005011872, scale: Double = 1.0) = FloatArray(count) {
        state = state * 2862933555777941757L + 3037000493L
        val uniform = ((state ushr 33) and 65535L) / 32767.5 - 1
        (uniform * amplitude * scale).toFloat()
    }
}
