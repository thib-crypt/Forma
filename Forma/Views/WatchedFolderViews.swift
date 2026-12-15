import SwiftUI
import AppKit

// Réglages › Automatisation: watched folders (list, editor, recent results) and scheduled runs.
// The watcher is Automation/FolderWatcher.swift, the stored options Shared/WatchRules.swift.

struct WatchedFoldersSettings: View {
    @Environment(PreferencesStore.self) private var store
    @State private var editing: WatchedFolder?
    @State private var adding = false
    @State private var confirmReprocess: WatchedFolder?
    private var watcher: FolderWatcher { FolderWatcher.shared }

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                if store.prefs.watchedFolders.isEmpty {
                    Text("Aucun dossier pour l'instant.").foregroundStyle(.secondary)
                }
                ForEach($store.prefs.watchedFolders) { $f in
                    WatchedFolderRow(folder: $f, edit: { editing = f; adding = false },
                                     reprocess: { confirmReprocess = f },
                                     remove: {
                                         store.prefs.watchedFolders.removeAll { $0.id == f.id }
                                         watcher.reload()
                                     })
                }
                Button("Ajouter un dossier à surveiller…", systemImage: "plus") { addFolder() }
            } header: {
                Text("Dossiers surveillés")
            } footer: {
                Text("Forma traite chaque fichier qui arrive dans ces dossiers : compression, conversion, agrandissement ou un outil comme Images en PDF. Les fichiers déjà traités ne le sont pas une seconde fois, sauf s'ils changent.")
            }

            if !watcher.recent.isEmpty {
                Section("Derniers traitements") {
                    ForEach(watcher.recent.prefix(8)) { r in WatchResultRow(result: r) }
                }
            }

            Section("Traitements planifiés") {
                if store.prefs.scheduledJobs.isEmpty {
                    Text("Aucun. Utilisez « … › Planifier pour plus tard » dans la fenêtre principale.").foregroundStyle(.secondary)
                }
                ForEach(store.prefs.scheduledJobs) { j in
                    HStack {
                        Label("\(j.mode.label) \(j.paths.count) fichier(s)", systemImage: "clock")
                        Spacer()
                        Text(j.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        Button(role: .destructive) { Scheduler.shared.cancel(j.id) } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { f in
            WatchedFolderEditor(folder: f, isNew: adding) { saved in
                if let i = store.prefs.watchedFolders.firstIndex(where: { $0.id == saved.id }) { store.prefs.watchedFolders[i] = saved }
                else { store.prefs.watchedFolders.append(saved) }
                watcher.reload()
            }
        }
        .confirmationDialog("Tout retraiter dans « \(confirmReprocess?.name ?? "") » ?",
                            isPresented: Binding(get: { confirmReprocess != nil }, set: { if !$0 { confirmReprocess = nil } })) {
            Button("Tout retraiter") {
                if let f = confirmReprocess { watcher.reprocessAll(f) }
                confirmReprocess = nil
            }
        } message: {
            Text("Forma oublie les fichiers déjà traités dans ce dossier et les traite à nouveau. Les résultats existants restent : les nouveaux prennent un autre nom.")
        }
    }

    private func addFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = "Surveiller"
        p.message = "Choisissez un dossier : Forma traitera chaque fichier qui y arrive."
        guard p.runModal() == .OK, let u = p.url?.standardizedFileURL else { return }
        if let clash = WatchedFolderPaths.overlap(u.path, store.prefs.watchedFolders.map(\.path)) {
            Toast.show("Ce dossier chevauche « \((clash as NSString).lastPathComponent) », déjà surveillé", symbol: "exclamationmark.triangle")
            return
        }
        var f = WatchedFolder(path: u.path)
        f.options = WatchedFolderOptions()
        adding = true
        editing = f
    }
}

/// Watched folders may not contain one another (a file would belong to two of them).
enum WatchedFolderPaths {
    static func overlap(_ path: String, _ existing: [String]) -> String? {
        existing.first { $0 == path || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }
    }
}

private struct WatchedFolderRow: View {
    @Binding var folder: WatchedFolder
    var edit: () -> Void
    var reprocess: () -> Void
    var remove: () -> Void
    private var exists: Bool { FileManager.default.fileExists(atPath: folder.path) }

    var body: some View {
        HStack(spacing: 10) {
            Toggle("Activer", isOn: $folder.enabled).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                .onChange(of: folder.enabled) { FolderWatcher.shared.reload() }
            Image(systemName: folder.action.symbol)
                .foregroundStyle(folder.enabled ? Color.accentColor : .secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(folder.name).fontWeight(.medium)
                    if !exists {
                        Label("introuvable", systemImage: "exclamationmark.triangle.fill").labelStyle(.titleAndIcon)
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                Text(folder.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button("Modifier", action: edit).buttonStyle(.borderless)
            Menu {
                Button("Traiter les fichiers présents", systemImage: "play") { FolderWatcher.shared.processExistingNow(folder) }
                    .disabled(!folder.enabled || !exists)
                Button("Tout retraiter…", systemImage: "arrow.clockwise", action: reprocess)
                    .disabled(!folder.enabled || !exists)
                Button("Afficher dans le Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
                    .disabled(!exists)
                if let out = folder.outputFolder, FileManager.default.fileExists(atPath: out.path) {
                    Button("Ouvrir le dossier des résultats", systemImage: "tray.full") { NSWorkspace.shared.open(out) }
                }
                Divider()
                Button("Ne plus surveiller", systemImage: "trash", role: .destructive, action: remove)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

private struct WatchResultRow: View {
    let result: WatchResult

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: result.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(result.ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(result.date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            if let first = result.outputs.first {
                Button { NSWorkspace.shared.activateFileViewerSelecting(result.outputs) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless).help("Afficher \(first.lastPathComponent) dans le Finder")
            }
        }
    }

    private var title: String {
        let names = result.inputs.map { ($0 as NSString).lastPathComponent }
        return names.count > 1 ? "\(names[0]) et \(names.count - 1) autre\(names.count > 2 ? "s" : "")" : names.first ?? ""
    }
    private var detail: String {
        if let m = result.message { return m }
        let total = result.outputs.reduce(Int64(0)) { $0 + $1.fileSize }
        let what = result.outputs.count > 1 ? "\(result.outputs.count) fichiers" : result.outputs.first?.lastPathComponent ?? ""
        return "→ \(what) · \(total.formattedBytes)"
    }
}

// MARK: - Editor

struct WatchedFolderEditor: View {
    @State var folder: WatchedFolder
    var isNew = false
    var onSave: (WatchedFolder) -> Void
    @Environment(PreferencesStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form {
                folderSection
                actionSection
                if folder.action.tool == nil { presetsSection }
                if folder.action.takes.contains(.image) && folder.action.tool == nil { resizeSection }
                filtersSection
                outputSection
            }
            .formStyle(.grouped)
            HStack {
                if !isNew {
                    Text("\(folder.processedCount) fichier\(folder.processedCount > 1 ? "s" : "") traité\(folder.processedCount > 1 ? "s" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Surveiller" : "Enregistrer") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(folder.settings.destination == .custom && (folder.settings.customFolder ?? "").isEmpty)
            }
            .padding()
        }
        .frame(width: 520, height: 640)
    }

    private func save() {
        if folder.outputSubfolder.trimmingCharacters(in: .whitespaces).isEmpty { folder.outputSubfolder = "Forma" }
        folder.settings.schemaVersion = WatchedFolderOptions.schema
        onSave(folder)
        dismiss()
    }

    // MARK: Sections

    private var folderSection: some View {
        Section {
            LabeledContent("Dossier") {
                Text((folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
            Toggle("Inclure les sous-dossiers", isOn: $folder.includeSubfolders)
            Toggle("Traiter aussi les fichiers déjà présents", isOn: $folder.processExisting)
        } header: {
            Text(folder.name)
        }
    }

    private var actionSection: some View {
        Section {
            Picker("Action", selection: $folder.action) {
                ForEach(ProcessMode.allCases) { m in Label(m.label, systemImage: m.symbol).tag(WatchAction.process(m)) }
                Divider()
                ForEach(ToolID.allCases.filter(\.isWatchable)) { t in Label(t.label, systemImage: t.symbol).tag(WatchAction.tool(t)) }
            }
            switch folder.action {
            case .process(.convert):
                Picker("Images →", selection: $folder.imageTarget) { ForEach(FormatCatalog.images) { Text($0.name).tag($0.id) } }
                Picker("Vidéos →", selection: $folder.videoTarget) { ForEach(FormatCatalog.video + FormatCatalog.audio) { Text($0.name).tag($0.id) } }
                Picker("Audio →", selection: $folder.audioTarget) { ForEach(FormatCatalog.audio) { Text($0.name).tag($0.id) } }
                Picker("Documents →", selection: Binding(get: { folder.officeTarget ?? "PDFDOC" }, set: { folder.officeTarget = $0 })) {
                    ForEach(FormatCatalog.office) { Text($0.name).tag($0.id) }
                }
                Toggle("Compresser aussi pendant la conversion", isOn: $folder.settings.compressAfterConvert)
            case .tool(let tool):
                if tool == .imagesToPDF { imagesToPDFOptions }
                if [.crop, .transcribe, .vectorize].contains(tool) { WatchedToolOptionsView(tool: tool, options: $folder.settings.toolOptions) }
                if tool.shape == .assemble {
                    Stepper(value: $folder.settings.batchWindow, in: 2...120, step: 1) {
                        LabeledContent("Regrouper les arrivées espacées de moins de", value: "\(Int(folder.settings.batchWindow)) s")
                    }
                }
            default:
                EmptyView()
            }
        } header: {
            Text("Action")
        } footer: {
            Text(actionFooter)
        }
    }

    private var actionFooter: String {
        switch folder.action {
        case .process(.compress): "Chaque fichier est compressé avec les préréglages ci-dessous."
        case .process(.convert): "Chaque fichier est converti dans le format choisi pour son type."
        case .process(.upscale): "Chaque image est agrandie avec les réglages d'Agrandir."
        case .tool(let t) where t.shape == .assemble:
            "Les fichiers arrivés ensemble forment un seul document, dans l'ordre de leurs noms comme dans le Finder. Les autres réglages sont ceux de l'outil « \(t.label) »."
        case .tool(let t) where !WatchToolOptions.keys(for: t).isEmpty:
            "Chaque fichier passe par « \(t.label) », avec les réglages de l'outil sauf ceux choisis ici."
        case .tool(let t): "Chaque fichier passe par « \(t.label) », avec les réglages de l'outil."
        }
    }

    @ViewBuilder private var imagesToPDFOptions: some View {
        Picker("Taille de page", selection: toolOption("pageSize", default: "")) {
            Text("Celle de l'outil").tag("")
            ForEach(PDFPageSizeKind.allCases.filter { $0 != .custom }) { Text($0.label).tag($0.rawValue) }
        }
        Picker("Qualité des images", selection: toolOptionInt("quality")) {
            Text("Celle de l'outil").tag(0)
            ForEach([100, 90, 85, 75, 60, 40], id: \.self) { Text("\($0)").tag($0) }
        }
    }

    private var presetsSection: some View {
        Section {
            let takes = folder.action.takes
            if takes.contains(.image) {
                Picker("Images", selection: $folder.settings.imagePreset) {
                    Text("Réglages actuels").tag(String?.none)
                    ForEach(CompressionPreset.allCases.filter { $0 != .custom }) { Text($0.label).tag(String?.some($0.rawValue)) }
                    ForEach(store.prefs.imagePresets) { p in Text(p.name).tag(String?.some("user:" + p.id.uuidString)) }
                }
                Toggle("Retirer les métadonnées des images", isOn: $folder.settings.removeMetadata)
            }
            if takes.contains(.video) {
                Picker("Vidéos", selection: $folder.settings.videoPreset) {
                    Text("Réglages actuels").tag(String?.none)
                    ForEach(VideoPreset.allCases.filter { $0 != .custom }) { Text($0.label).tag(String?.some($0.rawValue)) }
                    ForEach(store.prefs.videoPresets) { p in Text(p.name).tag(String?.some("user:" + p.id.uuidString)) }
                }
            }
            if takes.contains(.audio) {
                Picker("Audio", selection: $folder.settings.audioPreset) {
                    Text("Réglages actuels").tag(String?.none)
                    ForEach(AudioPreset.allCases.filter { $0 != .custom }) { Text($0.label).tag(String?.some($0.rawValue)) }
                    ForEach(store.prefs.audioPresets) { p in Text(p.name).tag(String?.some("user:" + p.id.uuidString)) }
                }
            }
        } header: {
            Text("Préréglages")
        } footer: {
            Text("« Réglages actuels » suit les réglages de l'app au moment du traitement.")
        }
    }

    private var resizeSection: some View {
        Section("Taille des images") {
            Picker("Redimensionner", selection: $folder.settings.resize.mode) {
                Text("Selon les réglages Images").tag(WatchResize.appSettings)
                ForEach([ResizeMode.none, .fit, .width, .height, .percent]) { Text($0.label).tag($0.rawValue) }
            }
            switch folder.settings.resize.mode {
            case ResizeMode.fit.rawValue:
                HStack {
                    TextField("Largeur max", value: $folder.settings.resize.width, format: .number)
                    Text("×")
                    TextField("Hauteur max", value: $folder.settings.resize.height, format: .number)
                    Text("px").foregroundStyle(.secondary)
                }
            case ResizeMode.width.rawValue:
                TextField("Largeur (px)", value: $folder.settings.resize.width, format: .number)
            case ResizeMode.height.rawValue:
                TextField("Hauteur (px)", value: $folder.settings.resize.height, format: .number)
            case ResizeMode.percent.rawValue:
                Stepper(value: $folder.settings.resize.percent, in: 5...200, step: 5) {
                    LabeledContent("Échelle", value: "\(folder.settings.resize.percent) %")
                }
            default:
                EmptyView()
            }
            TextField("Poids maximal (Ko)", value: $folder.settings.resize.targetSizeKB, format: .number,
                      prompt: Text("aucun"))
        }
    }

    private var filtersSection: some View {
        Section {
            let kinds = MediaKind.allCases.filter(folder.action.takes.contains)
            if kinds.count > 1 {
                LabeledContent("Types") {
                    HStack {
                        ForEach(kinds) { k in
                            Toggle(k.label, isOn: kindBinding(k)).toggleStyle(.button).controlSize(.small)
                        }
                    }
                }
            }
            TextField("Taille minimale (Ko)", value: $folder.settings.minSizeKB, format: .number, prompt: Text("aucune"))
            TextField("Taille maximale (Mo)", value: $folder.settings.maxSizeMB, format: .number, prompt: Text("aucune"))
        } header: {
            Text("Filtres")
        } footer: {
            Text("Les fichiers qui ne passent pas les filtres restent tels quels.")
        }
    }

    private var outputSection: some View {
        Section {
            Picker("Résultats", selection: $folder.settings.destination) {
                ForEach(WatchDestination.allCases) { Text($0.label).tag($0) }
            }
            switch folder.settings.destination {
            case .subfolder:
                TextField("Nom du sous-dossier", text: $folder.outputSubfolder, prompt: Text("Forma"))
            case .custom:
                LabeledContent("Dossier") {
                    HStack {
                        Text(folder.settings.customFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Aucun")
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choisir…") { chooseOutput() }
                    }
                }
            case .sameFolder:
                EmptyView()
            }
            TextField("Préfixe", text: $folder.settings.prefix, prompt: Text("aucun"))
            TextField("Suffixe", text: $folder.settings.suffix, prompt: Text("aucun"))
            Toggle("Mettre les originaux à la Corbeille", isOn: $folder.settings.deleteOriginals)
        } header: {
            Text("Sortie")
        } footer: {
            Text(outputFooter)
        }
    }

    private var outputFooter: String {
        var s = "Le préfixe et le suffixe s'ajoutent au nom habituel du résultat."
        if folder.settings.deleteOriginals { s += " Un original ne part à la Corbeille qu'une fois son résultat écrit ; Annuler dans l'historique le remet en place." }
        if folder.settings.destination == .sameFolder { s += " Les résultats rangés dans le dossier surveillé ne sont jamais retraités." }
        return s
    }

    // MARK: Helpers

    private func kindBinding(_ k: MediaKind) -> Binding<Bool> {
        Binding(get: { folder.settings.kinds?.contains(k) ?? true }, set: { on in
            let all = MediaKind.allCases.filter(folder.action.takes.contains)
            var set = Set(folder.settings.kinds ?? all)
            if on { set.insert(k) } else { set.remove(k) }
            guard !set.isEmpty else { return }
            folder.settings.kinds = set.count == all.count ? nil : all.filter(set.contains)
        })
    }

    private func toolOption(_ key: String, default d: String) -> Binding<String> {
        Binding(get: { folder.settings.toolOptions?[key]?.stringValue ?? d }, set: { v in
            var o = folder.settings.toolOptions ?? [:]
            o[key] = v.isEmpty ? nil : .string(v)
            folder.settings.toolOptions = o.isEmpty ? nil : o
        })
    }

    private func toolOptionInt(_ key: String) -> Binding<Int> {
        Binding(get: {
            if case .int(let i)? = folder.settings.toolOptions?[key] { return i }
            return 0
        }, set: { v in
            var o = folder.settings.toolOptions ?? [:]
            o[key] = v == 0 ? nil : .int(v)
            folder.settings.toolOptions = o.isEmpty ? nil : o
        })
    }

    private func chooseOutput() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Choisir"
        guard p.runModal() == .OK, let u = p.url else { return }
        folder.settings.customFolder = u.path
    }
}
