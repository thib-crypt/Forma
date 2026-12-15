import SwiftUI
import AppKit

// Forma 2.0, lot 7: settings sections close to the reference app (Général, Images, Audio, Sortie, À propos).

// MARK: - Général

/// « Compresser au dépôt » and « Compresser en convertissant ».
struct GeneralCompressionSection: View {
    @Environment(PreferencesStore.self) private var store
    var body: some View {
        @Bindable var store = store
        Section {
            Toggle(isOn: $store.prefs.autoStartOnDrop) {
                Text("Compresser au dépôt")
                Text("Dans Compresser (et Agrandir), les fichiers déposés sont traités aussitôt.")
            }
            Toggle(isOn: $store.prefs.processing.compressWhileConverting) {
                Text("Compresser en convertissant")
                Text("Sans cette option, une conversion garde la meilleure qualité du format choisi ; avec elle, elle applique aussi le préréglage de compression.")
            }
        } header: {
            Text("Compression")
        }
    }
}

/// « Compresser au dépôt » in the options of the Compresser window.
struct CompressOnDropSection: View {
    @Environment(PreferencesStore.self) private var store
    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Compresser au dépôt", isOn: $store.prefs.autoStartOnDrop)
        } footer: {
            Text("Les fichiers déposés sont compressés aussitôt, sans cliquer sur Compresser.")
        }
    }
}

/// A shortcut to the clipboard optimizer (its rules are in the Presse-papiers tab).
struct ClipboardShortcutSection: View {
    @Environment(PreferencesStore.self) private var store
    var body: some View {
        @Bindable var store = store
        Section {
            Toggle(isOn: $store.prefs.clipboard.enabled) {
                Text("Optimiser le presse-papiers")
                Text("Les images copiées sont allégées selon les règles de l'onglet Presse-papiers.")
            }
            Button("Régler les règles…") { WindowRouter.shared.showSettings(tab: .clipboard) }
                .buttonStyle(.link)
        } header: {
            Text("Presse-papiers")
        }
    }
}

/// The 8 categories of « Choisir quoi garder ».
struct MetadataCategoryList: View {
    @Binding var selection: Set<MetadataCategory>
    var body: some View {
        ForEach(MetadataCategory.allCases) { c in
            Toggle(isOn: Binding(get: { selection.contains(c) },
                                 set: { on in if on { selection.insert(c) } else { selection.remove(c) } })) {
                Label {
                    Text(c.label)
                    Text(c.help)
                } icon: {
                    Image(systemName: c.symbol).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Copyright written into every exported image, even when the metadata is removed.
struct CopyrightSection: View {
    @Environment(PreferencesStore.self) private var store
    var body: some View {
        @Bindable var store = store
        let on = store.prefs.processing.image.copyrightEnabled
        Section {
            Toggle(isOn: $store.prefs.processing.image.copyrightEnabled) {
                Text("Ajouter un copyright aux images")
                Text("Écrit dans chaque image exportée, même quand les autres métadonnées sont retirées.")
            }
            if on {
                TextField("Mention", text: $store.prefs.processing.image.copyright, prompt: Text("© 2026 Votre nom"))
                TextField("Auteur", text: $store.prefs.processing.image.artist, prompt: Text("Nom du photographe"))
                TextField("Crédit", text: $store.prefs.processing.image.copyrightCredit, prompt: Text("Agence, studio…"))
                TextField("Contact", text: $store.prefs.processing.image.copyrightContact, prompt: Text("adresse e-mail ou site"))
            }
        } header: {
            Text("Copyright")
        }
    }
}

// MARK: - Images

/// « Rogner les bords » and the orientation.
struct AdjustmentsSection: View {
    @Environment(PreferencesStore.self) private var store
    var body: some View {
        @Bindable var store = store
        let s = store.prefs.processing.image
        Section {
            Toggle(isOn: $store.prefs.processing.image.trimBorders) {
                Text("Rogner les bords")
                Text("Retire la bordure unie autour du contenu (la couleur des coins), avant le redimensionnement.")
            }
            if s.trimBorders {
                LabeledContent("Tolérance : \(s.trimFuzzPercent) %") {
                    Slider(value: Binding(get: { Double(s.trimFuzzPercent) },
                                          set: { store.prefs.processing.image.trimFuzzPercent = Int($0.rounded()) }),
                           in: 0...50, step: 1)
                }
                .help("Écart toléré entre un pixel et la couleur de la bordure avant que le rognage s'arrête.")
            }
            Picker("Orientation", selection: $store.prefs.processing.image.orientation) {
                ForEach(OrientationMode.allCases) { Text($0.label).tag($0) }
            }
            Text(s.orientation.help).font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("Ajustements")
        }
    }
}

// MARK: - Audio

struct CoverArtSection: View {
    @Environment(PreferencesStore.self) private var store
    var body: some View {
        @Bindable var store = store
        let a = store.prefs.processing.audio
        Section {
            Toggle(isOn: $store.prefs.processing.audio.embedCoverArt) {
                Text("Intégrer la pochette du dossier source")
                Text("MP3, M4A, M4B, ALAC et FLAC.")
            }
            if a.embedCoverArt {
                TextField("Noms recherchés, dans l'ordre", text: $store.prefs.processing.audio.coverArtNames,
                          prompt: Text(CoverArtNames.defaultList))
                Toggle("Ignorer les fichiers qui ont déjà une pochette", isOn: $store.prefs.processing.audio.skipIfArtwork)
            }
        } header: {
            Text("Pochette")
        } footer: {
            if a.embedCoverArt {
                Text("Le premier fichier trouvé dans le dossier du morceau est intégré. Séparez les noms par des espaces ; un nom sans extension cherche .jpg, .jpeg puis .png.")
            }
        }
    }
}

// MARK: - Sortie › Nommage

/// A pattern field with its « Insérer un jeton » menu, an example and the overwrite warning.
struct PatternField: View {
    let title: String
    @Binding var pattern: String
    var exampleExt = "webp"
    /// Kind of result that keeps the input format: when the pattern gives the original name, it would take its place.
    var sameFormatWarning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField(title, text: $pattern)
                    .font(.system(.body, design: .monospaced))
                Menu {
                    ForEach(NamingTokens.catalog, id: \.token) { t in
                        Button("\(t.token) — \(t.help)") { pattern += t.token }
                    }
                } label: {
                    Image(systemName: "curlybraces")
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Insérer un jeton")
            }
            Text("Exemple : \(NamingTokens.example(pattern, ext: exampleExt))")
                .font(.caption).foregroundStyle(.secondary)
            if let sameFormatWarning, NamingTokens.reproducesOriginal(pattern) {
                Label(sameFormatWarning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct FileNamingSection: View {
    @Environment(PreferencesStore.self) private var store
    var body: some View {
        @Bindable var store = store
        let o = store.prefs.processing.output
        let alongside = o.destination == .alongside
        Section {
            PatternField(title: "Convertir", pattern: $store.prefs.processing.output.convertPattern,
                         sameFormatWarning: alongside ? "Ce motif redonne le nom d'origine : une conversion vers le même format prendrait la place de l'original. Forma ajoute alors « _converted » pour ne pas l'écraser." : nil)
            Toggle("Même nom en compressant", isOn: $store.prefs.processing.output.samePatternForCompress)
            if !o.samePatternForCompress {
                PatternField(title: "Compresser", pattern: $store.prefs.processing.output.compressPattern, exampleExt: "jpg",
                             sameFormatWarning: alongside ? "Ce motif redonne le nom d'origine : le fichier compressé prendrait la place de l'original. Forma ajoute alors « _compressed » pour ne pas l'écraser (sauf « remplacer les originaux »)." : nil)
            } else if alongside, NamingTokens.reproducesOriginal(o.convertPattern) {
                Label("En compressant, ce motif redonne aussi le nom d'origine : Forma ajoute « _compressed » pour ne pas écraser l'original.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            PatternField(title: "Agrandir", pattern: $store.prefs.processing.output.upscalePattern, exampleExt: "png")
        } header: {
            Text("Nommage")
        } footer: {
            Text("Une métadonnée absente laisse le nom d'origine, un jeton inconnu est retiré. {sequence:3} donne 001, 002… et {sequence:3+10} commence à 010.")
        }
    }
}

// MARK: - Sortie › Format par défaut

struct FormatMappingsSection: View {
    @Environment(PreferencesStore.self) private var store
    @State private var newInput = "heic"
    @State private var newOutput = "JPEG"

    var body: some View {
        @Bindable var store = store
        Section {
            if store.prefs.processing.mappings.isEmpty {
                Text("Aucune règle pour l'instant.").foregroundStyle(.secondary)
            }
            ForEach(store.prefs.processing.mappings) { m in
                HStack {
                    Text(".\(m.input)").font(.system(.body, design: .monospaced))
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(m.output == FormatRules.keep ? "Garder le format" : FormatCatalog.format(m.output)?.name ?? m.output)
                    Spacer()
                    Button(role: .destructive) { store.prefs.processing.mappings.removeAll { $0.id == m.id } } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Retirer cette règle")
                }
            }
            HStack {
                TextField("Extension", text: $newInput).frame(width: 90)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Picker("", selection: $newOutput) {
                    Text("Garder le format").tag(FormatRules.keep)
                    Divider()
                    ForEach(FormatCatalog.all) { Text($0.name).tag($0.id) }
                }.labelsHidden()
                Button("Ajouter la règle") {
                    let ext = newInput.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                    guard !ext.isEmpty else { return }
                    store.prefs.processing.mappings.removeAll { $0.input == ext }
                    store.prefs.processing.mappings.append(FormatMapping(input: ext, output: newOutput))
                }
            }
            Picker("Convertir les images déposées en", selection: $store.prefs.droppedImageTarget) {
                Text("Selon le format d'entrée").tag("")
                Divider()
                ForEach(FormatCatalog.images) { Text($0.name).tag($0.id) }
            }
        } header: {
            Text("Format par défaut")
        } footer: {
            Text("Une règle choisit le format de sortie d'un type de fichier (.heic → JPEG, .mov → MP4…), quel que soit le format choisi dans la barre ; « Garder le format » le laisse dans son format. Selon le format d'entrée, une image déposée reprend le dernier format choisi pour son extension.")
        }
    }
}

// MARK: - À propos

struct AboutSettingsView: View {
    @State private var autoCheck = Updater.shared.automaticallyChecks

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(v) (\(b))"
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Forma").font(.title2.weight(.semibold))
                        Text("Version \(version)").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section("Mises à jour") {
                Button("Rechercher les mises à jour…") { Updater.shared.checkForUpdates() }
                Toggle("Rechercher automatiquement chaque jour", isOn: $autoCheck)
                    .onChange(of: autoCheck) { Updater.shared.automaticallyChecks = autoCheck }
            }
            Section("Forma") {
                LabeledContent("Formats de sortie", value: "\(FormatCatalog.all.count)")
                LabeledContent("Confidentialité", value: "Tout reste sur ce Mac")
                Link("Code source et notes de version", destination: URL(string: "https://github.com/thib-crypt/Forma")!)
            }
        }
        .formStyle(.grouped)
    }
}
