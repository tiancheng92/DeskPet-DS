import AppKit
import UniformTypeIdentifiers

// DeepSeek round-trip latency indicator.
extension ChatPanel {
    func measureLatency() {
        guard let session = latencySession else { return }
        if let latencyTask {
            latencyTask.cancel()
            latency.stringValue = "DeepSeek · 超时"
        }
        var request = URLRequest(url: DeepSeekConfig.pingURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false
        latencyTask = Task { @MainActor [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            let value: String
            do {
                let (_, response) = try await session.data(for: request)
                guard response is HTTPURLResponse else { throw URLError(.badServerResponse) }
                let ms = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
                value = "\(ms) ms"
            } catch {
                value = (error as? URLError)?.code == .timedOut ? "超时" : "未连接"
            }
            guard !Task.isCancelled else { return }
            self?.latency.stringValue = "DeepSeek · " + value
            self?.latencyTask = nil
        }
    }
}
