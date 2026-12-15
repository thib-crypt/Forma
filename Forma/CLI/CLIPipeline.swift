import Foundation
import AppKit

// `forma convert`, `forma compress` and `forma upscale`: the files go through the Pipeline, several at a time.

extension CLI {
    static func pipeline(_ cmd: String, _ args: [String]) -> Int32 {
        let mode: ProcessMode = cmd == "convert" ? .convert : cmd == "upscale" ? .upscale : .compress
        let prefs = PreferencesStore.loadSnapshot()
        var snap = prefs.processing
        // `forma upscale` without --factor stays ×2, as in 1.x: scripts and the apps that call it (Ledge's « Upscale ×2 »)
        // expect `@2x`. The window's ×2 / ×4 choice is not the command line's.
        if mode == .upscale { snap.upscaleFactor = 2 }
        var target: FormatDescriptor?
        var io = CLIFileOptions()
        var meta = CLIMetadataOptions()
        var dropOptions: DropOptions?
        var dropPrefs = prefs.drop
        var rest = args
        func value() -> String? { rest.isEmpty ? nil : rest.removeFirst() }
        while !rest.isEmpty {
            let a = rest.removeFirst()
            switch io.parse(a, &rest, allowsPattern: true) {
            case .consumed: continue
            case .error(let m): return usageFailure(m)
            case .notMine: break
            }
            switch meta.parse(a, &rest) {
            case .consumed: continue
            case .error(let m): return usageFailure(m)
            case .notMine: break
            }
            switch a {
            case "--to", "-t":
                guard let v = value(), let f = FormatCatalog.resolve(v) else { fputs("Format inconnu. Voir `forma formats`.\n", stderr); return 2 }
                target = f
            case "--factor", "--scale":
                guard let v = value()?.replacingOccurrences(of: "x", with: "").replacingOccurrences(of: "×", with: ""),
                      let n = Int(v), n == 2 || n == 4 else { fputs("--factor attend 2 ou 4.\n", stderr); return 2 }
                snap.upscaleFactor = n
            case "--quality", "-q":
                guard let v = value().flatMap(Int.init) else { return usageFailure("--quality attend un nombre de 1 à 100.") }
                snap.image.preset = .custom; snap.image.customQuality = v
                snap.video.preset = .custom; snap.video.quality = v
                if mode == .convert { snap.compressWhileConverting = true }
            case "--preset", "-p":
                guard let v = value(), let p = CompressionPreset(rawValue: v.replacingOccurrences(of: "-", with: "_")) else {
                    fputs("Préréglages : \(CompressionPreset.allCases.map(\.rawValue).joined(separator: ", "))\n", stderr); return 2
                }
                snap.image.preset = p
            case "--target-size":
                guard let v = value() else { return usageFailure("--target-size attend un poids, par exemple 500KB.") }
                let lower = v.lowercased()
                let n = Double(lower.trimmingCharacters(in: CharacterSet.letters)) ?? 0
                snap.image.targetFileSizeKB = Int(lower.hasSuffix("mb") ? n * 1024 : n)
            case "--resize", "-r":
                guard let v = value() else { return usageFailure("--resize attend LxH, L ou N%.") }
                if v.hasSuffix("%"), let p = Int(v.dropLast()) { snap.image.resizeMode = .percent; snap.image.percent = p }
                else {
                    let parts = v.lowercased().split(separator: "x").compactMap { Int($0) }
                    if parts.count == 2 { snap.image.resizeMode = .fit; snap.image.width = parts[0]; snap.image.height = parts[1] }
                    else if parts.count == 1 { snap.image.resizeMode = .width; snap.image.width = parts[0] }
                }
            case "--replace": snap.output.replaceOriginals = true
            case "--codec":
                if let v = value(), let c = VideoCodec(rawValue: v.lowercased()) { snap.video.codec = c; snap.video.preset = .custom }
            case "--resolution":
                guard let v = value(), let h = CLIVideoResolution.height(v) else {
                    return usageFailure("--resolution attend \(CLIVideoResolution.choices.joined(separator: ", ")).")
                }
                snap.video.resolution = VideoResolution(height: h)
            case "--no-hw": snap.video.hardwareAcceleration = false
            case "--drop": dropOptions = dropOptions ?? DropOptions()
            case "--expiry":
                guard let v = value(), let e = DropExpiry.parse(v) else { fputs("Durée inconnue : 1h, 1d, 7d, 30d, never.\n", stderr); return 2 }
                dropOptions = dropOptions ?? DropOptions()
                dropOptions?.expiry = e
            case "--direct": dropPrefs.linkStyle = .direct
            default:
                if a.hasPrefix("-") && a != "-" { fputs("Option inconnue : \(a)\n\(usage)\n", stderr); return 2 }
                io.addPath(a)
            }
        }
        if mode == .convert && target == nil { fputs("Précisez --to <format>.\n", stderr); return 2 }
        if io.paths.isEmpty { return usageFailure("Aucun fichier. Donnez des fichiers, un dossier, ou -i - pour lire les chemins sur l'entrée standard.") }
        if dropOptions != nil, !DropServer.isConfigured(dropPrefs) { fputs("✗ \(DropError.notConfigured.localizedDescription)\n", stderr); return 1 }
        meta.apply(to: &snap.image)
        if io.overwrite { snap.output.conflict = .overwrite }
        if let p = io.pattern { snap.output[keyPath: OutputResolver.patternKey(for: mode, settings: snap.output)] = p }

        let reporter = CLIReporter(command: cmd, options: io)
        let quiet = reporter.mode != .text || io.quiet
        let asJSON = reporter.isJSON
        // A path that does not exist fails on its own; the others still run.
        let missing = io.paths.filter { !FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        var inputs = io.inputs()
        if mode == .upscale {
            inputs = inputs.filter { FileDetection.classify($0.url).mediaKind == .image }
            if !Upscaler.isSupported { if reporter.isText { fputs("Super-résolution IA indisponible : agrandissement Lanczos.\n", stderr) } }
            else if Upscaler.modelState != .ready && !quiet { print("Téléchargement du modèle IA d'Apple (une seule fois)…") }
        }
        inputs.removeAll { input in missing.contains { $0.path == input.url.path } }
        reporter.start(inputs: inputs.count + missing.count)
        var report: [[String: Any]] = []
        for m in missing {
            reporter.failed(m, message: "Introuvable : \(m.path)", code: .inputMissing)
            if asJSON { report.append(["input": m.path, "inputSize": 0, "seconds": 0, "status": "error", "error": "Introuvable"]) }
            else if reporter.isText { fputs("✗ Introuvable : \(m.path)\n", stderr) }
        }
        guard !inputs.isEmpty else {
            if asJSON { printJSON(report) }
            if missing.isEmpty {
                if reporter.isText { fputs("Aucun fichier compatible.\n", stderr) }
                return reporter.finish(.unsupportedFormat)
            }
            return reporter.finish()
        }

        // Two inputs that would give the same file (`a/photo.png`, `b/photo.jpg` → `photo.webp`): the later ones are numbered.
        let folders = inputs.map { io.outputFolder(for: $0) }
        var suffixes = Array(repeating: "", count: inputs.count)
        if !(mode == .compress && snap.output.replaceOriginals) {
            let planned = inputs.enumerated().map { i, input in
                plannedPath(input.url, mode: mode, snapshot: snap, target: target, index: i + 1, folder: folders[i]) ?? "\u{0}\(i)"
            }
            warnCollisions(planned, inputs: inputs.map(\.url), reporter: reporter)
            suffixes = OutputCollisions.suffixes(planned)
        }

        let sem = DispatchSemaphore(value: 0)
        let snapshot = snap, tgt = target, batch = UUID(), org = io.origin
        let dropOpts = dropOptions, dropSettings = dropPrefs, jobs = Array(zip(inputs.map(\.url), zip(folders, suffixes)))
        nonisolated(unsafe) var collected = report
        nonisolated(unsafe) var links: [String] = []
        Task.detached {
            let width = mode == .upscale ? 2 : SystemInfo.imageParallelism(requested: 0)
            await withTaskGroup(of: (URL, Result<PipelineResult, Error>, TimeInterval, [DropUpload], [Error]).self) { group in
                var iterator = jobs.enumerated().makeIterator()
                func add() {
                    guard let (i, (u, (folder, suffix))) = iterator.next() else { return }
                    group.addTask {
                        let t = Date()
                        do {
                            let res = try await Pipeline.run(input: u, mode: mode, snapshot: snapshot, index: i + 1, targetOverride: tgt,
                                                             outputFolder: folder, origin: org, batch: batch, nameSuffix: suffix) { f in
                                reporter.progress(u, f)
                            }
                            // Results go to Drop as soon as they are written; the next file converts meanwhile.
                            var sent: [DropUpload] = []
                            var errors: [Error] = []
                            if let dropOpts {
                                for o in res.outputs {
                                    do { sent.append(try await DropUploader.upload(o, options: dropOpts, prefs: dropSettings, origin: org, batch: batch, entry: res.historyID)) }
                                    catch {
                                        errors.append(error)
                                        if reporter.isText { fputs("✗ \(o.lastPathComponent) : \(error.localizedDescription)\n", stderr) }
                                    }
                                }
                            }
                            return (u, .success(res), Date().timeIntervalSince(t), sent, errors)
                        } catch { return (u, .failure(error), Date().timeIntervalSince(t), [], []) }
                    }
                }
                for _ in 0..<width { add() }
                while let (u, r, t, sent, uploadErrors) = await group.next() {
                    links += sent.map(\.url)
                    if asJSON {
                        var item = resultJSON(u, r, t, mode: mode)
                        if !sent.isEmpty { item["drop"] = sent.map { ["url": $0.url, "key": $0.key] } }
                        collected.append(item)
                    }
                    switch r {
                    case .success(let res):
                        if res.outputs.isEmpty {
                            reporter.skipped(u, res.note ?? "inchangé")
                        } else {
                            var extra = pipelineFields(u, res, mode: mode)
                            if !sent.isEmpty { extra["drop"] = .array(sent.map { .object(["url": .string($0.url), "key": .string($0.key)]) }) }
                            reporter.done(u, outputs: res.outputs, seconds: t, extra: extra)
                        }
                        for e in uploadErrors { reporter.failed(u, e) }
                        if !quiet {
                            let before = u.fileSize
                            if res.outputs.isEmpty { print("• \(u.lastPathComponent): \(res.note ?? "inchangé")") }
                            else {
                                let pct = before > 0 && res.outputSize > 0 && mode != .upscale ? Int((1 - Double(res.outputSize) / Double(max(1, before))) * 100) : 0
                                print("✓ \(u.lastPathComponent) → \(res.outputs.map(\.lastPathComponent).joined(separator: ", ")) · \(res.outputSize.formattedBytes)\(pct > 0 ? " (−\(pct) %)" : "") · \(String(format: "%.2f s", t))")
                                for s in sent { print("  ↑ \(s.url)") }
                            }
                        } else if reporter.isText { sent.forEach { print($0.url) } }
                    case .failure(let e):
                        reporter.failed(u, e)
                        if reporter.isText { fputs("✗ \(u.lastPathComponent): \(e.localizedDescription)\n", stderr) }
                    }
                    add()
                }
            }
            sem.signal()
        }
        sem.wait()
        if asJSON { printJSON(collected) }
        if !links.isEmpty, dropOptions?.copyLink ?? dropPrefs.copyLink {
            MainActor.assumeIsolated { DropUploader.copy(links) }
            if !quiet { print(links.count == 1 ? "Lien Drop copié dans le presse-papiers." : "\(links.count) liens Drop copiés dans le presse-papiers.") }
        }
        return reporter.finish()
    }

    /// The file `Pipeline.run` would start from for `input` (before looking at the disk), nil when it cannot tell.
    private static func plannedPath(_ input: URL, mode: ProcessMode, snapshot: ProcessingSnapshot, target: FormatDescriptor?,
                                    index: Int, folder: URL?) -> String? {
        guard let kind = FileDetection.classify(input).mediaKind,
              var format = target ?? snapshot.target(for: input, kind: kind, mode: mode) else { return nil }
        if kind == .office, format.kind != .office, let f = FormatCatalog.officeEquivalent(of: format) { format = f }
        guard let (url, _, _) = try? OutputResolver.planned(for: input, format: format, mode: mode, settings: snapshot.output, index: index,
                                                            overrideFolder: folder,
                                                            upscaleFactor: UpscaleFactor(scale: snapshot.upscaleFactor).rawValue) else { return nil }
        return url.path
    }

    /// The fields of a `done` event besides the outputs.
    private static func pipelineFields(_ u: URL, _ res: PipelineResult, mode: ProcessMode) -> [String: JSONValue] {
        var d: [String: JSONValue] = ["inputSize": .int(Int(u.fileSize)), "outputSize": .int(Int(res.outputSize))]
        if mode != .upscale, res.outputSize > 0, u.fileSize > 0 {
            d["savingsPercent"] = .int(Int(((1 - Double(res.outputSize) / Double(u.fileSize)) * 100).rounded()))
        }
        if let n = res.note { d["note"] = .string(n) }
        if let h = res.historyID { d["historyID"] = .string(h.uuidString) }
        return d
    }
}

extension VideoResolution {
    /// The resolution for a height from `CLIVideoResolution.height` (0 = original).
    init(height: Int) {
        self = Self.allCases.first { $0 != .original && $0.rawValue == "p\(height)" } ?? .original
    }
}

// MARK: - Metadata flags

/// `--strip [catégories]`, `--strip-metadata`, `--keep <catégories>`, `--keep-metadata`, `--metadata <préréglage>`,
/// `--copyright`, `--artist`, `--credit`, `--contact`.
struct CLIMetadataOptions {
    var mode: MetadataMode?
    var keep: Set<MetadataCategory>?
    var strip: Set<MetadataCategory>?
    var copyright: String?
    var artist: String?
    var credit: String?
    var contact: String?

    mutating func parse(_ arg: String, _ rest: inout [String]) -> CLIFileOptions.Outcome {
        func text() -> String? { rest.isEmpty ? nil : rest.removeFirst() }
        switch arg {
        case "--strip", "--strip-metadata":
            // `--strip` alone removes everything; followed by categories (`--strip location,camera`) only those.
            if let next = rest.first, !next.hasPrefix("-"), !FileManager.default.fileExists(atPath: (next as NSString).expandingTildeInPath) {
                if let cats = CLIMetadataFlags.categories(next) {
                    rest.removeFirst()
                    strip = (strip ?? []).union(cats)
                    return .consumed
                }
                if next.contains(","), let bad = CLIMetadataFlags.unknownWord(next) {
                    return .error("Catégorie de métadonnées inconnue : \(bad). Catégories : \(CLICatalog.metadataCategories.joined(separator: ", ")).")
                }
            }
            mode = .stripAll
        case "--keep":
            guard let v = text() else { return .error("--keep attend des catégories : \(CLICatalog.metadataCategories.joined(separator: ", ")).") }
            guard let cats = CLIMetadataFlags.categories(v) else {
                return .error("Catégorie de métadonnées inconnue : \(CLIMetadataFlags.unknownWord(v) ?? v). Catégories : \(CLICatalog.metadataCategories.joined(separator: ", ")).")
            }
            keep = (keep ?? []).union(cats)
        case "--keep-metadata": mode = .keepAll
        case "--metadata":
            guard let v = text(), let m = CLIMetadataFlags.mode(v) else { return .error("--metadata attend stripall, essential ou keepall.") }
            mode = m
        case "--copyright":
            guard let v = text() else { return .error("--copyright attend un texte.") }
            copyright = v
        case "--artist":
            guard let v = text() else { return .error("--artist attend un nom.") }
            artist = v
        case "--credit":
            guard let v = text() else { return .error("--credit attend un texte.") }
            credit = v
        case "--contact":
            guard let v = text() else { return .error("--contact attend un contact.") }
            contact = v
        default:
            return .notMine
        }
        return .consumed
    }

    /// `--keep` and `--strip` by category win over the presets: `--strip --keep camera` keeps only the camera.
    func apply(to image: inout ImageSettings) {
        if keep != nil || strip != nil {
            image.metadata = .custom
            image.metadataKeep = CLIMetadataFlags.kept(keep: keep ?? (mode == .stripAll ? [] : nil), strip: strip)
        } else if let mode {
            image.metadata = mode
        }
        if copyright != nil || artist != nil || credit != nil || contact != nil {
            image.copyrightEnabled = true
            if let copyright { image.copyright = copyright }
            if let artist { image.artist = artist }
            if let credit { image.copyrightCredit = credit }
            if let contact { image.copyrightContact = contact }
        }
    }
}
