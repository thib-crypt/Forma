import Foundation

/// `forma estimate`: the sizes the Convertir / Compresser tables estimate, without the app (bench and scripts).
/// `--verify` also produces each result in a temporary folder and compares (nothing is written next to the files).
extension CLI {
    static func estimate(_ args: [String]) -> Int32 {
        var rest = args
        var mode: ProcessMode = .compress
        var target: FormatDescriptor?
        var files: [URL] = []
        var json = false, verify = false
        var imageSlots = 3, mediaSlots = 2
        func value() -> String? { rest.isEmpty ? nil : rest.removeFirst() }
        while !rest.isEmpty {
            let a = rest.removeFirst()
            switch a {
            case "--to", "-t":
                guard let v = value(), let f = FormatCatalog.resolve(v) else { fputs("Format inconnu.\n", stderr); return 2 }
                target = f; mode = .convert
            case "--mode":
                guard let v = value(), let m = ProcessMode(rawValue: v), m != .upscale else { return 2 }
                mode = m
            case "--image-slots": imageSlots = max(1, Int(value() ?? "") ?? 3)
            case "--media-slots": mediaSlots = max(1, Int(value() ?? "") ?? 2)
            case "--json": json = true
            case "--verify": verify = true
            case "-i", "--input", "-":
                // `-i <chemin>`, or `-i -` / `-`: one path per line on stdin.
                var io = CLIFileOptions()
                guard let v = a == "-" ? "-" : value() else { fputs("\(a) attend un chemin.\n", stderr); return 2 }
                io.addPath(v)
                files += io.paths.map { URL(fileURLWithPath: $0) }
            default:
                if a.hasPrefix("-") { fputs("Option inconnue : \(a)\n", stderr); return 2 }
                files.append(URL(fileURLWithPath: (a as NSString).expandingTildeInPath))
            }
        }
        if let missing = files.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
            fputs("✗ Introuvable : \(missing.path)\n", stderr); return CLIExitCode.inputMissing.rawValue
        }
        if files.isEmpty { return usageFailure("Aucun fichier.") }
        let inputs = Pipeline.expand(files)
        guard !inputs.isEmpty else { fputs("Aucun fichier compatible.\n", stderr); return CLIExitCode.unsupportedFormat.rawValue }
        let snapshot = PreferencesStore.loadSnapshot().processing
        let tgt = target, m = mode, check = verify
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var rows: [[String: Any]] = []
        let start = Date()

        Task.detached {
            let images = AsyncLimiter(imageSlots), media = AsyncLimiter(mediaSlots)
            await withTaskGroup(of: [String: Any].self) { group in
                for u in inputs {
                    let kind = FileDetection.classify(u).mediaKind
                    let limiter = kind == .video || kind == .audio ? media : images
                    group.addTask {
                        await limiter.run {
                            var row: [String: Any] = ["input": u.path, "inputSize": u.fileSize, "kind": kind?.rawValue ?? "?"]
                            let t = Date()
                            do {
                                let e = try await SizeEstimator.estimate(input: u, mode: m, snapshot: snapshot, format: tgt)
                                row["seconds"] = Date().timeIntervalSince(t)
                                row["doneAt"] = Date().timeIntervalSince(start)
                                if let e { row["estimate"] = e.bytes; row["method"] = e.method.rawValue }
                            } catch { row["error"] = error.localizedDescription }
                            if check, row["estimate"] != nil, let actual = try? await actualSize(u, mode: m, snapshot: snapshot, format: tgt) {
                                row["actual"] = actual
                            }
                            return row
                        }
                    }
                }
                for await r in group { rows.append(r) }
            }
            sem.signal()
        }
        sem.wait()
        let total = Date().timeIntervalSince(start)

        if json {
            let data = (try? JSONSerialization.data(withJSONObject: ["seconds": total, "files": rows], options: [.prettyPrinted, .sortedKeys])) ?? Data()
            print(String(decoding: data, as: UTF8.self))
            return 0
        }
        var errors: [Double] = []
        for r in rows.sorted(by: { ($0["doneAt"] as? Double ?? 0) < ($1["doneAt"] as? Double ?? 0) }) {
            let name = URL(fileURLWithPath: r["input"] as? String ?? "").lastPathComponent
            let size = (r["inputSize"] as? Int64) ?? 0
            var line = "\(name.padding(toLength: 34, withPad: " ", startingAt: 0)) \(size.formattedBytes.padding(toLength: 9, withPad: " ", startingAt: 0))"
            if let e = r["estimate"] as? Int64 {
                line += " ≈ \(e.formattedBytes.padding(toLength: 9, withPad: " ", startingAt: 0))"
                line += String(format: " %5.2f s (à %5.2f s)", r["seconds"] as? Double ?? 0, r["doneAt"] as? Double ?? 0)
                if let a = r["actual"] as? Int64, a > 0 {
                    let err = Double(e - a) / Double(a)
                    errors.append(abs(err))
                    line += String(format: "  réel %@  écart %+.0f %%", a.formattedBytes, err * 100)
                }
            } else if let err = r["error"] as? String {
                line += " ✗ \(err)"
            } else {
                line += " — (pas d'estimation)"
            }
            print(line)
        }
        let imageDone = rows.filter { $0["kind"] as? String == MediaKind.image.rawValue }.compactMap { $0["doneAt"] as? Double }.max() ?? 0
        print(String(format: "\n%d fichiers · images estimées en %.2f s · tout en %.2f s", rows.count, imageDone, total))
        if !errors.isEmpty {
            let sorted = errors.sorted()
            print(String(format: "écart absolu : médiane %.0f %% · moyenne %.0f %% · max %.0f %%",
                         sorted[sorted.count / 2] * 100, errors.reduce(0, +) / Double(errors.count) * 100, sorted.last! * 100))
        }
        return 0
    }

    /// The real result's size: the result is written to the system's temp folder, measured, then deleted.
    private static func actualSize(_ input: URL, mode: ProcessMode, snapshot: ProcessingSnapshot, format override: FormatDescriptor?) async throws -> Int64? {
        let cls = FileDetection.classify(input)
        guard let kind = cls.mediaKind, let format = override ?? snapshot.target(for: input, kind: kind, mode: mode) else { return nil }
        let compress = mode == .compress || (mode == .convert && snapshot.compressWhileConverting)
        let dir = SizeEstimator.scratch.appendingPathComponent("verify-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        switch kind {
        case .image:
            let job = ImageEngine.Job(input: input, inputClass: cls, format: format, settings: snapshot.resolvedImage, mode: mode, compress: compress, near: dir)
            let produced = try await ImageEngine.process(job, progress: { _ in })
            defer { produced.forEach { try? FileManager.default.removeItem(at: $0.url) } }
            return produced.reduce(Int64(0)) { $0 + $1.url.fileSize }
        case .video, .audio:
            let job = MediaEngine.Job(input: input, inputKind: kind, format: format, video: snapshot.video, audio: snapshot.audio,
                                      image: snapshot.resolvedImage, mode: mode, compress: compress, near: dir)
            let out = try await MediaEngine.process(job, progress: { _ in })
            defer { try? FileManager.default.removeItem(at: out) }
            return out.fileSize
        default:
            return nil
        }
    }
}
