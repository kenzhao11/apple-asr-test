import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var runner = TestRunner()

    var body: some View {
        VStack(spacing: 10) {
            Text("Fun-ASR-Nano 速度测试（NG / NC）")
                .font(.headline)
                .multilineTextAlignment(.center)

            Text("全程约 10～20 分钟，请保持屏幕常亮、App 在前台")
                .font(.footnote.bold())
                .foregroundStyle(.orange)
                .multilineTextAlignment(.center)

            Text("Fun-ASR-Nano：NG 使用 GPU，NC 使用 CPU")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Text(runner.summary)
                .font(.subheadline.bold())
                .multilineTextAlignment(.center)

            Text(runner.status)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Text(runner.uploadMessage)
                .font(.footnote)
                .foregroundStyle(runner.uploadMessage.contains("失败") ? .red : .primary)
                .multilineTextAlignment(.center)

            HStack(spacing: 10) {
                if runner.hasExisting {
                    Button("继续跑") {
                        runner.resume()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(runner.running || !runner.canResume)
                } else {
                    Button("开始跑") {
                        runner.startFresh()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(runner.running)
                }

                Button("重新跑") {
                    runner.startFresh()
                }
                .buttonStyle(.bordered)
                .disabled(runner.running)

                Button("上传") {
                    runner.uploadExisting()
                }
                .buttonStyle(.bordered)
                .disabled(runner.running)
            }

            ScrollView {
                Text(runner.log)
                    .font(.caption2.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding()
        .onAppear { runner.prepareOnLaunch() }
    }
}
