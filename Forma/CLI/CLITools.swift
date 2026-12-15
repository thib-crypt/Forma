import Foundation

/// `forma combine-pdfs | split-pdf | organize-pages | images-to-pdf`: the tools that are not pipeline modes, through
/// their runner (same code, same names, same history as the window).
extension CLI {
    static let toolCommands: [String: ToolID] = [
        "combine-pdfs": .combinePDFs, "split-pdf": .splitPDF, "organize-pages": .organizePages, "images-to-pdf": .imagesToPDF,
    ]

    static func tool(_ tool: ToolID, _ args: [String]) -> Int32 {
        var rest = args
        var files: [URL] = []
        var output: URL?
        var overwrite = false
        var json = false
        var quiet = false
        var origin: HistoryOrigin = .cli
        var options: [String: Any] = [:]
        var organizeOrder: String?
        var organizeRotation = 0
        func value() -> String? { rest.isEmpty ? nil : rest.removeFirst() }
        func usageError(_ message: String) -> Int32 { fputs("\(message)\n\(toolUsage(tool))\n", stderr); return 2 }

        while !rest.isEmpty {
            let a = rest.removeFirst()
            switch a {
            case "-o", "--out", "--output":
                guard let v = value() else { return usageError("--output attend un fichier ou un dossier.") }
                output = URL(fileURLWithPath: (v as NSString).expandingTildeInPath, isDirectory: v.hasSuffix("/"))
            case "--overwrite": overwrite = true
            case "--json": json = true; quiet = true
            case "--quiet": quiet = true
            case "--origin":
                guard let v = value(), let o = HistoryOrigin(rawValue: v) else { return usageError("Origine inconnue.") }
                origin = o
            case "--name" where tool != .splitPDF:
                guard let v = value() else { return usageError("--name attend un nom.") }
                options["outputName"] = v
            case "--pages":
                guard let v = value() else { return usageError("--pages attend des plages, ex. 1-3,5,8-") }
                if tool == .splitPDF {
                    guard PageRanges.isValidSyntax(v) else { return usageError("Plages invalides : \(v)") }
                    options["pageRange"] = v
                } else if tool == .organizePages {
                    organizeOrder = v
                } else { return usageError("--pages ne s'applique pas à \(tool.label).") }
            case "--rotate" where tool == .organizePages:
                guard let v = value().flatMap(Int.init), v % 90 == 0 else { return usageError("--rotate attend 90, 180, 270 ou -90.") }
                organizeRotation = v
            case "--page-size" where tool == .imagesToPDF:
                guard let v = value()?.lowercased() else { return usageError("--page-size attend fit, a4, letter ou LxHmm.") }
                switch v {
                case "fit", "fittoimage", "ajustée": options["pageSize"] = PDFPageSizeKind.fitToImage.rawValue
                case "a4": options["pageSize"] = PDFPageSizeKind.a4.rawValue
                case "letter": options["pageSize"] = PDFPageSizeKind.letter.rawValue
                default:
                    let mm = v.replacingOccurrences(of: "mm", with: "").split(separator: "x").compactMap { Double($0) }
                    guard mm.count == 2, mm.allSatisfy({ $0 >= 10 && $0 <= 5000 }) else {
                        return usageError("Taille de page inconnue : \(v). Formes valides : fit, a4, letter, 210x297mm.")
                    }
                    options["pageSize"] = PDFPageSizeKind.custom.rawValue
                    options["customWidthMM"] = mm[0]
                    options["customHeightMM"] = mm[1]
                }
            case "--quality", "-q" where tool == .imagesToPDF:
                guard let v = value().flatMap(Int.init), ImagesToPDFOptions.qualityRange.contains(v) else {
                    return usageError("La qualité va de 40 à 100.")
                }
                options["quality"] = v
            case "--password" where tool == .imagesToPDF:
                guard let v = value() else { return usageError("--password attend un mot de passe.") }
                options["password"] = v
            case "-h", "--help": print(toolUsage(tool)); return 0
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
        switch tool {
        case .combinePDFs where files.count < 2: return usageError("Il faut au moins deux PDF, dans l'ordre des pages.")
        case .organizePages where files.count != 1: return usageError("Organiser les pages prend un seul PDF.")
        case _ where files.isEmpty: return usageError("Aucun fichier.")
        default: break
        }
        if tool == .splitPDF, files.count > 1 || options["pageRange"] == nil, let o = output, !o.pathExtension.isEmpty, !o.hasDirectoryPath {
            return usageError("split-pdf écrit plusieurs fichiers : --output doit être un dossier.")
        }
        if tool == .organizePages {
            do {
                let count = try PDFTools.open(files[0]).pageCount
                let ranges = try PageRanges.parse(organizeOrder ?? "1-", pageCount: count)
                options["pages"] = ranges.flatMap(\.indices).map { ["index": $0, "rotation": organizeRotation] }
            } catch {
                fputs("✗ \(error.localizedDescription)\n", stderr); return 1
            }
        }

        HistoryStore.shared.enabled = PreferencesStore.loadSnapshot().historyEnabled
        guard let runner = ToolRunners.runner(for: tool),
              let optionsJSON = try? JSONSerialization.data(withJSONObject: options) else { return 1 }
        let ctx = ToolContext(tool: tool, origin: origin, outputOverride: output, overwrite: overwrite)
        let started = Date()
        let box = CLIResultBox()
        let sem = DispatchSemaphore(value: 0)
        let inputs = files
        Task.detached {
            do { box.set(.success(try await runner.run(inputs, options: optionsJSON, context: ctx))) } catch { box.set(.failure(error)) }
            sem.signal()
        }
        sem.wait()
        let elapsed = Date().timeIntervalSince(started)
        switch box.result {
        case .success(let outs)?:
            if json {
                printJSON(["tool": tool.rawValue, "inputs": inputs.map(\.path), "seconds": (elapsed * 100).rounded() / 100,
                           "outputs": outs.map { ["path": $0.path, "size": $0.fileSize] }, "history": ctx.entries.map(\.uuidString)])
            } else if !quiet {
                for o in outs { print("✓ \(o.path) · \(o.fileSize.formattedBytes)") }
                print("\(tool.label) : \(outs.count) fichier\(outs.count > 1 ? "s" : "") en \(String(format: "%.2f", elapsed)) s")
            }
            return 0
        case .failure(let error)?:
            if error is CancellationError { fputs("Interrompu.\n", stderr); return 7 }
            if json { printJSON(["tool": tool.rawValue, "error": error.localizedDescription]) }
            else { fputs("✗ \(error.localizedDescription)\n", stderr) }
            return 1
        case nil:
            return 1
        }
    }

    static func toolUsage(_ tool: ToolID) -> String {
        switch tool {
        case .combinePDFs: "forma combine-pdfs <a.pdf> <b.pdf>… [--name <nom>] [-o <fichier|dossier>] [--overwrite] [--json]"
        case .splitPDF: "forma split-pdf <fichiers.pdf…> [--pages 1-3,5,8-] [-o <dossier>] [--json]   (sans --pages : un PDF par page)"
        case .organizePages: "forma organize-pages <fichier.pdf> --pages 3,1-2,5- [--rotate 90] [--name <nom>] [-o <fichier|dossier>] [--json]"
        case .imagesToPDF: "forma images-to-pdf <images…> [--page-size fit|a4|letter|210x297mm] [--quality 40-100] [--password <mdp>] [--name <nom>] [-o <fichier|dossier>] [--json]"
        default: ""
        }
    }
}

private final class CLIResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<[URL], Error>?
    func set(_ r: Result<[URL], Error>) { lock.withLock { value = r } }
    var result: Result<[URL], Error>? { lock.withLock { value } }
}
