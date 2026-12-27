import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var runner = TestRunner()

    var body: some View {
        VStack(spacing: 12) {
            Text("苹果自带语音识别测试")
                .font(.title3.bold())

            Text(runner.summary)
                .font(.headline)
                .multilineTextAlignment(.center)

            Text(runner.status)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Text(runner.uploadMessage)
                .font(.footnote)
                .multilineTextAlignment(.center)

            ScrollView {
                Text(runner.log)
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button("重新跑") {
                runner.start()
            }
            .buttonStyle(.borderedProminent)
            .disabled(runner.running)
        }
        .padding()
        .onAppear {
            // 跑测试期间保持屏幕常亮，避免被自动锁屏挂起。
            UIApplication.shared.isIdleTimerDisabled = true
            runner.start()
        }
    }
}
