import SwiftUI

/// La conversation à voix haute, plein écran : une orbe qui dit où on en est, et les derniers mots de chacun.
struct VoiceView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var voice = VoiceTalk.shared
    let id: UUID?
    let options: ChatOptions
    var project: UUID?
    var passes = false
    /// La discussion où retrouver l'échange ; nil : rien n'a été dit.
    let done: (UUID?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Terminer", systemImage: "xmark") { dismiss() }.font(.body.weight(.semibold)).buttonStyle(IconButton(width: 48, height: 48, fill: .white.opacity(0.08)))
            }
            .padding(.horizontal, 20).padding(.top, 8)
            Spacer(minLength: 20)
            Button { voice.tap() } label: { VoiceOrb(state: voice.state).frame(width: 210, height: 210).contentShape(.circle) }
                .buttonStyle(.plain).accessibilityLabel(title).accessibilityHint(hint)
            VStack(spacing: 8) {
                Text(title).font(.title3.weight(.semibold))
                Text(hint).font(.subheadline).foregroundStyle(Nacre.secondary)
            }
            .multilineTextAlignment(.center).padding(.top, 36)
            Spacer(minLength: 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !voice.heard.isEmpty {
                        Text(voice.heard).padding(.horizontal, 16).padding(.vertical, 11).background(.white.opacity(0.10), in: .rect(cornerRadius: 22, style: .continuous))
                            .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
                    }
                    if !voice.said.isEmpty { Text(voice.said).lineSpacing(3) }
                    if let problem = voice.problem { Text(problem).foregroundStyle(Nacre.amber) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
            .defaultScrollAnchor(.bottom).frame(height: 230)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1)], startPoint: .top, endPoint: .bottom))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Nacre.ink)
        .onAppear { voice.start(in: id, options: options, project: project, passes: passes) }
        .onDisappear {
            voice.stop()
            done(voice.talk)
        }
        // iOS coupe le micro d'une app quittée.
        .onChange(of: phase) { if phase == .background { dismiss() } }
    }

    private var title: LocalizedStringKey {
        switch voice.state {
        case .off, .listening: "Je vous écoute"
        case .thinking: "Je réfléchis"
        case .speaking: "Je vous réponds"
        case .paused: "En pause"
        }
    }
    private var hint: LocalizedStringKey {
        switch voice.state {
        case .off, .listening: voice.heard.isEmpty ? "Touchez pour faire une pause" : "Touchez pour envoyer tout de suite"
        case .thinking, .speaking: "Touchez pour reprendre la parole"
        case .paused: "Touchez pour continuer"
        }
    }
}
