import Foundation

// `forma request … --dry-run | --here`, `forma watch`, `forma presets`, `forma version --json`, `forma completion zsh`.

enum RequestLocalMode { case dryRun, here }

extension CLI {
    /// `--option clé=valeur` (one option) or `--options '{"clé": valeur}'` (several).
    static func requestToolOptions(_ flag: String, _ value: String) -> [String: JSONValue]? {
        if flag == "--options" {
            guard let data = value.data(using: .utf8) else { return nil }
            return [String: JSONValue](jsonData: data)
        }
        guard let eq = value.firstIndex(of: "="), eq != value.startIndex else { return nil }
        return [String(value[..<eq]): JSONValue(parsing: String(value[value.index(after: eq)...]))]
    }

    /// Shows what a request would do (`--dry-run`), or runs a tool request in this process (`--here`) through the same
    /// planner and runner as the app's background jobs. Nothing goes through the installed app.
    static func requestLocally(_ request: ExternalRequest, _ mode: RequestLocalMode) -> Int32 {
        let r = request.normalized
        let prefs = PreferencesStore.loadSnapshot()
        if mode == .dryRun, let data = try? RequestCodec.encode(r), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        guard r.action == .tool else {
            guard mode == .dryRun else { fputs("--here ne s'applique qu'aux outils (forma request tool …).\n", stderr); return 2 }
            guard [.process, .recipe].contains(r.action) else { return 0 }
            do {
                let plan = try RequestPlanner.plan(r, prefs: prefs)
                print("\n\(plan.title) · \(plan.files.count) fichier\(plan.files.count > 1 ? "s" : "")\(plan.ignored > 0 ? " · \(plan.ignored) ignoré(s)" : "")")
                for f in plan.files { print("  \(f.url.path)\(f.target.map { " → \($0.name)" } ?? "")") }
                return 0
            } catch { fputs("✗ \(error.localizedDescription)\n", stderr); return 1 }
        }
        let plan: ToolJobPlan
        do { plan = try ToolJobs.plan(r, prefs: prefs) } catch { fputs("✗ \(error.localizedDescription)\n", stderr); return 1 }
        if mode == .dryRun {
            print("\n\(plan.title) · \(plan.units.count) passage\(plan.units.count > 1 ? "s" : "")\(plan.ignored > 0 ? " · \(plan.ignored) fichier(s) ignoré(s)" : "")")
            for (i, unit) in plan.units.enumerated() {
                print("  \(i + 1). " + unit.map(\.lastPathComponent).joined(separator: ", "))
            }
            let options = plan.options.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            print("  options : \(options)")
            print("  sortie : \(plan.outputFolder?.path ?? "à côté du premier fichier")\(plan.copyToClipboard ? " · copiée dans le presse-papiers" : "")")
            return 0
        }
        guard !plan.units.isEmpty else { fputs("✗ Aucun fichier que « \(plan.tool.label) » accepte.\n", stderr); return 1 }
        HistoryStore.shared.enabled = prefs.historyEnabled
        let started = Date()
        let sem = DispatchSemaphore(value: 0)
        let failures = Counter()
        let run = ToolJobRun(plan: plan, batch: UUID())
        Task.detached {
            await run.run { event in
                guard case .finished(let i, let result, _) = event else { return }
                switch result {
                case .success(let outs): for o in outs { print("✓ \(o.path) · \(o.fileSize.formattedBytes)") }
                case .failure(let e):
                    failures.increment()
                    fputs("✗ \(plan.units[i].first?.lastPathComponent ?? "?") : \(e.localizedDescription)\n", stderr)
                }
            }
            sem.signal()
        }
        sem.wait()
        print("\(plan.title) : \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
        return failures.value == 0 ? 0 : failures.value == plan.units.count ? 1 : 9
    }
}

/// A thread-safe count for the CLI's async callbacks.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
