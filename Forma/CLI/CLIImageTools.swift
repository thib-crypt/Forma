import Foundation

/// `forma crop | remove-background | vectorize | app-icons`: the image tools, through their runner (same code, same
/// names, same history as the window). Unlike the window, a batch goes on past a bad file; skipped and failed files
/// are listed at the end.
extension CLI {
    static let imageToolCommands: [String: ToolID] = [
        "crop": .crop, "remove-background": .removeBackground, "vectorize": .vectorize, "app-icons": .appIcons,
    ]

    /// The options of each tool, so that one meant for another tool is refused instead of ignored.
    private static let imageToolOptionOwners: [ToolID: Set<String>] = [
        .crop: ["--top", "--bottom", "--left", "--right", "--margins", "--margin", "--auto-trim", "--trim", "--fuzz",
                "--tolerance", "--ratio", "--anchor"],
        .removeBackground: ["--crop", "--crop-to-subject", "--background", "--bg", "--format", "-f"],
        .vectorize: ["--style", "--preset"],
        .appIcons: ["--macos", "--windows", "--ios", "--shape"],
    ]

    static func imageTool(_ tool: ToolID, _ args: [String]) -> Int32 {
        var rest = args
        var io = CLIFileOptions()
        var crop = CropOptions()
        var cropMargins = false, cropTrim = false, cropRatio = false, cropAnchor = false
        var cutout = RemoveBackgroundOptions()
        var vector = VectorizeOptions()
        var icons = AppIconsOptions()
        var iconTargets: Set<String> = []
        func value() -> String? { rest.isEmpty ? nil : rest.removeFirst() }
        func usageError(_ message: String) -> Int32 { fputs("\(message)\n\(imageToolUsage(tool))\n", stderr); return 2 }
        func number(_ v: String?) -> Double? { v.flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } }

        while !rest.isEmpty {
            let a = rest.removeFirst()
            if let owner = imageToolOptionOwners.first(where: { $0.value.contains(a) })?.key, owner != tool {
                return usageError("Option inconnue pour \(tool.label) : \(a)")
            }
            switch io.parse(a, &rest, allowsPattern: tool.takesNamePattern) {
            case .consumed: continue
            case .error(let m): return usageError(m)
            case .notMine: break
            }
            switch a {
            case "-h", "--help": print(imageToolUsage(tool)); return 0

            // Rogner
            case "--top", "--bottom", "--left", "--right", "--margins", "--margin":
                guard let n = number(value()), n >= 0, n.isFinite else { return usageError("\(a) attend un nombre positif ou nul.") }
                switch a {
                case "--top": crop.edges.top = n
                case "--bottom": crop.edges.bottom = n
                case "--left": crop.edges.left = n
                case "--right": crop.edges.right = n
                default: crop.edges = CropEdges(top: n, bottom: n, left: n, right: n)
                }
                cropMargins = true
            case "--auto-trim", "--trim":
                crop.autoTrim = true; cropTrim = true
            case "--fuzz", "--tolerance":
                guard let n = value().flatMap({ Int($0.replacingOccurrences(of: "%", with: "")) }), CropOptions.fuzzRange.contains(n) else {
                    return usageError("La tolérance va de 0 à 50 (%).")
                }
                crop.fuzz = n; crop.autoTrim = true; cropTrim = true
            case "--ratio":
                guard let v = value(), let r = AspectRatio(v) else { return usageError("--ratio attend L:H en nombres entiers, ex. 16:9 ou 1:1.") }
                crop.ratio = r.label; crop.mode = .aspectRatio; cropRatio = true
            case "--anchor":
                guard let v = value()?.lowercased(), let anchor = CropAnchor(cli: v) else {
                    return usageError("--anchor attend center, top, bottom, left, right ou smart.")
                }
                crop.anchor = anchor; cropAnchor = true

            // Supprimer l'arrière-plan
            case "--crop", "--crop-to-subject":
                cutout.cropToSubject = true
            case "--background", "--bg":
                guard let v = value(), let color = HexColor.normalized(v) else { return usageError("--background attend une couleur #RRGGBB.") }
                cutout.background = color   // "#RRGGBB" whatever was typed (00FF00, 0x00FF00, #0f0…)
            case "--format", "-f":
                guard let v = value()?.lowercased(), let f = CutoutFormat(rawValue: v) else { return usageError("--format attend png ou heic.") }
                cutout.format = f

            // Vectoriser
            case "--style", "--preset":
                guard let v = value(), let s = VectorizeStyle(cli: v) else { return usageError("--style attend logo, photo ou bw.") }
                vector.style = s

            // Icônes d'app
            case "--macos", "--windows", "--ios":
                iconTargets.insert(a)
            case "--shape":
                switch value()?.lowercased() {
                case "none", "plain", "raw": icons.shape = .none
                case "continuous", "macos", "rounded": icons.shape = .continuous
                default: return usageError("--shape attend none ou continuous.")
                }

            default:
                if a.hasPrefix("-") && a != "-" { return usageError("Option inconnue : \(a)") }
                io.addPath(a)
            }
        }

        let inputs: [CLIInput]
        switch checkedInputs(io, usage: imageToolUsage(tool)) {
        case .success(let list): inputs = list
        case .failure(let status): return status.code
        }
        let files = inputs.map(\.url)
        if let other = files.first(where: { !tool.takes($0) }) {
            fputs("✗ \(tool.label) ne prend pas « \(other.lastPathComponent) ».\n", stderr); return CLIExitCode.unsupportedFormat.rawValue
        }
        if files.isEmpty { return usageError("Aucun fichier.") }
        if let o = io.output, !io.outputIsFolder, !o.pathExtension.isEmpty {
            return usageError("--output doit être un dossier.")
        }

        var options: Data?
        switch tool {
        case .crop:
            if cropRatio, cropMargins || cropTrim { return usageError("--ratio remplace les marges et --auto-trim : choisissez l'un ou l'autre.") }
            if cropAnchor, !cropRatio { return usageError("--anchor s'utilise avec --ratio.") }
            if let problem = crop.problem { return usageError(problem + ".") }
            options = try? JSONEncoder().encode(crop)
        case .removeBackground: options = try? JSONEncoder().encode(cutout)
        case .vectorize:
            guard Vectorizer.isAvailable else { fputs("✗ \(Vectorizer.unavailableMessage)\n", stderr); return CLIExitCode.toolMissing.rawValue }
            options = try? JSONEncoder().encode(vector)
        case .appIcons:
            // `-o <dossier>` with one image: the icons go straight into that folder (the CLI only; see AppIconsOptions).
            icons.intoOutputFolder = io.output != nil && files.count == 1
            if !iconTargets.isEmpty {
                icons.macOS = iconTargets.contains("--macos")
                icons.windows = iconTargets.contains("--windows")
                icons.iOS = iconTargets.contains("--ios")
            }
            options = try? JSONEncoder().encode(icons)
        default: break
        }

        guard let options else { return 1 }
        let reporter = CLIReporter(command: tool.cliCommand ?? tool.rawValue, options: io)
        let json = reporter.isJSON, quiet = reporter.mode != .text || io.quiet
        reporter.start(inputs: files.count)
        let run = runTool(tool, inputs: inputs, options: options, io: io, reporter: reporter, perFile: true,
                          optionValues: [String: JSONValue](jsonData: options) ?? [:])
        let elapsed = run.elapsed
        let skipped = run.skipped, failed = run.failed, outs = run.outputs
        if let error = run.error, outs.isEmpty {
            if error is CancellationError { return finish(run, reporter) }
            if json { printJSON(["tool": tool.rawValue, "error": error.localizedDescription]) }
            else if reporter.isText { fputs("✗ \(error.localizedDescription)\n", stderr) }
            return finish(run, reporter)
        }
        if json {
            printJSON(["tool": tool.rawValue, "inputs": files.map(\.path), "seconds": (elapsed * 100).rounded() / 100,
                       "outputs": outs.map { ["path": $0.path, "size": $0.totalSize] },
                       "skipped": skipped.map { ["path": $0.input.path, "reason": $0.message] },
                       "failed": failed.map { ["path": $0.input.path, "error": $0.message] },
                       "history": run.entries.map(\.uuidString)])
        } else if reporter.isText {
            if !quiet {
                for o in outs { print("✓ \(o.path) · \(o.totalSize.formattedBytes)") }
                for s in skipped { print("– \(s.input.lastPathComponent) : \(s.message)") }
            }
            for f in failed { fputs("✗ \(f.input.lastPathComponent) : \(f.message)\n", stderr) }
            if let error = run.error, !(error is CancellationError) { fputs("✗ \(error.localizedDescription)\n", stderr) }
            if !quiet {
                var line = "\(tool.label) : \(outs.count) résultat\(outs.count > 1 ? "s" : "")"
                if !skipped.isEmpty { line += ", \(skipped.count) ignoré\(skipped.count > 1 ? "s" : "")" }
                if !failed.isEmpty { line += ", \(failed.count) échec\(failed.count > 1 ? "s" : "")" }
                print(line + " en \(String(format: "%.2f", elapsed)) s")
            }
        }
        return finish(run, reporter)
    }

    static func imageToolUsage(_ tool: ToolID) -> String {
        switch tool {
        case .crop: """
            forma crop <images|PDF…> [--top N] [--bottom N] [--left N] [--right N] [--margins N] [--auto-trim] [--fuzz 0-50]
                       [--ratio L:H [--anchor center|top|bottom|left|right|smart]] [-o <dossier>] [--overwrite] [--json]
              Marges en pixels pour les images, en millimètres pour les PDF. --ratio remplace les marges.
            """
        case .removeBackground: "forma remove-background <images…> [--crop] [--background #RRGGBB] [--format png|heic] [-o <dossier>] [--json]"
        case .vectorize: "forma vectorize <images…> [--style logo|photo|bw] [-o <dossier>] [--overwrite] [--json]"
        case .appIcons: "forma app-icons <image> [--macos] [--windows] [--ios] [--shape none|continuous] [-o <dossier>] [--json]   (sans cible : les trois)"
        default: ""
        }
    }
}

extension CropAnchor {
    init?(cli: String) {
        switch cli {
        case "center", "centre", "middle": self = .center
        case "top", "haut": self = .top
        case "bottom", "bas": self = .bottom
        case "left", "gauche": self = .left
        case "right", "droite": self = .right
        case "smart", "auto", "intelligent": self = .smart
        default: return nil
        }
    }
}
