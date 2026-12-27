import Foundation
import Speech
import Combine

@MainActor
final class TestRunner: ObservableObject {
    @Published var summary: String = "准备中…"
    @Published var status: String = ""
    @Published var uploadMessage: String = ""
    @Published var log: String = ""
    @Published var running: Bool = false

    private var task: Task<Void, Never>?
    private let engine = ASREngine()

    private struct Row {
        let file: String
        let method: String
        let text: String
        let seconds: String
        let error: String
    }

    private var rows: [Row] = []

    func start() {
        guard !running else { return }
        running = true
        rows = []
        summary = "准备中…"
        status = ""
        uploadMessage = ""
        log = ""
        task = Task { [weak self] in
            await self?.run()
        }
    }

    private func appendLog(_ line: String) {
        log += line + "\n"
        if log.count > 30000 {
            log = String(log.suffix(20000))
        }
        NSLog("[AppleASRTest] %@", line)
    }

    private func updateSummary(done: Int, total: Int, errors: Int) {
        summary = "已完成 \(done) / \(total) 条，出错 \(errors) 条"
    }

    private func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private func findRecordingsRoot() -> URL? {
        let fm = FileManager.default
        guard let resourceRoot = Bundle.main.resourceURL else { return nil }
        let candidate = resourceRoot.appendingPathComponent("recordings")
        if fm.fileExists(atPath: candidate.appendingPathComponent("1m").path) {
            return candidate
        }
        if fm.fileExists(atPath: resourceRoot.appendingPathComponent("1m").path) {
            return resourceRoot
        }
        if let enumerator = fm.enumerator(at: resourceRoot, includingPropertiesForKeys: [.isDirectoryKey]) {
            for case let url as URL in enumerator {
                if url.lastPathComponent == "1m",
                   (try? fm.contentsOfDirectory(atPath: url.path).contains(where: { $0.hasSuffix(".wav") })) == true {
                    return url.deletingLastPathComponent()
                }
            }
        }
        return nil
    }

    private struct InputFile {
        let relativePath: String
        let url: URL
        let localeID: String
    }

    private func collectInputFiles() -> [InputFile] {
        let fm = FileManager.default
        guard let root = findRecordingsRoot() else {
            appendLog("未找到打包的 recordings 目录")
            return []
        }
        var result: [InputFile] = []
        for dist in ["1m", "2m"] {
            let dir = root.appendingPathComponent(dist)
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else {
                appendLog("未找到目录 \(root.appendingPathComponent(dist).path)")
                continue
            }
            let wavs = names.filter { $0.hasSuffix(".wav") }
            let zh = wavs.filter { $0.hasPrefix("zh_") }.sorted()
            let en = wavs.filter { $0.hasPrefix("en_") }.sorted()
            // 中英交替排列，便于小样本烟测时同时覆盖两种语言。
            var ordered: [String] = []
            let maxCount = max(zh.count, en.count)
            for i in 0..<maxCount {
                if i < zh.count { ordered.append(zh[i]) }
                if i < en.count { ordered.append(en[i]) }
            }
            for name in ordered {
                let localeID: String
                if name.hasPrefix("zh_") {
                    localeID = "zh-CN"
                } else if name.hasPrefix("en_") {
                    localeID = "en-US"
                } else {
                    appendLog("跳过无法判断语言的文件：\(dist)/\(name)")
                    continue
                }
                result.append(InputFile(relativePath: "\(dist)/\(name)", url: dir.appendingPathComponent(name), localeID: localeID))
            }
        }
        if let limitString = ProcessInfo.processInfo.environment["ASR_LIMIT"],
           let limit = Int(limitString), limit > 0 {
            appendLog("ASR_LIMIT=\(limit)，仅运行前 \(min(limit, result.count)) 个文件（烟测模式）")
            return Array(result.prefix(limit))
        }
        return result
    }

    private func run() async {
        // 1. 语音识别权限
        status = "正在请求语音识别权限…"
        let authStatus = await requestSpeechAuthorization()
        guard authStatus == .authorized else {
            status = "语音识别权限未授权（状态 \(authStatus.rawValue)）。请到系统设置里允许本 App 使用语音识别，然后点「重新跑」。"
            summary = "未运行：未授权语音识别"
            running = false
            return
        }

        // 2. 环境诊断信息
        for line in await engine.diagnostics() {
            appendLog("[诊断] \(line)")
        }

        // 3. 收集音频文件
        let files = collectInputFiles()
        guard !files.isEmpty else {
            status = "App 包内没有找到 recordings/1m 或 recordings/2m 下的 wav 文件。"
            summary = "未运行：未找到音频文件"
            running = false
            return
        }
        appendLog("共 \(files.count) 个音频文件，每个跑 A1/A2/B/C 四种方式，共 \(files.count * 4) 条")

        // 4. 下载/检查 A1、A2 本机模型（不计入识别 seconds）
        status = "正在下载/检查 A1、A2 本机语言模型（需要联网，耗时不计入识别时间）…"
        var modelErrors: [String: String] = [:]
        for method in ["A1", "A2"] {
            for localeID in ["zh-CN", "en-US"] {
                do {
                    let message = try await engine.prepareModel(method: method, localeID: localeID)
                    appendLog("[模型] \(message)")
                } catch {
                    let message: String
                    if let asrError = error as? ASRError {
                        message = asrError.message
                    } else {
                        message = "不支持：\(error.localizedDescription)"
                    }
                    modelErrors["\(method)|\(localeID)"] = message
                    appendLog("[模型不可用] \(method) \(localeID): \(message)")
                }
            }
        }

        // 5. 逐文件、逐方式顺序识别（不并发）
        let methods = ["A1", "A2", "B", "C"]
        let total = files.count * methods.count
        var done = 0
        var errorCount = 0
        updateSummary(done: 0, total: total, errors: 0)

        for file in files {
            for method in methods {
                status = "正在识别 \(done + 1)/\(total)：\(file.relativePath) \(method)"
                var text = ""
                var seconds = ""
                var errorText = ""

                if let preflightError = modelErrors["\(method)|\(file.localeID)"] {
                    errorText = preflightError
                } else {
                    do {
                        let result = try await engine.recognize(method: method, url: file.url, localeID: file.localeID)
                        text = result.text
                        seconds = String(format: "%.3f", result.seconds)
                    } catch {
                        if let asrError = error as? ASRError {
                            errorText = asrError.message
                            if let elapsed = asrError.elapsed {
                                seconds = String(format: "%.3f", elapsed)
                            }
                        } else {
                            errorText = error.localizedDescription
                        }
                    }
                }

                if !errorText.isEmpty {
                    errorCount += 1
                }
                rows.append(Row(file: file.relativePath, method: method, text: text, seconds: seconds, error: errorText))
                done += 1
                updateSummary(done: done, total: total, errors: errorCount)
                let logLine = "\(file.relativePath) \(method) \(seconds)s \(errorText.isEmpty ? "text=\(text)" : "error=\(errorText)")"
                appendLog(logLine)
            }
        }

        // 6. 写 UTF-8 CSV 到 App 的 Documents
        let csv = makeCSV()
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let csvURL = documentsURL.appendingPathComponent("apple_asr_result.csv")
        let csvData = Data(csv.utf8)
        do {
            try csvData.write(to: csvURL, options: .atomic)
            appendLog("CSV 已保存：\(csvURL.path)")
        } catch {
            appendLog("CSV 保存失败：\(error.localizedDescription)")
        }

        // 7. 上传到 192.168.0.4:8765
        status = "正在上传结果到 http://192.168.0.4:8765/ …"
        let uploadResult = await CSVUploader.upload(csvData: csvData)
        uploadMessage = uploadResult
        appendLog("上传结果：\(uploadResult)")

        status = "已完成"
        running = false
    }

    private func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    private func makeCSV() -> String {
        var lines: [String] = ["file,method,text,seconds,error"]
        for row in rows {
            let fields = [row.file, row.method, row.text, row.seconds, row.error].map { csvEscape($0) }
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
