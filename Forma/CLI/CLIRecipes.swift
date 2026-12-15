import Foundation

/// Recipes made of tool steps in the terminal: `forma run <recette> [--dry-run] [--json] <fichiers…>` and
/// `forma request recipe --recipe <nom> --dry-run|--here <fichiers…>`, through the same planner and runner as the app.
extension CLI {
    /// `forma run` on a chain recipe (`args`: the files and the flags).
    static func runChain(_ recipe: Recipe, _ args: [String], prefs: Preferences, reporter: CLIReporter? = nil) -> Int32 {
        let paths = args.filter { !$0.hasPrefix("--") }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path }
        guard !paths.isEmpty else { fputs("forma run <recette> <fichiers…> [--dry-run] [--json]\n", stderr); return 2 }
        var r = ExternalRequest(source: .cli, action: .recipe, paths: paths)
        r.recipe = recipe.id
        let plan: RecipeChainPlan
        do { plan = try RecipeChains.plan(r, recipe: recipe, prefs: prefs) } catch { fputs("✗ \(error.localizedDescription)\n", stderr); return exitCode(for: error).rawValue }
        if args.contains("--dry-run") { printChainPlan(plan); return 0 }
        return runChainHere(plan, prefs: prefs, json: args.contains("--json"), reporter: reporter)
    }

    /// `--dry-run`: what the chain would do, without touching anything.
    static func printChainPlan(_ plan: RecipeChainPlan) {
        print("\(plan.title) · \(plan.items.count) résultat\(plan.items.count > 1 ? "s" : "")\(plan.ignored > 0 ? " · \(plan.ignored) fichier(s) ignoré(s)" : "")")
        for (i, step) in plan.steps.enumerated() {
            var line = "  étape \(i + 1) : \(step.title)"
            if let o = step.options.flatMap({ String(data: $0, encoding: .utf8) }) { line += " \(o)" }
            print(line)
        }
        if let d = plan.drop { print("  puis Drop : résultats envoyés\(d.expiry.map { ", expiration \($0.label.lowercased())" } ?? ""), lien copié") }
        for (i, item) in plan.items.enumerated() { print("  \(i + 1). " + item.map(\.lastPathComponent).joined(separator: ", ")) }
        print("  sortie : \(plan.outputFolder?.path ?? "à côté de l'original")\(plan.copyToClipboard ? " · copiée dans le presse-papiers" : "")")
    }

    /// Runs a chain in this process. Exit codes: 0, 1 (nothing made), 9 (some sets failed), 7 (stopped).
    static func runChainHere(_ plan: RecipeChainPlan, prefs: Preferences, json: Bool, reporter: CLIReporter? = nil) -> Int32 {
        guard !plan.items.isEmpty else {
            if json { print("[]") }
            fputs("Aucun fichier compatible avec la recette « \(plan.recipeName) ».\n", stderr); return CLIExitCode.unsupportedFormat.rawValue
        }
        HistoryStore.shared.enabled = prefs.historyEnabled
        // NDJSON: the events replace the lines (`forma run` piped).
        let json = json || reporter?.isNDJSON == true, events = reporter?.isNDJSON == true
        reporter?.start(inputs: plan.items.count)
        if !json { print("\(plan.title) · \(plan.summary) · \(plan.items.count) résultat\(plan.items.count > 1 ? "s" : "")") }
        let started = Date()
        let batch = UUID()
        let failures = Counter()
        let links = LinkBox()
        let report = ReportBox()
        let sem = DispatchSemaphore(value: 0)
        let run = RecipeChainRun(plan: plan, batch: batch)
        Task.detached {
            await run.run { event in
                guard case .finished(let i, let result, let entry) = event else { return }
                let item = plan.items[i]
                switch result {
                case .success(let outs):
                    reporter?.done(item.first, outputs: outs, extra: item.count > 1 ? ["inputs": .array(item.map { .string($0.path) })] : [:])
                    if json { report.add(["inputs": item.map(\.path), "outputs": outs.map { ["path": $0.path, "size": $0.fileSize] },
                                          "history": entry.map { $0.uuidString as Any } ?? NSNull()]) }
                    else if outs.isEmpty { print("• \(item[0].lastPathComponent) : inchangé") }
                    else { for o in outs { print("✓ \(o.path) · \(o.fileSize.formattedBytes)") } }
                    if let d = plan.drop, !outs.isEmpty { await links.upload(outs, options: d, prefs: prefs.drop, batch: batch, entry: entry) }
                case .failure(let e):
                    failures.increment()
                    reporter?.failed(item.first, e)
                    if json { report.add(["inputs": item.map(\.path), "error": e.localizedDescription]) }
                    else { fputs("✗ \(item[0].lastPathComponent) : \(e.localizedDescription)\n", stderr) }
                }
            }
            sem.signal()
        }
        sem.wait()
        if json, !events { printJSON(report.rows) }
        links.copyIfAsked(plan.drop, prefs: prefs.drop)
        if !json { print("\(plan.title) : \(String(format: "%.2f", Date().timeIntervalSince(started))) s") }
        if let reporter { return reporter.finish() }
        return failures.value == 0 ? 0 : failures.value == plan.items.count ? 1 : 9
    }
}

private final class ReportBox: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [[String: Any]] = []
    func add(_ row: [String: Any]) { lock.withLock { list.append(row) } }
    var rows: [[String: Any]] { lock.withLock { list } }
}
