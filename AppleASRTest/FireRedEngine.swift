import Foundation
import AVFoundation
import Darwin
import os
import SherpaOnnx

struct FireRedDecodeResult {
    let text: String
    let seconds: Double
    let memMB: Double
    let availableMB: Double
}

struct FireRedC4Result {
    let text: String
    let seconds: Double
    let memMB: Double
    let availableMB: Double
    let segments: Int
}

struct FireRedLoadResult {
    let seconds: Double
    let memMB: Double
    let availableMB: Double
    let sherpaVersion: String
    let onnxruntimeVersion: String
}

enum FireRedError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

func currentPhysFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
        MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
    )
    let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPointer, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return -1 }
    return Double(info.phys_footprint) / (1024.0 * 1024.0)
}

func currentAvailableMemoryMB() -> Double {
    let bytes = os_proc_available_memory()
    return bytes > 0 ? Double(bytes) / (1024.0 * 1024.0) : -1
}

func deviceIdentifier() -> String {
    var size = 0
    sysctlbyname("hw.machine", nil, &size, nil, 0)
    guard size > 0 else { return "unknown" }
    var machine = [CChar](repeating: 0, count: size)
    sysctlbyname("hw.machine", &machine, &size, nil, 0)
    return String(cString: machine)
}

private final class C4Collector {
    private let lock = NSLock()
    private var texts: [String] = []
    private var count = 0

    func append(_ text: String) {
        lock.lock()
        texts.append(text)
        lock.unlock()
    }

    func incrementCount() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    func snapshot() -> (texts: [String], count: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (texts, count)
    }
}

actor FireRedEngine {
    private var recognizer: SherpaOnnxOfflineRecognizer?
    private var vad: SherpaOnnxVoiceActivityDetectorWrapper?

    func unloadAll() {
        recognizer = nil
        vad = nil
    }

    func modelDirectory() -> URL? {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("model") else { return nil }
        return root
    }

    func modelFilesPresent() -> Bool {
        guard let root = modelDirectory() else { return false }
        let fm = FileManager.default
        for name in ["encoder.int8.onnx", "decoder.int8.onnx", "tokens.txt"] {
            if !fm.fileExists(atPath: root.appendingPathComponent(name).path) {
                return false
            }
        }
        return true
    }

    private func makeRecognizer(numThreads: Int) throws -> (SherpaOnnxOfflineRecognizer, Double) {
        guard let root = modelDirectory() else {
            throw FireRedError.message("模型文件缺失：App 包内没有 model 目录")
        }
        let encoderPath = root.appendingPathComponent("encoder.int8.onnx").path
        let decoderPath = root.appendingPathComponent("decoder.int8.onnx").path
        let tokensPath = root.appendingPathComponent("tokens.txt").path
        let fm = FileManager.default
        for path in [encoderPath, decoderPath, tokensPath] {
            guard fm.fileExists(atPath: path) else {
                throw FireRedError.message("模型文件缺失：\(path)")
            }
        }
        let start = Date()
        let fireRed = sherpaOnnxOfflineFireRedAsrModelConfig(
            encoder: encoderPath,
            decoder: decoderPath
        )
        let modelConfig = sherpaOnnxOfflineModelConfig(
            tokens: tokensPath,
            numThreads: numThreads,
            debug: 0,
            fireRedAsr: fireRed
        )
        let featConfig = sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80)
        var config = sherpaOnnxOfflineRecognizerConfig(
            featConfig: featConfig,
            modelConfig: modelConfig,
            decodingMethod: "greedy_search"
        )
        let created = SherpaOnnxOfflineRecognizer(config: &config)
        let elapsed = Date().timeIntervalSince(start)
        return (created, elapsed)
    }

    /// 加载整段识别模型（T2 / T6）。
    func loadModel(numThreads: Int) throws -> FireRedLoadResult {
        recognizer = nil
        vad = nil
        let (created, elapsed) = try makeRecognizer(numThreads: numThreads)
        recognizer = created
        return FireRedLoadResult(
            seconds: elapsed,
            memMB: currentPhysFootprintMB(),
            availableMB: currentAvailableMemoryMB(),
            sherpaVersion: getSherpaOnnxVersion(),
            onnxruntimeVersion: getSherpaOnnxOnnxruntimeVersion()
        )
    }

    /// 加载 C4 需要的 FireRedASR2-AED（num_threads=4）+ Silero VAD。
    func loadC4Model(numThreads: Int, vadModelPath: String) throws -> FireRedLoadResult {
        recognizer = nil
        vad = nil
        guard FileManager.default.fileExists(atPath: vadModelPath) else {
            throw FireRedError.message("VAD 模型缺失：\(vadModelPath)")
        }
        let start = Date()
        let (created, _) = try makeRecognizer(numThreads: numThreads)
        let silero = sherpaOnnxSileroVadModelConfig(
            model: vadModelPath,
            threshold: 0.5,
            minSilenceDuration: 0.25,
            minSpeechDuration: 0.25,
            windowSize: 512,
            maxSpeechDuration: 3.0
        )
        var vadConfig = sherpaOnnxVadModelConfig(
            sileroVad: silero,
            sampleRate: 16000,
            numThreads: 1,
            provider: "cpu",
            debug: 0
        )
        let createdVad = SherpaOnnxVoiceActivityDetectorWrapper(
            config: &vadConfig,
            buffer_size_in_seconds: 30
        )
        let elapsed = Date().timeIntervalSince(start)
        recognizer = created
        vad = createdVad
        return FireRedLoadResult(
            seconds: elapsed,
            memMB: currentPhysFootprintMB(),
            availableMB: currentAvailableMemoryMB(),
            sherpaVersion: getSherpaOnnxVersion(),
            onnxruntimeVersion: getSherpaOnnxOnnxruntimeVersion()
        )
    }

    /// T2 / T6：整段识别，计时为送入整段音频到拿到文字。
    func recognizeWhole(url: URL) throws -> FireRedDecodeResult {
        guard let recognizer else {
            throw FireRedError.message("模型尚未加载")
        }
        let samples = try FireRedEngine.loadSamples16kMonoFloat(url: url)
        let start = Date()
        let result = recognizer.decode(samples: samples, sampleRate: 16000)
        let elapsed = Date().timeIntervalSince(start)
        let text = result.text
        return FireRedDecodeResult(
            text: text,
            seconds: elapsed,
            memMB: currentPhysFootprintMB(),
            availableMB: currentAvailableMemoryMB()
        )
    }

    /// C4：按真实时间每 100 ms 喂 100 ms 音频，Silero VAD 切段后立刻在后台队列识别。
    /// seconds = 从最后 100 ms 音频喂完到所有段识别完成（整句文字可用）的时间。
    func recognizeC4(url: URL) async throws -> FireRedC4Result {
        guard let recognizer, let vad else {
            throw FireRedError.message("C4 模型/VAD 尚未加载")
        }
        let samples = try FireRedEngine.loadSamples16kMonoFloat(url: url)
        vad.reset()

        let queue = DispatchQueue(label: "com.kenzh.appleasrtest.c4.asr")
        let group = DispatchGroup()
        let collector = C4Collector()

        func drainVAD() {
            while !vad.isEmpty() {
                var segmentSamples: [Float] = []
                do {
                    let segment = vad.front()
                    segmentSamples = segment.samples
                }
                vad.pop()
                guard !segmentSamples.isEmpty else { continue }
                collector.incrementCount()
                group.enter()
                queue.async {
                    let result = recognizer.decode(samples: segmentSamples, sampleRate: 16000)
                    collector.append(result.text)
                    group.leave()
                }
            }
        }

        let chunkSize = 1600  // 100 ms @ 16 kHz
        let total = samples.count
        var offset = 0
        var chunkIndex = 0
        let feedStart = Date()
        while offset < total {
            let end = min(offset + chunkSize, total)
            let chunk = Array(samples[offset..<end])
            vad.acceptWaveform(samples: chunk)
            drainVAD()
            offset = end
            chunkIndex += 1
            if offset < total {
                let target = feedStart.addingTimeInterval(Double(chunkIndex) * 0.1)
                let remaining = target.timeIntervalSince(Date())
                if remaining > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                }
            }
        }

        let lastAudioFed = Date()
        vad.flush()
        drainVAD()
        group.wait()
        let elapsed = Date().timeIntervalSince(lastAudioFed)
        vad.reset()

        let snapshot = collector.snapshot()
        let text = snapshot.texts.filter { !$0.isEmpty }.joined(separator: " ")
        return FireRedC4Result(
            text: text,
            seconds: elapsed,
            memMB: currentPhysFootprintMB(),
            availableMB: currentAvailableMemoryMB(),
            segments: snapshot.count
        )
    }

    /// 读取音频并转成 16 kHz 单声道 float 采样。
    nonisolated static func loadSamples16kMonoFloat(url: URL) throws -> [Float] {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw FireRedError.message("读取音频失败（\(url.lastPathComponent)）：\(error.localizedDescription)")
        }
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0,
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
            throw FireRedError.message("音频为空或无法创建缓冲区（\(url.lastPathComponent)）")
        }
        do {
            try file.read(into: input)
        } catch {
            throw FireRedError.message("读取音频失败（\(url.lastPathComponent)）：\(error.localizedDescription)")
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ) else {
            throw FireRedError.message("无法创建 16 kHz 单声道 float 格式")
        }

        let buffer: AVAudioPCMBuffer
        if input.format == targetFormat {
            buffer = input
        } else {
            guard let converter = AVAudioConverter(from: input.format, to: targetFormat) else {
                throw FireRedError.message("无法创建音频格式转换器（\(input.format) -> \(targetFormat)）")
            }
            converter.primeMethod = .none
            let ratio = targetFormat.sampleRate / input.format.sampleRate
            let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 4096
            guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
                throw FireRedError.message("无法分配音频转换缓冲区")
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
                throw FireRedError.message("音频格式转换失败：\(conversionError?.localizedDescription ?? "未知错误")")
            }
            guard output.frameLength > 0 else {
                throw FireRedError.message("音频格式转换后为空（\(url.lastPathComponent)）")
            }
            buffer = output
        }

        guard let channels = buffer.floatChannelData else {
            throw FireRedError.message("音频不是 32 位 float 格式（\(url.lastPathComponent)）")
        }
        let count = Int(buffer.frameLength)
        return Array(UnsafeBufferPointer(start: channels[0], count: count))
    }
}
