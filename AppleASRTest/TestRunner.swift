import Foundation
import Combine

@MainActor
final class TestRunner: ObservableObject {
    @Published var summary: String = "准备中…"
    @Published var status: String = ""
    @Published var uploadMessage: String = ""
    @Published var log: String = ""
    @Published var running: Bool = false
    @Published var canResume: Bool = false
    @Published var completedCount: Int = 0
    @Published var totalCount: Int = 0

    private let engine = FireRedEngine()
    private let csvFileName = "apple_asr_result2.csv"
    private let csvHeader = "file,method,text,seconds,mem_mb,error"
    private let uploadTag = "apple_asr_result2"
    private var task: Task<Void, Never>?

    private var hasExistingCSV = false
    private var existingHasLoadRow = false
    private var existingFiles: Set<String> = []
    private var allFiles: [InputFile] = []
    private var errorCount: Int = 0

    private struct InputFile {
        let relativePath: String
        let url: URL
    }

    private var csvURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(csvFileName)
    }

    // MARK: - Launch

    func prepareOnLaunch() {
        guard !running else { return }
        allFiles = collectInputFiles()
        totalCount = allFiles.count
        guard totalCount > 0 else {
            status = "App 包内没有找到 recordings/1m 或 recordings/2m 下的 wav 文件。"
            summary = "未运行：未找到音频文件"
            return
        }
        refreshExistingState()
        if hasExistingCSV {
            if completedCount >= totalCount {
                summary = "已有完整结果：\(completedCount) / \(totalCount) 条（可点「上传」或「重新跑」）"
                status = "上次已跑完 \(totalCount) 个文件；CSV 在 Documents/\(csvFileName)"
            } else {
                summary = "上次已跑 \(completedCount) / \(totalCount) 条（点「继续跑」接着跑，或点「上传」上传已有部分）"
                status = "已从 Documents/\(csvFileName) 恢复 \(completedCount) 条结果"
            }
            appendLog("[启动] 检测到已有 CSV：完成 \(completedCount)/\(totalCount) 个文件，hasLoadRow=\(existingHasLoadRow)")
        } else {
            startFresh()
        }
    }

    // MARK: - Actions

    func startFresh() {
        guard !running else { return }
        if totalCount == 0 {
            allFiles = collectInputFiles()
            totalCount = allFiles.count
        }
        guard totalCount > 0 else {
            status = "App 包内没有找到 recordings/1m 或 recordings/2m 下的 wav 文件。"
            summary = "未运行：未找到音频文件"
            return
        }
        running = true
        errorCount = 0
        completedCount = 0
        existingFiles = []
        existingHasLoadRow = false
        hasExistingCSV = false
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
        if totalCount == 0 {
            allFiles = collectInputFiles()
            totalCount = allFiles.count
        }
        refreshExistingState()
        guard hasExistingCSV else {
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
        if allFiles.isEmpty {
            allFiles = collectInputFiles()
            totalCount = allFiles.count
        }
        guard !allFiles.isEmpty else {
            status = "没有音频文件可跑"
            running = false
            return
        }
        if resume {
            refreshExistingState()
        }

        let pending: [InputFile]
        if resume {
            pending = allFiles.filter { !existingFiles.contains($0.relativePath) }
        } else {
            pending = allFiles
        }

        appendLog("[诊断] device=\(deviceIdentifier()) physicalMemoryGB=\(String(format: "%.1f", Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0))")
        appendLog("[诊断] model=FireRedASR2-AED int8 (encoder.int8.onnx, decoder.int8.onnx, tokens.txt) num_threads=4 decoding=greedy_search")
        appendLog("[诊断] CSV=\(csvURL.path)")
        appendLog("[计划] 共 \(allFiles.count) 个文件，待跑 \(pending.count) 个（method=F）")

        var doneFiles = resume ? completedCount : 0
        var localErrors = resume ? errorCount : 0
        var hasLoadRow = resume && existingHasLoadRow

        if !pending.isEmpty {
            status = "正在加载 FireRedASR2-AED 模型（约 1.2 GB，可能需要几十秒）…"
            do {
                let load = try await engine.loadModel()
                appendLog(String(
                    format: "[模型加载] %.3f s, phys_footprint=%.1f MB, available=%.1f MB, sherpa-onnx=%@, onnxruntime=%@",
                    load.seconds, load.memMB, load.availableMB, load.sherpaVersion, load.onnxruntimeVersion
                ))
                if !hasLoadRow {
                    appendCSVRow(["__load__", "F", "", String(format: "%.3f", load.seconds), String(format: "%.1f", load.memMB), ""])
                    hasLoadRow = true
                } else {
                    appendLog("[模型加载] CSV 已有 __load__ 行，本次加载时间不重复写入")
                }
            } catch {
                status = "模型加载失败：\(error.localizedDescription)"
                appendLog("[模型加载失败] \(error.localizedDescription)")
                summary = "已完成 \(doneFiles) / \(totalCount) 条，出错 \(localErrors) 条"
                canResume = doneFiles < totalCount || hasLoadRow
                running = false
                return
            }

            for (index, file) in pending.enumerated() {
                status = "正在识别 \(doneFiles + 1)/\(totalCount)：\(file.relativePath)（本轮 \(index + 1)/\(pending.count)）"
                var text = ""
                var seconds = ""
                var memMB = ""
                var errorText = ""
                do {
                    let result = try await engine.recognize(url: file.url)
                    text = result.text
                    seconds = String(format: "%.3f", result.seconds)
                    memMB = String(format: "%.1f", result.memMB)
                    appendLog(String(
                        format: "%@ F %.3fs mem=%.1fMB avail=%.1fMB text=%@",
                        file.relativePath, result.seconds, result.memMB, result.availableMB, text
                    ))
                } catch {
                    errorText = error.localizedDescription
                    memMB = String(format: "%.1f", currentPhysFootprintMB())
                    appendLog("\(file.relativePath) F error=\(errorText)")
                }
                if !errorText.isEmpty {
                    localErrors += 1
                }
                appendCSVRow([file.relativePath, "F", text, seconds, memMB, errorText])
                doneFiles += 1
                completedCount = doneFiles
                errorCount = localErrors
                summary = "已完成 \(doneFiles) / \(totalCount) 条，出错 \(localErrors) 条"
            }
        } else {
            appendLog("[计划] 没有剩余文件需要跑")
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
        summary = "已完成 \(doneFiles) / \(totalCount) 条，出错 \(localErrors) 条"
        canResume = doneFiles < totalCount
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
        for rawLine in text.split(whereSeparator: { $0.isNewline }) {
            let line = String(rawLine)
            if line.isEmpty { continue }
            let fields = parseCSVLine(line)
            if fields.first == "file" { continue }
            rows.append(fields)
        }
        return rows
    }

    private func refreshExistingState() {
        let rows = readExistingCSV()
        let fileRows = rows.filter { ($0.first ?? "") != "__load__" }
        existingFiles = Set(fileRows.compactMap { $0.first }.filter { !$0.isEmpty })
        existingHasLoadRow = rows.contains { ($0.first ?? "") == "__load__" }
        errorCount = fileRows.filter { $0.count > 5 && !$0[5].isEmpty }.count
        completedCount = existingFiles.count
        hasExistingCSV = completedCount > 0 || existingHasLoadRow
        canResume = hasExistingCSV && completedCount < totalCount
    }

    // MARK: - Helpers

    private func appendLog(_ line: String) {
        log += line + "\n"
        if log.count > 30000 {
            log = String(log.suffix(20000))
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
                result.append(InputFile(relativePath: "\(dist)/\(name)", url: dir.appendingPathComponent(name)))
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
