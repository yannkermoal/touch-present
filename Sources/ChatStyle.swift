import SwiftUI

/// La façon de répondre choisie pour une discussion.
enum ChatStyle: String, CaseIterable, Identifiable {
    case concise, teacher, formal, warm

    var id: String { rawValue }

    var name: String {
        switch self {
        case .concise: String(localized: "Concis")
        case .teacher: String(localized: "Pédagogue")
        case .formal: String(localized: "Professionnel")
        case .warm: String(localized: "Chaleureux")
        }
    }

    var rule: String {
        switch self {
        case .concise: "Style demandé : concis. Réponds en aussi peu de mots que possible, sans introduction ni conclusion, sans perdre l'essentiel."
        case .teacher: "Style demandé : pédagogue. Explique pas à pas, avec un exemple concret ou une comparaison, et définis les mots techniques à leur première apparition."
        case .formal: "Style demandé : professionnel. Écris comme dans un document de travail soigné : ton neutre, phrases complètes, structure claire, pas d'émoji."
        case .warm: "Style demandé : chaleureux. Parle simplement, comme à quelqu'un que tu connais bien, sans perdre en exactitude."
        }
    }
}

/// Un projet : des discussions rangées ensemble, avec leurs consignes et leurs documents.
struct ChatProject: Codable, Equatable, Identifiable, Hashable {
    var id = UUID()
    var name = ""
    var instructions = ""
    /// Comme `ChatOptions.library`.
    var library: String?
}

/// De quoi commencer une demande. Rangées dans le menu « + » : elles ne s'affichent que si on les cherche.
enum ChatIdea: String, CaseIterable, Identifiable {
    case diagram, page, comparison, file

    var id: Self { self }

    var icon: String {
        switch self {
        case .diagram: return "point.3.connected.trianglepath.dotted"
        case .page: return "macwindow"
        case .comparison: return "chart.bar.xaxis"
        case .file: return "tablecells"
        }
    }

    var name: String {
        switch self {
        case .diagram: return String(localized: "Dessiner un schéma")
        case .page: return String(localized: "Créer une page interactive")
        case .comparison: return String(localized: "Comparer dans un tableau")
        case .file: return String(localized: "Créer un fichier")
        }
    }

    /// Le début de la demande, à compléter.
    var start: String {
        switch self {
        case .diagram: return String(localized: "Dessine-moi le schéma de ")
        case .page: return String(localized: "Crée une page interactive : ")
        case .comparison: return String(localized: "Compare dans un tableau : ")
        case .file: return String(localized: "Crée un fichier Excel avec ")
        }
    }
}

/// L'accueil d'une discussion : une salutation, rien d'autre.
struct ChatGreeting: View {
    /// Prénom, s'il est connu. Il ne sert qu'à l'affichage.
    var name = ""
    var size: CGFloat = 32

    static func text(_ name: String, at date: Date = Date()) -> String {
        let isDay = (5..<18).contains(Calendar.current.component(.hour, from: date))
        if name.isEmpty { return isDay ? String(localized: "Bonjour") : String(localized: "Bonsoir") }
        return isDay ? String(localized: "Bonjour, \(name)") : String(localized: "Bonsoir, \(name)")
    }

    var body: some View {
        HStack(spacing: size * 0.42) {
            Circle().fill(AngularGradient(colors: Nacre.spectrumColors.map { $0.opacity(0.35) }, center: .center))
                .overlay(Circle().strokeBorder(AngularGradient(colors: Nacre.spectrumColors, center: .center), lineWidth: 1.5))
                .frame(width: size * 0.8, height: size * 0.8).accessibilityHidden(true)
            Text(Self.text(name)).font(.system(size: size, weight: .regular, design: .serif)).lineLimit(2).minimumScaleFactor(0.7)
        }
        .foregroundStyle(Color.white.opacity(0.92))
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}
