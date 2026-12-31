package com.kenzhao.facetranslate.test

interface AsrEngine {
    fun load()
    fun recognize(samples: FloatArray, sampleRate: Int): String
    fun unload()
}
