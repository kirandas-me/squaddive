import Foundation

/// Minimal Messages API client over raw HTTP (Swift has no official Anthropic SDK).
/// Bodies stay as untyped JSON so assistant content (incl. thinking blocks) is echoed back byte-for-byte.
final class AnthropicClient {
    struct APIError: Error, LocalizedError {
        let status: Int; let message: String
        var errorDescription: String? { "API \(status): \(message)" }
    }

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 300
        c.timeoutIntervalForResource = 600
        return URLSession(configuration: c)
    }()

    /// Optional features we turn off for the rest of the session if the API rejects them.
    private(set) var useFallbacks = true
    private(set) var useProgressUpdates = true

    func send(_ body: [String: Any], apiKey: String) async throws -> [String: Any] {
        var attempt = 0
        while true {
            attempt += 1
            var b = body
            var betas: [String] = []
            let model = b["model"] as? String ?? ""
            if useFallbacks, !model.contains("haiku") {
                b["fallbacks"] = "default"
                betas.append("server-side-fallback-2026-07-01")
            }
            if useProgressUpdates, !model.contains("haiku") {
                b["thinking"] = ["type": "adaptive", "display": "updates"]
                betas.append("thinking-display-updates-2026-08-18")
            } else {
                b["thinking"] = ["type": "adaptive"]
            }

            var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "content-type")
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            if !betas.isEmpty { req.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta") }
            req.httpBody = try JSONSerialization.data(withJSONObject: b)

            let (data, resp) = try await session.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            if status == 200 { return json }

            let msg = ((json["error"] as? [String: Any])?["message"] as? String) ?? String(decoding: data.prefix(500), as: UTF8.self)
            if status == 400 {
                let m = msg.lowercased()
                if useFallbacks, m.contains("fallback") { useFallbacks = false; continue }
                if useProgressUpdates, m.contains("display") || m.contains("thinking-display") { useProgressUpdates = false; continue }
            }
            let retryable = status == 429 || status == 529 || status >= 500 || status == 0
            if retryable, attempt < 4 {
                let wait = Double((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after") ?? "") ?? pow(2, Double(attempt))
                try await Task.sleep(nanoseconds: UInt64(min(wait, 20) * 1_000_000_000))
                continue
            }
            throw APIError(status: status, message: msg)
        }
    }
}
