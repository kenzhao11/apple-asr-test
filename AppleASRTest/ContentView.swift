import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var runner = TestRunner()

    var body: some View {
        VStack(spacing: 10) {
            Text("FireRedASR2 iPhone 速度/内存测试")
                .font(.headline)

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

            HStack(spacing: 12) {
                Button("继续跑") {
                    runner.resume()
                }
                .buttonStyle(.borderedProminent)
                .disabled(runner.running || !runner.canResume)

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
        .onAppear {
            // 跑测试期间保持屏幕常亮，避免被自动锁屏挂起。
            UIApplication.shared.isIdleTimerDisabled = true
            runner.prepareOnLaunch()
        }
    }
}
