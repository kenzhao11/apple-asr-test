# 回归记录

## 0.5.1 / 2026-12-30（待 CI 验证）
- 复现：0.5 实机译文乱码、TTS 未播放、长句被分碎。
- 修复方向：16 kHz 20 ms 帧级断句；150 ms 开始阈值、300 ms 预录、滚动 3 s 非语音噪声 p20、静音起点结束时间；增量 UTF-8 解码；delegate 驱动 TTS；模型会话复用；生成本次 WAV ZIP 并上传。
- 修复：静音选项 600/800/1000 ms，默认 1000；开口 pre-roll 包含 300 ms + 8 个阈值帧；朗读期间推进时钟但不收进段；tap 使用 AsyncStream 单消费者 FIFO；TTS 起播 3 s、结束 30 s 超时。
- CI 纯 Swift 回归覆盖固定 `zh_01_sentence_16k.wav`、`en_01_sentence_16k.wav` fixture 的 1000 ms 一段断言/切片连续性/结束时刻，600/800 ms 观察，以及暂停数据排除和 UTF-8 分块。
- 真机音频路由、TTS callback/抑制、延迟和上传均待 Ken 验收。
