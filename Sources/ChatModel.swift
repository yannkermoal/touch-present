import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Une image envoyée, un schéma dessiné par l'app, ou une création de l'IA.
struct ChatPicture: Identifiable {
    let id: String
    let name: String
    let talk: UUID
    let date: Date
    var file: URL?
    var visual: Visual?
    var creation: Creation?

    @MainActor func image() -> CGImage? {
        file.flatMap { ImageText.load($0, side: 4096) } ?? visual.flatMap { VisualExport.image($0) }
    }
}

/// Ce que montre la fenêtre des discussions, et le message en cours d'écriture.
final class ChatModel: ObservableObject {
    static let shared = ChatModel()

    let store: ChatStore
    /// nil : nouvelle discussion, pas encore enregistrée.
    @Published private(set) var current: UUID?
    @Published var gallery = false
    /// Le projet ouvert : ses discussions, et de quoi en commencer une.
    @Published private(set) var project: UUID?
    @Published var editedProject: ChatProject?
    /// La prochaine discussion ne sera pas gardée.
    @Published var passes = false
    /// La création ouverte à côté de la discussion, ou à sa place.
    @Published private(set) var creation: Creation?
    @Published var creationFills = false
    /// La conversation à voix haute est ouverte.
    @Published private(set) var talksAloud = false
    @Published var query = ""
    @Published var draft = ""
    @Published var uploads: [ChatUpload] = []
    /// Fichiers en cours de lecture.
    @Published private(set) var reading = 0
    @Published var options: ChatOptions { didSet { if options != oldValue { keepOptions() } } }
    /// La question en cours de correction.
    @Published private(set) var editing: UUID?
    @Published private(set) var focus = 0
    @Published private(set) var searchFocus = 0
    @Published var dropping = false
    @Published var viewer: ChatPicture?
    @Published var renaming: UUID?
    @AppStorage("chatSidebar") var sidebar = true

    /// Messages commencés, par discussion ou projet (nil : la nouvelle).
    private var drafts: [UUID?: (text: String, uploads: [ChatUpload])] = [:]
    private var loading = false
    private var relay: AnyCancellable?
    private static let maxUploads = 10

    init(store: ChatStore = .shared) {
        self.store = store
        options = ChatOptions.last
        relay = store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    var talk: ChatTalk? { store.talk(current) }
    private var place: UUID? { current ?? project }
    /// La discussion affichée, ou celle qui va commencer, ne laissera rien.
    var isPassing: Bool { current == nil ? passes && project == nil : store.isPassing(current) }
    var live: ClaudeAnswer? { current.flatMap { store.live[$0] } }
    var answering: Bool { live != nil }
    var engine: ChatEngine? { options.usable }
    var canSend: Bool {
        !answering && reading == 0 && engine != nil && (!uploads.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    /// Rien d'écrit ni de joint : le bouton d'envoi propose de parler.
    var isBlank: Bool { !answering && reading == 0 && editing == nil && uploads.isEmpty && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var placeholder: String {
        engine == nil ? String(localized: "Ajoutez une IA dans Réglages › IA pour commencer") : talk == nil ? String(localized: "Comment puis-je vous aider ?") : String(localized: "Répondre…")
    }

    // MARK: Navigation

    func open(_ id: UUID?) { go(to: id, project: nil) }
    func newTalk() { open(nil) }
    func openProject(_ id: UUID) { go(to: nil, project: id) }

    private func go(to id: UUID?, project new: UUID?) {
        viewer = nil
        gallery = false
        renaming = nil
        if id != current || new != project {
            if editing != nil { cancelEditing() }
            let left = current
            drafts[place] = (draft, uploads)
            (current, project) = (id, new)
            let kept = drafts.removeValue(forKey: place)
            draft = kept?.text ?? ""
            uploads = kept?.uploads ?? []
            passes = false
            creation = nil
            loading = true
            options = store.talk(id)?.options ?? ChatOptions.last
            loading = false
            // Une discussion éphémère s'efface quand on la quitte.
            if store.isPassing(left), !store.isPassing(id) {
                drafts[left] = nil
                store.forgetPassing()
            }
        }
        focus += 1
    }

    /// La fenêtre se ferme.
    func leave() {
        endVoice()
        if store.isPassing(current) { newTalk() }
    }

    // MARK: Projets

    /// La discussion qui attend la création du projet pour y entrer.
    private var movesNext: UUID?

    func newProject(for talk: UUID? = nil) {
        movesNext = talk
        editedProject = ChatProject()
    }

    func save(_ project: ChatProject) {
        let isNew = store.project(project.id) == nil
        store.save(project)
        editedProject = nil
        if let talk = movesNext { store.move(talk, to: project.id) } else if isNew { openProject(project.id) }
        movesNext = nil
    }

    func deleteProject(_ project: ChatProject) {
        editedProject = nil
        if self.project == project.id { newTalk() }
        store.delete(project)
    }

    // MARK: Créations

    func show(_ creation: Creation?) {
        if creation == nil { creationFills = false }
        self.creation = creation
    }

    /// Les versions de la création ouverte ; la discussion peut en ajouter pendant qu'on la regarde.
    var creationVersions: [Creation] {
        guard let creation else { return [] }
        let all = Creation.versions(of: creation, in: talk?.messages ?? [])
        return all.contains(creation) ? all : [creation]
    }

    // MARK: Voix

    func beginVoice() {
        guard engine != nil, !answering, !talksAloud else { return }
        ChatWindowController.shared.releaseKeyboard()
        MainActor.assumeIsolated {
            ChatReader.shared.stop()
            VoiceTalk.shared.start(in: current, options: options, project: project, passes: passes)
        }
        talksAloud = true
    }

    func endVoice() {
        guard talksAloud else { return }
        talksAloud = false
        focus += 1
        let made = MainActor.assumeIsolated { () -> UUID? in
            VoiceTalk.shared.stop()
            return VoiceTalk.shared.talk
        }
        if let made, made != current { open(made) }
    }

    func searchHistory() { sidebar = true; searchFocus += 1 }

    /// La discussion au-dessus (-1) ou au-dessous (+1) dans la liste.
    func move(_ step: Int) {
        let list = ChatHistory.sections(store.found(query)).flatMap(\.talks).map(\.id)
        guard !list.isEmpty else { return }
        guard let at = current.flatMap(list.firstIndex(of:)) else { open(list[0]); return }
        if list.indices.contains(at + step) { open(list[at + step]) }
    }

    private func keepOptions() {
        guard !loading else { return }
        ChatOptions.last = options
        if let current { store.setOptions(current, options) }
    }

    // MARK: Envoyer

    func send() {
        guard canSend else { if engine == nil { SettingsWindowController.shared.show(.ai) }; return }
        if let editing, let current {
            store.resend(current, message: editing, text: draft, options: options)
            self.editing = nil
            let kept = drafts.removeValue(forKey: current)
            draft = kept?.text ?? ""
            uploads = kept?.uploads ?? []
        } else if let id = store.send(draft, uploads: uploads, options: options, in: current, project: project, passes: isPassing) {
            draft = ""
            uploads = []
            // Le message est parti : la page passe à la discussion, sans rien laisser derrière elle.
            (current, project, passes) = (id, nil, false)
        }
        focus += 1
    }

    func stop() { if let current { store.stop(current) } }
    /// `engine` : refaire avec un autre modèle.
    func retry(with engine: String? = nil) {
        guard let current else { return }
        if let engine { options.engine = engine }
        MainActor.assumeIsolated { ChatReader.shared.stop() }
        store.retry(current, options: options)
    }

    /// Échap : ferme ce qui est ouvert par-dessus, annule la correction, sinon arrête la réponse.
    func escape() -> Bool {
        if talksAloud { endVoice(); return true }
        if editedProject != nil { editedProject = nil; movesNext = nil; return true }
        if viewer != nil { viewer = nil; return true }
        if creation != nil { show(nil); return true }
        if editing != nil { cancelEditing(); return true }
        if answering { stop(); return true }
        return false
    }

    /// Le début d'une demande, le curseur à la fin.
    func start(_ idea: ChatIdea) {
        if idea == .file { options.files = true }
        draft = idea.start
        focus += 1
    }

    func edit(_ message: ChatMessage) {
        guard !answering else { return }
        if editing == nil { drafts[current] = (draft, uploads) }
        editing = message.id
        draft = message.text
        uploads = []
        focus += 1
    }

    func cancelEditing() {
        guard editing != nil else { return }
        editing = nil
        let kept = drafts.removeValue(forKey: current)
        draft = kept?.text ?? ""
        uploads = kept?.uploads ?? []
    }

    func fork(_ message: ChatMessage) {
        guard let current, let copy = store.fork(current, through: message.id) else { return }
        open(copy)
    }

    // MARK: Pièces jointes

    func take(_ board: NSPasteboard) -> Bool {
        let files = ChatDrop.files(board)
        if !files.isEmpty { attach(files); return true }
        // Un long texte collé encombrerait le message : il devient une pièce jointe.
        if let text = board.string(forType: .string), text.count > 3000, editing == nil, room(for: 1) {
            uploads.append(.pasted(text))
            return true
        }
        guard let image = ChatDrop.picture(board) else { return false }
        attach(image, name: String(localized: "Image collée"))
        return true
    }

    func pasteClipboard() {
        if !take(.general) {
            Toast.show(icon: "photo", title: String(localized: "Pas d'image à coller"), message: String(localized: "Copiez d'abord une image ou un fichier."), autoHide: 3)
        }
    }

    func attach(_ urls: [URL]) {
        guard room(for: urls.count) else { return }
        reading += urls.count
        for url in urls {
            Task { @MainActor in
                let read = await Task.detached(priority: .userInitiated) { ChatUpload.file(url) }.value
                reading -= 1
                switch read {
                case .success(let upload): uploads.append(upload)
                case .failure(let why): Toast.show(icon: "paperclip", title: String(localized: "Fichier non joint"), message: why.message, autoHide: 5)
                }
            }
        }
        focus += 1
    }

    func attach(_ image: CGImage, name: String) {
        guard room(for: 1) else { return }
        reading += 1
        Task { @MainActor in
            let upload = await Task.detached(priority: .userInitiated) { ChatUpload.image(image, name: name) }.value
            reading -= 1
            if let upload { uploads.append(upload) }
        }
        focus += 1
    }

    private func room(for count: Int) -> Bool {
        guard editing == nil else {
            Toast.show(icon: "paperclip", title: String(localized: "Correction en cours"), message: String(localized: "Envoyez ou annulez la correction avant de joindre un fichier."), autoHide: 4)
            return false
        }
        guard uploads.count + reading + count <= Self.maxUploads else {
            Toast.show(icon: "paperclip", title: String(localized: "Trop de pièces jointes"), message: String(localized: "\(Self.maxUploads) au plus par message."), autoHide: 4)
            return false
        }
        return true
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Joindre")
        AppFront.activate()
        if panel.runModal() == .OK { attach(panel.urls) }
        ChatWindowController.shared.front()
    }

    /// Capture d'une zone : la fenêtre s'efface le temps de choisir.
    func capture() {
        let window = ChatWindowController.shared
        window.stepAside()
        OverlayManager.shared.captureRegion { [weak self] image, _ in
            window.front()
            if let image { self?.attach(image, name: String(localized: "Capture")) }
        }
    }

    // MARK: Emporter

    func copyMarkdown(_ id: UUID) {
        guard let talk = store.talk(id) else { return }
        LauncherAction.copy(talk.markdown, title: String(localized: "Discussion copiée"))
    }

    func export(_ id: UUID) {
        guard let talk = store.talk(id) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = talk.shownTitle.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".md"
        AppFront.activate()
        if panel.runModal() == .OK, let url = panel.url {
            do { try talk.markdown.write(to: url, atomically: true, encoding: .utf8) } catch {
                Toast.show(icon: "exclamationmark.triangle.fill", title: String(localized: "Discussion non enregistrée"), message: error.localizedDescription)
            }
        }
        ChatWindowController.shared.front()
    }

    func delete(_ id: UUID) {
        guard let talk = store.talk(id) else { return }
        if current == id { open(nil) }
        drafts[id] = nil
        guard let undo = store.delete(id) else { return }
        Toast.show(icon: "trash", title: String(localized: "Discussion mise à la corbeille"), message: talk.shownTitle,
                   primary: (String(localized: "Annuler"), { [weak self] in undo(); self?.open(id) }), autoHide: 8)
    }

    // MARK: Images

    /// Toutes les images envoyées, tous les schémas et toutes les créations reçus, du plus récent au plus ancien.
    func pictures(in talks: [ChatTalk]? = nil) -> [ChatPicture] {
        // Une discussion reprise dans une autre partage ses images : chacune n'apparaît qu'une fois.
        var seen = Set<String>()
        return (talks ?? store.kept).flatMap { talk in
            talk.messages.flatMap { message -> [ChatPicture] in
                let sent = message.attachments.filter { $0.kind == .image && seen.insert($0.file).inserted }.map {
                    ChatPicture(id: $0.id.uuidString, name: $0.name, talk: talk.id, date: message.date, file: store.url($0, in: talk.id))
                }
                guard message.role == .assistant, message.text.contains("```") else { return sent }
                // La dernière version d'une création remplace les précédentes.
                let made = Creation.all(in: message.text).filter { Creation.versions(of: $0, in: talk.messages).last == $0 && seen.insert($0.code).inserted }.map {
                    ChatPicture(id: "\(message.id)-\($0.id)", name: $0.title, talk: talk.id, date: message.date, creation: $0)
                }
                let drawn = ChatText.blocks(message.text).enumerated().compactMap { i, block -> ChatPicture? in
                    guard case .drawn(.visual(let visual, let code)) = block, seen.insert(code).inserted else { return nil }
                    return ChatPicture(id: "\(message.id)-\(i)", name: visual.title.isEmpty ? visual.kind : visual.title, talk: talk.id, date: message.date, visual: visual)
                }
                return sent + made + drawn
            }
        }
        .sorted { $0.date > $1.date }
    }
}

final class ChatWindowController: NSObject, NSWindowDelegate {
    static let shared = ChatWindowController()
    private var window: NSWindow?

    /// Ouvre la fenêtre ; `talk` : la discussion à montrer (sinon la dernière affichée).
    func show(_ talk: UUID? = nil) {
        guard ChatConfig.enabled else { SettingsWindowController.shared.show(.ai); return }
        let model = ChatModel.shared
        model.store.load()
        model.store.onFinished = { [weak self] talk in self?.finished(talk) }
        if window == nil { window = makeWindow(model) }
        if let talk { model.open(talk) } else { model.open(model.current) }
        AppFront.show(window)
    }

    func newTalk() { show(); ChatModel.shared.newTalk() }

    /// Pendant la conversation à voix haute, les touches ne vont plus au message.
    func releaseKeyboard() { window?.makeFirstResponder(nil) }

    /// La réponse du lanceur devient une discussion, qui s'ouvre.
    func continueTalk(_ answer: ClaudeAnswer) {
        guard let id = ChatModel.shared.store.adopt(answer) else { return }
        LauncherController.shared.hide()
        show(id)
    }

    /// Une question tapée dans le lanceur commence une discussion.
    func ask(_ text: String) {
        show()
        let model = ChatModel.shared
        model.newTalk()
        guard model.draft.isEmpty, model.uploads.isEmpty, model.engine != nil else { model.draft = text; return }
        model.draft = text
        model.send()
    }

    /// Le raccourci : montre la fenêtre, ou la range si elle est devant.
    func toggle() {
        if let window, window.isVisible, window.isKeyWindow { stepAside() } else { show() }
    }

    func front() { if window != nil { AppFront.show(window) } }
    /// Range la fenêtre ; le micro ne reste jamais ouvert derrière une fenêtre cachée.
    func stepAside() {
        ChatModel.shared.endVoice()
        window?.orderOut(nil)
    }
    func windowDidMiniaturize(_ notification: Notification) { ChatModel.shared.endVoice() }

    /// Ferme pour de bon : une discussion éphémère s'efface. Échap et le raccourci, eux, rangent seulement la fenêtre.
    func close() { window?.performClose(nil) }
    func windowWillClose(_ notification: Notification) { ChatModel.shared.leave() }

    private func makeWindow(_ model: ChatModel) -> NSWindow {
        let w = FrontPanel(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        w.title = String(localized: "Discussions")
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.minSize = NSSize(width: 720, height: 480)
        w.appearance = NSAppearance(named: .darkAqua)
        let backdrop = NSVisualEffectView()
        backdrop.material = .underWindowBackground
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        let hosting = NSHostingView(rootView: ChatRootView(model: model))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor), hosting.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: backdrop.topAnchor), hosting.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
        ])
        w.contentView = backdrop
        w.setFrameAutosaveName("TouchPresentChat")
        if !w.setFrameUsingName("TouchPresentChat") { w.center() }
        w.delegate = self
        return w
    }

    /// La réponse est prête pendant qu'on fait autre chose : une notification y ramène.
    private func finished(_ talk: ChatTalk) {
        if let window, window.isVisible, window.isKeyWindow, ChatModel.shared.current == talk.id { return }
        Toast.show(icon: "bubble.left.and.text.bubble.right.fill", title: String(localized: "Réponse prête"), message: talk.shownTitle,
                   primary: (String(localized: "Lire"), { [weak self] in self?.show(talk.id) }), autoHide: 6)
    }
}
