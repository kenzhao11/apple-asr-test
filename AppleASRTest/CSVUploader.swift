import Foundation

enum CSVUploader {
    static let endpoint = URL(string: "http://192.168.0.4:8765/")!

    /// 以 multipart/form-data 上传 CSV：
    /// - 文件字段名 f，文件名以 .csv 结尾
    /// - 文本字段 n = apple_asr_result
    static func upload(csvData: Data, filename: String = "apple_asr_result.csv") async -> String {
        let boundary = "----AppleASRTestBoundary\(UUID().uuidString)"
        var body = Data()

        func append(_ string: String) {
            if let data = string.data(using: .utf8) {
                body.append(data)
            }
        }

        // 文本字段 n
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"n\"\r\n\r\n")
        append("apple_asr_result\r\n")

        // 文件字段 f
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"f\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: text/csv; charset=utf-8\r\n\r\n")
        body.append(csvData)
        append("\r\n")
        append("--\(boundary)--\r\n")

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            let text = String(data: data, encoding: .utf8) ?? ""
            if let http = response as? HTTPURLResponse {
                if (200..<300).contains(http.statusCode) {
                    return text.isEmpty ? "上传完成（HTTP \(http.statusCode)），服务器无返回内容" : text
                }
                return "上传失败（HTTP \(http.statusCode)）：\(text)"
            }
            return text.isEmpty ? "上传完成，无返回内容" : text
        } catch {
            return "上传失败：\(error.localizedDescription)"
        }
    }
}
