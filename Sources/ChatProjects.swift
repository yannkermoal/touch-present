import SwiftUI

// Les projets : des discussions rangées ensemble, avec leurs consignes et leurs documents.

/// Un projet ouvert, avant d'écrire : ses discussions. Ses consignes se lisent et se changent dans sa fiche.
struct ChatProjectHome: View {
    @ObservedObject var model: ChatModel
    let project: ChatProject
    let width: CGFloat

    var body: some View {
        let talks = model.store.talks(in: project.id)
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Image(systemName: "folder").font(.system(size: 20)).foregroundStyle(.secondary)
                Text(project.name).font(.system(size: 28, design: .serif)).lineLimit(2)
                Spacer(minLength: 8)
                ChatTool(icon: "slider.horizontal.3", help: String(localized: "Consignes et documents du projet")) { model.editedProject = project }
            }
            ChatComposer(model: model, roomy: true).padding(.horizontal, -14)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if talks.isEmpty {
                        Text("Les discussions de ce projet apparaîtront ici.").font(.system(size: 13.5)).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 6)
                    }
                    ForEach(talks) { row($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 24)
            }
            .padding(.horizontal, -12)
        }
        .frame(width: width).padding(.top, 30).frame(maxWidth: .infinity)
    }

    private func row(_ talk: ChatTalk) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button { model.open(talk.id) } label: {
            HStack(spacing: 10) {
                Text(talk.shownTitle).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 8)
                if model.store.live[talk.id] != nil { ProgressView().controlSize(.mini) }
                Text(talk.updated, format: .dateTime.day().month()).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).frame(height: 40).contentShape(shape).nacreHover(shape)
        }
        .buttonStyle(.plain).contextMenu { ChatTalkMenu(model: model, talk: talk) }
    }
}

/// Créer ou modifier un projet, par-dessus la fenêtre.
struct ChatProjectEditor: View {
    @ObservedObject var model: ChatModel
    @ViewState private var project: ChatProject
    @ViewState private var asks = false
    @FocusState private var naming: Bool

    init(model: ChatModel, project: ChatProject) {
        self.model = model
        _project = ViewState(initialValue: project)
    }

    private var name: String { project.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let isNew = model.store.project(project.id) == nil, libraries = LibraryStore.shared.enabled
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous), field = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack {
            Color.black.opacity(0.6).onTapGesture { model.editedProject = nil }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                Text(isNew ? "Nouveau projet" : "Modifier le projet").font(Nacre.display(20))
                TextField("Nom du projet", text: $project.name).textFieldStyle(.plain).font(.system(size: 14)).focused($naming).onSubmit(save)
                    .padding(.horizontal, 14).frame(height: 40).background(field.fill(Color.white.opacity(0.07)))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Consignes").font(.system(size: 12.5, weight: .semibold))
                    TextEditor(text: $project.instructions).font(.system(size: 13)).scrollContentBackground(.hidden).frame(height: 130)
                        .overlay(alignment: .topLeading) {
                            if project.instructions.isEmpty {
                                Text("« Le client s'appelle Durand. Réponds avec des phrases courtes. »").font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.35))
                                    .padding(.leading, 5).allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .padding(10).background(field.fill(Color.white.opacity(0.07))).accessibilityLabel(Text("Consignes"))
                    Text("L'IA les suit dans toutes les discussions du projet.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                if !libraries.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("Documents", selection: $project.library) {
                            Text("Sans mes documents").tag(String?.none)
                            Text("Toutes mes bibliothèques").tag(String?.some("all"))
                            ForEach(libraries) { Text($0.name).tag(String?.some($0.id.uuidString)) }
                        }
                        .font(.system(size: 12.5, weight: .semibold)).fixedSize()
                        Text("À chaque message, les passages utiles de ces documents partent avec la question.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 8) {
                    if !isNew { Button("Supprimer…", role: .destructive) { asks = true }.buttonStyle(NacreButtonStyle()) }
                    Spacer()
                    Button("Annuler") { model.editedProject = nil }.buttonStyle(NacreButtonStyle())
                    Button(isNew ? "Créer" : "Enregistrer", action: save).buttonStyle(NacreButtonStyle(prominent: true)).disabled(name.isEmpty)
                }
                .padding(.top, 4)
            }
            .padding(24).frame(width: 480)
            .background(shape.fill(Color(red: 0.09, green: 0.09, blue: 0.13))).overlay(shape.strokeBorder(Color.white.opacity(0.12)))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
        }
        .onAppear { if isNew { naming = true } }
        .confirmationDialog("Supprimer ce projet ?", isPresented: $asks) {
            Button("Supprimer le projet", role: .destructive) { model.deleteProject(project) }
        } message: { Text("Ses discussions restent dans l'historique.") }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
    }

    private func save() {
        guard !name.isEmpty else { return }
        project.name = name
        project.instructions = project.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        model.save(project)
    }
}

/// Range une discussion dans un projet.
struct ChatProjectMenu: View {
    @ObservedObject var model: ChatModel
    let talk: ChatTalk

    var body: some View {
        Menu("Projet") {
            Picker("", selection: Binding(get: { talk.project }, set: { model.store.move(talk.id, to: $0) })) {
                Text("Aucun projet").tag(UUID?.none)
                ForEach(model.store.projects) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            .pickerStyle(.inline).labelsHidden()
            Divider()
            Button("Nouveau projet…") { model.newProject(for: talk.id) }
        }
    }
}
