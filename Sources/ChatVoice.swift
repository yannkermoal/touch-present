import SwiftUI

/// La conversation à voix haute, sur toute la fenêtre : une orbe qui dit où on en est, et les derniers mots de chacun.
struct ChatVoiceView: View {
    @ObservedObject var model: ChatModel
    @ObservedObject private var voice = VoiceTalk.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Terminer") { model.endVoice() }.buttonStyle(NacreButtonStyle())
            }
            .padding(.horizontal, 20).frame(height: 56)
            Spacer(minLength: 0)
            Button { voice.tap() } label: { VoiceOrb(state: voice.state).frame(width: 210, height: 210).contentShape(Circle()) }
                .buttonStyle(.plain).keyboardShortcut(.space, modifiers: []).accessibilityLabel(title).accessibilityHint(hint)
            Text(title).font(Nacre.display(20, .semibold)).padding(.top, 26)
            HStack(spacing: 7) {
                Text(hint).font(.system(size: 13)).foregroundStyle(.secondary)
                KeyCap(text: String(localized: "Espace"))
            }
            .padding(.top, 7)
            Spacer(minLength: 0)
            words.frame(width: 560, height: 210)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.03, green: 0.03, blue: 0.05))
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
    }

    /// Les derniers mots restent en vue : le début d'une longue réponse s'efface vers le haut.
    private var words: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !voice.heard.isEmpty {
                Text(verbatim: voice.heard).padding(.horizontal, 16).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.1)))
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 60)
            }
            if !voice.said.isEmpty { Text(verbatim: voice.said).lineSpacing(4) }
            if voice.isDownloading { Text("macOS télécharge le modèle de votre langue…").foregroundStyle(.secondary) }
            if let problem = voice.problem { Text(problem).foregroundStyle(Color.orange) }
        }
        .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).clipped()
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.15)], startPoint: .top, endPoint: .bottom))
        .padding(.bottom, 28)
    }

    private var title: String {
        switch voice.state {
        case .off, .listening: return String(localized: "Je vous écoute")
        case .thinking: return String(localized: "Je réfléchis")
        case .speaking: return String(localized: "Je vous réponds")
        case .paused: return String(localized: "En pause")
        }
    }

    private var hint: String {
        switch voice.state {
        case .off, .listening: return voice.heard.isEmpty ? String(localized: "Cliquez pour faire une pause") : String(localized: "Cliquez pour envoyer tout de suite")
        case .thinking, .speaking: return String(localized: "Cliquez pour reprendre la parole")
        case .paused: return String(localized: "Cliquez pour continuer")
        }
    }
}
