import SwiftUI

/// Bottom bar shared by « Assembler des vidéos » and « Fusionner l'audio »: the list order is the order of the result.
/// The options popover says which way the files will be joined: copied without loss, or encoded again (and why).
struct MediaConcatBar: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    private var isVideo: Bool { store.tool == .combineVideos }
    private var tools: ToolPreferences { prefs.prefs.tools }
    private var outputName: String { isVideo ? tools.combineVideos.outputName : tools.mergeAudio.outputName }

    /// Extension of the result with the current options (the first file's when the format is kept).
    private var ext: String {
        let first = store.items.first?.url.pathExtension ?? (isVideo ? "mp4" : "m4a")
        return isVideo ? tools.combineVideos.format.ext(for: first) : tools.mergeAudio.format.ext(for: first)
    }

    private var path: ConcatPath? { MediaTools.plannedPath(store, ext: ext) }

    /// The extension actually written: an assembly that has to be encoded falls back to MP4 / M4A for formats
    /// Forma does not encode into.
    private var finalExt: String {
        guard let path, !path.isCopy else { return ext }
        if isVideo { return VideoOutputFormat.encodable.contains(ext) ? ext : "mp4" }
        return AudioEncoding.encodable.contains(ext) ? ext : "m4a"
    }

    private var status: String {
        let n = store.items.count
        let length = store.items.compactMap(\.media).reduce(0) { $0 + $1.duration }
        let what = isVideo ? "\(n) vidéo\(n > 1 ? "s" : "")" : "\(n) fichier\(n > 1 ? "s" : "") audio"
        return length > 0 ? "\(what) · \(MediaFormatting.duration(length))" : what
    }

    private var summary: String {
        var parts: [String] = []
        if let path { parts.append(path.isCopy ? "Sans perte" : "Ré-encodage") }
        parts.append(finalExt.uppercased())
        if !isVideo, tools.mergeAudio.addChapters { parts.append("chapitres") }
        return parts.joined(separator: " · ")
    }

    private var automaticName: String {
        guard let first = store.items.first?.url else { return isVideo ? "(combiné)" : "(fusionné)" }
        return (isVideo ? ToolNaming.combinedVideo(first: first) : ToolNaming.mergedAudio(first: first)) + ".\(finalExt)"
    }

    var body: some View {
        @Bindable var prefs = prefs
        ToolStoreBar(store: store, status: status, verb: isVideo ? "Assembler" : "Fusionner", verbSymbol: store.tool.symbol,
                     optionsSummary: summary) {
            ToolOptionsForm(title: store.tool.label) {
                ToolOptionField(label: isVideo ? "Nom de la vidéo" : "Nom du fichier", placeholder: automaticName,
                                text: isVideo ? $prefs.prefs.tools.combineVideos.outputName : $prefs.prefs.tools.mergeAudio.outputName,
                                help: "Enregistré à côté du premier fichier de la liste. Vide : nom automatique.")

                VStack(alignment: .leading, spacing: 5) {
                    Text("Format").font(.subheadline.weight(.medium))
                    if isVideo {
                        Picker("Format", selection: $prefs.prefs.tools.combineVideos.format) {
                            ForEach(VideoOutputFormat.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                    } else {
                        Picker("Format", selection: $prefs.prefs.tools.mergeAudio.format) {
                            ForEach(AudioOutputFormat.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                    }
                }

                if !isVideo {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Ajouter des chapitres", isOn: $prefs.prefs.tools.mergeAudio.addChapters)
                        Text(chapterHelp)
                            .font(.caption)
                            .foregroundStyle(chaptersLost ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                pathNote
            }
        }
    }

    private var chaptersLost: Bool { tools.mergeAudio.addChapters && !AudioOutputFormat.storesChapters(finalExt) }

    private var chapterHelp: String {
        if chaptersLost { return "Le format \(finalExt.uppercased()) ne garde pas les chapitres : choisissez M4B, M4A ou MP3." }
        return "Un chapitre par fichier, titré d'après ses tags ou son nom. En M4B, on obtient un livre audio à parcourir dans Livres, Musique ou QuickTime."
    }

    @ViewBuilder private var pathNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: path?.isCopy == true ? "bolt.fill" : path == nil ? "hourglass" : "gearshape.2.fill")
                .foregroundStyle(path?.isCopy == true ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(pathTitle).font(.callout.weight(.semibold))
                Text(pathDetail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10, style: .continuous))
    }

    private var pathTitle: String {
        switch path {
        case nil: "Mode choisi à l'analyse"
        case .copy?: "Copie sans perte"
        case .reencode?: "Ré-encodage"
        }
    }

    private var pathDetail: String {
        switch path {
        case nil:
            return store.items.count < 2
                ? "Ajoutez au moins deux fichiers : Forma dira s'ils se copient tels quels ou s'il faut les ré-encoder."
                : "Lecture des fichiers…"
        case .copy?:
            return isVideo
                ? "Mêmes codec, réglages, définition et cadence : les flux sont copiés tels quels. Rien n'est perdu et c'est presque instantané."
                : "Mêmes codec, réglages, fréquence et canaux : les flux sont copiés tels quels. Rien n'est perdu et c'est presque instantané."
        case .reencode(let why)?:
            let infos = store.items.compactMap(\.media)
            if isVideo, let first = infos.first {
                let hdr = infos.contains(where: \.needsSDRConversion) ? " Les couleurs HDR sont converties en SDR (BT.709)." : ""
                return "Raison : \(why). Chaque clip est mis au format du premier (\(first.displayWidth) × \(first.displayHeight), "
                    + "\(MediaFormatting.fpsLabel(first.fps > 0 ? first.fps : 30)) im/s), avec des bandes si besoin, son en 48 kHz stéréo, "
                    + "puis encodé en \(finalExt.uppercased()).\(hdr)"
            }
            let lossless = AudioReencoding.keepsEverything(ext: finalExt, inputs: infos) ? ", sans perte" : ""
            return "Raison : \(why). Tout est converti en \(finalExt.uppercased())\(lossless)."
        }
    }
}
