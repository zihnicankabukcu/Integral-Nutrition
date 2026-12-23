import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum AIProvider: String, CaseIterable, Identifiable, Sendable {
    case openai = "ChatGPT (OpenAI)"
    case claude = "Claude"
    case gemini = "Gemini"
    case one = "One AI API Key"
    case inferway = "Inferway"
    case malibu = "Malibu"

    var id: String { base.host! }
    var base: URL {
        switch self {
        case .openai: return URL(string: "https://api.openai.com/v1/")!
        case .claude: return URL(string: "https://api.anthropic.com/v1/")!
        case .gemini: return URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/")!
        case .one: return URL(string: "https://api.oneaiapikey.com/v1/")!
        case .inferway: return URL(string: "https://api.inferway.ai/v1/")!
        case .malibu: return URL(string: "https://api.malibu.tech/v1/")!
        }
    }

    enum Failure: LocalizedError {
        case key, response, http(Int)
        var errorDescription: String? {
            switch self {
            case .key: return "Geçerli bir API anahtarı kaydet."
            case .response: return "Beklenen yanıt alınamadı. Metin destekleyen bir model seç veya model kimliğini elle gir."
            case .http(401), .http(403): return "Anahtarı ve model erişim iznini kontrol et."
            case .http(402): return "Sağlayıcı hesabındaki bakiyeyi kontrol et."
            case .http(429): return "Kota veya istek sınırına ulaşıldı."
            case .http(let code): return "Sağlayıcı isteği tamamlayamadı (HTTP \(code))."
            }
        }
    }

    func request(key: String, question: (model: String, text: String)? = nil) throws -> URLRequest {
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.key }
        let path = question == nil ? "models" : (self == .claude ? "messages" : "chat/completions")
        var r = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 90)
        if self == .claude {
            r.setValue(key, forHTTPHeaderField: "x-api-key")
            r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        if let q = question {
            var body: [String: Any] = ["model": q.model, "messages": [["role":"user", "content":q.text]]]
            if self == .claude { body["max_tokens"] = 2048 }
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return r
    }

    func parse(_ data: Data, listing: Bool) throws -> [String] {
        typealias Object = [String: Any]
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? Object else { throw Failure.response }
        if listing {
            let models = (obj["data"] as? [Object] ?? []).compactMap { $0["id"] as? String }
            let result = Set(models.filter { !$0.isEmpty }).sorted()
            guard !result.isEmpty else { throw Failure.response }
            return result
        }
        let answer: String?
        if self == .claude {
            answer = (obj["content"] as? [Object])?.compactMap { $0["text"] as? String }.joined(separator: "\n")
        } else {
            let first = (obj["choices"] as? [Object])?.first
            answer = (first?["message"] as? Object)?["content"] as? String
        }
        guard let answer, !answer.isEmpty else { throw Failure.response }
        return [answer]
    }

    func send(key: String, question: (model: String, text: String)? = nil) async throws -> [String] {
        let r = try request(key: key, question: question)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: r)
        guard let http = response as? HTTPURLResponse else { throw Failure.response }
        guard 200..<300 ~= http.statusCode else { throw Failure.http(http.statusCode) }
        return try parse(data, listing: question == nil)
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
