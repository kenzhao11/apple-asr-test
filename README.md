# AppleASRTest

苹果自带语音识别测试工具（仅测试用，不是产品）。最低系统 iOS 26，Bundle ID `com.kenzhao.appleasrtest`，版本 0.1。

## 功能

- 打包了 `Resources/recordings/1m/`、`Resources/recordings/2m/` 共 60 个 16 kHz 单声道 wav（每层 30 个：`zh_01..15`、`en_01..15`）。
- 启动后自动按顺序、逐条对每个文件跑四种识别方式（不并发）：
  - A1：`SpeechAnalyzer` + `SpeechTranscriber`（本机）
  - A2：`SpeechAnalyzer` + `DictationTranscriber`（本机）
  - B：`SFSpeechRecognizer`，`requiresOnDeviceRecognition = true`（本机）
  - C：`SFSpeechRecognizer`，`requiresOnDeviceRecognition = false`（苹果服务器，仅对照）
- 语言按文件名决定：`zh_*` → `zh-CN`，`en_*` → `en-US`，不做语种自动判断。
- A1/A2 首次运行前通过 `AssetInventory.assetInstallationRequest(supporting:)` 下载对应语言的本机模型（需要联网，下载时间不计入 `seconds`）。
- 音频在计时前用 `AVAudioConverter` 转成 `SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:)` 给出的推荐格式。
- 结果写入 App Documents 的 `apple_asr_result.csv`（UTF-8，列：`file,method,text,seconds,error`，`file` 形如 `1m/zh_01.wav`），同时用 multipart/form-data POST 到 `http://192.168.0.4:8765/`：文件字段 `f`（文件名 `apple_asr_result.csv`），文本字段 `n=apple_asr_result`。屏幕显示服务器返回文字（成功时以 `OK` 开头）。
- 屏幕显示汇总行（已完成/总数、出错数）和「重新跑」按钮；运行期间保持屏幕常亮。
- 不支持的语言或下载不了的模型：该行 `error` 写「不支持：」+ 系统原话，继续跑下一格。

## 构建

GitHub Actions 手动触发 `.github/workflows/ios-ipa.yml`（`macos-26` runner，Xcode 26.6，无定时触发）。流程：XcodeGen 生成工程 → Release 真机编译（未签名）→ 打包 IPA → 模拟器烟测（`ASR_LIMIT=2`，只跑前 2 个文件 × 4 方式）。

本地可用 Xcode 26+ 打开 `AppleASRTest.xcodeproj`（需先 `xcodegen generate`）。

## 调试用环境变量

- `ASR_LIMIT=<N>`：只跑前 N 个文件（烟测用），正式运行不要设置。
