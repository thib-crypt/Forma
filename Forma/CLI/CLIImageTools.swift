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
        var files: [URL] = []
        var output: URL?
        var overwrite = false
        var json = false
        var quiet = false
        var origin: HistoryOrigin = .cli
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
            switch a {
            case "-o", "--out", "--output":
                guard let v = value() else { return usageError("--output attend un dossier.") }
                output = URL(fileURLWithPath: (v as NSString).expandingTildeInPath, isDirectory: v.hasSuffix("/"))
            case "--overwrite": overwrite = true
            case "--json": json = true; quiet = true
            case "--quiet": quiet = true
            case "--origin":
                guard let v = value(), let o = HistoryOrigin(rawValue: v) else { return usageError("Origine inconnue.") }
                origin = o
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
                guard let v = value(), HexColor.parse(v) != nil else { return usageError("--background attend une couleur #RRGGBB.") }
                cutout.background = v.hasPrefix("#") ? v : "#" + v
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
                if a.hasPrefix("-") { return usageError("Option inconnue : \(a)") }
                files.append(URL(fileURLWithPath: (a as NSString).expandingTildeInPath))
            }
        }

        if let missing = files.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
            fputs("✗ Introuvable : \(missing.path)\n", stderr); return 4
        }
        files = Pipeline.expand(files)
        if let other = files.first(where: { !tool.takes($0) }) {
            fputs("✗ \(tool.label) ne prend pas « \(other.lastPathComponent) ».\n", stderr); return 5
        }
        if files.isEmpty { return usageError("Aucun fichier.") }
        if let o = output, !o.hasDirectoryPath, !o.isDirectory, !o.pathExtension.isEmpty {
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
            guard Vectorizer.isAvailable else { fputs("✗ \(Vectorizer.unavailableMessage)\n", stderr); return 1 }
            options = try? JSONEncoder().encode(vector)
        case .appIcons:
            if !iconTargets.isEmpty {
                icons.macOS = iconTargets.contains("--macos")
                icons.windows = iconTargets.contains("--windows")
                icons.iOS = iconTargets.contains("--ios")
            }
            options = try? JSONEncoder().encode(icons)
        default: break
        }

        HistoryStore.shared.enabled = PreferencesStore.loadSnapshot().historyEnabled
        guard let runner = ToolRunners.runner(for: tool), let options else { return 1 }
        let ctx = ToolContext(tool: tool, origin: origin, outputOverride: output, overwrite: overwrite)
        let started = Date()
        let box = ImageCLIResultBox()
        let sem = DispatchSemaphore(value: 0)
        let inputs = files
        Task.detached {
            do { box.set(.success(try await runner.run(inputs, options: options, context: ctx))) } catch { box.set(.failure(error)) }
            sem.signal()
        }
        sem.wait()
        let elapsed = Date().timeIntervalSince(started)
        let skipped = ctx.issues.filter(\.skipped), failed = ctx.issues.filter { !$0.skipped }
        switch box.result {
        case .success(let outs)?:
            if json {
                printJSON(["tool": tool.rawValue, "inputs": inputs.map(\.path), "seconds": (elapsed * 100).rounded() / 100,
                           "outputs": outs.map { ["path": $0.path, "size": $0.totalSize] },
                           "skipped": skipped.map { ["path": $0.input.path, "reason": $0.message] },
                           "failed": failed.map { ["path": $0.input.path, "error": $0.message] },
                           "history": ctx.entries.map(\.uuidString)])
            } else {
                if !quiet {
                    for o in outs { print("✓ \(o.path) · \(o.totalSize.formattedBytes)") }
                    for s in skipped { print("– \(s.input.lastPathComponent) : \(s.message)") }
                }
                for f in failed { fputs("✗ \(f.input.lastPathComponent) : \(f.message)\n", stderr) }
                if !quiet {
                    var line = "\(tool.label) : \(outs.count) résultat\(outs.count > 1 ? "s" : "")"
                    if !skipped.isEmpty { line += ", \(skipped.count) ignoré\(skipped.count > 1 ? "s" : "")" }
                    if !failed.isEmpty { line += ", \(failed.count) échec\(failed.count > 1 ? "s" : "")" }
                    print(line + " en \(String(format: "%.2f", elapsed)) s")
                }
            }
            return failed.isEmpty ? 0 : 1
        case .failure(let error)?:
            if error is CancellationError { fputs("Interrompu.\n", stderr); return 7 }
            if json { printJSON(["tool": tool.rawValue, "error": error.localizedDescription]) }
            else { fputs("✗ \(error.localizedDescription)\n", stderr) }
            return 1
        case nil:
            return 1
        }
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

private final class ImageCLIResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<[URL], Error>?
    func set(_ r: Result<[URL], Error>) { lock.withLock { value = r } }
    var result: Result<[URL], Error>? { lock.withLock { value } }
}
