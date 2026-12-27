import Foundation
import AVFoundation
import Speech

struct ASRResult {
    let text: String
    let seconds: Double
}

struct ASRError: LocalizedError {
    let message: String
    let elapsed: Double?

    init(_ message: String, elapsed: Double? = nil) {
        self.message = message
        self.elapsed = elapsed
    }

    var errorDescription: String? { message }
}

private final class OnceFlag {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

private final class SFSpeechTaskBox {
    var task: SFSpeechRecognitionTask?
}

final class ASREngine {
    private var activeRecognizer: SFSpeechRecognizer?

    // MARK: - Diagnostics

    func diagnostics() async -> [String] {
        var lines: [String] = []

        let stAvailable = SpeechTranscriber.isAvailable
        let stSupportedLocales = await SpeechTranscriber.supportedLocales
        let stInstalledLocales = await SpeechTranscriber.installedLocales
        lines.append("SpeechTranscriber.isAvailable=\(stAvailable)")
        lines.append("SpeechTranscriber.supportedLocales=\(stSupportedLocales.map { $0.identifier(.bcp47) })")
        lines.append("SpeechTranscriber.installedLocales(before)=\(stInstalledLocales.map { $0.identifier(.bcp47) })")

        let dtSupportedLocales = await DictationTranscriber.supportedLocales
        let dtInstalledLocales = await DictationTranscriber.installedLocales
        lines.append("DictationTranscriber.supportedLocales=\(dtSupportedLocales.map { $0.identifier(.bcp47) })")
        lines.append("DictationTranscriber.installedLocales(before)=\(dtInstalledLocales.map { $0.identifier(.bcp47) })")

        let sfSupported = SFSpeechRecognizer.supportedLocales().map { $0.identifier }.sorted()
        lines.append("SFSpeechRecognizer.supportedLocales.contains(zh-CN)=\(sfSupported.contains("zh-CN")) contains(en-US)=\(sfSupported.contains("en-US")) total=\(sfSupported.count)")

        for id in ["zh-CN", "en-US"] {
            if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: id)) {
                lines.append("SFSpeechRecognizer(\(id)): supportsOnDeviceRecognition=\(recognizer.supportsOnDeviceRecognition) isAvailable=\(recognizer.isAvailable)")
            } else {
                lines.append("SFSpeechRecognizer(\(id)): nil")
            }
        }

        lines.append("AssetInventory.maximumReservedLocales=\(AssetInventory.maximumReservedLocales)")
        return lines
    }

    // MARK: - Model preparation (A1/A2)

    func prepareModel(method: String, localeID: String) async throws -> String {
        let locale = Locale(identifier: localeID)
        switch method {
        case "A1":
            guard SpeechTranscriber.isAvailable else {
                throw ASRError("不支持：SpeechTranscriber 在当前设备不可用")
            }
            guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
                throw ASRError("不支持：SpeechTranscriber 不支持语言 \(localeID)")
            }
            let bcp47 = supported.identifier(.bcp47)
            let module = SpeechTranscriber(
                locale: supported,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: []
            )
            let installedBefore = (await SpeechTranscriber.installedLocales).map { $0.identifier(.bcp47) }.contains(bcp47)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await request.downloadAndInstall()
                let installedAfter = (await SpeechTranscriber.installedLocales).map { $0.identifier(.bcp47) }.contains(bcp47)
                return "SpeechTranscriber \(bcp47)：已执行下载安装（安装前=\(installedBefore)，安装后=\(installedAfter)）"
            } else {
                return "SpeechTranscriber \(bcp47)：无需下载，已就绪（安装前已安装=\(installedBefore)）"
            }

        case "A2":
            guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
                throw ASRError("不支持：DictationTranscriber 不支持语言 \(localeID)")
            }
            let bcp47 = supported.identifier(.bcp47)
            let module = DictationTranscriber(
                locale: supported,
                contentHints: [],
                transcriptionOptions: [.punctuation],
                reportingOptions: [.volatileResults],
                attributeOptions: []
            )
            let installedBefore = (await DictationTranscriber.installedLocales).map { $0.identifier(.bcp47) }.contains(bcp47)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await request.downloadAndInstall()
                let installedAfter = (await DictationTranscriber.installedLocales).map { $0.identifier(.bcp47) }.contains(bcp47)
                return "DictationTranscriber \(bcp47)：已执行下载安装（安装前=\(installedBefore)，安装后=\(installedAfter)）"
            } else {
                return "DictationTranscriber \(bcp47)：无需下载，已就绪（安装前已安装=\(installedBefore)）"
            }

        default:
            return ""
        }
    }

    // MARK: - Dispatch

    func recognize(method: String, url: URL, localeID: String) async throws -> ASRResult {
        switch method {
        case "A1":
            return try await recognizeSpeechTranscriber(url: url, localeID: localeID)
        case "A2":
            return try await recognizeDictationTranscriber(url: url, localeID: localeID)
        case "B":
            return try await recognizeSFSpeech(url: url, localeID: localeID, onDevice: true)
        case "C":
            return try await recognizeSFSpeech(url: url, localeID: localeID, onDevice: false)
        default:
            throw ASRError("未知识别方式：\(method)")
        }
    }

    // MARK: - A1: SpeechAnalyzer + SpeechTranscriber (on device)

    private func recognizeSpeechTranscriber(url: URL, localeID: String) async throws -> ASRResult {
        guard SpeechTranscriber.isAvailable else {
            throw ASRError("不支持：SpeechTranscriber 在当前设备不可用")
        }
        let locale = Locale(identifier: localeID)
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw ASRError("不支持：SpeechTranscriber 不支持语言 \(localeID)")
        }
        let transcriber = SpeechTranscriber(
            locale: supported,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw ASRError("不支持：无法获取 SpeechTranscriber 推荐音频格式（\(localeID)）")
        }
        // 在计时前按接口推荐格式完成转换，不因格式不对而跳过。
        let inputs = try loadAudioInputs(url: url, analyzerFormat: analyzerFormat)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let collector = Task { () -> String in
            var finalText = ""
            var volatileText = ""
            do {
                for try await result in transcriber.results {
                    let s = String(result.text.characters)
                    if result.isFinal {
                        finalText += s
                    } else {
                        volatileText = s
                    }
                }
            } catch {
                // 错误会从 analyze/finalize 抛出
            }
            return finalText.isEmpty ? volatileText : finalText
        }

        let start = Date()
        do {
            let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
            for input in inputs {
                builder.yield(input)
            }
            builder.finish()
            let last = try await analyzer.analyzeSequence(stream)
            if let last {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw ASRError(error.localizedDescription, elapsed: Date().timeIntervalSince(start))
        }
        let text = await collector.value
        let elapsed = Date().timeIntervalSince(start)
        return ASRResult(text: text, seconds: elapsed)
    }

    // MARK: - A2: SpeechAnalyzer + DictationTranscriber (on device)

    private func recognizeDictationTranscriber(url: URL, localeID: String) async throws -> ASRResult {
        let locale = Locale(identifier: localeID)
        guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
            throw ASRError("不支持：DictationTranscriber 不支持语言 \(localeID)")
        }
        let transcriber = DictationTranscriber(
            locale: supported,
            contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw ASRError("不支持：无法获取 DictationTranscriber 推荐音频格式（\(localeID)）")
        }
        let inputs = try loadAudioInputs(url: url, analyzerFormat: analyzerFormat)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let collector = Task { () -> String in
            var finalText = ""
            var volatileText = ""
            do {
                for try await result in transcriber.results {
                    let s = String(result.text.characters)
                    if result.isFinal {
                        finalText += s
                    } else {
                        volatileText = s
                    }
                }
            } catch {
                // 错误会从 analyze/finalize 抛出
            }
            return finalText.isEmpty ? volatileText : finalText
        }

        let start = Date()
        do {
            let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
            for input in inputs {
                builder.yield(input)
            }
            builder.finish()
            let last = try await analyzer.analyzeSequence(stream)
            if let last {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw ASRError(error.localizedDescription, elapsed: Date().timeIntervalSince(start))
        }
        let text = await collector.value
        let elapsed = Date().timeIntervalSince(start)
        return ASRResult(text: text, seconds: elapsed)
    }

    // MARK: - Audio loading / format conversion

    private func loadAudioInputs(url: URL, analyzerFormat: AVAudioFormat) throws -> [AnalyzerInput] {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw ASRError("读取音频失败（\(url.lastPathComponent)）：\(error.localizedDescription)")
        }
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0,
              let inputBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
            throw ASRError("音频为空或无法创建缓冲区（\(url.lastPathComponent)）")
        }
        do {
            try file.read(into: inputBuffer)
        } catch {
            throw ASRError("读取音频失败（\(url.lastPathComponent)）：\(error.localizedDescription)")
        }
        let converted = try convertBuffer(inputBuffer, to: analyzerFormat)
        return [AnalyzerInput(buffer: converted)]
    }

    private func convertBuffer(_ input: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if input.format == format {
            return input
        }
        guard let converter = AVAudioConverter(from: input.format, to: format) else {
            throw ASRError("不支持：无法创建音频格式转换器（\(input.format) -> \(format)）")
        }
        converter.primeMethod = .none
        let ratio = format.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 4096
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw ASRError("无法分配音频转换缓冲区")
        }
        var conversionError: NSError?
        var providedInput = false
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if providedInput {
                inputStatus.pointee = .endOfStream
                return nil
            }
            providedInput = true
            inputStatus.pointee = .haveData
            return input
        }
        if status == .error {
            throw ASRError("音频格式转换失败：\(conversionError?.localizedDescription ?? "未知错误")")
        }
        guard output.frameLength > 0 else {
            throw ASRError("音频格式转换后为空")
        }
        return output
    }

    // MARK: - B / C: SFSpeechRecognizer

    private func recognizeSFSpeech(url: URL, localeID: String, onDevice: Bool) async throws -> ASRResult {
        let locale = Locale(identifier: localeID)
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw ASRError("不支持：SFSpeechRecognizer 不支持语言 \(localeID)")
        }
        if onDevice && !recognizer.supportsOnDeviceRecognition {
            throw ASRError("不支持：SFSpeechRecognizer 本机识别不支持语言 \(localeID)")
        }
        // 等待可用（最多约 3 秒），避免首次查询时服务尚未就绪。
        for _ in 0..<10 {
            if recognizer.isAvailable { break }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        guard recognizer.isAvailable else {
            throw ASRError("不支持：SFSpeechRecognizer 当前不可用（\(localeID)，\(onDevice ? "本机" : "服务器")）")
        }

        activeRecognizer = recognizer
        defer { activeRecognizer = nil }

        recognizer.requiresOnDeviceRecognition = onDevice
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = onDevice
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.addsPunctuation = true

        let start = Date()
        let outcome: (String, Error?) = await withCheckedContinuation { continuation in
            let once = OnceFlag()
            let box = SFSpeechTaskBox()
            let timeout = DispatchWorkItem {
                if once.claim() {
                    box.task?.cancel()
                    continuation.resume(returning: ("", ASRError("超时（90 秒）未返回结果")))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: timeout)
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    if once.claim() {
                        timeout.cancel()
                        continuation.resume(returning: ("", error))
                    }
                    return
                }
                if let result, result.isFinal {
                    if once.claim() {
                        timeout.cancel()
                        continuation.resume(returning: (result.bestTranscription.formattedString, nil))
                    }
                }
            }
            box.task = task
        }
        let elapsed = Date().timeIntervalSince(start)
        if let error = outcome.1 {
            if let asrError = error as? ASRError {
                throw ASRError(asrError.message, elapsed: elapsed)
            }
            throw ASRError(error.localizedDescription, elapsed: elapsed)
        }
        return ASRResult(text: outcome.0, seconds: elapsed)
    }
}
