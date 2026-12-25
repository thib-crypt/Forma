import Foundation
import AppKit

/// `forma` command-line interface (the app binary itself, symlinked into /usr/local/bin).
enum CLI {
    static let commands: Set<String> = ["convert", "compress", "upscale", "formats", "tools", "help", "--help", "-h", "--version", "version", "info", "history", "undo", "optimize", "request", "run", "finder", "drop",
                                          "combine-pdfs", "split-pdf", "organize-pages", "images-to-pdf",
                                          "watch", "presets", "completion",
                                          "combine-videos", "merge-audio", "split-chapters", "slideshow",
                                          "estimate", "transcribe", "download"]

    static func shouldHandle(_ args: [String]) -> Bool {
        guard args.count > 1 else { return false }
        if imageToolCommands[args[1]] != nil { return true }
        return commands.contains(args[1])
    }

    static func run(_ args: [String]) -> Int32 {
        let cmd = args[1]
        let rest = Array(args.dropFirst(2))
        // `--help` anywhere after a command shows its help and runs nothing (`forma undo --help` must not undo).
        if CLIHelp.wantsHelp(cmd, rest) { print(helpText(cmd, rest)); return 0 }
        switch cmd {
        case "help", "--help", "-h": print(usage); return 0
        case "version": return version(rest)
        case "watch": return watch(rest)
        case "presets": return presets(rest)
        case "completion": return completion(rest)
        case "--version":
            print("forma \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")"); return 0
        case "formats":
            for kind in [MediaKind.image, .audio, .video, .office] {
                print("\n\(kind.label.uppercased())")
                let list = kind == .image ? FormatCatalog.images : kind == .audio ? FormatCatalog.audio : kind == .video ? FormatCatalog.video : FormatCatalog.office
                for f in list { print("  \(f.id.padding(toLength: 8, withPad: " ", startingAt: 0)) .\(f.ext.padding(toLength: 6, withPad: " ", startingAt: 0)) \(f.name) — \(f.detail)") }
            }
            return 0
        case "tools":
            for t in Tool.allCases { print("\(t.isAvailable ? "✓" : "✗") \(t.label.padding(toLength: 18, withPad: " ", startingAt: 0)) \(t.path.map { "\($0) (\(t.source?.label ?? ""))" } ?? "brew install \(t.brewFormula)")") }
            return 0
        case "history": return history(rest)
        case "optimize": return optimize(rest)
        case "undo": return undo(rest)
        case "request": return request(rest)
        case "run": return runRecipe(rest)
        case "finder": return finder(rest)
        case "drop": return drop(rest)
        case "estimate": return estimate(rest)
        case let c where toolCommands[c] != nil: return tool(toolCommands[c]!, rest)
        case let c where mediaCommands[c] != nil: return media(mediaCommands[c]!, rest)
        case let c where imageToolCommands[c] != nil: return imageTool(imageToolCommands[c]!, rest)
        case "transcribe", "download": return speechWeb(cmd, rest)
        case "info":
            for p in rest {
                let u = URL(fileURLWithPath: p)
                print("\(u.lastPathComponent): \(FileDetection.classify(u)) · \(u.fileSize.formattedBytes)")
            }
            return 0
        default: break
        }

        return pipeline(cmd, rest)
    }

    static func printJSON(_ obj: Any) {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8)
        print(String(data: data, encoding: .utf8) ?? "[]")
    }

    static func resultJSON(_ u: URL, _ r: Result<PipelineResult, Error>, _ t: TimeInterval, mode: ProcessMode) -> [String: Any] {
        var d: [String: Any] = ["input": u.path, "inputSize": u.fileSize, "seconds": (t * 100).rounded() / 100]
        switch r {
        case .success(let res):
            d["status"] = res.outputs.isEmpty ? (res.skipped ? "skipped" : "unchanged") : "done"
            d["outputs"] = res.outputs.map { ["path": $0.path, "size": $0.fileSize] }
            d["outputSize"] = res.outputSize
            if mode != .upscale, res.outputSize > 0, u.fileSize > 0 { d["savingsPercent"] = Int(((1 - Double(res.outputSize) / Double(u.fileSize)) * 100).rounded()) }
            if let n = res.note { d["note"] = n }
            if let h = res.historyID { d["historyID"] = h.uuidString }
        case .failure(let e):
            d["status"] = "error"
            d["error"] = e.localizedDescription
        }
        return d
    }

    // MARK: Clipboard rules

    /// `forma optimize <images…> [--app <bundle id>] [--force] [-o <dossier>] [--json]`
    /// Applies the clipboard optimizer rules to files (used by Copia's "Coller optimisé").
    static func optimize(_ args: [String]) -> Int32 {
        var app: String?, force = false
        var io = CLIFileOptions()
        var rest = args
        while !rest.isEmpty {
            let a = rest.removeFirst()
            switch io.parse(a, &rest) {
            case .consumed: continue
            case .error(let m): return usageFailure(m)
            case .notMine: break
            }
            switch a {
            case "--app": app = rest.isEmpty ? nil : rest.removeFirst()
            case "--force": force = true
            default:
                if a.hasPrefix("-") && a != "-" { fputs("Option inconnue : \(a)\n", stderr); return 2 }
                io.addPath(a)
            }
        }
        let files = io.paths.map { URL(fileURLWithPath: $0) }
        guard !files.isEmpty else { fputs("forma optimize <images…> [--app <bundle id>] [--force] [-o dossier] [--json]\n", stderr); return 2 }
        let settings = PreferencesStore.loadSnapshot().clipboard
        let reporter = CLIReporter(command: "optimize", options: io)
        let json = reporter.mode != .text, quiet = io.quiet
        reporter.start(inputs: files.count)
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var report: [[String: Any]] = []
        let list = files, src = app, f = force, out = io.output
        Task.detached {
            for u in list {
                var d: [String: Any] = ["input": u.path]
                do {
                    let o = try await ClipboardEngine.optimize(file: u, sourceApp: src, settings: settings, force: f, outputDir: out)
                    d["status"] = o.status.rawValue
                    d["rule"] = o.rule
                    d["inputSize"] = o.before
                    d["outputSize"] = o.after
                    d["width"] = o.width
                    d["height"] = o.height
                    if let r = o.reason { d["reason"] = r }
                    if let out = o.output { d["output"] = out.path }
                    if let fmt = o.format { d["format"] = fmt.name; d["ext"] = fmt.ext }
                    if o.status == .optimized { d["savingsPercent"] = o.savingsPercent }
                    if let output = o.output { reporter.done(u, outputs: [output], extra: ["rule": .string(o.rule)]) }
                    else { reporter.skipped(u, o.reason ?? "inchangée") }
                    if !json && !quiet {
                        switch o.status {
                        case .optimized: print("✓ \(u.lastPathComponent) → \(o.output?.lastPathComponent ?? "") · \(o.after.formattedBytes) (−\(o.savingsPercent) %) · règle « \(o.rule) »")
                        default: print("• \(u.lastPathComponent): \(o.reason ?? "inchangée") · règle « \(o.rule) »")
                        }
                    }
                } catch {
                    reporter.failed(u, error)
                    d["status"] = "error"; d["error"] = error.localizedDescription
                    if !json { fputs("✗ \(u.lastPathComponent): \(error.localizedDescription)\n", stderr) }
                }
                report.append(d)
            }
            sem.signal()
        }
        sem.wait()
        if reporter.isJSON { printJSON(report) }
        return reporter.finish()
    }

    // MARK: History

    static func entryJSON(_ e: HistoryEntry) -> [String: Any] {
        var d: [String: Any] = [
            "id": e.id.uuidString, "date": ISO8601DateFormatter().string(from: e.date), "mode": e.tool.rawValue,
            "origin": e.origin.rawValue, "input": e.input.path, "inputSize": e.inputSize,
            "outputs": e.outputs.map { ["path": $0.path, "size": $0.size] }, "outputSize": e.outputSize,
            "format": e.formatName, "originalTrashed": e.originalWasTrashed, "undone": e.isUndone,
        ]
        if let b = e.batch { d["batch"] = b.uuidString }
        if !e.inputs.isEmpty { d["inputs"] = e.inputs.map(\.path) }
        if let s = e.savings { d["savingsPercent"] = Int((s * 100).rounded()) }
        if let n = e.note { d["note"] = n }
        return d
    }

    /// `forma history [-n 20] [--json]`
    static func history(_ args: [String]) -> Int32 {
        var limit = 20, json = false
        var it = args.makeIterator()
        while let a = it.next() {
            switch a {
            case "-n", "--limit": limit = it.next().flatMap(Int.init) ?? limit
            case "--json": json = true
            case "--all": limit = 100_000
            default: fputs("Option inconnue : \(a)\n", stderr); return 2
            }
        }
        let list = HistoryStore.shared.fetch(limit: limit)
        if json {
            let data = (try? JSONSerialization.data(withJSONObject: list.map(entryJSON), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
            print(String(data: data, encoding: .utf8) ?? "[]")
            return 0
        }
        if list.isEmpty { print("Historique vide."); return 0 }
        let df = DateFormatter(); df.dateFormat = "dd/MM HH:mm"
        for e in list {
            let flag = e.isUndone ? "↩" : e.outputURLs.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) ? "✓" : "?"
            let pct = e.savings.map { $0 > 0.005 ? " (−\(Int(($0 * 100).rounded())) %)" : "" } ?? ""
            print("\(flag) \(df.string(from: e.date))  \(e.tool.label.padding(toLength: 20, withPad: " ", startingAt: 0)) \(e.input.lastPathComponent) → \(e.outputs.first.map { ($0.path as NSString).lastPathComponent } ?? "—") · \(e.outputSize.formattedBytes)\(pct)\(e.origin == .app ? "" : "  [\(e.origin.label)]")  \(e.id.uuidString.prefix(8))")
        }
        return 0
    }

    /// `forma undo [--last | <id…>]` — the last batch by default.
    static func undo(_ args: [String]) -> Int32 {
        // An option this command does not know stops it: undo moves files to the Trash, it must not guess.
        if let unknown = args.first(where: { $0.hasPrefix("-") && $0 != "--last" }) {
            return usageFailure("Option inconnue : \(unknown)", "forma undo [--last | <id…>]")
        }
        let all = HistoryStore.shared.fetch(limit: 100_000)
        var targets: [HistoryEntry]
        let ids = args.filter { !$0.hasPrefix("-") }
        if ids.isEmpty {
            guard let first = all.first(where: { !$0.isUndone }) else { fputs("Rien à annuler.\n", stderr); return 1 }
            targets = first.batch.map { b in all.filter { $0.batch == b && !$0.isUndone } } ?? [first]
        } else {
            targets = all.filter { e in ids.contains { e.id.uuidString.lowercased().hasPrefix($0.lowercased()) } }
            guard !targets.isEmpty else { fputs("Aucune entrée ne correspond.\n", stderr); return CLIExitCode.inputMissing.rawValue }
        }
        var failures: Int32 = 0
        var done: [UUID] = []
        for e in targets {
            do {
                let r = try HistoryUndo.undo(e)
                done.append(e.id)
                print("↩ \(e.input.lastPathComponent): \(r.trashedOutputs.count) résultat(s) à la Corbeille\(r.restored.isEmpty ? "" : ", \(r.restored.count) fichier(s) restauré(s)")\(r.keptModified.isEmpty ? "" : ", \(r.keptModified.count) modifié(s) conservé(s)")")
            } catch {
                failures += 1
                fputs("✗ \(e.input.lastPathComponent): \(error.localizedDescription)\n", stderr)
            }
        }
        HistoryStore.shared.markUndone(done)
        // Results that were sent to Drop go away with their conversion.
        let remote = DropUploader.records(forEntries: done).filter { !$0.isDeleted }
        if !remote.isEmpty {
            let prefs = PreferencesStore.loadSnapshot().drop
            let failed = wait { await DropUploader.delete(remote, prefs: prefs) }
            print("🗑  \(remote.count - failed.count) lien\(remote.count - failed.count > 1 ? "s" : "") Drop supprimé\(remote.count - failed.count > 1 ? "s" : "")")
            for k in failed { fputs("✗ \(k) n'a pas pu être supprimé de Drop\n", stderr); failures += 1 }
        }
        return CLIExitCode.batch(succeeded: done.count, failed: Int(failures)).rawValue
    }

    // MARK: Background requests (same path as the Finder menu)

    /// `forma request <convert|compress|upscale|recipe|open|undo|clipboard> [options] <fichiers…>`
    /// Writes a request into the App Group inbox and wakes Forma, exactly like the Finder extension does.
    static func request(_ args: [String]) -> Int32 {
        var it = args.makeIterator()
        guard let verb = it.next() else { fputs(requestUsage, stderr); return 2 }
        var r = ExternalRequest(source: .cli)
        switch verb {
        case "convert": r.mode = .convert
        case "compress": r.mode = .compress
        case "upscale": r.mode = .upscale
        case "recipe": r.action = .recipe
        case "open": r.action = .open
        case "undo": r.action = .undo
        case "clipboard": r.action = .clipboard
        case "watch": r.action = .watch
        case "upload", "drop": r.action = .upload; r.drop = DropOptions()
        case "tool":
            guard let t = it.next().flatMap(ToolID.resolve) else { fputs("Outil inconnu. Exemples : combine-pdfs, images-to-pdf, split-pdf.\n", stderr); return 2 }
            r.action = .tool; r.tool = t
        case let v where toolCommands[v] != nil: r.action = .tool; r.tool = toolCommands[v]
        case let v where ToolID.allCases.contains(where: { $0.engine == .runner && $0.cliCommand == v }):
            r.action = .tool; r.tool = ToolID.allCases.first { $0.engine == .runner && $0.cliCommand == v }
        default: fputs(requestUsage, stderr); return 2
        }
        var local: RequestLocalMode?
        let prefs = PreferencesStore.loadSnapshot()
        var o = RequestOverrides()
        while let a = it.next() {
            switch a {
            case "--to", "-t":
                guard let v = it.next(), let f = FormatCatalog.resolve(v) else { fputs("Format inconnu.\n", stderr); return 2 }
                r.target = f.id
            case "--recipe", "--name":
                guard let v = it.next(), let rec = prefs.recipes.named(v) else { fputs("Recette inconnue. Voir `forma run --list`.\n", stderr); return 2 }
                r.recipe = rec.id
            case "--preset", "-p":
                guard let v = it.next(), let p = CompressionPreset(rawValue: v.replacingOccurrences(of: "-", with: "_")) else { return 2 }
                o.preset = p
            case "--quality", "-q": o.quality = it.next().flatMap(Int.init)
            case "--max": o.maxDimension = it.next().flatMap(Int.init)
            case "--dest":
                guard let v = it.next() else { return 2 }
                r.destination = v == "alongside" ? .alongside : v == "clipboard" ? .clipboard : v == "default" ? .standard
                    : .folder((v as NSString).expandingTildeInPath)
            case "--only":
                r.kinds = it.next()?.split(separator: ",").compactMap { MediaKind(rawValue: String($0)) }
            case "--drop": r.drop = r.drop ?? DropOptions()
            case "--expiry":
                guard let v = it.next(), let e = DropExpiry.parse(v) else { fputs("Durée inconnue : 1h, 1d, 7d, 30d, never.\n", stderr); return 2 }
                var d = r.drop ?? DropOptions(); d.expiry = e; r.drop = d
            case "--no-recursive": r.recursive = false
            case "--reveal": r.reveal = true
            case "--batch": r.batch = it.next().flatMap(UUID.init(uuidString:))
            case "--option", "--options", "-O":
                guard let v = it.next(), let given = requestToolOptions(a, v) else { fputs("--option attend clé=valeur, --options un objet JSON.\n", stderr); return 2 }
                r.toolOptions = (r.toolOptions ?? [:]).merging(given) { _, new in new }
            case "--dry-run": local = .dryRun
            case "--here": local = .here
            case "-i", "--input", "-":
                // `-i <chemin>`, or `-i -` / `-`: one path per line on stdin.
                var io = CLIFileOptions()
                guard let v = a == "-" ? "-" : it.next() else { fputs("\(a) attend un chemin, ou - pour l'entrée standard.\n", stderr); return 2 }
                io.addPath(v)
                r.paths += io.paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            default:
                if a.hasPrefix("-") { fputs("Option inconnue : \(a)\n", stderr); return 2 }
                r.paths.append(URL(fileURLWithPath: (a as NSString).expandingTildeInPath).standardizedFileURL.path)
            }
        }
        if !o.isEmpty { r.overrides = o }
        if r.action == .recipe, r.recipe == nil { fputs("Précisez --recipe <nom>.\n", stderr); return 2 }
        if [.process, .recipe, .open, .watch, .upload, .tool].contains(r.action), r.paths.isEmpty { fputs("Aucun fichier.\n", stderr); return 2 }
        if let local { return requestLocally(r, local) }
        do {
            guard let inbox = GroupContainer.inbox, let url = GroupContainer.requestURL(r.id) else { throw GroupContainer.GroupError.unavailable }
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            try RequestCodec.encode(r).write(to: url, options: .atomic)
        } catch {
            fputs("✗ \(error.localizedDescription)\n", stderr); return CLIExitCode.ioFailure.rawValue
        }
        // Wait for Launch Services to deliver the URL before this process exits.
        let sem = DispatchSemaphore(value: 0)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.arguments = ["--headless"]
        let app = GroupContainer.preferredAppURL() ?? GroupContainer.installedAppURL
        nonisolated(unsafe) var failure: Error?
        NSWorkspace.shared.open([GroupContainer.jobURL(r.id)], withApplicationAt: app, configuration: config) { _, e in failure = e; sem.signal() }
        _ = sem.wait(timeout: .now() + 15)
        // Forma could not be opened to take the request: it stays in the inbox for its next launch.
        if let failure { fputs("✗ \(failure.localizedDescription)\n", stderr); return CLIExitCode.serverUnreachable.rawValue }
        print("→ demande \(r.id.uuidString.prefix(8)) envoyée à Forma (\(app.path))")
        return 0
    }

    static let requestUsage = """
    forma request <convert|compress|upscale|recipe|open|undo|clipboard|watch|upload> [options] <fichiers…>
    forma request tool <outil> | <commande d'outil> [--option clé=valeur…] [--options '{json}'] <fichiers…>
      --to <fmt>  --recipe <nom>  --preset <nom>  -q <1-100>  --max <px>
      --dest alongside|clipboard|default|<dossier>  --only image,video,…  --no-recursive  --reveal
      --drop [--expiry 7d]     envoie les résultats sur Drop (avec « upload » : les fichiers tels quels)
      --dry-run                affiche la demande et ce qu'elle ferait, sans rien envoyer
      --here                   (outils) exécute la demande dans ce terminal, par le même chemin que l'app

    """

    /// `forma run <recette> <fichiers…> [--json]` — applies a recipe in this process. `forma run --list` lists them.
    static func runRecipe(_ args: [String]) -> Int32 {
        let prefs = PreferencesStore.loadSnapshot()
        guard let name = args.first, name != "--list" else {
            if prefs.recipes.isEmpty { print("Aucune recette (Réglages › Finder › Recettes).") }
            for r in prefs.recipes { print("• \(r.name.padding(toLength: 14, withPad: " ", startingAt: 0)) \(r.detail)") }
            return 0
        }
        guard let recipe = prefs.recipes.named(name) else { fputs("Recette inconnue : \(name). Voir `forma run --list`.\n", stderr); return 2 }
        var io = CLIFileOptions()
        var dryRun = false
        var rest = Array(args.dropFirst())
        while !rest.isEmpty {
            let a = rest.removeFirst()
            switch io.parse(a, &rest) {
            case .consumed: continue
            case .error(let m): return usageFailure(m)
            case .notMine: break
            }
            switch a {
            case "--dry-run": dryRun = true
            default:
                if a.hasPrefix("-") && a != "-" { return usageFailure("Option inconnue : \(a)", "forma run <recette> <fichiers…> [--dry-run] [--json]") }
                io.addPath(a)
            }
        }
        if io.output != nil || io.overwrite { return usageFailure("Une recette a sa propre destination : -o et --overwrite ne s'y appliquent pas.") }
        let paths = io.paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        guard !paths.isEmpty else { fputs("forma run <recette> <fichiers…> [--dry-run] [--json]\n", stderr); return 2 }
        if let missing = io.missing { fputs("✗ Introuvable : \(missing)\n", stderr); return CLIExitCode.inputMissing.rawValue }
        let reporter = CLIReporter(command: "run", options: io)
        if recipe.isChain {
            return runChain(recipe, paths + (dryRun ? ["--dry-run"] : []) + (reporter.isJSON ? ["--json"] : []), prefs: prefs, reporter: reporter)
        }
        let json = reporter.isJSON, quiet = reporter.mode != .text || io.quiet
        var r = ExternalRequest(source: .cli, action: .recipe, paths: paths)
        r.recipe = recipe.id
        let plan: JobPlan
        do { plan = try RequestPlanner.plan(r, prefs: prefs) } catch { fputs("✗ \(error.localizedDescription)\n", stderr); return exitCode(for: error).rawValue }
        if dryRun {
            print("\(plan.title) · \(plan.files.count) fichier\(plan.files.count > 1 ? "s" : "")\(plan.ignored > 0 ? " · \(plan.ignored) ignoré(s)" : "")")
            for f in plan.files { print("  \(f.url.path)\(f.target.map { " → \($0.name)" } ?? "")") }
            return 0
        }
        guard !plan.files.isEmpty else {
            if json { print("[]") }
            fputs("Aucun fichier compatible avec la recette « \(recipe.name) ».\n", stderr); return CLIExitCode.unsupportedFormat.rawValue
        }
        reporter.start(inputs: plan.files.count)
        if !quiet { print("\(plan.title) · \(plan.files.count) fichier\(plan.files.count > 1 ? "s" : "")\(plan.ignored > 0 ? " (\(plan.ignored) ignoré(s))" : "")") }
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var report: [[String: Any]] = []
        let batch = UUID()
        let dropSettings = prefs.drop
        nonisolated(unsafe) var links: [String] = []
        Task.detached {
            let width = plan.mode == .upscale ? 2 : SystemInfo.imageParallelism(requested: 0)
            await withTaskGroup(of: (URL, Result<PipelineResult, Error>, TimeInterval).self) { group in
                var iterator = plan.files.enumerated().makeIterator()
                func add() {
                    guard let (i, f) = iterator.next() else { return }
                    group.addTask {
                        let t = Date()
                        do {
                            let res = try await Pipeline.run(input: f.url, mode: plan.mode, snapshot: plan.snapshot, index: i + 1, targetOverride: f.target,
                                                             outputFolder: f.outputFolder, origin: io.origin, batch: batch) { p in reporter.progress(f.url, p) }
                            if let dropOptions = plan.drop {
                                for o in res.outputs {
                                    do {
                                        let up = try await DropUploader.upload(o, options: dropOptions, prefs: dropSettings, origin: io.origin, batch: batch, entry: res.historyID)
                                        links.append(up.url)
                                        if !quiet { print("  ↑ \(up.url)") }
                                    } catch {
                                        reporter.failed(f.url, error)
                                        if reporter.isText { fputs("✗ \(o.lastPathComponent) : \(error.localizedDescription)\n", stderr) }
                                    }
                                }
                            }
                            return (f.url, .success(res), Date().timeIntervalSince(t))
                        } catch { return (f.url, .failure(error), Date().timeIntervalSince(t)) }
                    }
                }
                for _ in 0..<width { add() }
                while let (u, res, t) = await group.next() {
                    if json { report.append(resultJSON(u, res, t, mode: plan.mode)) }
                    switch res {
                    case .success(let out):
                        if out.outputs.isEmpty { reporter.skipped(u, out.note ?? "inchangé") }
                        else { reporter.done(u, outputs: out.outputs, seconds: t) }
                        if !quiet { print(out.outputs.isEmpty ? "• \(u.lastPathComponent): \(out.note ?? "inchangé")" : "✓ \(u.lastPathComponent) → \(out.outputs.map(\.lastPathComponent).joined(separator: ", ")) · \(out.outputSize.formattedBytes)") }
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
        if json { printJSON(report) }
        if !links.isEmpty, plan.drop?.copyLink ?? dropSettings.copyLink {
            MainActor.assumeIsolated { DropUploader.copy(links) }
            if !quiet { print(links.count == 1 ? "Lien Drop copié dans le presse-papiers." : "\(links.count) liens Drop copiés dans le presse-papiers.") }
        }
        return reporter.finish()
    }

    /// `forma finder status|enable|disable|reset|menu [--container|--toolbar] <fichiers…>`
    static func finder(_ args: [String]) -> Int32 {
        switch args.first ?? "status" {
        case "status":
            for id in [ExtensionStatus.finderID, ExtensionStatus.shareID] {
                let s = ExtensionStatus.query(id)
                print("\(s.state == .enabled ? "✓" : "✗") \(id) — \(s.label)\(s.version.map { " · \($0)" } ?? "")")
                if let p = s.path { print("    chargée : \(p)") }
                for o in s.otherPaths { print("    autre copie enregistrée : \(o)") }
            }
            if let url = GroupContainer.menuConfigURL {
                let m = url.modificationDate.map { ISO8601DateFormatter().string(from: $0) } ?? "absent"
                print("menu.json : \(url.path) (\(m))")
            }
            print("demandes en attente : \(GroupContainer.pendingRequests().count)")
            return 0
        case "enable":
            ExtensionStatus.setEnabled(ExtensionStatus.finderID, true); ExtensionStatus.setEnabled(ExtensionStatus.shareID, true)
            print("Extensions activées."); return 0
        case "disable":
            ExtensionStatus.setEnabled(ExtensionStatus.finderID, false); ExtensionStatus.setEnabled(ExtensionStatus.shareID, false)
            print("Extensions désactivées."); return 0
        case "reset":
            ExtensionStatus.reset().forEach { print($0) }
            return 0
        case "menu":
            let rest = Array(args.dropFirst())
            let place: MenuPlace = rest.contains("--container") ? .container : rest.contains("--toolbar") ? .toolbar : .items
            let urls = rest.filter { !$0.hasPrefix("--") }.map { p -> URL in
                let path = (p as NSString).expandingTildeInPath
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                return URL(fileURLWithPath: path, isDirectory: isDir.boolValue)
            }
            let config = MenuConfigStore.Reader().config
            let t = Date()
            let nodes = MenuBuilder.build(MenuBuilder.summarize(urls), config: config, place: place)
            let ms = Date().timeIntervalSince(t) * 1000
            if nodes.isEmpty { print("(aucun menu Forma pour cette sélection)") }
            func dump(_ n: MenuNode, _ depth: Int) {
                let pad = String(repeating: "   ", count: depth)
                switch n {
                case .separator: print(pad + "─────────")
                case .header(let t): print(pad + "[\(t)]")
                case .item(let t, _, let e):
                    var d = e.action.rawValue
                    if e.action == .process { d += " \(e.mode.rawValue)" + (e.target.map { " → \($0)" } ?? "") }
                    if let k = e.kinds { d += " [\(k.map(\.rawValue).joined(separator: ","))]" }
                    if let t = e.tool { d += " \(t.rawValue)" + (e.toolOptions?.jsonData.flatMap { String(data: $0, encoding: .utf8) }.map { " \($0)" } ?? "") }
                    if e.drop != nil, e.action != .upload { d += " + Drop" }
                    if let p = e.preset { d += " preset=\(p.rawValue)" }
                    print(pad + t + "    · " + d)
                case .submenu(let t, _, let c):
                    print(pad + t + " ▸")
                    c.forEach { dump($0, depth + 1) }
                }
            }
            nodes.forEach { dump($0, 0) }
            print(String(format: "(%d éléments analysés en %.2f ms)", urls.count, ms))
            return 0
        default:
            fputs("forma finder status|enable|disable|reset|menu [--container|--toolbar] <fichiers…>\n", stderr)
            return 2
        }
    }

    static let usage = """
    forma — convertisseur & compresseur local (images, vidéo, audio, PDF, documents)
    « forma <commande> --help » : l'aide d'une commande, sans rien exécuter.

    UTILISATION
      forma convert <fichiers|dossiers…> --to <format> [options]
      forma compress <fichiers|dossiers…> [options]
      forma upscale <images|dossiers…> [--factor 2|4] [--to <format>] [-o <dossier>]
                               agrandit par super-résolution IA (Neural Engine) ; ×2 sans --factor
                               (« <nom>@2x ») ; ×4 jusqu'à 12 Mpx, ×2 jusqu'à 50 Mpx
      forma history [-n 20] [--json]   derniers traitements (toutes origines)
      forma undo [<id>…]       annule le dernier lot (ou les entrées données)
      forma formats            liste des formats de sortie
      forma estimate <fichiers…> [--to <format>] [--mode compress|convert] [--verify] [--json]
                               taille estimée avant traitement (--verify : compare au vrai résultat)
      forma tools              état des moteurs (ffmpeg, ImageMagick…)
      forma version [--json]   versions de Forma et des moteurs installés
      forma presets list [--kind image|video|audio] [--json] | show <id|nom> [--json]
      forma completion zsh     script de complétion (source <(forma completion zsh))

    OPTIONS
      -t, --to <fmt>           format de sortie (jpg, webp, heic, avif, mp4, mp3, docx, pdf, md, epub…)
      -q, --quality <1-100>    qualité
      -p, --preset <nom>       maximum_quality | high_quality | balanced | web_optimized | social_media | maximum_compression
          --target-size <taille>  ex. 500KB, 2MB (images)
      -r, --resize <WxH|W|N%>  redimensionner (tenir dans WxH)
          --strip [catégories] / --keep <catégories> / --keep-metadata / --metadata stripall|essential|keepall
                               catégories : location, camera, date, copyright, icc, orientation, serial, thumbnail
          --copyright <texte> --artist <nom> --credit <texte> --contact <contact>   écrits dans chaque image
          --codec <h264|hevc|av1|vp9|prores>   --resolution <4k|1440p|1080p|720p|480p|360p>   --no-hw
      -o, --out <dossier>      dossier de sortie ; un dossier donné en entrée y garde ses sous-dossiers
      -i, --input <chemin|->   une entrée de plus ; « - » lit un chemin par ligne sur l'entrée standard
          --pattern <motif>    nom des résultats : {original} {date} {sequence:3} {format}… (voir Réglages)
          --replace            remplacer les originaux (compression, originaux à la Corbeille)
          --overwrite          écraser les fichiers existants
          --quiet
          --json               résultat en JSON (pour les scripts et Copia)
          --text / --ndjson    texte ou événements JSON, quelle que soit la sortie
          --drop [--expiry 7d] [--direct]   envoie ensuite chaque résultat sur Drop et copie le lien

      forma optimize <images…> [--app <bundle id>] [--force] [-o <dossier>] [--json]
                               applique les règles de l'optimiseur de presse-papiers

    OUTILS PDF
      forma combine-pdfs <a.pdf> <b.pdf>… [--name <nom>] [-o <fichier|dossier>]
                               un seul PDF dans l'ordre donné : « <premier> (combiné).pdf »
      forma split-pdf <pdf…> [--pages 1-3,5,8-] [-o <dossier>]
                               un PDF par plage (« <nom>-1-3.pdf »), ou un par page sans --pages
      forma organize-pages <pdf> --pages 3,1-2,5- [--rotate 90] [--name <nom>]
                               nouveau PDF avec ces pages dans cet ordre : « <nom> (modifié).pdf »
      forma images-to-pdf <images…> [--page-size fit|a4|letter|210x297mm] [--quality 40-100] [--password <mdp>]
                               une page par image : « <première image>.pdf »
      Ces commandes acceptent aussi --overwrite, --json et --quiet. Les résultats vont dans l'historique.

    OUTILS AUDIO ET VIDÉO
      forma combine-videos <vidéos…> [--format keep|mp4|mov|mkv] [--name <nom>] [-o <fichier|dossier>]
                               une seule vidéo dans l'ordre donné : « <première> (combiné).<ext> ».
                               Copie sans perte si codec, définition et cadence sont identiques, sinon tout est
                               mis au format du premier clip et ré-encodé.
      forma merge-audio <fichiers…> [--chapters] [--format keep|m4b|m4a|mp3|flac|wav] [--name <nom>]
                               un seul fichier : « <premier> (fusionné).<ext> », sans perte si les fichiers se
                               ressemblent ; --chapters ajoute un chapitre par fichier (en M4B : un livre audio)
      forma split-chapters <livres audio…> [--format keep|m4a|m4b|mp3|flac|wav] [-o <dossier>]
                               un fichier par chapitre : « <livre> - 01 - <titre>.<ext> », titre et piste tagués ;
                               un fichier sans chapitres est signalé et ignoré
      forma slideshow <images et vidéos…> [--duration 3] [--resolution 720p|1080p|4k|match] [--aspect 16:9]
                      [--fit fit|fill] [--margin 0-40] [--corner-radius 0-50] [--background #RRGGBB]
                      [--codec h264|hevc] [--mute] [--trim DÉBUT:FIN]… [--device none|phone]
                      [--finish black|silver|natural] [--camera pill|hole] [--name <nom>] [-o <fichier|dossier>]
                      [--mockup <image.png>] [--mockup-screen X,Y,L,H[,R]]
                               un film MP4 à 30 im/s : « <premier> (diaporama).mp4 ». Sans --aspect, 16:9 tourné
                               dans le sens de la plupart des fichiers ; --trim une fois vaut pour toutes les vidéos ;
                               --device phone montre chaque image sur l'écran d'un téléphone dessiné, --mockup dans
                               l'écran d'une maquette (PNG dont l'écran est transparent ou uni, trouvé tout seul).
      Ces commandes acceptent aussi --overwrite, --json et --quiet. FFmpeg est intégré (sur Mac Intel : brew install ffmpeg).
    OUTILS IMAGE
      forma crop <images|pdf…> [--top N] [--bottom N] [--left N] [--right N] [--auto-trim] [--fuzz 0-50]
                 [--ratio L:H [--anchor center|top|bottom|left|right|smart]] [-o <dossier>]
                               « <nom>_rogné » ; marges en px (images) ou en mm (PDF, texte et liens gardés)
      forma remove-background <images…> [--crop] [--background #RRGGBB] [--format png|heic]
                               « <nom>_détouré.png » ; une image sans sujet est ignorée, les autres continuent
      forma vectorize <images…> [--style logo|photo|bw] [-o <dossier>]
                               « <nom>.svg », tracé par vtracer
      forma app-icons <image> [--macos] [--windows] [--ios] [--shape none|continuous] [-o <dossier>]
                               dossier « <nom> (icônes d'app) » : AppIcon.icns, AppIcon.ico, AppIcon.appiconset
      Ces commandes acceptent aussi --overwrite, --json et --quiet. Les résultats vont dans l'historique.
    \(speechWebUsage)

    RECETTES & INTÉGRATION FINDER
      forma run <recette> <fichiers…> [--json] [--dry-run]   applique une recette (forma run --list)
      forma request <convert|compress|upscale|recipe|open|undo|clipboard> [options] <fichiers…>
                               confie le travail à Forma en arrière-plan, comme le menu du Finder
      forma drop <fichiers…> [--expiry 7d] [--direct]   envoie sur Drop et copie le lien (forma drop --help)
      forma finder status|enable|disable|reset   état des extensions Finder et Partager
      forma finder menu [--container|--toolbar] <fichiers…>   affiche le menu Finder pour ces fichiers

    DOSSIERS SURVEILLÉS (traités par l'app Forma ouverte)
      forma watch list [--json]
      forma watch add <dossier> [--action compress|convert|upscale|crop|transcribe|…] [--to <format>] [-r] [-o <sous-dossier>]
      forma watch remove <id|dossier> [--yes]     (forma watch help pour toutes les options)

    SCRIPTS
      Toutes les commandes de fichiers acceptent -i <chemin|->, --text, --ndjson et --origin. Quand la sortie est
      redirigée (pipe, fichier), elles écrivent un événement JSON par ligne : start, progress, done, skipped,
      failed, warning, puis completed {produced, failed, skipped, exitCode}. --text garde les lignes lisibles,
      --json donne un seul document à la fin, FORMA_OUTPUT=text|ndjson|json choisit pour toutes les commandes.
      Codes de sortie : 0 ok · 1 échec · 2 commande incorrecte · 4 fichier introuvable · 5 format refusé
      6 serveur ou app injoignable · 7 interrompu · 8 disque ou droits · 9 lot en partie raté · 10 moteur absent
      11 fichier abîmé · 12 modèle absent. Deux entrées qui donneraient le même nom : les suivantes sont numérotées.
    """
}
