import Foundation

/// `forma combine-videos | merge-audio | split-chapters | slideshow`: the audio and video tools, through their runner
/// (same code, same names, same history as the window).
extension CLI {
    static let mediaCommands: [String: ToolID] = [
        "combine-videos": .combineVideos, "merge-audio": .mergeAudio, "split-chapters": .splitChapters, "slideshow": .slideshow,
    ]

    static func media(_ tool: ToolID, _ args: [String]) -> Int32 {
        var rest = args
        var io = CLIFileOptions()
        var options: [String: Any] = [:]
        var trims: [MediaTrim] = []
        var mockup: URL?
        var mockupScreen: MockupScreen?
        var drawnPhoneOption: String?
        func value() -> String? { rest.isEmpty ? nil : rest.removeFirst() }
        func usageError(_ message: String) -> Int32 { fputs("\(message)\n\(mediaUsage(tool))\n", stderr); return 2 }
        let isSlideshow = tool == .slideshow
        if isSlideshow { options["aspect"] = SlideshowAspect.auto.rawValue }

        while !rest.isEmpty {
            let a = rest.removeFirst()
            switch io.parse(a, &rest) {
            case .consumed: continue
            case .error(let m): return usageError(m)
            case .notMine: break
            }
            switch a {
            case "--name" where tool != .splitChapters:
                guard let v = value() else { return usageError("--name attend un nom.") }
                options["outputName"] = v
            case "--format" where !isSlideshow, "-f" where !isSlideshow, "--to" where !isSlideshow:
                guard let v = value()?.lowercased() else { return usageError("--format attend un format.") }
                let key = v == "garder" || v == "same" ? "keep" : v
                if tool == .combineVideos {
                    guard VideoOutputFormat(rawValue: key) != nil else { return usageError("Format inconnu : \(v). Choix : keep, mp4, mov, mkv.") }
                } else {
                    guard AudioOutputFormat(rawValue: key) != nil else { return usageError("Format inconnu : \(v). Choix : keep, m4b, m4a, mp3, flac, wav.") }
                }
                options["format"] = key
            case "--chapters" where tool == .mergeAudio: options["addChapters"] = true
            case "--no-chapters" where tool == .mergeAudio: options["addChapters"] = false
            case "--duration" where isSlideshow, "--seconds" where isSlideshow:
                guard let v = value().flatMap(parseNumber), v > 0, v <= SlideshowOptions.secondsRange.upperBound else {
                    return usageError("--duration attend une durée en secondes, plus grande que zéro (par exemple 3).")
                }
                options["secondsPerImage"] = v
            case "--resolution" where isSlideshow:
                guard let v = value()?.lowercased() else { return usageError("--resolution attend 720p, 1080p, 4k ou match.") }
                switch v {
                case "720", "720p": options["resolution"] = SlideshowResolution.p720.rawValue
                case "1080", "1080p": options["resolution"] = SlideshowResolution.p1080.rawValue
                case "2160", "2160p", "4k": options["resolution"] = SlideshowResolution.p2160.rawValue
                case "match", "largest", "original": options["resolution"] = SlideshowResolution.matchLargest.rawValue
                default: return usageError("Définition inconnue : \(v). Choix : 720p, 1080p, 4k, match.")
                }
            case "--aspect" where isSlideshow:
                guard let v = value() else { return usageError("--aspect attend un rapport comme 16:9.") }
                let parts = v.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2, parts.allSatisfy({ (1...100).contains($0) }) else {
                    return usageError("--aspect attend un rapport L:H en nombres entiers de 1 à 100, comme 16:9 ou 4:3.")
                }
                let preset = SlideshowAspect.allCases.first { $0.ratio.map { $0.w == parts[0] && $0.h == parts[1] } ?? false }
                options["aspect"] = (preset ?? .custom).rawValue
                options["customAspectWidth"] = parts[0]
                options["customAspectHeight"] = parts[1]
            case "--fit" where isSlideshow:
                guard let v = value()?.lowercased(), let f = SlideshowFit(rawValue: v == "ajuster" ? "fit" : v == "remplir" ? "fill" : v) else {
                    return usageError("--fit attend fit ou fill.")
                }
                options["fit"] = f.rawValue
            case "--margin" where isSlideshow:
                guard let v = value().flatMap(parseNumber), SlideshowGeometry.marginRange.contains(v) else {
                    return usageError("--margin va de 0 à 40 (%). 10 laisse l'image à 80 % du cadre.")
                }
                options["marginPercent"] = v
            case "--corner-radius" where isSlideshow, "--corners" where isSlideshow:
                guard let v = value().flatMap(parseNumber), SlideshowGeometry.cornerRange.contains(v) else {
                    return usageError("--corner-radius va de 0 à 50 (% du petit côté). 16 arrondit doucement.")
                }
                options["cornerRadiusPercent"] = v
            case "--background" where isSlideshow:
                guard let v = value(), let hex = HexColor.normalized(v) else {
                    return usageError("--background attend une couleur #RRGGBB (ou #RGB), comme #FCF6ED.")
                }
                options["backgroundHex"] = hex
            case "--codec" where isSlideshow:
                guard let v = value()?.lowercased() else { return usageError("--codec attend h264 ou hevc.") }
                switch v {
                case "h264", "avc": options["codec"] = SlideshowCodec.h264.rawValue
                case "hevc", "h265": options["codec"] = SlideshowCodec.h265.rawValue
                default: return usageError("Codec inconnu : \(v). Choix : h264, hevc.")
                }
            case "--mute" where isSlideshow: options["keepSound"] = false
            case "--device" where isSlideshow:
                guard let raw = value() else { return usageError("--device attend none, phone, pill, punch-hole ou le chemin d'une maquette.") }
                switch raw.lowercased() {
                case "none", "aucun": options["device"] = SlideshowDevice.none.rawValue
                case "phone", "iphone", "telephone", "téléphone": options["device"] = SlideshowDevice.phone.rawValue
                case "pill", "island":
                    options["device"] = SlideshowDevice.phone.rawValue
                    options["phoneStyle"] = SlideshowPhoneStyle.island.rawValue
                case "punch-hole", "punchhole", "hole":
                    options["device"] = SlideshowDevice.phone.rawValue
                    options["phoneStyle"] = SlideshowPhoneStyle.punchHole.rawValue
                default:
                    // Anything else is the path of a mockup picture, as with --mockup.
                    guard raw.contains("/") || raw.contains(".") else {
                        return usageError("--device attend none, phone, pill, punch-hole ou le chemin d'une maquette.")
                    }
                    mockup = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
                }
            case "--mockup" where isSlideshow:
                guard let v = value() else { return usageError("--mockup attend le chemin d'une image d'appareil (PNG dont l'écran est transparent ou uni).") }
                mockup = URL(fileURLWithPath: (v as NSString).expandingTildeInPath)
            case "--mockup-screen" where isSlideshow:
                guard let v = value(), let screen = MockupScreen.parse(v) else {
                    return usageError("--mockup-screen attend X,Y,L,H ou X,Y,L,H,R en pixels de la maquette, comme 60,58,1060,2300,120.")
                }
                mockupScreen = screen
            case "--finish" where isSlideshow:
                guard let v = value()?.lowercased(), let f = SlideshowDeviceFinish(rawValue: v) else {
                    return usageError("--finish attend black, silver ou natural.")
                }
                options["deviceFinish"] = f.rawValue
                if options["device"] == nil { options["device"] = SlideshowDevice.phone.rawValue }
                drawnPhoneOption = a
            case "--camera" where isSlideshow:
                guard let v = value()?.lowercased() else { return usageError("--camera attend pill ou hole.") }
                switch v {
                case "pill", "island": options["phoneStyle"] = SlideshowPhoneStyle.island.rawValue
                case "hole", "punch-hole", "punchhole": options["phoneStyle"] = SlideshowPhoneStyle.punchHole.rawValue
                default: return usageError("--camera attend pill ou hole.")
                }
                if options["device"] == nil { options["device"] = SlideshowDevice.phone.rawValue }
                drawnPhoneOption = a
            case "--trim" where isSlideshow:
                guard let v = value(), let t = MediaTrim.parse(v) else {
                    return usageError("--trim attend DÉBUT:FIN en secondes, comme 1.5:9 (au moins 0,1 s d'écart).")
                }
                trims.append(t)
            case "-h", "--help": print(mediaUsage(tool)); return 0
            default:
                if a.hasPrefix("-") && a != "-" { return usageError("Option inconnue : \(a)") }
                io.addPath(a)
            }
        }

        let inputs: [CLIInput]
        switch checkedInputs(io, usage: mediaUsage(tool)) {
        case .success(let list): inputs = list
        case .failure(let status): return status.code
        }
        let output = io.output
        if mockupScreen != nil, mockup == nil { return usageError("--mockup-screen va avec --mockup <image>.") }
        if let mockup {
            if let option = drawnPhoneOption {
                return usageError("\(option) ne vaut que pour le téléphone dessiné : une maquette garde ses propres couleurs.")
            }
            guard FileManager.default.fileExists(atPath: mockup.path) else { fputs("✗ Maquette introuvable : \(mockup.path)\n", stderr); return 4 }
            options["device"] = SlideshowDevice.mockup.rawValue
            options["mockupPath"] = mockup.standardizedFileURL.path
            if let s = mockupScreen {
                options["mockupScreen"] = ["x": s.x, "y": s.y, "width": s.width, "height": s.height, "cornerRadius": s.cornerRadius]
            }
        }
        let files = inputs.map(\.url)
        if let other = files.first(where: { !tool.takes($0) }) {
            fputs("✗ \(tool.label) ne prend pas « \(other.lastPathComponent) ».\n", stderr); return CLIExitCode.unsupportedFormat.rawValue
        }
        switch tool {
        case .combineVideos where files.count < 2: return usageError("Il faut au moins deux vidéos, dans l'ordre voulu.")
        case .mergeAudio where files.count < 2: return usageError("Il faut au moins deux fichiers audio, dans l'ordre voulu.")
        case _ where files.isEmpty: return usageError("Aucun fichier.")
        default: break
        }
        if tool == .splitChapters, let o = output, !o.pathExtension.isEmpty, !o.hasDirectoryPath, !o.isDirectory {
            return usageError("split-chapters écrit plusieurs fichiers : --output doit être un dossier.")
        }
        if isSlideshow, !trims.isEmpty {
            let videos = files.filter { FileDetection.classify($0) == .video }
            if trims.count != 1, trims.count != videos.count {
                return usageError("Donnez --trim une fois (pour toutes les vidéos) ou une fois par vidéo, dans l'ordre (\(videos.count) vidéo\(videos.count > 1 ? "s" : "")).")
            }
            // By place in the list, not by path: the same video given twice keeps both of its trims.
            var byPlace: [String: [String: Double]] = [:]
            var n = 0
            for (position, file) in files.enumerated() where FileDetection.classify(file) == .video {
                let t = trims.count == 1 ? trims[0] : trims[n]
                byPlace[SlideshowOptions.trimKey(position: position, path: file.path)] = ["start": t.start, "end": t.end]
                n += 1
            }
            options["trims"] = byPlace
        }

        HistoryStore.shared.enabled = PreferencesStore.loadSnapshot().historyEnabled
        guard let runner = ToolRunners.runner(for: tool),
              let optionsJSON = try? JSONSerialization.data(withJSONObject: options) else { return 1 }
        let reporter = CLIReporter(command: tool.cliCommand ?? tool.rawValue, options: io)
        let json = reporter.isJSON, quiet = reporter.mode != .text || io.quiet
        reporter.start(inputs: files.count)
        let batchID = UUID()
        let started = Date()
        // Découper par chapitres goes file by file: a file without chapters is reported and skipped. A folder given
        // with -o keeps its tree.
        let batches: [(inputs: [URL], output: URL?)] = tool == .splitChapters
            ? inputs.map { ([$0.url], io.outputFolder(for: $0)) } : [(files, output)]
        var outputs: [URL] = []
        var skipped: [String] = []
        var entries: [UUID] = []
        var failure: Error?
        for batch in batches {
            let single = batch.inputs.count == 1 ? batch.inputs[0] : nil
            let ctx = ToolContext(tool: tool, origin: io.origin, batch: batchID, outputOverride: batch.output, overwrite: io.overwrite,
                                  progress: { f in reporter.progress(single, f) })
            ctx.observer = { event in
                if case .recorded(let ins, let outs) = event {
                    reporter.done(ins.count == 1 ? ins[0] : nil, outputs: outs,
                                  extra: ins.count > 1 ? ["inputs": .array(ins.map { .string($0.path) })] : [:])
                }
            }
            let box = MediaCLIResultBox()
            let sem = DispatchSemaphore(value: 0)
            let urls = batch.inputs
            Task.detached {
                do { box.set(.success(try await runner.run(urls, options: optionsJSON, context: ctx))) } catch { box.set(.failure(error)) }
                sem.signal()
            }
            sem.wait()
            entries += ctx.entries
            switch box.result {
            case .success(let outs)?: outputs += outs
            case .failure(let e as MediaToolError)?:
                skipped.append(batch.inputs[0].path)
                reporter.skipped(batch.inputs[0], e.localizedDescription)
                if !quiet { fputs("⚠︎ \(e.localizedDescription) Ignoré.\n", stderr) }
            case .failure(let e)?:
                failure = e
                if !(e is CancellationError) { reporter.failed(single, e) }
            case nil: return 1
            }
            if failure is CancellationError { break }
            if failure != nil, tool != .splitChapters { break }
        }
        let elapsed = Date().timeIntervalSince(started)
        if failure is CancellationError {
            if reporter.isText { fputs("Interrompu.\n", stderr) }
            return reporter.finish(.cancelled)
        }
        if json {
            var result: [String: Any] = ["tool": tool.rawValue, "inputs": files.map(\.path), "seconds": (elapsed * 100).rounded() / 100,
                                         "outputs": outputs.map { ["path": $0.path, "size": $0.fileSize] }, "history": entries.map(\.uuidString)]
            if !skipped.isEmpty { result["skipped"] = skipped }
            if let failure { result["error"] = failure.localizedDescription }
            printJSON(result)
        } else if reporter.isText {
            if let failure { fputs("✗ \(failure.localizedDescription)\n", stderr) }
            if !quiet {
                for o in outputs { print("✓ \(o.path) · \(o.fileSize.formattedBytes)") }
                if !outputs.isEmpty {
                    print("\(tool.label) : \(outputs.count) fichier\(outputs.count > 1 ? "s" : "") en \(String(format: "%.2f", elapsed)) s")
                }
            }
        }
        // Nothing made because no file had chapters: the input does not suit the tool.
        if outputs.isEmpty, failure == nil, !skipped.isEmpty { return reporter.finish(.unsupportedFormat) }
        return reporter.finish()
    }

    private static func parseNumber(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: ".")) }

    static func mediaUsage(_ tool: ToolID) -> String {
        switch tool {
        case .combineVideos: "forma combine-videos <vidéos…> [--format keep|mp4|mov|mkv] [--name <nom>] [-o <fichier|dossier>] [--overwrite] [--json]"
        case .mergeAudio: "forma merge-audio <fichiers…> [--chapters] [--format keep|m4b|m4a|mp3|flac|wav] [--name <nom>] [-o <fichier|dossier>] [--overwrite] [--json]"
        case .splitChapters: "forma split-chapters <livres audio…> [--format keep|m4a|m4b|mp3|flac|wav] [-o <dossier>] [--json]"
        case .slideshow:
            """
            forma slideshow <images et vidéos…> [--duration 3] [--resolution 720p|1080p|4k|match] [--aspect 16:9]
                [--fit fit|fill] [--margin 0-40] [--corner-radius 0-50] [--background #RRGGBB] [--codec h264|hevc]
                [--mute] [--trim DÉBUT:FIN]… [--device none|phone|pill|punch-hole] [--finish black|silver|natural]
                [--camera pill|hole] [--mockup <image.png>] [--mockup-screen X,Y,L,H[,R]]
                [--name <nom>] [-o <fichier|dossier>] [--overwrite] [--json]
              --mockup : chaque image et vidéo s'affiche dans l'écran d'une maquette d'appareil (PNG dont l'écran est
                transparent ou d'une seule couleur, trouvé tout seul). --mockup-screen règle l'écran à la main.
            """
        default: ""
        }
    }
}

private final class MediaCLIResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<[URL], Error>?
    func set(_ r: Result<[URL], Error>) { lock.withLock { value = r } }
    var result: Result<[URL], Error>? { lock.withLock { value } }
}
