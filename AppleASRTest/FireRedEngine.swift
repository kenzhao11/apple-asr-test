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

actor FireRedEngine {
    private var recognizer: SherpaOnnxOfflineRecognizer?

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

    /// 加载 FireRedASR2-AED int8 模型（不计入每个文件的识别秒数）。
    func loadModel() throws -> FireRedLoadResult {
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
            numThreads: 4,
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
        recognizer = created

        let version = getSherpaOnnxVersion()
        let ortVersion = getSherpaOnnxOnnxruntimeVersion()
        return FireRedLoadResult(
            seconds: elapsed,
            memMB: currentPhysFootprintMB(),
            availableMB: currentAvailableMemoryMB(),
            sherpaVersion: version,
            onnxruntimeVersion: ortVersion
        )
    }

    /// 识别单个 wav：先转成 16 kHz 单声道 float，再送入 OfflineRecognizer。
    /// 计时只包含「送入音频到拿到文字」，不含音频读取/转换。
    func recognize(url: URL) throws -> FireRedDecodeResult {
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
