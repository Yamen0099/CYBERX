import Foundation

enum AIError: LocalizedError {
    case missingKey
    case server(String)
    var errorDescription: String? {
        switch self {
        case .missingKey: return "أدخل مفتاح API الخاص بك من تبويب الإعدادات أولاً."
        case .server(let m): return m
        }
    }
}

/// Real AI chat using the user's own API key (entered in Settings, kept in Keychain).
/// The app ships with no key and makes no AI call until the user provides one.
struct AIService {
    static func ask(provider: AIProvider, model: String, apiKey: String,
                    question: String, marketContext: String) async throws -> String {
        let system = """
        أنت محلل ذهب XAU/USD داخل تطبيق EH12. أجب بالعربية بوضوح واختصار.
        اعتمد على بيانات السوق المرفقة فقط، واذكر الاتجاه والدخول ووقف الخسارة والهدف إن طُلب.
        لا تعد بأرباح مضمونة أبداً، وذكّر أن التداول فيه مخاطرة وأن التنفيذ الحالي ورقي تجريبي.
        بيانات السوق: \(marketContext)
        """
        return try await complete(provider: provider, model: model, apiKey: apiKey,
                                  system: system, question: question, maxTokens: nil)
    }

    /// Cheap real round-trip used by the Settings "test connection" button.
    /// Returns the model's (tiny) reply; throws with the provider's own message on failure.
    static func testConnection(provider: AIProvider, model: String, apiKey: String) async throws -> String {
        try await complete(provider: provider, model: model, apiKey: apiKey,
                           system: "أجب بكلمة واحدة فقط.",
                           question: "قل: متصل",
                           maxTokens: 16)
    }

    private static func complete(provider: AIProvider, model: String, apiKey: String,
                                 system: String, question: String, maxTokens: Int?) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIError.missingKey }
        var chosenModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if chosenModel.isEmpty { chosenModel = provider.defaultModel }
        switch provider {
        case .openAI:
            return try await openAI(model: chosenModel, key: key, system: system,
                                    question: question, maxTokens: maxTokens)
        case .gemini:
            // Accept "models/gemini-…" pasted from Google AI Studio as well as the bare name.
            if chosenModel.hasPrefix("models/") { chosenModel = String(chosenModel.dropFirst(7)) }
            return try await gemini(model: chosenModel, key: key, system: system,
                                    question: question, maxTokens: maxTokens)
        }
    }

    private static func openAI(model: String, key: String, system: String,
                               question: String, maxTokens: Int?) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 60
        var body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": question]
            ]
        ]
        if let maxTokens { body["max_tokens"] = maxTokens }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw AIError.server(serverMessage(data: data, provider: "OpenAI",
                                               status: (response as? HTTPURLResponse)?.statusCode))
        }
        struct Resp: Decodable {
            struct Choice: Decodable { struct Msg: Decodable { let content: String? }; let message: Msg }
            let choices: [Choice]
        }
        let decoded = try JSONDecoder().decode(Resp.self, from: data)
        guard let text = decoded.choices.first?.message.content, !text.isEmpty else {
            throw AIError.server("رد فارغ من النموذج.")
        }
        return text
    }

    private static func gemini(model: String, key: String, system: String,
                               question: String, maxTokens: Int?) async throws -> String {
        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = 60
        var body: [String: Any] = [
            "system_instruction": ["parts": [["text": system]]],
            "contents": [["parts": [["text": question]]]]
        ]
        if let maxTokens { body["generationConfig"] = ["maxOutputTokens": maxTokens] }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw AIError.server(serverMessage(data: data, provider: "Gemini",
                                               status: (response as? HTTPURLResponse)?.statusCode))
        }
        struct Resp: Decodable {
            struct Candidate: Decodable {
                struct Content: Decodable { struct Part: Decodable { let text: String? }; let parts: [Part]? }
                let content: Content?
            }
            let candidates: [Candidate]?
        }
        let decoded = try JSONDecoder().decode(Resp.self, from: data)
        let text = decoded.candidates?.first?.content?.parts?.compactMap(\.text).joined(separator: "\n") ?? ""
        guard !text.isEmpty else { throw AIError.server("رد فارغ من النموذج (قد يكون محجوباً بفلاتر الأمان).") }
        return text
    }

    /// Surface the provider's own error message instead of a generic guess.
    private static func serverMessage(data: Data, provider: String, status: Int?) -> String {
        struct ErrResp: Decodable {
            struct Err: Decodable { let message: String? }
            let error: Err?
        }
        if let decoded = try? JSONDecoder().decode(ErrResp.self, from: data),
           let message = decoded.error?.message, !message.isEmpty {
            return "\(provider): \(message)"
        }
        return "رفض \(provider) الطلب (رمز \(status.map(String.init) ?? "؟")). تأكد من المفتاح واسم النموذج والرصيد."
    }
}
