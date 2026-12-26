import AppKit
import SwiftUI
import WebKit

// Ce que l'IA fabrique dans une réponse : une carte dans la discussion, la création à côté.

struct ChatCreationCard: View {
    let creation: Creation
    let open: (Creation) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button { open(creation) } label: {
            HStack(spacing: 12) {
                Image(systemName: creation.icon).font(.system(size: 17)).foregroundStyle(Nacre.cyan).frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.06)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(creation.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(creation.kindName).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "sidebar.right").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).padding(.trailing, 4)
            }
            .padding(9).frame(maxWidth: 440, alignment: .leading)
            .background(shape.fill(Color.white.opacity(0.05))).overlay(shape.strokeBorder(Color.white.opacity(0.08))).contentShape(shape)
            .nacreHover(shape, fill: false)
        }
        .buttonStyle(.plain).accessibilityLabel(Text("Ouvrir \(creation.title), \(creation.kindName)"))
    }
}

/// Une création qui s'écrit.
struct ChatCreationPending: View {
    let lines: Int

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(spacing: 12) {
            ProgressView().controlSize(.small).frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text("Création en cours…").font(.system(size: 13, weight: .semibold))
                Text(lines > 1 ? String(localized: "\(lines) lignes") : String(localized: "1 ligne")).font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .padding(9).frame(maxWidth: 440, alignment: .leading)
        .background(shape.fill(Color.white.opacity(0.05))).overlay(IridescentRim(shape: shape, period: Nacre.livePeriod))
        .accessibilityElement(children: .combine)
    }
}

/// La création ouverte : la page qui fonctionne, son code, ses versions.
struct ChatCreationPanel: View {
    @ObservedObject var model: ChatModel
    let creation: Creation
    /// Elle occupe toute la place : la discussion est cachée.
    let fills: Bool
    @ViewState private var showsCode = false

    var body: some View {
        let versions = model.creationVersions, place = versions.firstIndex(of: creation) ?? 0
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(creation.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Text(creation.kindName).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                ChatTool(icon: "doc.on.doc", help: creation.kind == .document ? String(localized: "Copier le texte") : String(localized: "Copier le code")) {
                    LauncherAction.copy(creation.code, title: creation.kind == .document ? String(localized: "Texte copié") : String(localized: "Code copié"))
                }
                ChatTool(icon: "square.and.arrow.down", help: String(localized: "Enregistrer le fichier…")) { save() }
                ChatTool(icon: model.creationFills ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                         help: model.creationFills ? String(localized: "Réduire") : String(localized: "Agrandir")) { model.creationFills.toggle() }
                ChatTool(icon: "xmark", help: String(localized: "Fermer la création")) { model.show(nil) }
            }
            .padding(.leading, fills && !model.sidebar ? 84 : 18).padding(.trailing, 12).frame(height: 52)
            Group {
                if showsCode { code } else if creation.kind == .document { document } else {
                    ChatWebPane(html: creation.page).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)).padding(.horizontal, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 10) {
                Picker("", selection: $showsCode) {
                    Text("Aperçu").tag(false)
                    Text(creation.kind == .document ? "Texte" : "Code").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityLabel(Text("Affichage"))
                Spacer(minLength: 0)
                if versions.count > 1 {
                    ChatVersions(number: place + 1, count: versions.count, busy: false) { step in
                        if versions.indices.contains(place + step) { model.show(versions[place + step]) }
                    }
                }
            }
            .padding(.horizontal, 16).frame(height: 50)
        }
        .background(Color.white.opacity(0.03))
        .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1) }
        // Une nouvelle version arrive pendant qu'on regarde la dernière : elle prend sa place.
        .onChange(of: versions) { [versions] now in if versions.last == creation, let last = now.last, last != creation { model.show(last) } }
        .accessibilityElement(children: .contain).accessibilityLabel(creation.title)
    }

    private var code: some View {
        ScrollView([.vertical, .horizontal]) {
            Text(CodePaint.paint(creation.code, language: creation.fileExtension)).font(.system(size: 12.5, design: .monospaced)).lineSpacing(3)
                .textSelection(.enabled).fixedSize().padding(18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var document: some View {
        GeometryReader { page in
            ScrollView {
                let width = min(720, page.size.width - 48)
                ChatTextView(raw: creation.code, width: width).frame(width: width).padding(.vertical, 12).frame(maxWidth: .infinity)
            }
        }
    }

    private func save() {
        let name = creation.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").prefix(60)
        ChatFiles.save(as: name + "." + creation.fileExtension) { try creation.code.write(to: $0, atomically: true, encoding: .utf8) }
    }
}

/// La page d'une création, coupée du réseau : elle ne peut rien charger ni rien envoyer. Un lien cliqué s'ouvre dans le navigateur.
private struct ChatWebPane: NSViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let setup = WKWebViewConfiguration()
        setup.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: setup)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.html != html else { return }
        context.coordinator.html = html
        let html = html, coordinator = context.coordinator
        Task { @MainActor in
            // Sans la règle qui coupe le réseau, la page ne s'ouvre pas.
            guard let wall = await CreationWall.rules(), coordinator.html == html else { return }
            view.configuration.userContentController.removeAllContentRuleLists()
            view.configuration.userContentController.add(wall)
            view.loadHTMLString(html, baseURL: nil)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var html: String?

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            switch CreationWall.decide(action) {
            case .stay: decisionHandler(.allow)
            case .leave(let url):
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            case .refuse: decisionHandler(.cancel)
            }
        }

        // Un jeu annonce souvent la fin d'une partie de cette façon.
        func webView(_ view: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            guard let window = view.window, window.attachedSheet == nil else { return completionHandler() }
            let alert = NSAlert()
            alert.messageText = message
            alert.beginSheetModal(for: window) { _ in completionHandler() }
        }
    }
}
