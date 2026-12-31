# FaceTranslate Android 0.1

基准提交为 iOS 31db372，applicationId 为 com.kenzhao.facetranslate.test。

## sherpa-onnx v2.0.4

从 https://github.com/k2-fsa/sherpa-onnx/releases/tag/v2.0.4 下载 sherpa-onnx-v2.0.4-android.tar.bz2。Release asset SHA-256 为 F173FD0253ABA5A2258816A72DC2789E34F9A7AC27D29994E347ADB9BDFE7305。解包 jniLibs/arm64-v8a 下四个 so 到 app/src/main/jniLibs/arm64-v8a。它们由 Git 忽略。

- libonnxruntime.so
- libsherpa-onnx-c-api.so
- libsherpa-onnx-cxx-api.so
- libsherpa-onnx-jni.so

OfflineRecognizer.kt、OfflineStream.kt、WaveReader.kt、FeatureConfig.kt、HomophoneReplacerConfig.kt、KaldiModelConfig.kt、QnnConfig.kt 来自同一 v2.0.4 tag 的 sherpa-onnx/kotlin-api。

## 外置模型

模型放在设备 getExternalFilesDir("models") 返回目录下，不打进 APK。Nano 使用 sherpa-onnx-funasr-nano-int8-2025-12-30。SenseVoice 使用 sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09。SenseVoice release asset SHA-256 为 7305F7905BFCF77FA0B39388A313F3DA35C68D971661A65475B56FB2162C8E63。需将 release 解包目录原样复制到 models 下。

## 构建

使用 JDK 17、Android SDK 35 和 Gradle 8.11.1，执行 testDebugUnitTest assembleDebug。把模型放到设备 models 目录，不把模型或本地 SDK 配置加入 Git。
