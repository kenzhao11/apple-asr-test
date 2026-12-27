# AppleASRTest

苹果本地语音识别测试工具（仅测试用，不是产品）。最低系统 iOS 26，Bundle ID `com.kenzhao.appleasrtest`。

当前版本 **0.3（build 3）**：FireRedASR2 提速测试（T2 / T6 线程数对比、C4 Silero VAD 边听边识别、A1rt 苹果 SpeechAnalyzer 实时喂入）。详见 `交付说明_v0.3.md`。

- 0.1（build 1）：苹果自带识别 A1/A2/B/C 对照，见 git tag `v0.1`、`交付说明.md`、`legacy_v0.1/`。
- 0.2（build 2）：FireRedASR2-AED int8 整段速度/内存测试（method F），见 git tag `v0.2`、`交付说明_v0.2.md`。

## v0.3 功能

- 打包 60 个 16 kHz 单声道 wav：`Resources/recordings/1m/`、`Resources/recordings/2m/`（各 30 个：`en_01..15`、`zh_01..15`）。
- 打包模型：`Resources/model/{encoder.int8.onnx,decoder.int8.onnx,tokens.txt,silero_vad.onnx}`（不进 git，构建时从官方地址下载）。
- 依次跑 4 种方式，每种跑全部 60 个文件（按文件名顺序），每种方式前写一行 `file=__load__`：
  - `T2`：整段识别，num_threads=2
  - `T6`：整段识别，num_threads=6
  - `C4`：num_threads=4，按真实时间每 100 ms 喂 100 ms 音频，Silero VAD 切段（min_silence=0.25、min_speech=0.25、max_speech=3.0、threshold=0.5），后台串行队列逐段识别，`segments` 列记段数，`seconds` 从最后 100 ms 喂完到所有段识别完成
  - `A1rt`：SpeechAnalyzer + SpeechTranscriber，按真实时间每 100 ms 喂 100 ms，喂完立刻 finalize，`seconds` 从最后 100 ms 喂完到最终结果可用
- CSV：`Documents/apple_asr_result3.csv`，列 `file,method,text,seconds,mem_mb,segments,error`，每文件即时追加同步写盘；被杀后可继续跑剩余、可上传已有部分。
- 跑完自动上传 `http://192.168.0.4:8765/`（`f` 文件名 `apple_asr_result3.csv`、`n=apple_asr_result3`）；保留手动「上传」按钮和错误提示。
- 界面提示「全程约 20 分钟，请保持屏幕常亮、App 在前台」；运行期间 `isIdleTimerDisabled=true`。

## 构建

GitHub Actions 手动触发 `.github/workflows/ios-ipa.yml`（`macos-26` runner，Xcode 26.6，无定时触发）：下载模型与 VAD → XcodeGen 生成工程（SPM 依赖 sherpa-onnx 2.0.4）→ Release 真机编译（未签名）→ 打包 IPA → 模拟器烟测（`ASR_FILES=1m/en_01.wav,2m/zh_01.wav`、`ASR_AUTOSTART=1`）。

本地可用 Xcode 26+ 打开 `AppleASRTest.xcodeproj`（需先 `xcodegen generate`，并先把模型放到 `Resources/model/`）。

## 调试用环境变量

- `ASR_FILES=1m/en_01.wav,2m/zh_01.wav`：只跑指定文件（烟测用）。
- `ASR_LIMIT=<N>`：只跑前 N 个文件（烟测用）。
- `ASR_AUTOSTART=1`：启动后自动开始跑（烟测用；正常不设置，先显示提示等点「开始跑」）。
