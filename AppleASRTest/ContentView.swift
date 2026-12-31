import SwiftUI

struct ContentView: View {
    @StateObject private var e2e = E2ERunner()
    @StateObject private var batch = TestRunner()
    var body: some View {
        TabView {
            e2eView.tabItem { Label("实时样机", systemImage: "mic") }
            batchView.tabItem { Label("批量测试 0.4", systemImage: "list.number") }
        }
    }
    private var e2eView: some View {
        ScrollView { VStack(spacing: 12) {
            Text("面对面中英互译 · 0.5.4 实时样机").font(.headline)
            Text("实时麦克风 → 断句 → Fun-ASR-Nano → 翻译 → 朗读").font(.footnote).foregroundStyle(.secondary)
            HStack { Picker("麦克风模式", selection: $e2e.micMode) { Text("measurement").tag("measurement"); Text("default").tag("default"); Text("voiceChat").tag("voiceChat") }; Picker("静音", selection: $e2e.silenceMs) { Text("600ms").tag(600); Text("800ms").tag(800); Text("1000ms").tag(1000) } }
            TextField("中转地址", text: $e2e.relayURL).textFieldStyle(.roundedBorder).keyboardType(.URL)
            Toggle("朗读译文", isOn: $e2e.ttsEnabled)
            Button("朗读测试") { e2e.speechTest() }.disabled(e2e.running || e2e.processing || e2e.speechTesting).buttonStyle(.bordered)
            Button("用录音文件测试") { e2e.start(.files) }.disabled(e2e.running || e2e.processing || e2e.speechTesting).buttonStyle(.bordered)
            Button(e2e.running ? "停止并处理队列" : "开始") { e2e.running ? e2e.stop() : e2e.start(.microphone) }.disabled(e2e.processing || e2e.speechTesting).buttonStyle(.borderedProminent)
            Text(e2e.status).font(.footnote).foregroundStyle(.secondary)
            GroupBox("原文") { Text(e2e.transcript).frame(maxWidth: .infinity, alignment: .leading) }
            GroupBox("译文") { Text(e2e.translation).font(.title3).frame(maxWidth: .infinity, alignment: .leading) }
            Button("上传 CSV + WAV ZIP") { Task { await e2e.upload() } }.disabled(e2e.running || e2e.processing || e2e.speechTesting).buttonStyle(.bordered)
            GroupBox("最近分段（最多 20）") {
                if e2e.rows.isEmpty { Text("暂无分段").foregroundStyle(.secondary) }
                ForEach(e2e.rows) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("#\(row.id) · \(row.lang) · seg_audio_s \(row.segmentTime) · e2e_voice_s \(row.voiceTime)").font(.caption.monospaced())
                        Text("原文：\(row.original)").font(.caption)
                        Text("译文：\(row.translated)").font(.caption)
                        if !row.error.isEmpty { Text("错误：\(row.error)").font(.caption).foregroundStyle(.red) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                }
            }
            Text(e2e.log).font(.caption2.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
        }.padding() }.onAppear { UIApplication.shared.isIdleTimerDisabled = false }
    }
    private var batchView: some View {
        VStack(spacing: 10) { Text("Fun-ASR-Nano 0.4 批量测试（NG / NC）").font(.headline); Text("60 个 wav 的原有批量测试入口").font(.footnote); Text(batch.summary); Text(batch.status); HStack { Button("开始/继续") { batch.hasExisting ? batch.resume() : batch.startFresh() }.disabled(batch.running); Button("重新跑") { batch.startFresh() }.disabled(batch.running); Button("上传") { batch.uploadExisting() } }; ScrollView { Text(batch.log).font(.caption2.monospaced()).frame(maxWidth:.infinity,alignment:.leading) }.frame(maxHeight:.infinity) }.padding().onAppear { batch.prepareOnLaunch() }
    }
}
