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
        if let recipe = RecipeChains.recipe(for: r, prefs: prefs) {
            let plan: RecipeChainPlan
            do { plan = try RecipeChains.plan(r, recipe: recipe, prefs: prefs) } catch { fputs("✗ \(error.localizedDescription)\n", stderr); return 1 }
            if mode == .dryRun { print(""); printChainPlan(plan); return 0 }
            return runChainHere(plan, prefs: prefs, json: false)
        }
        guard r.action == .tool else {
            guard mode == .dryRun else { fputs("--here ne s'applique qu'aux outils et aux recettes à étapes.\n", stderr); return 2 }
            guard [.process, .recipe].contains(r.action) else { return 0 }
            do {
                let plan = try RequestPlanner.plan(r, prefs: prefs)
                print("\n\(plan.title) · \(plan.files.count) fichier\(plan.files.count > 1 ? "s" : "")\(plan.ignored > 0 ? " · \(plan.ignored) ignoré(s)" : "")")
                for f in plan.files { print("  \(f.url.path)\(f.target.map { " → \($0.name)" } ?? "")") }
                return 0
            } catch { fputs("✗ \(error.localizedDescription)\n", stderr); return 1 }
        }
        let plan: ToolJobPlan
        do { plan = try ToolJobs.plan(r, prefs: prefs) } catch { fputs("✗ \(error.localizedDescription)\n", stderr); return exitCode(for: error).rawValue }
        if mode == .dryRun {
            print("\n\(plan.title) · \(plan.units.count) passage\(plan.units.count > 1 ? "s" : "")\(plan.ignored > 0 ? " · \(plan.ignored) fichier(s) ignoré(s)" : "")")
            for (i, unit) in plan.units.enumerated() {
                print("  \(i + 1). " + unit.map(\.lastPathComponent).joined(separator: ", "))
            }
            let options = plan.options.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            print("  options : \(options)")
            print("  sortie : \(plan.outputFolder?.path ?? "à côté du premier fichier")\(plan.copyToClipboard ? " · copiée dans le presse-papiers" : "")")
            if let d = plan.drop { print("  Drop : résultats envoyés\(d.expiry.map { ", expiration \($0.label.lowercased())" } ?? ""), lien copié") }
            return 0
        }
        guard !plan.units.isEmpty else { fputs("✗ Aucun fichier que « \(plan.tool.label) » accepte.\n", stderr); return CLIExitCode.unsupportedFormat.rawValue }
        HistoryStore.shared.enabled = prefs.historyEnabled
        let started = Date()
        let sem = DispatchSemaphore(value: 0)
        let failures = Counter()
        let batch = UUID()
        let run = ToolJobRun(plan: plan, batch: batch)
        let links = LinkBox()
        Task.detached {
            await run.run { event in
                guard case .finished(let i, let result, let entries) = event else { return }
                switch result {
                case .success(let outs):
                    for o in outs { print("✓ \(o.path) · \(o.fileSize.formattedBytes)") }
                    if let d = plan.drop { await links.upload(outs, options: d, prefs: prefs.drop, batch: batch, entry: entries.first) }
                case .failure(let e):
                    failures.increment()
                    fputs("✗ \(plan.units[i].first?.lastPathComponent ?? "?") : \(e.localizedDescription)\n", stderr)
                }
            }
            sem.signal()
        }
        sem.wait()
        links.copyIfAsked(plan.drop, prefs: prefs.drop)
        print("\(plan.title) : \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
        return failures.value == 0 ? 0 : failures.value == plan.units.count ? 1 : 9
    }
}

/// Drop links made by a command (tools and recipe chains run in the terminal), copied at the end like the app does.
final class LinkBox: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [String] = []

    func upload(_ files: [URL], options: DropOptions, prefs: DropPreferences, batch: UUID, entry: UUID?) async {
        for f in files {
            do {
                let up = try await DropUploader.upload(f, options: options, prefs: prefs, origin: .cli, batch: batch, entry: entry)
                lock.withLock { made.append(up.url) }
                print("  ↑ \(up.url)")
            } catch { fputs("✗ \(f.lastPathComponent) : \(error.localizedDescription)\n", stderr) }
        }
    }

    var links: [String] { lock.withLock { made } }

    func copyIfAsked(_ options: DropOptions?, prefs: DropPreferences) {
        let all = links
        guard let options, !all.isEmpty, options.copyLink ?? prefs.copyLink else { return }
        MainActor.assumeIsolated { DropUploader.copy(all) }
        print(all.count == 1 ? "Lien Drop copié dans le presse-papiers." : "\(all.count) liens Drop copiés dans le presse-papiers.")
    }
}

/// A thread-safe count for the CLI's async callbacks.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

// MARK: - Preferences written by the CLI

/// The preferences blob, for the commands that change it (`forma watch add|remove`). Only the key they own changes:
/// everything else stays as it was, keys of newer versions included. With `FORMA_PREFERENCES_JSON=<file>` they read
/// and write that JSON file instead (tests: CFFIXED_USER_HOME does not redirect the system preferences).
enum CLIPreferences {
    static let key = "forma.preferences.v1"
    static let domain = "com.thibault.forma"

    static func data() -> Data? {
        if let path = PreferencesStore.testFile { return FileManager.default.contents(atPath: path) }
        CFPreferencesAppSynchronize(domain as CFString)
        return CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? Data
    }

    static func load() -> Preferences { data().flatMap(PreferencesStore.decode) ?? Preferences() }

    /// A copy built by Xcode never writes the user's real preferences: tests go through FORMA_PREFERENCES_JSON.
    static var isBuildCopy: Bool { Bundle.main.bundlePath.contains("/Build/Products/") }

    static func saveWatchedFolders(_ folders: [WatchedFolder]) throws {
        var raw = data().flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        raw["watchedFolders"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(folders))
        let blob = try JSONSerialization.data(withJSONObject: raw)
        if let path = PreferencesStore.testFile {
            try blob.write(to: URL(fileURLWithPath: path), options: .atomic)
            return
        }
        guard !isBuildCopy else {
            throw ToolError("Copie de développement : définissez FORMA_PREFERENCES_JSON=<fichier.json> pour tester sans toucher aux vrais réglages.")
        }
        CFPreferencesSetAppValue(key as CFString, blob as CFData, domain as CFString)
        guard CFPreferencesAppSynchronize(domain as CFString) else { throw ToolError("Impossible d'enregistrer les réglages de Forma.") }
        // The running app rereads its watched folders.
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(FolderWatcher.changedNotification as CFString), nil, nil, true)
    }
}

// MARK: - forma watch

extension CLI {
    static let watchUsage = """
    forma watch list [--json]
    forma watch add <dossier> [--action compress|convert|upscale|<outil>]
                    [--to <format>] [-r] [-o <sous-dossier|/chemin>] [--same-folder]
                    [--prefix <texte>] [--suffix <texte>] [--strip] [--preset <id>]
                    [--types image,video,audio,document,office] [--min-size 100KB] [--max-size 50MB]
                    [--ratio <L:H>] [--anchor <partie>] [--format txt|srt|vtt] [--style logo|photo|bw]
                    [--existing] [--delete-originals] [--window <secondes>] [--disabled] [--json]
    forma watch remove <id|dossier> [--yes]

      --action         compress (défaut), convert, upscale ou un outil (crop, transcribe, vectorize, images-to-pdf…)
      --to             format de conversion (convert) ; le type du format choisit la catégorie
      --ratio          Rogner : proportions du dossier (1:1, 4:5, 3:4, 2:3, 9:16, 16:9, 4:3, 3:2)
      --anchor         Rogner, avec --ratio : partie gardée (center, top, bottom, left, right, smart)
      --format, -f     Transcrire : format des transcriptions (txt, srt, vtt) ; ailleurs, comme --to
      --style          Vectoriser : style (logo, photo, bw)
                       Sans ces quatre options, le dossier suit les réglages de l'outil.
      -r               inclut les sous-dossiers
      -o               sous-dossier des résultats (défaut : Forma) ou dossier absolu
      --same-folder    résultats dans le dossier surveillé lui-même
      --preset         préréglage images, vidéo ou audio (voir forma presets list)
      --existing       traite aussi les fichiers déjà présents
      --window         outils qui assemblent : regroupe les arrivées espacées de moins de N s (défaut 10)
      remove demande confirmation dans un terminal ; ailleurs, --yes est obligatoire.
    """

    static func watch(_ args: [String]) -> Int32 {
        guard let sub = args.first else { print(watchUsage); return 0 }
        let rest = Array(args.dropFirst())
        switch sub {
        case "list", "ls": return watchList(rest)
        case "add": return watchAdd(rest)
        case "remove", "rm": return watchRemove(rest)
        case "help", "--help", "-h": print(watchUsage); return 0
        default:
            fputs("Sous-commande inconnue : \(sub)\n\n\(watchUsage)\n", stderr)
            return 2
        }
    }

    private static func watchJSON(_ value: some Encodable) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        return (try? enc.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    static func watchList(_ args: [String]) -> Int32 {
        let folders = CLIPreferences.load().watchedFolders
        if args.contains("--json") { print(watchJSON(folders)); return 0 }
        if folders.isEmpty { print("Aucun dossier surveillé. Ajoutez-en un avec : forma watch add <dossier>"); return 0 }
        for f in folders {
            let state = !FileManager.default.fileExists(atPath: f.path) ? "introuvable" : f.enabled ? "actif" : "en pause"
            print("\(f.id.uuidString.prefix(8))  \((f.path as NSString).abbreviatingWithTildeInPath)  [\(state)]")
            print("          \(f.summary)")
        }
        return 0
    }

    static func watchAdd(_ args: [String]) -> Int32 {
        var it = args.makeIterator()
        var path: String?
        var folder = WatchedFolder(path: "")
        var o = WatchedFolderOptions()
        var json = false
        var action: WatchAction = .process(.compress)
        var format: FormatDescriptor?
        var formatArg: (flag: String, value: String)?
        var toolValues = WatchToolOptions.CLIValues()
        func fail(_ m: String) -> Int32 { fputs(m + "\n", stderr); return 2 }
        while let a = it.next() {
            switch a {
            case "--action", "-a":
                guard let v = it.next() else { return fail("--action attend une valeur.") }
                if let m = ProcessMode(rawValue: v.lowercased()) { action = .process(m) }
                else if let t = ToolID.resolve(v) ?? ToolID.resolve(v + "s"), t.isWatchable { action = .tool(t) }
                else { return fail("Action inconnue : \(v). Possibles : compress, convert, upscale, " +
                                   ToolID.allCases.filter(\.isWatchable).map(\.cliName).joined(separator: ", ") + ".") }
            case "--to", "-t", "--format", "-f":
                // Read once the action is known: with Transcrire, --format is the transcripts' format.
                guard let v = it.next(), !v.isEmpty else { return fail("\(a) attend un format. Voir `forma formats`.") }
                formatArg = (a, v)
            case "--ratio", "--anchor", "--style":
                guard let v = it.next(), !v.isEmpty else { return fail("\(a) attend une valeur.") }
                switch a {
                case "--ratio": toolValues.ratio = v
                case "--anchor": toolValues.anchor = v
                default: toolValues.style = v
                }
            case "-r", "--recursive": folder.includeSubfolders = true
            case "-o", "--output", "--out":
                guard let v = it.next(), !v.isEmpty else { return fail("-o attend un nom de sous-dossier ou un dossier.") }
                if v.hasPrefix("/") || v.hasPrefix("~") {
                    o.destination = .custom
                    o.customFolder = canonical((v as NSString).expandingTildeInPath).path
                } else {
                    o.destination = .subfolder
                    folder.outputSubfolder = v
                }
            case "--same-folder": o.destination = .sameFolder
            case "--prefix": o.prefix = it.next() ?? ""
            case "--suffix": o.suffix = it.next() ?? ""
            case "--strip": o.removeMetadata = true
            case "--compress": o.compressAfterConvert = true
            case "--preset", "-p":
                guard let v = it.next() else { return fail("--preset attend un identifiant.") }
                guard let p = PresetCatalog.find(v, prefs: CLIPreferences.load()) else { return fail("Préréglage inconnu : \(v). Voir `forma presets list`.") }
                switch p.kind {
                case .image: o.imagePreset = p.id
                case .video: o.videoPreset = p.id
                default: o.audioPreset = p.id
                }
            case "--types", "--kinds":
                let kinds = (it.next() ?? "").split(separator: ",").compactMap { MediaKind(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) }
                guard !kinds.isEmpty else { return fail("--types attend une liste : image,video,audio,document,office.") }
                o.kinds = kinds
            case "--min-size":
                guard let k = it.next().flatMap(ByteSizeText.kilobytes) else { return fail("--min-size attend une taille, par exemple 100KB.") }
                o.minSizeKB = k
            case "--max-size":
                guard let k = it.next().flatMap(ByteSizeText.kilobytes) else { return fail("--max-size attend une taille, par exemple 50MB.") }
                o.maxSizeMB = max(1, Int((Double(k) / 1024).rounded(.up)))
            case "--existing": folder.processExisting = true
            case "--delete-originals": o.deleteOriginals = true
            case "--window":
                guard let s = it.next().flatMap(Double.init), s > 0 else { return fail("--window attend un nombre de secondes.") }
                o.batchWindow = s
            case "--disabled": folder.enabled = false
            case "--json": json = true
            case let v where v.hasPrefix("-"): return fail("Option inconnue : \(v)\n\n\(watchUsage)")
            default:
                guard path == nil else { return fail("Un seul dossier à la fois.") }
                path = a
            }
        }
        if let arg = formatArg {
            if WatchToolOptions.formatIsTranscript(flag: arg.flag, tool: action.tool) { toolValues.format = arg.value }
            else if let f = FormatCatalog.resolve(arg.value) { format = f }
            else if TranscriptFormat(rawValue: arg.value.lowercased()) != nil {
                return fail(action.tool == .transcribe ? "Le format des transcriptions se donne avec --format, pas \(arg.flag)."
                                                       : "\(arg.flag) \(arg.value) s'utilise avec --action transcribe.")
            } else { return fail("Format inconnu. Voir `forma formats`.") }
        }
        do { o.toolOptions = try WatchToolOptions.options(for: action.tool, cli: toolValues) } catch { return fail(error.localizedDescription) }
        guard let path else { return fail("Indiquez le dossier à surveiller.\n\n\(watchUsage)") }
        let url = canonical((path as NSString).expandingTildeInPath)
        guard url.isDirectory else { return fail("« \(path) » n'est pas un dossier.") }
        var prefs = CLIPreferences.load()
        if let clash = WatchedFolderPaths.overlap(url.path, prefs.watchedFolders.map(\.path)) {
            return fail("Ce dossier chevauche « \((clash as NSString).abbreviatingWithTildeInPath) », déjà surveillé.")
        }
        if let format {
            guard action == .process(.convert) || action == .process(.compress) else { return fail("--to ne s'applique qu'à la conversion.") }
            action = .process(.convert)
            switch format.kind {
            case .image: folder.imageTarget = format.id
            case .video: folder.videoTarget = format.id
            case .audio: folder.audioTarget = format.id
            default: folder.officeTarget = format.id
            }
        }
        folder.path = url.path
        folder.options = o
        folder.action = action
        prefs.watchedFolders.append(folder)
        do { try CLIPreferences.saveWatchedFolders(prefs.watchedFolders) } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            return 1
        }
        if json { print(watchJSON(folder)) } else {
            print("✓ \((folder.path as NSString).abbreviatingWithTildeInPath) est surveillé (\(folder.id.uuidString.prefix(8)))")
            print("  \(folder.summary)")
            if PreferencesStore.testFile == nil { print("  Forma doit être ouvert (fenêtre ou barre des menus) pour traiter les fichiers.") }
        }
        return 0
    }

    static func watchRemove(_ args: [String]) -> Int32 {
        let yes = args.contains("--yes") || args.contains("-y")
        guard let target = args.first(where: { !$0.hasPrefix("-") }) else {
            fputs("Indiquez l'identifiant (forma watch list) ou le chemin du dossier.\n", stderr)
            return 2
        }
        var prefs = CLIPreferences.load()
        let typed = (target as NSString).expandingTildeInPath
        let paths: Set<String> = [URL(fileURLWithPath: typed).standardizedFileURL.path, canonical(typed).path]
        let matches = prefs.watchedFolders.filter {
            $0.id.uuidString.caseInsensitiveCompare(target) == .orderedSame
                || (target.count >= 4 && $0.id.uuidString.lowercased().hasPrefix(target.lowercased()))
                || paths.contains($0.path)
        }
        guard matches.count == 1, let folder = matches.first else {
            fputs(matches.isEmpty ? "Aucun dossier surveillé ne correspond à « \(target) ».\n"
                                  : "Plusieurs dossiers correspondent à « \(target) » : donnez un identifiant plus long.\n", stderr)
            return matches.isEmpty ? 1 : 2
        }
        let shown = (folder.path as NSString).abbreviatingWithTildeInPath
        if !yes {
            guard isatty(STDIN_FILENO) != 0 else {
                fputs("Confirmation nécessaire : relancez avec --yes pour ne plus surveiller \(shown).\n", stderr)
                return 2
            }
            print("Ne plus surveiller \(shown) ? Les fichiers déjà créés restent. [o/N] ", terminator: "")
            fflush(stdout)
            let answer = (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            guard ["o", "oui", "y", "yes"].contains(answer) else { print("Rien n'a changé."); return 1 }
        }
        prefs.watchedFolders.removeAll { $0.id == folder.id }
        do { try CLIPreferences.saveWatchedFolders(prefs.watchedFolders) } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            return 1
        }
        print("✓ \(shown) n'est plus surveillé.")
        return 0
    }
}

extension CLI {
    /// The real path, as FSEvents reports it (/tmp → /private/tmp, no symbolic links).
    static func canonical(_ path: String) -> URL {
        let absolute = URL(fileURLWithPath: path).standardizedFileURL.path
        guard let real = realpath(absolute, nil) else { return URL(fileURLWithPath: absolute, isDirectory: true) }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }
}

extension ToolID {
    /// The name of the tool's CLI command (`combine-pdfs`), or its id.
    var cliName: String { cliCommand ?? rawValue }
}

// MARK: - forma presets

/// Built-in presets (images, video, audio) and the ones saved in Réglages › Préréglages (`user:<uuid>`).
enum PresetCatalog {
    struct Entry: Encodable {
        var id: String
        var kind: MediaKind
        var name: String
        var detail: String
        var builtIn: Bool
        var settings: JSONValue?
    }

    static func all(_ prefs: Preferences) -> [Entry] {
        var out: [Entry] = []
        for p in CompressionPreset.allCases where p != .custom {
            out.append(Entry(id: p.rawValue, kind: .image, name: p.label, detail: p.detail, builtIn: true,
                             settings: .object(["quality": .int(p.quality(custom: 80))])))
        }
        for p in VideoPreset.allCases where p != .custom {
            out.append(Entry(id: p.rawValue, kind: .video, name: p.label, detail: p.detail, builtIn: true,
                             settings: p.quality.map { .object(["quality": .int($0)]) }))
        }
        for p in AudioPreset.allCases where p != .custom {
            out.append(Entry(id: p.rawValue, kind: .audio, name: p.label, detail: p.detail, builtIn: true,
                             settings: p.bitrate.map { .object(["bitrateKbps": .int($0)]) }))
        }
        func user<T: Encodable>(_ list: [NamedPreset<T>], _ kind: MediaKind) {
            for p in list {
                let json = (try? JSONEncoder().encode(p.value)).flatMap { try? JSONSerialization.jsonObject(with: $0) }.map(JSONValue.init(any:))
                out.append(Entry(id: "user:" + p.id.uuidString, kind: kind, name: p.name, detail: "Préréglage enregistré", builtIn: false, settings: json))
            }
        }
        user(prefs.imagePresets, .image)
        user(prefs.videoPresets, .video)
        user(prefs.audioPresets, .audio)
        return out
    }

    /// By id (`balanced`, `web-optimized`, `user:…`, the first characters of a saved preset's id) or by name.
    static func find(_ text: String, prefs: Preferences) -> Entry? {
        let list = all(prefs)
        let key = text.lowercased().replacingOccurrences(of: "-", with: "_")
        return list.first { $0.id.lowercased() == key }
            ?? list.first { !$0.builtIn && key.count >= 4 && $0.id.lowercased().dropFirst(5).hasPrefix(key) }
            ?? list.first { $0.name.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }
}

extension CLI {
    static func presets(_ args: [String]) -> Int32 {
        var rest = args
        let sub = rest.first.map { $0.hasPrefix("-") ? "list" : rest.removeFirst() } ?? "list"
        let json = rest.contains("--json")
        let prefs = CLIPreferences.load()
        switch sub {
        case "list", "ls":
            var list = PresetCatalog.all(prefs)
            if let i = rest.firstIndex(where: { $0 == "--kind" || $0 == "-k" }) {
                guard i + 1 < rest.count, let kind = MediaKind(rawValue: rest[i + 1].lowercased()) else {
                    fputs("--kind attend image, video ou audio.\n", stderr)
                    return 2
                }
                list = list.filter { $0.kind == kind }
            }
            if json { print(jsonText(list)); return 0 }
            for kind in [MediaKind.image, .video, .audio] {
                let items = list.filter { $0.kind == kind }
                guard !items.isEmpty else { continue }
                print("\n\(kind.label.uppercased())")
                for e in items {
                    let id = e.builtIn ? e.id : String(e.id.prefix(13))
                    print("  \(id.padding(toLength: 20, withPad: " ", startingAt: 0)) \(e.name) — \(e.detail)")
                }
            }
            return 0
        case "show":
            guard let name = rest.first(where: { !$0.hasPrefix("-") }) else { fputs("forma presets show <id|nom>\n", stderr); return 2 }
            guard let e = PresetCatalog.find(name, prefs: prefs) else {
                fputs("Préréglage inconnu : \(name). Voir `forma presets list`.\n", stderr)
                return 1
            }
            if json { print(jsonText(e)); return 0 }
            print("\(e.name) (\(e.kind.label.lowercased()), \(e.builtIn ? "intégré" : "enregistré"))")
            print("  id      \(e.id)")
            print("  usage   \(e.detail)")
            if let s = e.settings { print("  réglages \(jsonText(s))") }
            return 0
        default:
            fputs("forma presets list [--kind image|video|audio] [--json]\nforma presets show <id|nom> [--json]\n", stderr)
            return 2
        }
    }

    static func jsonText(_ value: some Encodable) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }
}

// MARK: - forma version

extension Tool {
    /// The argument that prints the version.
    var versionFlag: String {
        switch self {
        case .magick, .ffmpeg, .ffprobe, .cwebp, .gif2webp, .mozjpeg: "-version"
        default: "--version"
        }
    }

    /// The version this engine reports, or nil (missing, or no answer within 5 s).
    var installedVersion: String? {
        guard let path else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = [versionFlag]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let deadline = Date().addingTimeInterval(5)
        while p.isRunning, Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return nil }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Self.version(in: text)
    }

    /// The first version number in the first lines that hold one (« ffmpeg version 7.1.1 » → 7.1.1).
    static func version(in text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline).prefix(4) {
            if let r = line.range(of: #"\d+(\.\d+)+(-\d+)?"#, options: .regularExpression) { return String(line[r]) }
        }
        return nil
    }
}

extension CLI {
    static func version(_ args: [String]) -> Int32 {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info["CFBundleVersion"] as? String ?? ""
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let engines = Array(Tool.allCases)
        var versions = [String?](repeating: nil, count: engines.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: engines.count) { i in
            let v = engines[i].installedVersion
            lock.withLock { versions[i] = v }
        }
        if args.contains("--json") {
            var list: [JSONValue] = []
            for (t, v) in zip(engines, versions) {
                var e: [String: JSONValue] = ["id": .string(t.rawValue), "name": .string(t.label), "available": .bool(t.isAvailable),
                                              "purpose": .string(t.purpose)]
                e["path"] = t.path.map(JSONValue.string) ?? .null
                e["source"] = t.source.map { .string($0.rawValue) } ?? .null
                e["version"] = v.map(JSONValue.string) ?? .null
                list.append(.object(e))
            }
            let out: JSONValue = .object([
                "name": .string("forma"), "version": .string(version), "build": .string(build),
                "macOS": .string("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"),
                "engines": .array(list),
            ])
            print(jsonText(out))
            return 0
        }
        print("forma \(version)")
        print("build \(build) · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
        for (t, v) in zip(engines, versions) {
            let state = t.isAvailable ? "\(v ?? "version inconnue") (\(t.source?.label ?? ""))" : "absent (brew install \(t.brewFormula))"
            print("  \(t.label.padding(toLength: 20, withPad: " ", startingAt: 0)) \(state)")
        }
        return 0
    }
}

// MARK: - forma completion

extension CLI {
    static func completion(_ args: [String]) -> Int32 {
        guard let shell = args.first, shell == "zsh" else {
            fputs("forma completion zsh   (à charger avec : source <(forma completion zsh), ou à placer dans un dossier de $fpath sous le nom _forma)\n", stderr)
            return args.isEmpty ? 0 : 2
        }
        print(zshCompletion)
        return 0
    }

    /// Generated from `CLICatalog`: every command, its subcommands and options.
    static var zshCompletion: String {
        let formats = (FormatCatalog.images + FormatCatalog.video + FormatCatalog.audio + FormatCatalog.office).map { $0.ext }
        let presetIDs = (CompressionPreset.allCases.map(\.rawValue) + VideoPreset.allCases.map(\.rawValue) + AudioPreset.allCases.map(\.rawValue))
            .filter { $0 != "custom" }
        return CLICatalog.zshCompletion(formats: Array(Set(formats)).sorted(), presets: presetIDs)
    }
}
