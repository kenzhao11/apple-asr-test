package com.kenzhao.facetranslate.test

import android.content.Context
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.OfflineFunAsrNanoModelConfig
import com.k2fsa.sherpa.onnx.OfflineModelConfig
import com.k2fsa.sherpa.onnx.OfflineRecognizer
import com.k2fsa.sherpa.onnx.OfflineRecognizerConfig
import com.k2fsa.sherpa.onnx.OfflineSenseVoiceModelConfig
import java.io.File

class SherpaAsrEngine(
    private val context: Context,
    private val engine: String,
    private val maxNewTokens: Int = 128,
) : AsrEngine {
    private var recognizer: OfflineRecognizer? = null

    override fun load() {
        System.loadLibrary("sherpa-onnx-jni")
        val modelsRoot = checkNotNull(context.getExternalFilesDir("models"))
        val model = if (engine == "NANO") {
            File(modelsRoot, "sherpa-onnx-funasr-nano-int8-2025-12-30")
        } else {
            File(modelsRoot, "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09")
        }
        fun required(name: String): String {
            val file = File(model, name)
            check(file.isFile && file.length() > 0) { "缺少模型文件 $file" }
            return file.absolutePath
        }
        val modelConfig = OfflineModelConfig(numThreads = 4)
        if (engine == "NANO") {
            required("Qwen3-0.6B/vocab.json")
            required("Qwen3-0.6B/merges.txt")
            val tokenizer = File(model, "Qwen3-0.6B")
            modelConfig.funasrNano = OfflineFunAsrNanoModelConfig(
                encoderAdaptor = required("encoder_adaptor.int8.onnx"),
                llm = required("llm.int8.onnx"),
                embedding = required("embedding.int8.onnx"),
                tokenizer = tokenizer.absolutePath,
                maxNewTokens = maxNewTokens,
            )
        } else {
            modelConfig.tokens = required("tokens.txt")
            modelConfig.senseVoice = OfflineSenseVoiceModelConfig(
                model = required("model.int8.onnx"),
                language = "auto",
            )
        }
        recognizer = OfflineRecognizer(
            assetManager = null,
            config = OfflineRecognizerConfig(
                featConfig = FeatureConfig(sampleRate = 16000, featureDim = 80),
                modelConfig = modelConfig,
            ),
        )
    }

    override fun recognize(samples: FloatArray, sampleRate: Int): String {
        val active = checkNotNull(recognizer) { "识别模型尚未加载" }
        val stream = active.createStream()
        return try {
            stream.acceptWaveform(samples, sampleRate)
            active.decode(stream)
            active.getResult(stream).text
        } finally {
            stream.release()
        }
    }

    override fun unload() {
        recognizer?.release()
        recognizer = null
    }
}
