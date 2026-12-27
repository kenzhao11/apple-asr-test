import Foundation
import AVFoundation
import Speech
import Darwin

struct A1rtResult {
    let text: String
    let seconds: Double
    let memMB: Double
    let availableMB: Double
}

enum A1rtError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

enum AudioBufferLoader {
    /// 读取 wav 并转换到目标格式（A1rt 用 SpeechAnalyzer 推荐格式）。
    static func loadBuffer(url: URL, targetFormat: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw A1rtError.message("读取音频失败（\(url.lastPathComponent)）：\(error.localizedDescription)")
        }
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0,
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
            throw A1rtError.message("音频为空或无法创建缓冲区（\(url.lastPathComponent)）")
        }
        do {
            try file.read(into: input)
        } catch {
            throw A1rtError.message("读取音频失败（\(url.lastPathComponent)）：\(error.localizedDescription)")
        }
        if input.format == targetFormat {
            return input
        }
        guard let converter = AVAudioConverter(from: input.format, to: targetFormat) else {
            throw A1rtError.message("无法创建音频格式转换器（\(input.format) -> \(targetFormat)）")
        }
        converter.primeMethod = .none
        let ratio = targetFormat.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 4096
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            throw A1rtError.message("无法分配音频转换缓冲区")
        }
        var conversionError: NSError?
        var provided = false
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if provided {
                inputStatus.pointee = .endOfStream
                return nil
            }
            provided = true
            inputStatus.pointee = .haveData
            return input
        }
        if status == .error {
            throw A1rtError.message("音频格式转换失败：\(conversionError?.localizedDescription ?? "未知错误")")
        }
        guard output.frameLength > 0 else {
            throw A1rtError.message("音频格式转换后为空（\(url.lastPathComponent)）")
        }
        return output
    }

    /// 从已转换好的 buffer 中切出 [start, start+count) 帧。
    static func slice(_ buffer: AVAudioPCMBuffer, start: Int, count: Int) -> AVAudioPCMBuffer? {
        guard count > 0, start >= 0, start + count <= Int(buffer.frameLength) else { return nil }
        guard let output = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)) else {
            return nil
        }
        output.frameLength = AVAudioFrameCount(count)
        let bytesPerFrame = Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
        let srcList = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let dstList = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList)
        let byteOffset = start * bytesPerFrame
        let byteCount = count * bytesPerFrame
        for i in 0..<min(srcList.count, dstList.count) {
            guard let src = srcList[i].mData, let dst = dstList[i].mData else { continue }
            memcpy(dst, src.advanced(by: byteOffset), byteCount)
        }
        return output
    }
}

actor AppleStreamEngine {
    private var prepareErrors: [String: String] = [:]

    /// 为 zh-CN / en-US 准备本机模型（需要联网下载）；返回失败的语言及原因。
    func prepare(localeIDs: [String]) async -> [String: String] {
        var errors: [String: String] = [:]
        for localeID in localeIDs {
            if let existing = prepareErrors[localeID] {
                errors[localeID] = existing
                continue
            }
            do {
                try await prepareLocale(localeID)
            } catch {
                let message: String
                if let a1Error = error as? A1rtError {
                    message = a1Error.errorDescription ?? "不支持：未知错误"
                } else {
                    message = "不支持：\(error.localizedDescription)"
                }
                prepareErrors[localeID] = message
                errors[localeID] = message
            }
        }
        return errors
    }

    private func prepareLocale(_ localeID: String) async throws {
        guard SpeechTranscriber.isAvailable else {
            throw A1rtError.message("不支持：SpeechTranscriber 在当前设备不可用")
        }
        let locale = Locale(identifier: localeID)
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw A1rtError.message("不支持：SpeechTranscriber 不支持语言 \(localeID)")
        }
        let module = SpeechTranscriber(
            locale: supported,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
    }

    /// A1rt：按真实时间每 100 ms 喂 100 ms 音频，喂完立刻 finalize，取最终结果。
    /// seconds = 从最后 100 ms 音频喂完到最终结果可用的时间。
    func recognize(url: URL, localeID: String) async throws -> A1rtResult {
        if let error = prepareErrors[localeID] {
            throw A1rtError.message(error)
        }
        guard SpeechTranscriber.isAvailable else {
            throw A1rtError.message("不支持：SpeechTranscriber 在当前设备不可用")
        }
        let locale = Locale(identifier: localeID)
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw A1rtError.message("不支持：SpeechTranscriber 不支持语言 \(localeID)")
        }
        let transcriber = SpeechTranscriber(
            locale: supported,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw A1rtError.message("不支持：无法获取 SpeechTranscriber 推荐音频格式（\(localeID)）")
        }
        let converted = try AudioBufferLoader.loadBuffer(url: url, targetFormat: analyzerFormat)

        let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
        let collector = Task { () -> String in
            var finalText = ""
            var volatileText = ""
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        finalText += text
                    } else {
                        volatileText = text
                    }
                }
            } catch {
                // 错误从 start/finalize 抛出
            }
            return finalText.isEmpty ? volatileText : finalText
        }

        do {
            try await analyzer.start(inputSequence: stream)
        } catch {
            collector.cancel()
            throw A1rtError.message("SpeechAnalyzer 启动失败：\(error.localizedDescription)")
        }

        let totalFrames = Int(converted.frameLength)
        let chunkFrames = max(1, Int(analyzerFormat.sampleRate * 0.1))
        var offset = 0
        var chunkIndex = 0
        let feedStart = Date()
        while offset < totalFrames {
            let count = min(chunkFrames, totalFrames - offset)
            if let chunk = AudioBufferLoader.slice(converted, start: offset, count: count) {
                builder.yield(AnalyzerInput(buffer: chunk))
            }
            offset += count
            chunkIndex += 1
            if offset < totalFrames {
                let target = feedStart.addingTimeInterval(Double(chunkIndex) * 0.1)
                let remaining = target.timeIntervalSince(Date())
                if remaining > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                }
            }
        }

        let lastAudioFed = Date()
        builder.finish()
        do {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            collector.cancel()
            throw A1rtError.message("SpeechAnalyzer 结束失败：\(error.localizedDescription)")
        }
        let text = await collector.value
        let elapsed = Date().timeIntervalSince(lastAudioFed)
        return A1rtResult(
            text: text,
            seconds: elapsed,
            memMB: currentPhysFootprintMB(),
            availableMB: currentAvailableMemoryMB()
        )
    }
}
