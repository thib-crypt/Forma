import SwiftUI

// Recipe editor, tool steps (Shared/RecipeSteps.swift): « Une action » keeps the 1.x editor, « Plusieurs outils à la
// suite » edits the list of steps. The recipe's Drop section stays below and follows the last step.

/// Type of recipe. Going back to « Une action » keeps the steps until the sheet closes.
struct RecipeTypePicker: View {
    @Binding var recipe: Recipe
    @State private var kept: [RecipeStep]?

    var body: some View {
        Picker("Type", selection: Binding(get: { recipe.steps != nil }, set: { chain in
            if chain {
                recipe.steps = kept ?? [Self.firstStep(from: recipe)]
            } else {
                kept = recipe.steps
                recipe.steps = nil
            }
        })) {
            Text("Une action").tag(false)
            Text("Plusieurs outils à la suite").tag(true)
        }
    }

    /// The simple action as a first step, so switching keeps what was set.
    static func firstStep(from r: Recipe) -> RecipeStep {
        var step: RecipeStep
        switch r.mode {
        case .convert:
            step = RecipeStep(tool: .convert)
            step.target = r.targets[MediaKind.image.rawValue] ?? r.targets.values.sorted().first
        case .compress: step = RecipeStep(tool: .compress)
        case .upscale: step = RecipeStep(tool: .upscale)
        }
        step.overrides = r.overrides
        return step
    }
}

/// The steps of a chain recipe: add, reorder, set, delete.
struct RecipeStepsSection: View {
    @Binding var recipe: Recipe

    private var steps: [RecipeStep] { recipe.steps ?? [] }

    var body: some View {
        Section {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                RecipeStepRow(index: index, count: steps.count, step: binding(step.id),
                              move: { move(step.id, by: $0) }, delete: { recipe.steps?.removeAll { $0.id == step.id } })
            }
            Menu {
                ForEach(RecipeChainRules.stepTools) { tool in
                    Button { recipe.steps = steps + [RecipeStep(tool: tool)] } label: { Label(tool.label, systemImage: tool.symbol) }
                }
            } label: {
                Label("Ajouter une étape", systemImage: "plus")
            }
        } header: {
            Text("Étapes")
        } footer: {
            if let problem = RecipeChainRules.problem(steps) {
                Text(problem).foregroundStyle(.red)
            } else {
                Text("Chaque étape reçoit les fichiers de la précédente. Les fichiers intermédiaires sont supprimés : seul le résultat final reste. Drop, s'il est activé plus bas, vient en dernier.")
            }
        }
    }

    private func binding(_ id: RecipeStep.ID) -> Binding<RecipeStep> {
        Binding(get: { recipe.steps?.first { $0.id == id } ?? RecipeStep(tool: .convert) },
                set: { new in if let i = recipe.steps?.firstIndex(where: { $0.id == id }) { recipe.steps?[i] = new } })
    }

    private func move(_ id: RecipeStep.ID, by offset: Int) {
        guard var list = recipe.steps, let i = list.firstIndex(where: { $0.id == id }), list.indices.contains(i + offset) else { return }
        list.swapAt(i, i + offset)
        recipe.steps = list
    }
}

private struct RecipeStepRow: View {
    let index: Int
    let count: Int
    @Binding var step: RecipeStep
    let move: (Int) -> Void
    let delete: () -> Void
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if let tool = step.tool {
                if tool.processMode != nil { PipelineStepOptions(step: $step) } else { ToolStepOptions(tool: tool, step: $step) }
            } else {
                Text("Cette étape vient d'une version plus récente de Forma. Supprimez-la pour utiliser la recette.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } label: {
            HStack {
                Label("\(index + 1). \(step.title)", systemImage: step.tool?.symbol ?? "questionmark.circle")
                Spacer()
                Button { move(-1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0).help("Monter")
                Button { move(1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == count - 1).help("Descendre")
                Button(role: .destructive) { delete() } label: { Image(systemName: "trash") }
                    .help("Supprimer l'étape")
            }
            .buttonStyle(.borderless)
        }
    }
}

/// Convertir, Compresser, Agrandir: format and settings (empty = the current settings).
private struct PipelineStepOptions: View {
    @Binding var step: RecipeStep

    /// Every output format once, in the kinds' order.
    private var formats: [FormatDescriptor] {
        var seen = Set<String>()
        return [MediaKind.image, .video, .audio, .office].flatMap(FormatCatalog.outputs(for:)).filter { seen.insert($0.id).inserted }
    }

    var body: some View {
        if step.tool != .compress {
            Picker("Format", selection: Binding(get: { step.target }, set: { step.target = $0 })) {
                Text(step.tool == .upscale ? "Format d'origine" : "Format par défaut de chaque fichier").tag(String?.none)
                Divider()
                ForEach(formats) { Text($0.name).tag(Optional($0.id)) }
            }
        }
        Picker("Préréglage (images)", selection: Binding(get: { step.preset }, set: { step.preset = $0 })) {
            Text("Réglage actuel").tag(CompressionPreset?.none)
            ForEach(CompressionPreset.allCases.filter { $0 != .custom }) { Text($0.label).tag(Optional($0)) }
        }
        StepNumber(title: "Qualité (1–100)", value: override(\.quality), placeholder: "Réglage actuel", range: 1...100)
        StepNumber(title: "Taille maximale (px)", value: override(\.maxDimension), placeholder: "Inchangée", range: 16...20000)
        StepNumber(title: "Poids maximal (Ko)", value: override(\.targetSizeKB), placeholder: "Aucun", range: 10...500_000)
        Picker("Métadonnées", selection: override(\.metadata)) {
            Text("Réglage actuel").tag(MetadataMode?.none)
            ForEach(MetadataMode.allCases) { Text($0.label).tag(Optional($0)) }
        }
    }

    private func override<T>(_ key: WritableKeyPath<RequestOverrides, T>) -> Binding<T> {
        Binding(get: { step.overrides[keyPath: key] }, set: { v in var o = step.overrides; o[keyPath: key] = v; step.overrides = o })
    }
}

/// Other tools: the tool's own options. Empty = the tool's current settings at run time.
private struct ToolStepOptions: View {
    let tool: ToolID
    @Binding var step: RecipeStep
    @State private var text = ""
    @State private var invalid = false

    var body: some View {
        if !tool.menuVariants.isEmpty {
            Picker("Préréglage", selection: Binding(get: { tool.menuVariants.firstIndex { $0.options == step.options } },
                                                    set: { i in step.options = i.map { tool.menuVariants[$0].options } ?? [:] })) {
                Text("Réglages de l'outil").tag(Int?.none)
                ForEach(Array(tool.menuVariants.enumerated()), id: \.offset) { i, v in Text(v.title).tag(Optional(i)) }
            }
        }
        LabeledContent("Options") {
            Text(step.options.isEmpty ? "Réglages actuels de l'outil" : "\(step.options.count) réglage\(step.options.count > 1 ? "s" : "") fixé\(step.options.count > 1 ? "s" : "")")
                .foregroundStyle(.secondary)
        }
        HStack {
            Button("Reprendre les réglages actuels de l'outil") {
                step.options = ToolJobs.savedOptions(tool, prefs: PreferencesStore.shared.prefs)
            }
            Button("Effacer") { step.options = [:] }.disabled(step.options.isEmpty)
        }
        TextField("JSON", text: $text, prompt: Text("{\"pageSize\": \"a4\"}"), axis: .vertical)
            .font(.caption.monospaced())
            .lineLimit(1...4)
            .onAppear { text = Self.json(step.options) }
            .onChange(of: step.options) { _, o in text = Self.json(o); invalid = false }
            .onSubmit(apply)
        if invalid { Text("JSON invalide : un objet est attendu, par exemple {\"pageSize\": \"a4\"}.").font(.caption).foregroundStyle(.red) }
    }

    private func apply() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { step.options = [:]; return }
        guard let o = [String: JSONValue](jsonData: Data(trimmed.utf8)) else { invalid = true; return }
        step.options = o
    }

    private static func json(_ o: [String: JSONValue]) -> String {
        o.isEmpty ? "" : o.jsonData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

private struct StepNumber: View {
    let title: String
    @Binding var value: Int?
    let placeholder: String
    let range: ClosedRange<Int>

    var body: some View {
        TextField(title, value: Binding(get: { value }, set: { v in value = v.map { min(range.upperBound, max(range.lowerBound, $0)) } }),
                  format: .number, prompt: Text(placeholder))
    }
}
