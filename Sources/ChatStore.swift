import AppKit
import Combine
import PDFKit

// Discussions avec l'IA : leur contenu, leur enregistrement sur ce Mac et l'arrivée des réponses.

extension ChatOptions {
    private static let key = "chatOptions"
    static var last: ChatOptions {
        get {
            var options = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ChatOptions.self, from: $0) }
                ?? ChatOptions(web: ClaudeConfig.searchesWeb)
            options.engine = ChatEngine.preferred?.id
            // Consulter ses documents se décide discussion par discussion.
            options.library = nil
            return options
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: key) }
            if let engine = newValue.engine { UserDefaults.standard.set(engine, forKey: ChatEngine.lastKey) }
        }
    }

    /// Le modèle choisi, ou celui par défaut si sa clé a été retirée.
    var usable: ChatEngine? { ChatEngine.available(engine) ?? ChatEngine.preferred }
}

/// Pièce jointe pas encore envoyée.
struct ChatUpload: Identifiable, Equatable {
    let id = UUID()
    let kind: ChatAttachment.Kind
    let name: String
    let data: Data
    let fileExtension: String
    /// Le PDF entier, quand il est assez court pour que l'IA en voie aussi les images.
    var whole: Data?
    var preview: NSImage?

    static func == (a: ChatUpload, b: ChatUpload) -> Bool { a.id == b.id }

    static let documentLimit = 60_000
    /// Au-delà, seul le texte d'un PDF part : chaque page montrée coûte autant qu'une photo.
    static let paperPages = 20, paperBytes = 6_000_000

    static func image(_ image: CGImage, name: String) -> ChatUpload? {
        guard let encoded = ClaudeAnswer.encode(image), let data = Data(base64Encoded: encoded.data) else { return nil }
        return ChatUpload(kind: .image, name: name, data: data, fileExtension: encoded.mediaType == "image/jpeg" ? "jpg" : "png",
                          preview: NSImage(data: data))
    }

    /// Une image, un PDF ou un fichier texte du disque ; l'erreur dit pourquoi il ne peut pas être joint.
    static func file(_ url: URL) -> Result<ChatUpload, OnlineAI.Failure> {
        let name = url.lastPathComponent, ext = url.pathExtension.lowercased()
        func refuse(_ why: String) -> Result<ChatUpload, OnlineAI.Failure> { .failure(.init(message: why)) }
        if DocLibrary.imageExtensions.contains(ext) || ext == "heif" {
            guard let image = ImageText.load(url, side: 1568), let upload = Self.image(image, name: name) else {
                return refuse(String(localized: "« \(name) » n'est pas une image lisible."))
            }
            return .success(upload)
        }
        var text: String?, whole: Data?
        if ext == "pdf" {
            let paper = PDFDocument(url: url)
            text = paper?.string
            if let paper, !paper.isEncrypted, paper.pageCount <= paperPages, let data = try? Data(contentsOf: url), data.count <= paperBytes { whole = data }
            if text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                guard whole != nil else { return refuse(String(localized: "« \(name) » ne contient pas de texte : c'est un long PDF scanné. Joignez-en une capture.")) }
                text = String(localized: "(PDF scanné)")
            }
        } else if ["docx", "doc", "rtf", "odt"].contains(ext) {
            text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
        } else if let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count < 20_000_000, !data.prefix(4000).contains(0) {
            text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        }
        guard var text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return refuse(String(localized: "« \(name) » ne peut pas être joint : images, PDF, Word et fichiers texte seulement."))
        }
        if text.count > documentLimit { text = String(text.prefix(documentLimit)) + "\n[… la suite du document n'est pas jointe]" }
        return .success(ChatUpload(kind: .document, name: name, data: Data(text.utf8), fileExtension: "txt", whole: whole))
    }

    /// Un long texte collé devient une pièce jointe.
    static func pasted(_ text: String) -> ChatUpload {
        ChatUpload(kind: .document, name: String(localized: "Texte collé"), data: Data(text.prefix(documentLimit).utf8), fileExtension: "txt")
    }
}

/// Toutes les discussions. Une par dossier : « discussion.json » et ses pièces jointes. Tout reste sur ce Mac.
final class ChatStore: ObservableObject {
    static let shared = ChatStore()

    @Published private(set) var talks: [ChatTalk] = []
    @Published private(set) var projects: [ChatProject] = []
    /// Faux tant que l'historique n'est pas lu.
    @Published private(set) var loaded = false
    /// Réponses en cours d'arrivée, par discussion.
    @Published private(set) var live: [UUID: ClaudeAnswer] = [:]
    /// Pourquoi la dernière question d'une discussion n'a pas eu de réponse.
    @Published private(set) var failures: [UUID: String] = [:]

    /// Appelé quand une réponse est complète (notification si la fenêtre n'est pas devant).
    var onFinished: ((ChatTalk) -> Void)?

    private var watchers: [UUID: AnyCancellable] = [:]
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var titling: [UUID: (answer: ClaudeAnswer, watcher: AnyCancellable)] = [:]
    /// Réponse remplacée par « Refaire » : elle revient si la nouvelle n'arrive pas.
    private var replaced: [UUID: UUID] = [:]
    /// Discussions éphémères : jamais écrites dans l'historique, oubliées en les quittant.
    @Published private var passing: Set<UUID> = []
    private let disk = DispatchQueue(label: "TouchPresent.chat", qos: .utility)
    private var folded: [UUID: (date: Date, text: String)] = [:]

    static var folder: URL {
        AppName.support.appendingPathComponent("Discussions", isDirectory: true)
    }
    /// Met un dossier à la corbeille et dit où il est ; remplacé dans les essais.
    static var trash: (URL) throws -> URL? = { folder in
        var place: NSURL?
        try FileManager.default.trashItem(at: folder, resultingItemURL: &place)
        return place as URL?
    }
    /// Les pièces jointes des discussions éphémères, le temps de s'en servir.
    private static var lobby: URL { folder.appendingPathComponent(".ephemeres", isDirectory: true) }
    /// Des copies sous leur vrai nom, à ouvrir dans une autre app.
    private static let copies = FileManager.default.temporaryDirectory.appendingPathComponent("Leurenn-pieces", isDirectory: true)
    private static var projectsFile: URL { folder.appendingPathComponent("projets.json") }
    func folder(of id: UUID) -> URL { (passing.contains(id) ? Self.lobby : Self.folder).appendingPathComponent(id.uuidString, isDirectory: true) }
    func url(_ item: ChatAttachment, in id: UUID) -> URL { folder(of: id).appendingPathComponent(item.file) }

    /// Une copie sous son vrai nom, à ouvrir ou à enregistrer.
    func export(_ item: ChatAttachment, in id: UUID) -> URL? {
        var name = item.name.replacingOccurrences(of: "/", with: "-")
        // Le texte lu dans un document s'ouvre comme du texte, quel que soit son format d'origine.
        if item.whole == nil, item.letters != nil, item.file.hasSuffix(".txt"), !name.hasSuffix(".txt") { name += ".txt" }
        let place = Self.copies.appendingPathComponent(item.id.uuidString, isDirectory: true), copy = place.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: copy.path) { return copy }
        try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        do { try FileManager.default.copyItem(at: folder(of: id).appendingPathComponent(item.whole ?? item.file), to: copy) } catch { return nil }
        return copy
    }

    // MARK: Lecture et enregistrement

    /// Lit l'historique, une fois, sans bloquer la fenêtre.
    func load() {
        guard !loaded else { return }
        disk.async { [weak self] in
            // Restes d'une discussion éphémère, si l'app s'est arrêtée brusquement.
            try? FileManager.default.removeItem(at: Self.lobby)
            try? FileManager.default.removeItem(at: Self.copies)
            let projects = (try? Data(contentsOf: Self.projectsFile)).flatMap { try? Self.decoder.decode([ChatProject].self, from: $0) } ?? []
            let folders = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
            let read = folders.compactMap { folder -> ChatTalk? in
                guard let data = try? Data(contentsOf: folder.appendingPathComponent("discussion.json")) else { return nil }
                return try? Self.decoder.decode(ChatTalk.self, from: data)
            }
            DispatchQueue.main.async {
                guard let self, !self.loaded else { return }
                let known = Set(self.talks.map(\.id))
                self.talks = (self.talks + read.filter { !known.contains($0.id) }).sorted { $0.updated > $1.updated }
                self.projects = projects + self.projects
                self.loaded = true
            }
        }
    }

    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e
    }()

    private func save(_ id: UUID) {
        guard !passing.contains(id), let talk = talk(id) else { return }
        let folder = folder(of: id)
        disk.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let data = try? Self.encoder.encode(talk) else { return }
            do { try data.write(to: folder.appendingPathComponent("discussion.json"), options: .atomic) } catch {
                DispatchQueue.main.async {
                    Toast.show(icon: "exclamationmark.triangle.fill", title: String(localized: "Discussion non enregistrée"), message: error.localizedDescription)
                }
            }
        }
    }

    func flush() { disk.sync {} }

    /// L'app quitte : ce qui est déjà écrit des réponses en cours est gardé.
    func close() {
        live.keys.forEach(stop)
        forgetPassing()
        flush()
    }

    func talk(_ id: UUID?) -> ChatTalk? { id.flatMap { id in talks.first { $0.id == id } } }

    private func change(_ id: UUID, touch: Bool = false, _ edit: (inout ChatTalk) -> Void) {
        guard let i = talks.firstIndex(where: { $0.id == id }) else { return }
        var talk = talks[i]
        edit(&talk)
        guard talk != talks[i] else { return }
        if touch { talk.updated = Date() }
        talks[i] = talk
        if touch { talks.sort { $0.updated > $1.updated } }
        save(id)
    }

    // MARK: Discussions éphémères

    func isPassing(_ id: UUID?) -> Bool { id.map(passing.contains) ?? false }
    /// Celles de l'historique.
    var kept: [ChatTalk] { passing.isEmpty ? talks : talks.filter { !passing.contains($0.id) } }

    /// On les quitte : il n'en reste rien.
    func forgetPassing() {
        guard !passing.isEmpty else { return }
        for id in passing {
            stop(id)
            titling[id] = nil
            talks.removeAll { $0.id == id }
            failures[id] = nil
        }
        disk.async {
            try? FileManager.default.removeItem(at: Self.lobby)
            try? FileManager.default.removeItem(at: Self.copies)
        }
        passing = []
    }

    // MARK: Projets

    func project(_ id: UUID?) -> ChatProject? { id.flatMap { id in projects.first { $0.id == id } } }
    func talks(in project: UUID) -> [ChatTalk] { kept.filter { $0.project == project } }

    /// Ajoute ou remplace un projet.
    func save(_ project: ChatProject) {
        if let i = projects.firstIndex(where: { $0.id == project.id }) { projects[i] = project } else { projects.append(project) }
        projects.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        saveProjects()
    }

    /// Ses discussions restent dans l'historique.
    func delete(_ project: ChatProject) {
        projects.removeAll { $0.id == project.id }
        for talk in talks where talk.project == project.id { change(talk.id) { $0.project = nil } }
        saveProjects()
    }

    func move(_ id: UUID, to project: UUID?) { change(id) { $0.project = project } }

    private func saveProjects() {
        let projects = projects
        disk.async {
            do {
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                try Self.encoder.encode(projects).write(to: Self.projectsFile, options: .atomic)
            } catch {
                DispatchQueue.main.async {
                    Toast.show(icon: "exclamationmark.triangle.fill", title: String(localized: "Projet non enregistré"), message: error.localizedDescription)
                }
            }
        }
    }

    // MARK: Gestion

    func rename(_ id: UUID, _ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        change(id) { $0.title = title; $0.titled = true }
    }

    func togglePin(_ id: UUID) { change(id) { $0.pinned.toggle() } }

    func setOptions(_ id: UUID, _ options: ChatOptions) { change(id) { $0.options = options } }

    /// À la corbeille du Mac ; rend de quoi annuler.
    @discardableResult
    func delete(_ id: UUID) -> (() -> Void)? {
        if passing.contains(id) { forgetPassing(); return nil }
        // Une réponse en cours s'arrête, et ce qu'elle a déjà écrit reste avec la discussion.
        stop(id)
        guard let talk = talk(id) else { return nil }
        titling[id] = nil
        failures[id] = nil
        talks.removeAll { $0.id == id }
        flush()
        let trashed: URL?
        let folder = folder(of: id)
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        do { trashed = try Self.trash(folder) } catch {
            talks = (talks + [talk]).sorted { $0.updated > $1.updated }
            Toast.show(icon: "exclamationmark.triangle.fill", title: String(localized: "Discussion non supprimée"), message: error.localizedDescription)
            return nil
        }
        return { [weak self] in
            guard let self, let trashed, self.talk(id) == nil else { return }
            do { try FileManager.default.moveItem(at: trashed, to: folder) } catch {
                Toast.show(icon: "exclamationmark.triangle.fill", title: String(localized: "Discussion restée dans la corbeille"), message: error.localizedDescription)
                return
            }
            self.talks = (self.talks + [talk]).sorted { $0.updated > $1.updated }
        }
    }

    /// Une nouvelle discussion qui reprend celle-ci jusqu'à ce message compris : l'originale ne change pas.
    func fork(_ id: UUID, through message: UUID) -> UUID? {
        guard let talk = talk(id), let end = talk.messages.firstIndex(where: { $0.id == message }) else { return nil }
        var copy = ChatTalk(title: talk.title, titled: talk.titled, options: talk.options, messages: Array(talk.messages[...end]), project: talk.project)
        for i in copy.messages.indices { copy.messages[i].id = UUID() }
        let files = copy.messages.flatMap(\.attachments).flatMap(\.files)
        if passing.contains(id) { passing.insert(copy.id) }
        let from = folder(of: id), to = folder(of: copy.id)
        disk.sync {
            try? FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            for file in files { try? FileManager.default.copyItem(at: from.appendingPathComponent(file), to: to.appendingPathComponent(file)) }
        }
        talks.insert(copy, at: 0)
        save(copy.id)
        return copy.id
    }

    /// Discussions dont le titre ou un message contient tous les mots cherchés.
    func found(_ query: String) -> [ChatTalk] {
        let words = Fuzzy.fold(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return kept }
        return kept.filter { talk in
            let text: String
            if let known = folded[talk.id], known.date == talk.updated, known.text.hasPrefix(Fuzzy.fold(talk.title)) { text = known.text } else {
                text = Fuzzy.fold(([talk.title] + talk.messages.flatMap { [$0.text] + $0.attachments.map(\.name) }).joined(separator: "\n"))
                folded[talk.id] = (talk.updated, text)
            }
            return words.allSatisfy { text.contains($0) }
        }
    }

    /// Pour le lanceur : les discussions dont le titre contient tous les mots (`query` déjà sans accents ni majuscules).
    func titled(_ query: String) -> [ChatTalk] {
        let words = query.split(separator: " ")
        return kept.filter { talk in let title = Fuzzy.fold(talk.title); return words.allSatisfy { title.contains($0) } }
    }

    // MARK: Messages

    /// Envoie un message ; crée la discussion si `id` est nil, dans un projet ou éphémère. Rend son identifiant.
    /// `spoken` : la réponse sera dite à voix haute.
    @discardableResult
    func send(_ text: String, uploads: [ChatUpload] = [], options: ChatOptions, in id: UUID? = nil, project: UUID? = nil, passes: Bool = false,
              spoken: Bool = false) -> UUID? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !uploads.isEmpty else { return nil }
        if let id, live[id] != nil { return nil }
        var talk = talk(id) ?? ChatTalk(project: project)
        if passes, id == nil { passing.insert(talk.id) }
        let folder = folder(of: talk.id)
        var attachments: [ChatAttachment] = []
        do {
            if !uploads.isEmpty { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            for upload in uploads {
                var item = ChatAttachment(kind: upload.kind, name: upload.name, file: upload.id.uuidString + "." + upload.fileExtension,
                                          letters: upload.kind == .document ? String(decoding: upload.data, as: UTF8.self).count : nil)
                try upload.data.write(to: folder.appendingPathComponent(item.file), options: .atomic)
                if let whole = upload.whole {
                    item.whole = upload.id.uuidString + ".pdf"
                    try whole.write(to: folder.appendingPathComponent(upload.id.uuidString + ".pdf"), options: .atomic)
                }
                attachments.append(item)
            }
        } catch {
            Toast.show(icon: "exclamationmark.triangle.fill", title: String(localized: "Pièce jointe non enregistrée"), message: error.localizedDescription)
            return nil
        }
        if talk.title.isEmpty { talk.title = ChatPrompt.firstTitle(text.isEmpty ? uploads[0].name : text) }
        talk.options = options
        talk.messages.append(ChatMessage(role: .user, text: text, attachments: attachments))
        talk.updated = Date()
        talks.removeAll { $0.id == talk.id }
        talks.insert(talk, at: 0)
        ChatOptions.last = options
        save(talk.id)
        answer(talk.id, spoken: spoken)
        return talk.id
    }

    /// Corrige une question : sa réponse est refaite. L'ancienne version et sa suite restent à portée de flèche.
    func resend(_ id: UUID, message: UUID, text: String, options: ChatOptions) {
        guard live[id] == nil, let place = talk(id)?.messages.firstIndex(where: { $0.id == message }) else { return }
        change(id, touch: true) { talk in
            let old = talk.messages[place]
            talk.setAside(from: place)
            talk.messages.append(ChatMessage(role: .user, text: text.trimmingCharacters(in: .whitespacesAndNewlines), attachments: old.attachments))
            talk.options = options
        }
        answer(id)
    }

    /// Montre la version d'avant ou d'après d'un message.
    func turn(_ id: UUID, _ message: UUID, by step: Int) {
        guard live[id] == nil else { return }
        failures[id] = nil
        change(id) { $0.turn(message, by: step) }
    }

    /// Refait la dernière réponse, ou répond à une question restée sans réponse.
    func retry(_ id: UUID, options: ChatOptions? = nil) {
        guard live[id] == nil else { return }
        change(id) { talk in
            if talk.messages.last?.role == .assistant { replaced[id] = talk.setAside(from: talk.messages.count - 1) }
            if let options { talk.options = options }
        }
        answer(id)
    }

    /// Arrête la réponse en cours ; ce qui est déjà écrit reste.
    func stop(_ id: UUID) {
        guard let answer = live[id] else { return }
        jobs[id]?.cancel()
        finish(id, answer, stopped: true)
    }

    /// Fait répondre l'IA au dernier message de la discussion. `spoken` : la réponse sera dite à voix haute.
    private func answer(_ id: UUID, spoken: Bool = false) {
        guard let talk = talk(id), talk.messages.last?.role == .user else { return }
        failures[id] = nil
        guard let engine = talk.options.usable else {
            restore(id)
            failures[id] = String(localized: "Aucune IA n'est réglée : ajoutez une clé Claude ou Gemini, ou un modèle local, dans Réglages › IA.")
            return
        }
        let answer = ClaudeAnswer(), project = project(talk.project), library = talk.options.library ?? project?.library
        answer.beginChat(engine, stage: library != nil ? String(localized: "Recherche dans vos documents…") : nil)
        live[id] = answer
        watchers[id] = answer.$state.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self, weak answer] state in
            guard let self, let answer, self.live[id] === answer else { return }
            switch state {
            case .done, .failed: self.finish(id, answer)
            default: break
            }
        }
        let folder = folder(of: id)
        jobs[id] = Task { @MainActor [weak self, weak answer] in
            let passages = await Self.passages(for: talk, in: library)
            let messages = talk.messages
            let parts = await Task.detached(priority: .userInitiated) { ChatWire.parts(messages, folder: folder, maker: engine.maker) }.value
            guard !Task.isCancelled, let self, let answer, self.live[id] === answer else { return }
            let order = ChatWire.order(engine, talk, parts: parts, passages: passages, project: project, spoken: spoken)
            do {
                if engine.maker == .claude {
                    let client = try ChatWire.client(engine)
                    answer.converse(client, order, passages: passages) { [weak self] in await self?.collect($0, client, id) ?? [] }
                } else { answer.streamChat(try ChatWire.request(engine, parts: parts, passages: passages, system: order.system), passages: passages) }
            } catch { answer.failChat(error.localizedDescription) }
        }
    }

    /// Les fichiers créés par Claude, rangés avec la discussion.
    @MainActor private func collect(_ files: [String], _ client: ClaudeClient, _ id: UUID) async -> [ChatAttachment] {
        let folder = folder(of: id)
        var made: [ChatAttachment] = []
        for file in files.prefix(10) {
            do {
                let (name, data) = try await client.collect(file)
                let item = ChatAttachment(kind: .document, name: name, file: UUID().uuidString + "-" + name)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: folder.appendingPathComponent(item.file), options: .atomic)
                // Refait dans la même réponse : seule la dernière version compte.
                made.removeAll { $0.name == name }
                made.append(item)
            } catch {
                if Task.isCancelled { break }
                Toast.show(icon: "exclamationmark.triangle.fill", title: String(localized: "Fichier créé non récupéré"), message: error.localizedDescription)
            }
        }
        return made
    }

    /// Les passages des documents qui concernent le dernier message. « Et pour les écoles ? » ne dit pas de quoi il
    /// parle : la suite d'une discussion cherche aussi avec la question d'avant.
    @MainActor private static func passages(for talk: ChatTalk, in chosen: String?) async -> [PassageHit] {
        guard let chosen else { return [] }
        let enabled = LibraryStore.shared.enabled.map(\.id)
        let library = UUID(uuidString: chosen)
        // Bibliothèque retirée ou en pause depuis : rien, plutôt que chercher ailleurs sans le dire.
        guard !enabled.isEmpty, library.map(enabled.contains) ?? true else { return [] }
        let questions = talk.messages.filter { $0.role == .user }.map(\.text)
        guard let text = questions.last, !text.isEmpty else { return [] }
        let count = ClaudeConfig.passageCount
        let own = await PrompterKnowledge.passages(for: String(text.prefix(400)), count: count, in: library)
        guard questions.count > 1 else { return own }
        let near = await PrompterKnowledge.passages(for: String((questions[questions.count - 2].prefix(200) + " " + text).prefix(400)), count: count, in: library)
        var seen = Set<Int64>()
        return Array((own.prefix(count / 2 + 1) + near + own).filter { seen.insert($0.id).inserted }.prefix(count + 2))
    }

    /// La réponse est complète, arrêtée ou interrompue : ce qui est écrit rejoint la discussion.
    private func finish(_ id: UUID, _ answer: ClaudeAnswer, stopped: Bool = false) {
        guard live[id] === answer else { return }
        let message = Self.message(from: answer), container = answer.latest?.container
        var problem: String?
        if case .failed(let why) = answer.state { problem = why }
        live[id] = nil
        watchers[id] = nil
        jobs[id] = nil
        answer.cancel()
        if var message {
            replaced[id] = nil
            if stopped { message.note = String(localized: "Réponse arrêtée.") }
            if let problem { message.note = problem }
            change(id, touch: true) { talk in
                talk.messages.append(message)
                if let container { talk.container = container }
            }
        } else {
            // Rien n'est arrivé : la réponse d'avant, que l'on refaisait, reprend sa place.
            restore(id)
            if !stopped { failures[id] = problem ?? String(localized: "L'IA a renvoyé une réponse vide.") }
        }
        guard !stopped, problem == nil, let talk = talk(id) else { return }
        if !talk.titled, talk.messages.count == 2 { makeTitle(talk) }
        if message != nil { onFinished?(talk) }
    }

    private func restore(_ id: UUID) {
        guard let old = replaced.removeValue(forKey: id) else { return }
        change(id) { $0.bringBack(old) }
    }

    /// Ce que l'IA a écrit, avec ses sources numérotées ; nil si rien n'est arrivé.
    static func message(from answer: ClaudeAnswer) -> ChatMessage? {
        let text = answer.marked.trimmingCharacters(in: .whitespacesAndNewlines), draft = answer.latest
        guard !text.isEmpty else { return nil }
        let documents = (draft?.cited ?? answer.cited).filter(answer.passages.indices.contains).map { index -> ChatSource in
            let hit = answer.passages[index]
            return ChatSource(title: hit.title.isEmpty ? hit.fileName : hit.title, place: hit.shortPlace, path: hit.path, page: hit.page > 0 ? hit.page : nil)
        }
        let pages = draft.map { $0.pages.map { ChatSource(title: $0.title, place: $0.host, url: $0.url) } }
            ?? answer.webSources.map { ChatSource(title: $0.title, place: $0.host, url: $0.url) }
        let thought = (draft?.thought ?? "").trimmingCharacters(in: .whitespacesAndNewlines), seconds = draft?.pondered ?? 0, steps = draft?.steps ?? []
        return ChatMessage(role: .assistant, text: text, attachments: answer.made, sources: documents + pages, author: draft?.author ?? answer.modelName,
                           note: answer.note ?? draft?.note, thought: thought.isEmpty ? nil : thought, seconds: seconds >= 1 ? Int(seconds.rounded()) : nil,
                           steps: steps.isEmpty ? nil : steps)
    }

    private func makeTitle(_ talk: ChatTalk) {
        guard let engine = talk.options.usable, talk.messages.count > 1 else { return }
        let id = talk.id, question = talk.messages[0].text, reply = talk.messages[1].text
        // Renommée entre-temps par la personne : son titre reste.
        let use: (String?) -> Void = { [weak self] title in
            guard let self, let title, self.talk(id)?.titled == false else { return }
            self.change(id) { $0.title = title; $0.titled = true }
        }
        if engine.maker == .claude {
            guard let client = try? ChatWire.client(engine) else { return }
            Task { @MainActor in use(await client.title(question: question, answer: reply)) }
            return
        }
        guard let request = try? ChatWire.titleRequest(engine, question: question, answer: reply) else { return }
        let answer = ClaudeAnswer()
        answer.beginChat(engine, stage: nil)
        titling[id] = (answer, answer.$state.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self, weak answer] state in
            guard let self, let answer, self.titling[id]?.answer === answer else { return }
            switch state {
            case .done:
                use(ChatPrompt.cleanTitle(answer.plainText))
                self.titling[id] = nil
            case .failed: self.titling[id] = nil
            default: break
            }
        })
        answer.streamChat(request)
    }

    // MARK: Depuis le lanceur

    /// La réponse affichée dans le lanceur devient une discussion, avec ses questions d'avant, son image et ses sources.
    func adopt(_ answer: ClaudeAnswer) -> UUID? {
        guard answer.state == .done, let last = Self.message(from: answer) else { return nil }
        var talk = ChatTalk(options: ChatOptions.last)
        if !answer.passages.isEmpty, answer.project == nil { talk.options.library = "all" }
        for turn in answer.turns {
            talk.messages.append(ChatMessage(role: .user, text: turn.question))
            // Ses numéros renvoient aux sources de toute la conversation, qui ne suivent pas : ils sont retirés.
            talk.messages.append(ChatMessage(role: .assistant, text: ClaudeRender.unmarked(turn.text), author: answer.modelName))
        }
        talk.messages.append(ChatMessage(role: .user, text: answer.question))
        talk.messages.append(last)
        if let image = answer.image, let upload = ChatUpload.image(image, name: String(localized: "Capture")) {
            let file = upload.id.uuidString + "." + upload.fileExtension
            do {
                try FileManager.default.createDirectory(at: folder(of: talk.id), withIntermediateDirectories: true)
                try upload.data.write(to: folder(of: talk.id).appendingPathComponent(file), options: .atomic)
                talk.messages[0].attachments = [ChatAttachment(kind: .image, name: upload.name, file: file)]
            } catch { return nil }
        }
        talk.title = ChatPrompt.firstTitle(talk.messages[0].text)
        talks.insert(talk, at: 0)
        save(talk.id)
        return talk.id
    }
}

// MARK: - À voix haute

extension ChatStore: VoicePartner {
    func ask(_ text: String, options: ChatOptions, in talk: UUID?, project: UUID?, passes: Bool) -> UUID? {
        send(text, options: options, in: talk, project: project, passes: passes, spoken: true)
    }

    func reply(in id: UUID) -> (text: String, isDone: Bool)? {
        if let answer = live[id] { return (answer.marked, false) }
        return talk(id)?.messages.last.flatMap { $0.role == .assistant ? ($0.text, true) : nil }
    }

    func trouble(in id: UUID) -> String? { failures[id] }
}

extension VoiceTalk {
    static let shared = VoiceTalk(ChatStore.shared)
}
