import AVFoundation
import Combine
import NaturalLanguage

// Discuter à voix haute avec l'IA. Fichier commun au Mac et à l'iPhone ; chacun apporte son `Microphone`.

/// Les discussions où s'écrit la conversation.
@MainActor
protocol VoicePartner: AnyObject {
    /// Pose la question, dans une nouvelle discussion si `talk` est nil. Rend la discussion.
    func ask(_ text: String, options: ChatOptions, in talk: UUID?, project: UUID?, passes: Bool) -> UUID?
    /// Où en est la réponse. nil : elle ne viendra pas (`trouble` dit pourquoi).
    func reply(in talk: UUID) -> (text: String, isDone: Bool)?
    func trouble(in talk: UUID) -> String?
    func stop(_ talk: UUID)
}

/// Une conversation à voix haute : l'appareil écoute, l'IA répond, l'appareil lit la réponse, puis il écoute de nouveau.
/// La voix est transcrite et lue sur place ; seul le texte part chez l'IA, comme dans une discussion écrite.
@MainActor
final class VoiceTalk: ObservableObject {
    enum State { case off, listening, thinking, speaking, paused }

    @Published private(set) var state = State.off
    /// Ce que dit la personne, puis ce que répond l'IA.
    @Published private(set) var heard = ""
    @Published private(set) var said = ""
    @Published private(set) var problem: String?
    /// Une attente à expliquer : le modèle de la langue se télécharge.
    @Published private(set) var isDownloading = false
    private(set) var talk: UUID?

    private let partner: any VoicePartner

    private let microphone = Microphone(), speaker = Speaker()
    private var options = ChatOptions()
    private var project: UUID?
    private var passes = false
    private var opening: Task<Void, Never>?
    private var silence: Task<Void, Never>?
    private var following: Task<Void, Never>?

    init(_ partner: any VoicePartner) { self.partner = partner }

    var isOn: Bool { state != .off }

    /// `talk` : la discussion à continuer ; nil : une nouvelle.
    func start(in talk: UUID?, options: ChatOptions, project: UUID?, passes: Bool) {
        guard state == .off else { return }
        (self.talk, self.options, self.project, self.passes) = (talk, options, project, passes)
        said = ""
        listen()
    }

    func stop() {
        guard state != .off else { return }
        hush()
        if state == .thinking || state == .speaking, let talk { partner.stop(talk) }
        state = .off
    }

    /// Un appui sur l'orbe : couper la parole à l'IA, faire une pause, ou reprendre.
    func tap() {
        switch state {
        case .off: break
        case .listening where !heard.isEmpty: ask()
        case .listening:
            hush()
            state = .paused
        case .thinking, .speaking:
            hush()
            if let talk { partner.stop(talk) }
            listen()
        case .paused: listen()
        }
    }

    private func hush() {
        for task in [opening, silence, following] { task?.cancel() }
        isDownloading = false
        // La voix d'abord : le micro rend ensuite le son aux autres apps, ce qu'iOS refuse tant qu'on parle.
        speaker.stop()
        microphone.stop()
    }

    private func listen() {
        problem = nil
        heard = ""
        state = .listening
        var settled = ""
        opening = Task {
            do {
                try await microphone.start(onDownload: { self.isDownloading = true }) { text in
                    guard self.state == .listening else { return }
                    self.isDownloading = false
                    let words = text.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let now = settled + words
                    if text.isFinal, !words.isEmpty { settled = now + " " }
                    guard now.trimmingCharacters(in: .whitespaces) != self.heard else { return }
                    self.heard = now.trimmingCharacters(in: .whitespaces)
                    self.wait()
                } onEnd: { why in self.fail(why) }
                isDownloading = false
            } catch { if !(error is CancellationError), !Task.isCancelled { fail(error.localizedDescription) } }
        }
    }

    /// La personne se tait : sa question est finie.
    private func wait() {
        silence?.cancel()
        guard !heard.isEmpty else { return }
        silence = Task {
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { ask() }
        }
    }

    private func ask() {
        guard state == .listening, !heard.isEmpty else { return }
        silence?.cancel()
        opening?.cancel()
        microphone.stop()
        said = ""
        state = .thinking
        guard let id = partner.ask(heard, options: options, in: talk, project: project, passes: passes) else { return fail(nil) }
        talk = id
        following = Task { await follow(id) }
    }

    /// Dit la réponse phrase par phrase, pendant qu'elle s'écrit.
    private func follow(_ id: UUID) async {
        var place = 0
        while !Task.isCancelled {
            guard let reply = partner.reply(in: id) else { return fail(partner.trouble(in: id)) }
            let text = ChatText.spoken(reply.text), next = Phrases.ready(text, after: place, isDone: reply.isDone)
            said = text
            place = next.said
            for phrase in next.phrases {
                state = .speaking
                speaker.say(phrase)
            }
            if reply.isDone { break }
            try? await Task.sleep(for: .milliseconds(120))
        }
        while speaker.isSpeaking, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(80)) }
        if !Task.isCancelled { listen() }
    }

    private func fail(_ why: String?) {
        guard state != .off else { return }
        hush()
        problem = why ?? String(localized: "La conversation s'est interrompue.")
        state = .paused
    }
}

/// Dit des phrases à la suite, avec la meilleure voix installée.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var waiting = 0
    /// Tout a été dit.
    var onEnd: () -> Void = {}
    private var voice: (language: String, voice: AVSpeechSynthesisVoice?)?

    var isSpeaking: Bool { waiting > 0 }

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func say(_ text: String) {
        #if os(iOS)
        if waiting == 0 {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .voicePrompt, options: .duckOthers)
            try? session.setActive(true)
        }
        #endif
        waiting += 1
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = best(for: text)
        synthesizer.speak(utterance)
    }

    func stop() {
        waiting = 0
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// La voix réglée sur l'appareil, ou une plus naturelle de la même langue si elle est installée.
    private func best(for text: String) -> AVSpeechSynthesisVoice? {
        let usual = SpokenLanguage.voice(for: text) ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        guard let usual else { return nil }
        if let voice, voice.language == usual.language { return voice.voice }
        let better = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == usual.language && !SpokenLanguage.isOdd($0) }
            .max { $0.quality.rawValue < $1.quality.rawValue }
        let chosen = better.map { $0.quality.rawValue > usual.quality.rawValue ? $0 : usual } ?? usual
        voice = (usual.language, chosen)
        return chosen
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard waiting > 0 else { return }
            waiting -= 1
            if waiting == 0 { onEnd() }
        }
    }
}

/// La langue d'un texte à lire.
enum SpokenLanguage {
    /// Une réponse en anglais ne se lit pas avec une voix française. nil : la voix réglée sur l'appareil convient.
    static func voice(for text: String, own: String? = Locale(identifier: AVSpeechSynthesisVoice.currentLanguageCode()).language.languageCode?.identifier) -> AVSpeechSynthesisVoice? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, sure) = recognizer.languageHypotheses(withMaximum: 1).first, sure > 0.8, language.rawValue != own else { return nil }
        // « en » seul donnerait l'accent australien : on demande le pays le plus courant.
        let full = Locale.Language(identifier: Locale.Language(identifier: language.rawValue).maximalIdentifier)
        let usual = [full.languageCode?.identifier, full.region?.identifier].compactMap { $0 }.joined(separator: "-")
        return AVSpeechSynthesisVoice(language: usual) ?? AVSpeechSynthesisVoice(language: language.rawValue)
    }

    /// Voix amusantes, ou voix personnelle : jamais choisies toutes seules.
    static func isOdd(_ voice: AVSpeechSynthesisVoice) -> Bool {
        guard #available(macOS 14.0, iOS 17.0, *) else { return voice.identifier.hasPrefix("com.apple.speech.synthesis.voice") }
        return voice.voiceTraits.contains(.isNoveltyVoice) || voice.voiceTraits.contains(.isPersonalVoice)
    }
}
