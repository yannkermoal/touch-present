import SwiftUI

/// Une bulle de nacre : elle respire quand elle écoute, tourne quand elle réfléchit, bat quand elle parle.
/// Fichier commun au Mac et à l'iPhone.
struct VoiceOrb: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: VoiceTalk.State

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || state == .paused || state == .off)) { time in
            let t = reduceMotion ? 0 : time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            let beat = state == .speaking ? 0.05 * sin(t * 7) + 0.03 * sin(t * 11.3) : state == .thinking ? 0.015 * sin(t * 4) : 0.03 * sin(t * 1.8)
            ZStack {
                Circle().fill(AngularGradient(colors: Nacre.spectrumColors, center: .center, angle: .degrees(t * (state == .thinking ? 140 : 26)))).blur(radius: 34).opacity(state == .paused ? 0.14 : 0.42)
                Circle().fill(RadialGradient(colors: [Color(red: 0.11, green: 0.11, blue: 0.16), Color(red: 0.03, green: 0.03, blue: 0.05)], center: .init(x: 0.38, y: 0.3), startRadius: 4, endRadius: 150))
                Circle().fill(AngularGradient(colors: Nacre.spectrumColors.map { $0.opacity(0.5) }, center: .init(x: 0.42, y: 0.62), angle: .degrees(-t * (state == .thinking ? 90 : 18))))
                    .blur(radius: 26).mask(Circle().padding(3)).opacity(state == .paused ? 0.25 : 0.75)
                Circle().fill(LinearGradient(colors: [.white.opacity(0.30), .clear], startPoint: .top, endPoint: .center)).padding(16).blur(radius: 10)
                Circle().strokeBorder(AngularGradient(colors: Nacre.spectrumColors, center: .center, angle: .degrees(t * 40)), lineWidth: 1).opacity(state == .paused ? 0.4 : 0.9)
                if state == .paused { Image(systemName: "play.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.85)) }
            }
            .padding(18).scaleEffect(1 + beat)
        }
        .animation(.easeInOut(duration: 0.4), value: state)
    }
}
