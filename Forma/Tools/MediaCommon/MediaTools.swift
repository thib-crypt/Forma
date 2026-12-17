import Foundation
import AppKit

/// Errors of the audio and video tools that callers treat apart.
enum MediaToolError: LocalizedError, Equatable {
    /// « Découper par chapitres »: reported and skipped, the other files go on.
    case noChapters(String)

    var errorDescription: String? {
        switch self {
        case .noChapters(let name): "« \(name) » n'a aucun chapitre à découper. Essayez un livre audio M4B."
        }
    }
}

/// What the audio and video tools share around their runners: reading the inputs, and the window's part (what a row
/// shows, what blocks the run, the options of the next run).
enum MediaTools {
    static let tools: Set<ToolID> = [.combineVideos, .slideshow, .mergeAudio, .splitChapters]

    static func handles(_ tool: ToolID) -> Bool { tools.contains(tool) }

    // MARK: Runners

    /// Probes the inputs of a tool, in order, and stops with a clear message on the first one it cannot use.
    static func probe(_ inputs: [URL], for tool: ToolID) async throws -> [MediaInfo] {
        let infos = await MediaAssembly.probeAll(inputs)
        return try zip(inputs, infos).map { url, info in
            guard let info else { throw ToolError("« \(url.lastPathComponent) » n'a pas pu être lu : fichier abîmé ou format inconnu.") }
            switch tool {
            case .combineVideos where !info.hasVideo:
                throw ToolError("« \(url.lastPathComponent) » n'est pas une vidéo : seules des vidéos s'assemblent.")
            case .mergeAudio where !info.hasAudio, .splitChapters where !info.hasAudio:
                throw ToolError("« \(url.lastPathComponent) » n'a pas de piste audio.")
            default: return info
            }
        }
    }

    // MARK: Window

    /// Reads what a row shows and what would make the tool refuse the file. Runs once, when the file is added.
    @MainActor static func inspect(_ item: ToolItem, tool: ToolID) {
        let url = item.url
        if tool == .slideshow, FileDetection.classify(url) != .video {
            Task.detached(priority: .userInitiated) {
                let size = MediaAssembly.imageSize(url)
                await MainActor.run {
                    item.pixelSize = size
                    if size == nil { item.problem = "Image illisible" }
                }
            }
            return
        }
        Task.detached(priority: .userInitiated) {
            let info = await MediaAssembly.probe(url)
            let chapters = tool == .splitChapters && info?.hasAudio == true ? await MediaAssembly.chapters(url, probe: info) : []
            await MainActor.run {
                guard var info else {
                    item.problem = "Fichier illisible"
                    return
                }
                info.chapters = chapters
                item.media = info
                switch tool {
                case .combineVideos, .slideshow:
                    if !info.hasVideo { item.problem = "Pas d'image vidéo" }
                case .mergeAudio:
                    if !info.hasAudio { item.problem = "Pas de piste audio" }
                case .splitChapters:
                    if !info.hasAudio { item.problem = "Pas de piste audio" }
                    else if chapters.isEmpty, item.status == .pending { item.status = .skipped("Aucun chapitre") }
                default: break
                }
            }
        }
    }

    /// Why the tool cannot run now (after the store's own checks), or nil.
    @MainActor static func blocker(_ store: ToolStore) -> String? {
        let items = store.items
        let reading = items.contains { $0.problem == nil && $0.media == nil && $0.pixelSize == nil }
        switch store.tool {
        case .combineVideos:
            if items.count < 2 { return "Ajoutez au moins deux vidéos à assembler" }
        case .mergeAudio:
            if items.count < 2 { return "Ajoutez au moins deux fichiers audio à fusionner" }
        case .splitChapters:
            if reading { return "Lecture des chapitres…" }
            if items.allSatisfy({ $0.media?.chapters.isEmpty ?? true }) { return "Aucun de ces fichiers n'a de chapitres" }
            if store.pendingCount == 0 { return "Tout est déjà découpé" }
            return nil
        case .slideshow:
            if items.count > SlideshowGeometry.maxItems { return "Au plus \(SlideshowGeometry.maxItems) images et vidéos par diaporama" }
            let clips = items.filter { $0.media != nil }.count
            if clips > SlideshowGeometry.maxClips { return "Au plus \(SlideshowGeometry.maxClips) vidéos par diaporama" }
            if !items.isEmpty, let mockup = MockupInspector.shared.blocker(PreferencesStore.shared.prefs.tools.slideshow) { return mockup }
        default: return nil
        }
        return reading ? "Analyse des fichiers…" : nil
    }

    /// The options of the next run: the saved ones, plus what only lives in the window (the trims).
    @MainActor static func options(for store: ToolStore) -> Data? {
        let t = PreferencesStore.shared.prefs.tools
        let enc = JSONEncoder()
        switch store.tool {
        case .combineVideos: return try? enc.encode(t.combineVideos)
        case .mergeAudio: return try? enc.encode(t.mergeAudio)
        case .splitChapters: return try? enc.encode(t.splitChapters)
        case .slideshow:
            var o = t.slideshow
            o.trims = Dictionary(store.items.compactMap { i in i.trim.map { (i.url.path, $0) } }, uniquingKeysWith: { a, _ in a })
            return try? enc.encode(o)
        default: return nil
        }
    }

    /// The details of a row: « 1920 × 1080 · 30 im/s · H.264 · 0:42 » or « AAC · 44,1 kHz · stéréo · 1:53:20 ».
    static func detail(_ m: MediaInfo, tool: ToolID) -> [String] {
        var parts: [String] = []
        if tool == .combineVideos || tool == .slideshow, m.hasVideo {
            parts.append("\(m.width) × \(m.height)")
            if m.fps > 0 { parts.append("\(MediaFormatting.fpsLabel(m.fps)) im/s") }
            parts.append(ConcatPlanner.codecLabel(m.videoCodec))
            if m.isHDR { parts.append("HDR") }
            if !m.hasAudio { parts.append("sans son") }
        } else if m.hasAudio {
            parts.append(ConcatPlanner.codecLabel(m.audioCodec))
            if m.sampleRate > 0 { parts.append(MediaFormatting.kHz(m.sampleRate)) }
            if m.channels > 0 { parts.append(MediaFormatting.channels(m.channels)) }
        }
        if m.duration > 0 { parts.append(MediaFormatting.duration(m.duration)) }
        if tool == .splitChapters, !m.chapters.isEmpty { parts.append("\(m.chapters.count) chapitre\(m.chapters.count > 1 ? "s" : "")") }
        return parts
    }

    /// The path an assembly will take with the files listed now, or nil while they are being read.
    @MainActor static func plannedPath(_ store: ToolStore, ext: String) -> ConcatPath? {
        let infos = store.items.compactMap(\.media)
        guard infos.count == store.items.count, infos.count >= 2 else { return nil }
        return store.tool == .combineVideos ? ConcatPlanner.video(infos, outputExt: ext) : ConcatPlanner.audio(infos, outputExt: ext)
    }
}
