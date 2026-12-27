import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var runner = TestRunner()

    var body: some View {
        VStack(spacing: 10) {
            Text("FireRedASR2 提速测试（T2 / T6 / C4 / A1rt）")
                .font(.headline)
                .multilineTextAlignment(.center)

            Text("全程约 20 分钟，请保持屏幕常亮、App 在前台")
                .font(.footnote.bold())
                .foregroundStyle(.orange)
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
        .onAppear {
            // 跑测试期间保持屏幕常亮，避免被自动锁屏挂起。
            UIApplication.shared.isIdleTimerDisabled = true
            runner.prepareOnLaunch()
        }
    }
}
