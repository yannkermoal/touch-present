import AppKit
import Foundation

// Discussions avec l'IA : qui répond, et ce qui part à chaque message.

enum ChatConfig {
    /// La fenêtre de discussion, son raccourci, son bouton dans le dock (activée par défaut ; rien ne part sans message).
    static var enabled: Bool { UserDefaults.standard.object(forKey: "chatEnabled") as? Bool ?? true }
    /// Ce que l'IA doit savoir dans toutes les discussions (« Je suis architecte, réponds court »).
    static var instructions: String {
        (UserDefaults.standard.string(forKey: "chatInstructions") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Le modèle qui répond dans une discussion.
struct ChatEngine: Identifiable, Equatable {
    enum Maker { case claude, gemini, local }

    /// « claude-sonnet-5-6 », « gemini » ou « local » : c'est ce que la discussion retient.
    let id: String

    var maker: Maker { id == "gemini" ? .gemini : id == "local" ? .local : .claude }
    var name: String {
        switch maker {
        case .claude: return ClaudeConfig.name(id)
        case .gemini: return "Gemini"
        case .local: return LocalServer.chatModel
        }
    }
    var makerTitle: String {
        switch maker {
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .local: return String(localized: "Modèle local")
        }
    }
    var note: String {
        switch maker {
        case .claude: return ClaudeConfig.models.first { $0.id == id }?.note ?? ""
        case .gemini: return "Google AI Studio"
        case .local: return String(localized: "rien ne sort de votre réseau")
        }
    }

    static var all: [ChatEngine] {
        var list: [ChatEngine] = []
        if KeyVault.has(.claude) { list += ClaudeConfig.models.map { ChatEngine(id: $0.id) } }
        if KeyVault.has(.google) { list.append(ChatEngine(id: "gemini")) }
        // Le serveur local a une adresse par défaut : on ne le propose que s'il a été choisi ou réglé.
        if ClaudeConfig.provider == .local || UserDefaults.standard.object(forKey: "localChatModel") != nil { list.append(ChatEngine(id: "local")) }
        return list
    }

    static let lastKey = "chatEngine"
    /// Celui de la dernière discussion, sinon celui des réponses du lanceur ; nil : aucune IA réglée.
    static var preferred: ChatEngine? {
        let usual: String
        switch ClaudeConfig.provider {
        case .claude: usual = ClaudeConfig.model
        case .gemini: usual = "gemini"
        case .local: usual = "local"
        }
        return available(UserDefaults.standard.string(forKey: lastKey)) ?? available(usual) ?? all.first
    }

    /// Le modèle demandé s'il est encore utilisable (un modèle Claude retiré laisse place à l'actuel de sa famille).
    static func available(_ id: String?) -> ChatEngine? {
        guard let id else { return nil }
        let current = id.hasPrefix("claude-") ? ClaudeConfig.offered(id) : id
        return all.first { $0.id == current }
    }
}

extension ChatIdea {
    /// Ce que ce modèle sait faire ici.
    static func offered(_ maker: ChatEngine.Maker?) -> [Self] {
        switch maker {
        case .claude: return allCases
        case .gemini: return [.diagram, .page, .comparison]
        case .local: return [.diagram, .comparison]
        case nil: return []
        }
    }
}

enum ChatWire {
    typealias Part = ChatPart
    static func textLimit(_ maker: ChatEngine.Maker) -> Int { maker == .local ? 24_000 : ChatPart.textLimit }

    /// La discussion, à la mesure de ce que le modèle sait lire.
    static func parts(_ messages: [ChatMessage], folder: URL, maker: ChatEngine.Maker) -> [Part] {
        ChatPart.read(messages, folder: folder, textLimit: textLimit(maker), papers: maker != .local)
    }

    /// Ce qui part pour un message. `spoken` : la réponse sera dite à voix haute.
    static func order(_ engine: ChatEngine, _ talk: ChatTalk, parts: [Part], passages: [PassageHit], project: ChatProject?, spoken: Bool) -> ChatOrder {
        let options = talk.options, claude = engine.maker == .claude
        return ChatOrder(parts: parts, passages: passages.enumerated().map { ClaudeClient.Passage(title: ClaudeAnswer.title(of: $1), text: ClaudeAnswer.text(of: $1, rank: $0)) },
                         web: claude && options.web, deep: claude && options.deep && !spoken, files: claude && options.files == true && !spoken,
                         container: talk.container, style: options.style.flatMap(ChatStyle.init), spoken: spoken, instructions: ChatConfig.instructions,
                         project: project, drawing: ClaudeAnswer.visualRule(weather: true), numbering: claude ? "" : ClaudeAnswer.numberingRule,
                         creates: engine.maker != .local)
    }

    // MARK: Requêtes

    static func client(_ engine: ChatEngine) throws -> ClaudeClient {
        guard let key = KeyVault.read(.claude) else { throw OnlineAI.Failure(message: String(localized: "Clé Claude illisible dans le trousseau.")) }
        return ClaudeClient(key: key, model: engine.id)
    }

    /// Gemini ou un modèle local ; Claude passe par `ClaudeClient`. `parts` : la discussion, le nouveau message à la fin ;
    /// `passages` : extraits des documents pour ce message.
    static func request(_ engine: ChatEngine, parts: [Part], passages: [PassageHit] = [], system: String, short: Bool = false) throws -> URLRequest {
        guard engine.maker == .gemini else { return try local(parts, passages, system) }
        guard let key = KeyVault.read(.google) else { throw OnlineAI.Failure(message: String(localized: "Clé Google AI Studio illisible dans le trousseau.")) }
        return try gemini(parts, passages, system: system, short: short, key: key)
    }

    private static func withPassages(_ text: String, _ passages: [PassageHit]) -> String {
        passages.isEmpty ? text : "Passages :\n\n\(ClaudeAnswer.numbered(passages))\n\nQuestion : \(text)"
    }

    static func gemini(_ parts: [Part], _ passages: [PassageHit] = [], system: String, short: Bool = false, key: String) throws -> URLRequest {
        let contents: [[String: Any]] = parts.enumerated().map { i, part in
            let images: [[String: Any]] = part.papers.map { ["inline_data": ["mime_type": "application/pdf", "data": $0.data]] }
                + part.images.map { ["inline_data": ["mime_type": $0.mediaType, "data": $0.data]] }
            let text = i == parts.count - 1 ? withPassages(part.text, passages) : part.text
            return ["role": part.user ? "user" : "model", "parts": images + [["text": text.isEmpty ? "Regarde ce qui est joint." : text]]]
        }
        let body: [String: Any] = ["system_instruction": ["parts": [["text": system]]], "contents": contents,
                                   "generationConfig": ["maxOutputTokens": short ? 2000 : 16_000]]
        var request = URLRequest(url: URL(string:
            "https://generativelanguage.googleapis.com/v1beta/models/\(ClaudeConfig.geminiModel):streamGenerateContent?alt=sse")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func local(_ parts: [Part], _ passages: [PassageHit], _ system: String) throws -> URLRequest {
        let model = LocalServer.chatModel
        let noThink = model.lowercased().contains("qwen3") ? " /no_think" : ""
        let messages: [[String: Any]] = parts.enumerated().map { i, part in
            let last = i == parts.count - 1
            let text = (last ? withPassages(part.text, passages) : part.text) + (last ? noThink : "")
            guard !part.images.isEmpty else { return ["role": part.user ? "user" : "assistant", "content": text] }
            let images: [[String: Any]] = part.images.map { ["type": "image_url", "image_url": ["url": "data:\($0.mediaType);base64,\($0.data)"]] }
            return ["role": "user", "content": images + [["type": "text", "text": text]]]
        }
        return try LocalServer.request("/chat/completions", body: ["model": model, "stream": true,
                                                                   "messages": [["role": "system", "content": system]] + messages])
    }

    /// La demande de titre part au même fournisseur que la discussion.
    static func titleRequest(_ engine: ChatEngine, question: String, answer: String) throws -> URLRequest {
        try request(engine, parts: [Part(user: true, text: ChatPrompt.titleQuestion(question, answer))], system: ChatPrompt.titleRule, short: true)
    }
}
