import AppKit
import SwiftUI

// Ce qui entoure une réponse : la réflexion, les versions, les fichiers créés, la lecture à voix haute.

/// Ce que l'IA a fait avant de répondre, replié : sa réflexion, ses recherches, les pages lues, ses calculs.
struct ChatPondering: View {
    let thought: String?
    var seconds: Int?
    var steps: [ChatStep] = []
    /// Ce qui se passe en ce moment ; nil : la réponse s'écrit, ou elle est finie.
    var status: String?
    @ViewState private var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasMore: Bool { thought != nil || !steps.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { isOpen.toggle() } } label: {
                HStack(spacing: 8) {
                    if status != nil { ProgressView().controlSize(.small) } else { Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold)) }
                    Text(status ?? ChatStep.summary(thought: thought, seconds: seconds, steps: steps)).lineLimit(1).truncationMode(.middle)
                    if hasMore { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(isOpen ? 90 : 0)) }
                }
                .font(.system(size: 13)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).frame(height: 28).contentShape(Capsule()).nacreHover(Capsule(), enabled: hasMore)
            }
            .buttonStyle(.plain).disabled(!hasMore).padding(.leading, -10)
            .accessibilityHint(!hasMore ? "" : isOpen ? String(localized: "Replier") : String(localized: "Voir le détail"))
            if isOpen, hasMore {
                VStack(alignment: .leading, spacing: 12) {
                    if let thought {
                        Text(ChatText.inline(thought)).font(.system(size: 12.5)).lineSpacing(3).foregroundStyle(Color.white.opacity(0.66))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in row(step) }
                }
                .padding(.leading, 16)
                .overlay(alignment: .leading) { Capsule().fill(Color.white.opacity(0.14)).frame(width: 2) }
            }
        }
    }

    private func row(_ step: ChatStep) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: step.icon).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 4) {
                Text(step.title).font(.system(size: 12.5, weight: .medium))
                if let detail = step.detail {
                    Text(detail).font(step.kind == .code ? .system(size: 11.5, design: .monospaced) : .system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(12).textSelection(.enabled)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// « ‹ 2/3 › » : passe d'une version d'un message à l'autre.
struct ChatVersions: View {
    let number: Int
    let count: Int
    let busy: Bool
    let turn: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ChatTool(icon: "chevron.left", help: String(localized: "Version précédente")) { turn(-1) }.disabled(busy || number == 1).opacity(number == 1 ? 0.35 : 1)
            Text(verbatim: "\(number)/\(count)").font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(Color.white.opacity(0.7))
                .accessibilityLabel(Text("Version \(number) sur \(count)"))
            ChatTool(icon: "chevron.right", help: String(localized: "Version suivante")) { turn(1) }.disabled(busy || number == count).opacity(number == count ? 0.35 : 1)
        }
    }
}

/// Un fichier créé par Claude : l'ouvrir, l'enregistrer ou le montrer dans le Finder.
struct ChatMadeFile: View {
    let item: ChatAttachment
    let talk: UUID
    let store: ChatStore

    private var icon: String {
        switch (item.name as NSString).pathExtension.lowercased() {
        case "xlsx", "xls", "csv", "tsv": return "tablecells"
        case "pptx", "ppt", "key": return "rectangle.on.rectangle"
        case "png", "jpg", "jpeg", "svg", "gif": return "photo"
        case "zip": return "doc.zipper"
        default: return "doc.richtext"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(spacing: 6) {
            Button { withFile { NSWorkspace.shared.open($0) } } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Nacre.cyan).frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.06)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Text("Fichier créé").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).named(String(localized: "Ouvrir « \(item.name) »"))
            ChatTool(icon: "folder", help: String(localized: "Montrer dans le Finder")) { withFile { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }
            ChatTool(icon: "square.and.arrow.down", help: String(localized: "Enregistrer le fichier…")) { withFile { ChatFiles.save(copyOf: $0) } }
        }
        .padding(9).frame(maxWidth: 440, alignment: .leading)
        .background(shape.fill(Color.white.opacity(0.05))).overlay(shape.strokeBorder(Color.white.opacity(0.08)))
    }

    private func withFile(_ use: (URL) -> Void) {
        if let url = store.export(item, in: talk) { use(url) } else {
            Toast.show(icon: "doc.questionmark", title: String(localized: "Fichier introuvable"), message: item.name, autoHide: 4)
        }
    }
}

/// Enregistrer là où la personne le souhaite.
enum ChatFiles {
    static func save(copyOf url: URL) {
        save(as: url.lastPathComponent) { target in
            // Le panneau a déjà demandé s'il fallait remplacer un fichier du même nom.
            try Data(contentsOf: url).write(to: target, options: .atomic)
        }
    }

    static func save(as name: String, _ write: (URL) throws -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        AppFront.activate()
        if panel.runModal() == .OK, let url = panel.url {
            do { try write(url) } catch {
                Toast.show(icon: "exclamationmark.triangle.fill", title: String(localized: "Fichier non enregistré"), message: error.localizedDescription)
            }
        }
        ChatWindowController.shared.front()
    }
}

/// Lit une réponse à voix haute.
@MainActor
final class ChatReader: ObservableObject {
    static let shared = ChatReader()
    @Published private(set) var reading: UUID?
    private let speaker = Speaker()

    private init() { speaker.onEnd = { [weak self] in self?.reading = nil } }

    func toggle(_ message: ChatMessage) {
        let wasThis = reading == message.id
        stop()
        let text = ChatText.spoken(message.text)
        guard !wasThis, !text.isEmpty else { return }
        reading = message.id
        speaker.say(text)
    }

    func stop() {
        speaker.stop()
        reading = nil
    }
}

struct ChatReadButton: View {
    @ObservedObject private var reader = ChatReader.shared
    let message: ChatMessage

    var body: some View {
        let on = reader.reading == message.id
        ChatTool(icon: on ? "stop.fill" : "speaker.wave.2", help: on ? String(localized: "Arrêter la lecture") : String(localized: "Écouter")) { reader.toggle(message) }
    }
}
