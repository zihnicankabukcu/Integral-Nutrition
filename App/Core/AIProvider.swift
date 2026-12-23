import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct AIProvider: Identifiable, Equatable, Sendable {
    enum Format: String, Codable, CaseIterable, Sendable {
        case chat = "Chat Completions"
        case messages = "Anthropic Messages"
        case responses = "OpenAI Responses"
        var path: String {
            switch self {
            case .chat: return "chat/completions"
            case .messages: return "messages"
            case .responses: return "responses"
            }
        }
    }

    enum Auth: String, Codable, CaseIterable, Sendable {
        case bearer = "Bearer"
        case anthropic = "x-api-key"
        case apiKey = "api-key"
        case google = "x-goog-api-key"
        case none = "Anahtarsız"
    }

    struct Profile: Codable, Identifiable, Sendable {
        let id: UUID
        let name: String
        let address: String
        let format: Format
        let auth: Auth
    }

    let rawValue: String
    let base: URL
    let format: Format
    let auth: Auth
    let profileID: UUID?
    var id: String {
        guard let profileID else { return base.host! }
        return "custom-" + profileID.uuidString + "-" + base.absoluteString
    }
    var selection: String { profileID?.uuidString ?? rawValue }
    private init(_ title: String, _ url: String, _ format: Format = .chat, _ auth: Auth = .bearer) {
        rawValue = title
        base = URL(string: url)!
        self.format = format
        self.auth = auth
        profileID = nil
    }
    static let openai = AIProvider("ChatGPT (OpenAI)", "https://api.openai.com/v1/")
    static let claude = AIProvider("Claude", "https://api.anthropic.com/v1/", .messages, .anthropic)
    static let allCases: [AIProvider] = [
        openai, claude,
        AIProvider("Gemini", "https://generativelanguage.googleapis.com/v1beta/openai/"),
        AIProvider("One AI API Key", "https://api.oneaiapikey.com/v1/"),
        AIProvider("Inferway", "https://api.inferway.ai/v1/"),
        AIProvider("Malibu", "https://api.malibu.tech/v1/")
    ]

    init?(_ profile: Profile) {
        let address = profile.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !address.contains("\\"), !address.contains(where: { $0.isWhitespace }),
              let url = URL(string: address), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        var root = url
        for candidate in Format.allCases where url.path.hasSuffix("/" + candidate.path) {
            guard candidate == profile.format else { return nil }
            for _ in candidate.path.split(separator: "/") { root.deleteLastPathComponent() }
            break
        }
        rawValue = title
        base = root
        format = profile.format
        auth = profile.auth
        profileID = profile.id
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

    func request(key: String, question: (model: String, text: String)? = nil, photo: Data? = nil) throws -> URLRequest {
        guard auth == .none || (!key.isEmpty && key.utf8.allSatisfy({ (33...126).contains($0) })) else { throw Failure.key }
        let path = question == nil ? "models" : format.path
        var r = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 90)
        switch auth {
        case .none: break
        case .bearer: r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        default: r.setValue(key, forHTTPHeaderField: auth.rawValue)
        }
        if format == .messages { r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        if let q = question {
            var body: [String: Any] = ["model": q.model, "messages": [["role":"user", "content":q.text]]]
            if format == .responses { body = ["model": q.model, "input": q.text] }
            if format == .messages { body["max_tokens"] = 2048 }
            if let photo {
                let encoded = photo.base64EncodedString()
                let url = "data:image/jpeg;base64," + encoded
                let block: [String: Any]
                switch format {
                case .messages:
                    block = ["type":"image", "source":["type":"base64", "media_type":"image/jpeg", "data":encoded]]
                case .responses:
                    block = ["type":"input_image", "image_url":url]
                case .chat:
                    block = ["type":"image_url", "image_url":["url":url]]
                }
                let content: [[String: Any]] = [block, ["type":format == .responses ? "input_text" : "text", "text":q.text]]
                let message: [String: Any] = ["role":"user", "content":content]
                body[format == .responses ? "input" : "messages"] = [message]
            }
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
        if format == .responses {
            let output = obj["output"] as? [Object] ?? []
            let blocks = output.flatMap { $0["content"] as? [Object] ?? [] }
            answer = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        } else if format == .messages {
            answer = (obj["content"] as? [Object])?.compactMap { $0["text"] as? String }.joined(separator: "\n")
        } else {
            let first = (obj["choices"] as? [Object])?.first
            answer = (first?["message"] as? Object)?["content"] as? String
        }
        guard let answer, !answer.isEmpty else { throw Failure.response }
        return [answer]
    }

    func send(key: String, question: (model: String, text: String)? = nil, photo: Data? = nil) async throws -> [String] {
        let r = try request(key: key, question: question, photo: photo)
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
