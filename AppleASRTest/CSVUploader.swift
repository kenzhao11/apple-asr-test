import Foundation

enum CSVUploader {
    static let endpoint = URL(string: "http://192.168.0.4:8765/")!
    static func upload(csvData: Data, filename: String, tag: String) async -> String {
        await uploadFile(data: csvData, filename: filename, tag: tag, contentType: "text/csv; charset=utf-8")
    }
    static func uploadFile(data: Data, filename: String, tag: String, contentType: String) async -> String {
        let boundary = "----AppleASRTestBoundary\(UUID().uuidString)"; var body=Data()
        func add(_ s:String){ body.append(s.data(using:.utf8)!) }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"n\"\r\n\r\n\(tag)\r\n")
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"f\"; filename=\"\(filename)\"\r\nContent-Type: \(contentType)\r\n\r\n"); body.append(data); add("\r\n--\(boundary)--\r\n")
        var request=URLRequest(url:endpoint); request.httpMethod="POST"; request.httpBody=body; request.timeoutInterval=60; request.setValue("multipart/form-data; boundary=\(boundary)",forHTTPHeaderField:"Content-Type")
        do { let (d,r)=try await URLSession.shared.data(for:request); let text=String(data:d,encoding:.utf8) ?? ""; let code=(r as? HTTPURLResponse)?.statusCode ?? 0; return (200..<300).contains(code) ? (text.isEmpty ? "上传完成（HTTP \(code)）" : text) : "上传失败（HTTP \(code)）：\(text)" } catch { return "上传失败：\(error.localizedDescription)" }
    }
}
