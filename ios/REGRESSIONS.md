# 回归记录

## 0.5.1 / 2026-12-29（待 CI 验证）
- 复现：0.5 实机译文乱码、TTS 未播放、长句被分碎。
- 修复方向：16 kHz 20 ms 帧级断句；150 ms 开始阈值、300 ms 预录、滚动 3 s 非语音噪声 p20、静音起点结束时间；增量 UTF-8 解码；delegate 驱动 TTS；模型会话复用；生成本次 WAV ZIP 并上传。
- 本地环境无 swiftc，纯 Swift 测试未验证；等待 workflow macOS runner 执行。
- 真机音频路由、TTS callback/抑制、延迟和上传均待 Ken 验收。
