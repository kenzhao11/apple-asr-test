# AppleASRTest

苹果本地语音识别测试工具（仅测试用，不是产品）。最低系统 iOS 26，Bundle ID `com.kenzhao.appleasrtest`。

当前版本 **0.2（build 2）**：FireRedASR2-AED int8 速度/内存测试（method F，sherpa-onnx 2.0.4 OfflineRecognizer）。详见 `交付说明_v0.2.md`。

- 0.1（build 1）：苹果自带识别 A1/A2/B/C 对照，见 git tag `v0.1`、`交付说明.md`、`legacy_v0.1/`。

## v0.2 功能

- 打包 60 个 16 kHz 单声道 wav：`Resources/recordings/1m/`、`Resources/recordings/2m/`（各 30 个：`en_01..15`、`zh_01..15`）。
- 打包 FireRedASR2-AED int8 模型：`Resources/model/{encoder.int8.onnx,decoder.int8.onnx,tokens.txt}`（不进 git，构建时从官方 tar.bz2 下载解压）。
- 启动后按文件名顺序逐条跑（method=F）：sherpa-onnx `OfflineRecognizer`，`num_threads=4`，`greedy_search`；音频先转 16 kHz 单声道 float。
- 每个文件识别完记录 `seconds`（送入音频到拿到文字，不含模型加载）和 `mem_mb`（`phys_footprint`），即时追加写入 `Documents/apple_asr_result2.csv`（列：`file,method,text,seconds,mem_mb,error`）；模型加载单独一行 `file=__load__`。
- 中断恢复：重开 App 显示已跑数量，可「继续跑」（只补剩余文件）、「重新跑」（清空重来）、「上传」（手动上传已有 CSV）。
- 跑完自动 multipart POST 到 `http://192.168.0.4:8765/`：字段 `f`（文件名 `apple_asr_result2.csv`）、`n=apple_asr_result2`；屏幕显示返回/错误。运行期间屏幕常亮。

## 构建

GitHub Actions 手动触发 `.github/workflows/ios-ipa.yml`（`macos-26` runner，Xcode 26.6，无定时触发）：下载模型 → XcodeGen 生成工程（SPM 依赖 sherpa-onnx 2.0.4）→ Release 真机编译（未签名）→ 打包 IPA → 模拟器烟测（`ASR_FILES=1m/en_01.wav,2m/zh_01.wav`）。

本地可用 Xcode 26+ 打开 `AppleASRTest.xcodeproj`（需先 `xcodegen generate`，并先把模型放到 `Resources/model/`）。

## 调试用环境变量

- `ASR_FILES=1m/en_01.wav,2m/zh_01.wav`：只跑指定文件（烟测用）。
- `ASR_LIMIT=<N>`：只跑前 N 个文件（烟测用）。
