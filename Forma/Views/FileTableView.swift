import SwiftUI
import AppKit

// Forma 2.0, lot 6: the Convertir / Compresser list as a table (Nom, De, Vers, Qualité, Taille, Gain, État),
// with an estimate of the gain before processing and bulk actions. It stays a List: rows keep reordering,
// drop, context menus and Quick Look (space); the header gives the columns.

private typealias C = FileTableColumns

enum FileTableColumns {
    static let check: CGFloat = 18
    static let from: CGFloat = 50
    static let to: CGFloat = 104
    static let quality: CGFloat = 132
    static let size: CGFloat = 74
    static let gain: CGFloat = 70
    static let state: CGFloat = 92
    static let spacing: CGFloat = 10
}

/// Column titles and bulk actions, above the rows.
struct FileTableHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(PreferencesStore.self) private var store
    @State private var bulk: BulkTarget?

    struct BulkTarget: Identifiable {
        let kind: MediaKind
        let selectionOnly: Bool
        var id: String { "\(kind.rawValue)-\(selectionOnly)" }
    }

    private var kinds: [MediaKind] {
        var seen: [MediaKind] = []
        for i in model.items where !seen.contains(i.kind) { seen.append(i.kind) }
        return seen
    }

    private var selected: [FileItem] { model.items.filter { model.selection.contains($0.id) } }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text(model.items.count == 1 ? "1 fichier" : "\(model.items.count) fichiers")
                    .font(.caption).foregroundStyle(.secondary)
                if !selected.isEmpty {
                    Text("· \(selected.count) sélectionné\(selected.count > 1 ? "s" : "")").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.mode == .convert {
                    bulkFormatMenu(title: "Tous en…", items: model.items, selectionOnly: false)
                    bulkFormatMenu(title: "La sélection en…", items: selected, selectionOnly: true)
                        .disabled(selected.isEmpty)
                }
                bulkPresetMenu
                if model.mode == .convert, model.items.contains(where: { $0.kind == .video }) {
                    bulkSubtitlesMenu
                }
            }
            .controlSize(.small)
            HStack(spacing: C.spacing) {
                Toggle("", isOn: Binding(
                    get: { !model.items.isEmpty && model.selection.count == model.items.count },
                    set: { model.selection = $0 ? Set(model.items.map(\.id)) : [] }))
                    .toggleStyle(.checkbox).labelsHidden()
                    .frame(width: C.check)
                    .help("Tout sélectionner")
                Text("Nom").frame(maxWidth: .infinity, alignment: .leading)
                Text("De").frame(width: C.from, alignment: .leading)
                Text("Vers").frame(width: C.to, alignment: .leading)
                Text(model.mode == .convert ? "Qualité" : "Préréglage").frame(width: C.quality, alignment: .leading)
                Text("Taille").frame(width: C.size, alignment: .trailing)
                Text("Gain").frame(width: C.gain, alignment: .trailing)
                    .help("Avant le traitement : estimation sur un échantillon de l'image ou un extrait de quelques secondes. Le résultat réel peut varier.")
                Text("État").frame(width: C.state, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .popover(item: $bulk, arrowEdge: .top) { target in
            FormatPicker(kind: target.kind, selection: Binding(
                get: { "" },
                set: { id in apply(format: id, kind: target.kind, selectionOnly: target.selectionOnly) }
            ), allowAuto: true, allowKeep: true)
        }
    }

    /// « Tous en… » / « La sélection en… »: one entry per kind present (a format applies to the files that can take it).
    private func bulkFormatMenu(title: String, items: [FileItem], selectionOnly: Bool) -> some View {
        let present = kinds.filter { k in items.contains { $0.kind == k } }
        return Menu(title) {
            ForEach(present, id: \.self) { k in
                let n = items.filter { $0.kind == k }.count
                Button("\(n) \(k.label.lowercased())\(n > 1 ? "s" : "")…") { bulk = BulkTarget(kind: k, selectionOnly: selectionOnly) }
            }
        }
        .fixedSize()
        .disabled(present.isEmpty)
    }

    /// Preset of the selection: only when it holds one kind of media (the presets differ by kind).
    private var bulkPresetMenu: some View {
        let ks = Set(selected.map(\.kind))
        let kind = ks.count == 1 ? ks.first : nil
        return Menu("Préréglage…") {
            if let kind {
                Button("Réglage général (\(RowPreset.current(kind: kind, snapshot: store.prefs.processing)))") { setPreset(nil) }
                Divider()
                ForEach(RowPreset.options(for: kind)) { o in Button(o.label) { setPreset(o.id) } }
            }
        }
        .fixedSize()
        .disabled(kind == nil || RowPreset.options(for: kind ?? .office).isEmpty)
        .help(ks.count > 1 ? "Sélectionnez des fichiers d'un seul type (images, vidéos ou audio)." : "Préréglage des fichiers sélectionnés")
    }

    /// « Sous-titres » of the selection, or of every video: « Transcrire et incruster », or back to none.
    private var bulkSubtitlesMenu: some View {
        let actions = RowSubtitleActions.shared
        let videos = model.items.filter { $0.kind == .video }
        let selectedVideos = selected.filter { $0.kind == .video }
        let selectedEligible = actions.eligible(selectedVideos).count
        let allEligible = actions.eligible(videos).count
        let withSubtitles = selectedVideos.filter { ($0.subtitle != nil || $0.subtitleJob != nil) && $0.status.isEditable }
        return Menu("Sous-titres…") {
            Button(selectedEligible > 0 ? "Transcrire et incruster : la sélection (\(selectedEligible))" : "Transcrire et incruster : la sélection") {
                actions.transcribeAndBurn(selectedVideos)
            }
            .disabled(selectedEligible == 0)
            Button("Transcrire et incruster : toutes les vidéos (\(allEligible))") { actions.transcribeAndBurn(videos) }
                .disabled(allEligible == 0)
            Divider()
            Button("Retirer les sous-titres de la sélection") { actions.clear(withSubtitles) }
                .disabled(withSubtitles.isEmpty)
        }
        .fixedSize()
        .help("Sous-titres des vidéos : transcrits sur ce Mac (moteur et langue de Transcrire), puis incrustés à la conversion")
    }

    private func setPreset(_ id: String?) {
        for item in selected where !item.status.isProcessing { item.presetOverride = id }
    }

    private func apply(format id: String, kind: MediaKind, selectionOnly: Bool) {
        bulk = nil
        let targets = (selectionOnly ? selected : model.items).filter { $0.kind == kind && !$0.status.isProcessing }
        for item in targets { item.targetOverride = id.isEmpty ? nil : id }
        model.rememberFormat(id.isEmpty ? nil : id, for: targets)
    }
}

/// One row of the table.
struct FileTableRow: View {
    @Environment(AppModel.self) private var model
    @Environment(PreferencesStore.self) private var store
    let item: FileItem
    @State private var hovering = false
    @State private var showInfo = false

    var body: some View {
        let mode = model.mode
        let snapshot = EstimateStore.shared.snapshot(for: item, mode: mode, base: store.prefs.processing)
        let target = item.overrideFormat ?? snapshot.target(for: item.url, kind: item.kind, mode: mode)
        let key = EstimateStore.shared.key(for: item, mode: mode, base: store.prefs.processing)
        HStack(spacing: C.spacing) {
            Toggle("", isOn: Binding(
                get: { model.selection.contains(item.id) },
                set: { on in if on { model.selection.insert(item.id) } else { model.selection.remove(item.id) } }))
                .toggleStyle(.checkbox).labelsHidden()
                .frame(width: C.check)

            HStack(spacing: 8) {
                Thumbnail(image: item.thumbnail, kind: item.kind).scaleEffect(0.76).frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    if case .failed(let msg) = item.status {
                        Text(msg).font(.system(size: 10.5)).foregroundStyle(.red).lineLimit(1)
                    } else if let note = item.note {
                        Text(note).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if mode == .convert, item.kind == .video { RowSubtitleLine(item: item) }
                }
                Button { showInfo = true } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Métadonnées de l'original et du résultat")
                    .popover(isPresented: $showInfo, arrowEdge: .bottom) { MetadataComparePopover(item: item) }
                if item.kind == .video, mode == .convert {
                    VideoOptionsButton(item: item)   // its own subtitles, « Transcrire et incruster »
                } else if item.kind == .video {
                    Button { WindowRouter.shared.showSettings(tab: .video) } label: { Image(systemName: "slider.horizontal.3") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Options vidéo (Réglages › Vidéo)")
                }
                if hovering, PreviewRenderer.canPreview(item.kind), !item.status.isProcessing {
                    Button { PreviewWindow.open(item, mode: mode) } label: { Image(systemName: "eye") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help(item.status == .done ? "Comparer avant / après (Espace)" : "Aperçu avec les réglages actuels (Espace)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(item.inputExt).font(.system(size: 11, weight: .medium).monospaced()).foregroundStyle(.secondary)
                .lineLimit(1).frame(width: C.from, alignment: .leading)

            Group {
                if mode == .convert, item.status == .pending || item.status == .cancelled {
                    FormatOverrideMenu(item: item)
                } else {
                    Text(target?.name ?? "—").font(.caption).lineLimit(1)
                }
            }
            .frame(width: C.to, alignment: .leading)

            RowPresetMenu(item: item, snapshot: store.prefs.processing)
                .frame(width: C.quality, alignment: .leading)

            VStack(alignment: .trailing, spacing: 0) {
                Text(item.size.formattedBytes)
                if item.status == .done, item.outputSize > 0 {
                    Text(item.outputSize.formattedBytes).foregroundStyle(.primary)
                }
            }
            .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            .frame(width: C.size, alignment: .trailing)

            GainCell(item: item, key: key, mode: mode, target: target)
                .frame(width: C.gain, alignment: .trailing)

            StateCell(item: item)
                .frame(width: C.state, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .task(id: key) {
            guard item.status == .pending || item.status == .cancelled else { return }
            await EstimateStore.shared.estimate(item, key: key, mode: mode, snapshot: snapshot)
        }
    }
}

/// « Qualité » / « Préréglage » column: the general setting, or a preset for this file only.
struct RowPresetMenu: View {
    let item: FileItem
    let snapshot: ProcessingSnapshot
    var body: some View {
        let options = RowPreset.options(for: item.kind)
        if options.isEmpty || item.status.isProcessing || item.status == .done {
            Text(RowPreset.label(item.presetOverride, kind: item.kind) ?? (options.isEmpty ? "—" : RowPreset.current(kind: item.kind, snapshot: snapshot)))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else {
            Menu {
                Button("Réglage général (\(RowPreset.current(kind: item.kind, snapshot: snapshot)))") { item.presetOverride = nil }
                Divider()
                ForEach(options) { o in
                    Button(o.label) { item.presetOverride = o.id }
                }
            } label: {
                Text(RowPreset.label(item.presetOverride, kind: item.kind) ?? RowPreset.current(kind: item.kind, snapshot: snapshot))
                    .font(.caption).lineLimit(1)
                    .foregroundStyle(item.presetOverride == nil ? .secondary : .primary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: false, vertical: true)
            .help(item.presetOverride == nil ? "Préréglage pour ce fichier seulement" : "Préréglage propre à ce fichier")
        }
    }
}

/// « Gain »: the actual gain once processed, an estimate before.
struct GainCell: View {
    let item: FileItem
    let key: String
    let mode: ProcessMode
    let target: FormatDescriptor?

    var body: some View {
        if item.status == .done || item.status.isProcessing || item.resolutionBadge != nil {
            if let s = item.savings, abs(s) >= 0.005 {
                Text(s > 0 ? "−\(Int((s * 100).rounded())) %" : "+\(Int((-s * 100).rounded())) %")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(s > 0 ? .green : .orange)
            } else {
                Text("—").font(.caption).foregroundStyle(.tertiary)
            }
        } else {
            switch EstimateStore.shared.state(key) {
            case .running:
                ProgressView().controlSize(.mini).help("Estimation en cours…")
            case .done(let e):
                let sameFormat = target.map { FileDetection.sameFormat(for: item.url) == $0 } ?? false
                let gain = item.size > 0 ? 1 - Double(e.bytes) / Double(item.size) : 0
                if mode == .compress, sameFormat, gain <= 0 {
                    Text("déjà optimal").font(.caption2).foregroundStyle(.secondary)
                        .help("Estimation : la compression ne gagnerait rien, l'original serait gardé.")
                } else {
                    Text(gain >= 0 ? "≈ −\(Int((gain * 100).rounded())) %" : "≈ +\(Int((-gain * 100).rounded())) %")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(gain > 0 ? Color.green.opacity(0.75) : Color.orange.opacity(0.8))
                        .help("Estimation : environ \(e.bytes.formattedBytes) (\(e.method == .sample ? "échantillon de l'image" : e.method == .remux ? "flux copiés" : "extrait de quelques secondes")). Le résultat réel peut varier.")
                }
            case .unavailable, nil:
                Text("—").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }
}

/// « État »: the status; while processing, a click shows the progress and the time left.
struct StateCell: View {
    let item: FileItem
    @State private var show = false
    var body: some View {
        if case .processing = item.status {
            Button { show = true } label: { StatusView(item: item) }
                .buttonStyle(.plain)
                .help("Progression et temps restant")
                .popover(isPresented: $show, arrowEdge: .bottom) { ProgressPopover(item: item) }
        } else {
            StatusView(item: item)
        }
    }
}

struct ProgressPopover: View {
    let item: FileItem
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let p = item.progress
            let elapsed = item.startedAt.map { context.date.timeIntervalSince($0) } ?? 0
            VStack(alignment: .leading, spacing: 8) {
                Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle)
                ProgressView(value: min(1, max(0, p)))
                HStack {
                    Text("\(Int(p * 100)) %").monospacedDigit()
                    Spacer()
                    Text("Écoulé : \(Self.duration(elapsed))").monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
                if p > 0.03, elapsed > 2 {
                    Text("Temps restant : environ \(Self.duration(elapsed * (1 - p) / p))")
                        .font(.callout.monospacedDigit())
                } else {
                    Text("Calcul du temps restant…").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(width: 280)
        }
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min \(String(format: "%02d", s % 60)) s" }
        return "\(s / 3600) h \(String(format: "%02d", (s % 3600) / 60)) min"
    }
}

/// ⓘ: the metadata of the original, and of the result once there is one, side by side.
struct MetadataComparePopover: View {
    let item: FileItem
    @State private var original: [(String, [(String, String)])] = []
    @State private var result: [(String, [(String, String)])]?
    @State private var loaded = false

    private struct Line: Identifiable {
        let id: String
        let section: String
        let key: String
        let before: String?
        let after: String?
    }

    private var lines: [Line] {
        var out: [Line] = []
        var seen = Set<String>()
        let after = Dictionary((result ?? []).flatMap { s in s.1.map { ("\(s.0)|\($0.0)", $0.1) } }, uniquingKeysWith: { a, _ in a })
        for (section, rows) in original {
            for (k, v) in rows {
                let id = "\(section)|\(k)"
                guard seen.insert(id).inserted else { continue }
                out.append(Line(id: id, section: section, key: k, before: v, after: result == nil ? nil : after[id]))
            }
        }
        for (section, rows) in result ?? [] {
            for (k, v) in rows where seen.insert("\(section)|\(k)").inserted {
                out.append(Line(id: "\(section)|\(k)", section: section, key: k, before: nil, after: v))
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Métadonnées").font(.headline)
                Spacer()
                Button("Tout afficher…") { MetadataWindow.show(item.outputs.first ?? item.url) }.buttonStyle(.link)
            }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                    GridRow {
                        Text("")
                        Text("Original").font(.caption.weight(.semibold))
                        Text(result == nil ? "Résultat (après traitement)" : "Résultat").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.secondary)
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
                ScrollView {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                        ForEach(lines) { l in
                            GridRow {
                                Text(l.key).foregroundStyle(.secondary).lineLimit(1).frame(width: 130, alignment: .leading)
                                Text(l.before ?? "—").lineLimit(1).frame(width: 170, alignment: .leading)
                                    .foregroundStyle(l.before == nil ? .tertiary : .primary)
                                afterCell(l).lineLimit(1).frame(width: 170, alignment: .leading)
                            }
                            .font(.system(size: 11))
                            .help(l.section)
                        }
                    }
                }
                .frame(maxHeight: 320)
                if result == nil {
                    Text("Le résultat apparaît ici une fois le fichier traité.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(width: 520)
        .task {
            original = await MetadataView.read(item.url)
            if let out = item.outputs.first { result = await MetadataView.read(out) }
            loaded = true
        }
    }

    @ViewBuilder
    private func afterCell(_ l: Line) -> some View {
        if result == nil {
            Text("")
        } else if let a = l.after {
            Text(a).foregroundStyle(l.before != nil && l.before != a ? .orange : .primary)
        } else {
            Text("retiré").italic().foregroundStyle(.secondary)
        }
    }
}
