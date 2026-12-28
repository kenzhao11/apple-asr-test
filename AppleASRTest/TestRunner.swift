import Foundation
import Combine
import UIKit

@MainActor
final class TestRunner: ObservableObject {
    @Published var summary: String = "准备中…"
    @Published var status: String = ""
    @Published var uploadMessage: String = ""
    @Published var log: String = ""
    @Published var running: Bool = false
    @Published var canResume: Bool = false
    @Published var hasExisting: Bool = false
    @Published var completedCount: Int = 0
    @Published var totalCount: Int = 0

    private let engine = NanoEngine()
    private let methods = ["NG", "NC"]
    private let csvFileName = "apple_asr_result4.csv"
    private let csvHeader = "file,method,text,seconds,mem_mb,error"
    private let uploadTag = "apple_asr_result4"
    private var task: Task<Void, Never>?

    private var existingKeys: Set<String> = []
    private var existingLoadRows: Set<String> = []
    private var allFiles: [InputFile] = []
    private var errorCount: Int = 0

    private struct InputFile {
        let relativePath: String
        let url: URL
        let localeID: String
    }

    private var csvURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(csvFileName)
    }

    // MARK: - Launch

    func prepareOnLaunch() {
        guard !running else { return }
        allFiles = collectInputFiles()
        totalCount = allFiles.count * methods.count
        guard totalCount > 0 else {
            status = "App 包内没有找到 recordings/1m 或 recordings/2m 下的 wav 文件。"
            summary = "未运行：未找到音频文件"
            return
        }
        refreshExistingState()
        if hasExisting {
            if completedCount >= totalCount {
                summary = "已有完整结果：\(completedCount) / \(totalCount) 条（可点「上传」或「重新跑」）"
                status = "上次已跑完；CSV 在 Documents/\(csvFileName)"
            } else {
                summary = "上次已跑 \(completedCount) / \(totalCount) 条（点「继续跑」补完剩余，或点「上传」上传已有部分）"
                status = "已从 Documents/\(csvFileName) 恢复 \(completedCount) 条结果"
            }
            appendLog("[启动] 检测到已有 CSV：完成 \(completedCount)/\(totalCount) 条，__load__ 行方法=\(existingLoadRows.sorted())")
        } else {
            summary = "准备就绪：0 / \(totalCount) 条"
            status = "全程约 10～20 分钟，请保持屏幕常亮、App 在前台（点「开始跑」）"
            if ProcessInfo.processInfo.environment["ASR_AUTOSTART"] == "1" {
                appendLog("[启动] ASR_AUTOSTART=1，自动开始")
                startFresh()
            }
        }
    }

    // MARK: - Actions

    func startFresh() {
        guard !running else { return }
        if totalCount == 0 || allFiles.isEmpty {
            allFiles = collectInputFiles()
            totalCount = allFiles.count * methods.count
        }
        guard totalCount > 0 else {
            status = "App 包内没有找到 recordings/1m 或 recordings/2m 下的 wav 文件。"
            summary = "未运行：未找到音频文件"
            return
        }
        running = true
        errorCount = 0
        completedCount = 0
        existingKeys = []
        existingLoadRows = []
        hasExisting = false
        canResume = false
        uploadMessage = ""
        log = ""
        summary = "已完成 0 / \(totalCount) 条，出错 0 条"
        status = "准备重新跑…"
        if let headerData = (csvHeader + "\n").data(using: .utf8) {
            do {
                try headerData.write(to: csvURL, options: .atomic)
            } catch {
                appendLog("创建 CSV 失败：\(error.localizedDescription)")
            }
        }
        task = Task { [weak self] in
            await self?.run(resume: false)
        }
    }

    func resume() {
        guard !running else { return }
        if totalCount == 0 || allFiles.isEmpty {
            allFiles = collectInputFiles()
            totalCount = allFiles.count * methods.count
        }
        refreshExistingState()
        guard hasExisting else {
            startFresh()
            return
        }
        running = true
        uploadMessage = ""
        log = ""
        summary = "已完成 \(completedCount) / \(totalCount) 条，出错 \(errorCount) 条"
        status = "准备继续跑…"
        task = Task { [weak self] in
            await self?.run(resume: true)
        }
    }

    func uploadExisting() {
        guard !running else { return }
        guard let data = try? Data(contentsOf: csvURL), !data.isEmpty else {
            uploadMessage = "还没有可上传的 CSV（尚未跑过）"
            return
        }
        uploadMessage = "正在上传…"
        Task { [weak self] in
            guard let self else { return }
            let result = await CSVUploader.upload(csvData: data, filename: self.csvFileName, tag: self.uploadTag)
            self.uploadMessage = result
            self.appendLog("手动上传结果：\(result)")
        }
    }

    // MARK: - Main run loop

    private func run(resume: Bool) async {
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        if allFiles.isEmpty {
            allFiles = collectInputFiles()
            totalCount = allFiles.count * methods.count
        }
        guard !allFiles.isEmpty else {
            status = "没有音频文件可跑"
            running = false
            return
        }
        if resume {
            refreshExistingState()
        }

        appendLog("[诊断] device=\(deviceIdentifier())")
        appendLog("[诊断] model=Fun-ASR-Nano GGUF f16 encoder + Q4_K_M LLM；方法顺序=\(methods.joined(separator: ","))")
        appendLog("[诊断] CSV=\(csvURL.path)")

        var doneCount = resume ? existingKeys.count : 0
        var localErrors = resume ? errorCount : 0
        var loadRows = resume ? existingLoadRows : []

        for method in methods {
            let pending = allFiles.filter { !existingKeys.contains("\(method)|\($0.relativePath)") }
            guard !pending.isEmpty else { continue }

            status = "\(method)：加载模型…"
            let loadStart = ProcessInfo.processInfo.systemUptime
            do {
                let load = try await engine.load(gpu: method == "NG")
                appendLog(String(format: "[%@ 加载] %.3fs mem=%.1fMB %@",
                                 method, load.seconds, load.memory, load.backend))
                if !loadRows.contains(method) {
                    appendCSVRow(["__load__", method, "", String(format: "%.3f", load.seconds),
                                  String(format: "%.1f", load.memory), ""])
                    loadRows.insert(method)
                }
            } catch {
                let message = error.localizedDescription
                appendLog("[\(method) 加载失败] \(message)")
                if !loadRows.contains(method) {
                    appendCSVRow(["__load__", method, "",
                                  String(format: "%.3f", ProcessInfo.processInfo.systemUptime - loadStart),
                                  String(format: "%.1f", currentPhysFootprintMB()), message])
                    loadRows.insert(method)
                }
                for file in pending {
                    if !existingKeys.contains("\(method)|\(file.relativePath)") {
                        appendCSVRow([file.relativePath, method, "", "",
                                      String(format: "%.1f", currentPhysFootprintMB()), message])
                        existingKeys.insert("\(method)|\(file.relativePath)")
                        doneCount += 1
                        localErrors += 1
                        completedCount = doneCount
                        errorCount = localErrors
                    }
                }
                await engine.unload()
                continue
            }
            for file in pending {
                guard !existingKeys.contains("\(method)|\(file.relativePath)") else { continue }
                status = "\(method)：识别 \(doneCount + 1)/\(totalCount)：\(file.relativePath)"
                do {
                    let result = try await engine.recognize(url: file.url)
                    appendCSVRow([file.relativePath, method, result.text,
                                  String(format: "%.3f", result.seconds),
                                  String(format: "%.1f", result.memory), ""])
                    appendLog(String(format: "%@ %@ %.3fs mem=%.1fMB text=%@",
                                     file.relativePath, method, result.seconds, result.memory, result.text))
                } catch {
                    appendCSVRow([file.relativePath, method, "", "",
                                  String(format: "%.1f", currentPhysFootprintMB()), error.localizedDescription])
                    appendLog("\(file.relativePath) \(method) error=\(error.localizedDescription)")
                    localErrors += 1
                }
                existingKeys.insert("\(method)|\(file.relativePath)")
                doneCount += 1
                completedCount = doneCount
                errorCount = localErrors
                summary = "已完成 \(doneCount) / \(totalCount) 条，出错 \(localErrors) 条"
            }
            await engine.unload()
            appendLog("[\(method)] 已释放模型")
        }

        status = "全部跑完，正在自动上传…"
        if let data = try? Data(contentsOf: csvURL), !data.isEmpty {
            let uploadResult = await CSVUploader.upload(csvData: data, filename: csvFileName, tag: uploadTag)
            uploadMessage = uploadResult
            appendLog("自动上传结果：\(uploadResult)")
            if uploadResult.contains("失败") {
                status = "已完成（自动上传失败，可点「上传」重试）"
            } else {
                status = "已完成"
            }
        } else {
            uploadMessage = "没有可上传的 CSV"
            status = "已完成"
        }
        UIApplication.shared.isIdleTimerDisabled = false
        summary = "已完成 \(doneCount) / \(totalCount) 条，出错 \(localErrors) 条"
        canResume = doneCount < totalCount
        hasExisting = doneCount > 0 || !loadRows.isEmpty
        running = false
    }

    // MARK: - CSV

    private func appendCSVRow(_ fields: [String]) {
        let line = fields.map { csvEscape($0) }.joined(separator: ",") + "\n"
        guard let data = line.data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: csvURL.path) {
            if let headerData = (csvHeader + "\n").data(using: .utf8) {
                try? headerData.write(to: csvURL, options: .atomic)
            }
        }
        guard let handle = try? FileHandle(forWritingTo: csvURL) else {
            appendLog("CSV 打开失败：\(csvURL.path)")
            return
        }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.synchronize()
        } catch {
            appendLog("CSV 写入失败：\(error.localizedDescription)")
        }
        try? handle.close()
    }

    private func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    private func parseCSVLine(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        current.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    current.append(c)
                }
            } else {
                if c == "\"" {
                    inQuotes = true
                } else if c == "," {
                    fields.append(current)
                    current = ""
                } else {
                    current.append(c)
                }
            }
            i += 1
        }
        fields.append(current)
        return fields
    }

    private func readExistingCSV() -> [[String]] {
        guard let data = try? Data(contentsOf: csvURL),
              let text = String(data: data, encoding: .utf8) else {
            return []
        }
        var rows: [[String]] = []
        var record = ""
        var quoted = false
        for character in text {
            if character == "\"" { quoted.toggle() }
            if character == "\n" && !quoted {
                let fields = parseCSVLine(record)
                if fields.count == 6 && fields.first != "file" { rows.append(fields) }
                record = ""
            } else {
                record.append(character)
            }
        }
        return rows
    }

    private func refreshExistingState() {
        let rows = readExistingCSV()
        var keys: Set<String> = []
        var loads: Set<String> = []
        var errors = 0
        for row in rows {
            let file = row.count > 0 ? row[0] : ""
            let method = row.count > 1 ? row[1] : ""
            if file == "__load__" {
                if !method.isEmpty { loads.insert(method) }
                continue
            }
            if file.isEmpty || !methods.contains(method) { continue }
            if row.count > 5 && !row[5].isEmpty { continue }
            keys.insert("\(method)|\(file)")
        }
        existingKeys = keys
        existingLoadRows = loads
        errorCount = errors
        completedCount = keys.count
        hasExisting = !keys.isEmpty || !loads.isEmpty
        canResume = hasExisting && completedCount < totalCount
    }

    // MARK: - Helpers

    private func appendLog(_ line: String) {
        log += line + "\n"
        if log.count > 40000 {
            log = String(log.suffix(28000))
        }
        NSLog("[AppleASRTest] %@", line)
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

    private func collectInputFiles() -> [InputFile] {
        let fm = FileManager.default
        guard let root = findRecordingsRoot() else {
            return []
        }
        var result: [InputFile] = []
        for dist in ["1m", "2m"] {
            let dir = root.appendingPathComponent(dist)
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in names.filter({ $0.hasSuffix(".wav") }).sorted() {
                let localeID = name.hasPrefix("zh_") ? "zh-CN" : "en-US"
                result.append(InputFile(
                    relativePath: "\(dist)/\(name)",
                    url: dir.appendingPathComponent(name),
                    localeID: localeID
                ))
            }
        }
        if let spec = ProcessInfo.processInfo.environment["ASR_FILES"], !spec.isEmpty {
            let wanted = spec.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let filtered = wanted.compactMap { path in result.first(where: { $0.relativePath == path }) }
            return filtered
        }
        if let limitString = ProcessInfo.processInfo.environment["ASR_LIMIT"],
           let limit = Int(limitString), limit > 0 {
            return Array(result.prefix(limit))
        }
        return result
    }
}
