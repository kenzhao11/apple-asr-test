import Foundation
import AVFoundation
import Darwin

enum NanoError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

actor NanoEngine {
    private var handle: UnsafeMutableRawPointer?

    func unload() {
        if let handle { funasr_destroy(handle) }
        handle = nil
    }

    func load(gpu: Bool) throws -> (seconds: Double, memory: Double, backend: String) {
        unload()
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("nano-model") else {
            throw NanoError.message("模型目录缺失")
        }
        let start = ProcessInfo.processInfo.systemUptime
        let encoder = root.appendingPathComponent("funasr-encoder-f16.gguf")
        let llm = root.appendingPathComponent("qwen3-0.6b-q4km.gguf")
        guard FileManager.default.fileExists(atPath: encoder.path),
              FileManager.default.fileExists(atPath: llm.path) else {
            throw NanoError.message("Fun-ASR-Nano 模型文件缺失")
        }
        handle = funasr_create(root.appendingPathComponent("funasr-encoder-f16.gguf").path,
                               llm.path, gpu)
        guard let handle else { throw NanoError.message(String(cString: funasr_error())) }
        return (ProcessInfo.processInfo.systemUptime - start, currentPhysFootprintMB(),
                String(cString: funasr_backend_info(handle)))
    }

    func recognize(url: URL) throws -> (text: String, seconds: Double, memory: Double) {
        guard let handle else { throw NanoError.message("模型尚未加载") }
        let samples = try Self.loadSamples(url: url)
        let start = ProcessInfo.processInfo.systemUptime
        let result = samples.withUnsafeBufferPointer {
            funasr_transcribe(handle, $0.baseAddress, Int32($0.count))
        }
        guard let result else { throw NanoError.message(String(cString: funasr_error())) }
        let text = String(cString: result)
        return (text, ProcessInfo.processInfo.systemUptime - start, currentPhysFootprintMB())
    }

    private static func loadSamples(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.sampleRate == 16000,
              file.processingFormat.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)) else {
            throw NanoError.message("测试 wav 必须为 16kHz 单声道")
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else {
            throw NanoError.message("无法读取 float 音频采样")
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}

func currentPhysFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
}

func deviceIdentifier() -> String {
    var size = 0
    sysctlbyname("hw.machine", nil, &size, nil, 0)
    var machine = [CChar](repeating: 0, count: max(size, 1))
    sysctlbyname("hw.machine", &machine, &size, nil, 0)
    return String(cString: machine)
}
