import Foundation
import Testing

@Suite("CLI · contrat pour les scripts")
struct CLIContractTests {
    // MARK: Codes de sortie

    @Test("Table des codes : valeurs, noms uniques, pas de 3")
    func exitCodes() {
        let expected: [CLIExitCode: Int32] = [.ok: 0, .generic: 1, .usage: 2, .inputMissing: 4, .unsupportedFormat: 5,
                                              .serverUnreachable: 6, .cancelled: 7, .ioFailure: 8, .partialSuccess: 9,
                                              .toolMissing: 10, .corruptInput: 11, .modelMissing: 12]
        #expect(CLIExitCode.allCases.count == expected.count)
        for c in CLIExitCode.allCases { #expect(c.rawValue == expected[c]) }
        #expect(CLIExitCode(rawValue: 3) == nil)
        #expect(Set(CLIExitCode.allCases.map(\.name)).count == CLIExitCode.allCases.count)
        #expect(CLIExitCode.allCases.allSatisfy { !$0.label.isEmpty })
    }

    @Test("Code d'un lot : rien de raté, en partie, tout raté")
    func batchCode() {
        #expect(CLIExitCode.batch(succeeded: 3, failed: 0) == .ok)
        #expect(CLIExitCode.batch(succeeded: 0, failed: 0) == .ok)
        #expect(CLIExitCode.batch(succeeded: 2, failed: 1, failure: .corruptInput) == .partialSuccess)
        #expect(CLIExitCode.batch(succeeded: 0, failed: 2, failure: .toolMissing) == .toolMissing)
        #expect(CLIExitCode.batch(succeeded: 0, failed: 1, failure: .ok) == .generic)
    }

    @Test("Erreurs de Foundation : fichier absent, disque, réseau, arrêt")
    func classify() {
        #expect(CLIExitCode.classify(foundation: CocoaError(.fileNoSuchFile)) == .inputMissing)
        #expect(CLIExitCode.classify(foundation: CocoaError(.fileReadCorruptFile)) == .corruptInput)
        #expect(CLIExitCode.classify(foundation: CocoaError(.fileWriteOutOfSpace)) == .ioFailure)
        #expect(CLIExitCode.classify(foundation: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))) == .ioFailure)
        #expect(CLIExitCode.classify(foundation: URLError(.notConnectedToInternet)) == .serverUnreachable)
        #expect(CLIExitCode.classify(foundation: CancellationError()) == .cancelled)
        #expect(CLIExitCode.classify(foundation: NSError(domain: "autre", code: 1)) == nil)
    }

    // MARK: Mode de sortie

    @Test("Terminal : texte ; pipe : NDJSON ; --text, --json, --quiet et FORMA_OUTPUT l'emportent")
    func outputMode() {
        func mode(json: Bool = false, ndjson: Bool = false, text: Bool = false, quiet: Bool = false, tty: Bool, env: [String: String] = [:]) -> CLIOutputMode {
            CLIOutputMode.resolve(json: json, ndjson: ndjson, text: text, quiet: quiet, stdoutIsTerminal: tty, environment: env)
        }
        #expect(mode(tty: true) == .text)
        #expect(mode(tty: false) == .ndjson)
        #expect(mode(text: true, tty: false) == .text)
        #expect(mode(quiet: true, tty: false) == .text)
        #expect(mode(json: true, tty: false) == .json)
        #expect(mode(json: true, text: true, tty: true) == .json)
        #expect(mode(ndjson: true, tty: true) == .ndjson)
        #expect(mode(tty: false, env: ["FORMA_OUTPUT": "text"]) == .text)
        #expect(mode(tty: true, env: ["FORMA_OUTPUT": "ndjson"]) == .ndjson)
        #expect(mode(tty: false, env: ["FORMA_OUTPUT": "n'importe quoi"]) == .ndjson)
    }

    // MARK: Événements NDJSON

    private func decode(_ line: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
    }

    @Test("Un événement = une ligne JSON, « event » en tête")
    func eventLine() {
        let e = CLIEvent.done(input: "/tmp/a b/photo.jpg", outputs: [CLIEventOutput(path: "/tmp/out/photo.webp", size: 1234)],
                              seconds: 0.1, extra: ["note": .string("ligne 1\nligne 2")])
        let line = e.jsonLine
        #expect(!line.contains("\n"))
        #expect(line.hasPrefix("{\"event\":\"done\","))
        #expect(line.contains("\"seconds\":0.1"))
        #expect(line.contains("/tmp/out/photo.webp"))
        let d = decode(line)
        #expect(d["event"] as? String == "done")
        #expect(d["input"] as? String == "/tmp/a b/photo.jpg")
        #expect((d["outputs"] as? [[String: Any]])?.first?["size"] as? Int == 1234)
        #expect(d["note"] as? String == "ligne 1\nligne 2")
    }

    @Test("Fin de lot : produced, failed, skipped, code")
    func completedEvent() {
        let d = decode(CLIEvent.completed(produced: 3, failed: 1, skipped: 2, seconds: 1.234, code: .partialSuccess).jsonLine)
        #expect(d["event"] as? String == "completed")
        #expect(d["produced"] as? Int == 3)
        #expect(d["failed"] as? Int == 1)
        #expect(d["skipped"] as? Int == 2)
        #expect(d["exitCode"] as? Int == 9)
        #expect(d["codeName"] as? String == "partial-success")
        #expect(d["seconds"] as? Double == 1.23)
    }

    @Test("Début, progression bornée, échec avec son code, avertissement")
    func otherEvents() {
        #expect(decode(CLIEvent.start(command: "convert", inputs: 4).jsonLine)["inputs"] as? Int == 4)
        #expect(decode(CLIEvent.progress(input: nil, fraction: 1.7).jsonLine)["fraction"] as? Double == 1)
        #expect(decode(CLIEvent.progress(input: nil, fraction: 0.4567).jsonLine)["fraction"] as? Double == 0.457)
        let f = decode(CLIEvent.failed(input: "/x.jpg", error: "abîmé", code: .corruptInput).jsonLine)
        #expect(f["code"] as? Int == 11)
        #expect(f["codeName"] as? String == "corrupt-input")
        #expect(CLIEvent.warning("attention").jsonLine == "{\"event\":\"warning\",\"message\":\"attention\"}")
    }

    // MARK: Entrées

    @Test("-i - : un chemin par ligne, lignes vides et CR ignorés, espaces gardés, ~ développé")
    func stdinPaths() {
        let list = CLIPaths.parseList("/a/photo 1.jpg\n\n  \n/b/c.png\r\n~/d.pdf\n")
        #expect(list.count == 3)
        #expect(list[0] == "/a/photo 1.jpg")
        #expect(list[1] == "/b/c.png")
        #expect(list[2] == NSHomeDirectory() + "/d.pdf")
        #expect(CLIPaths.parseList("/a\0/b c\0") == ["/a", "/b c"])
        #expect(CLIPaths.parseList("").isEmpty)
    }

    @Test("Arborescence gardée sous -o : dossier relatif au dossier donné")
    func relativeFolder() {
        #expect(CLIPaths.relativeFolder(of: "/in/a/b/x.jpg", under: "/in") == "a/b")
        #expect(CLIPaths.relativeFolder(of: "/in/x.jpg", under: "/in/") == "")
        #expect(CLIPaths.relativeFolder(of: "/other/x.jpg", under: "/in") == nil)
        #expect(CLIPaths.relativeFolder(of: "/inbox/x.jpg", under: "/in") == nil)
    }

    // MARK: Collisions

    @Test("Deux entrées, un même résultat : repérées, sans tenir compte de la casse")
    func collisionGroups() {
        let planned = ["/o/photo.webp", "/o/autre.webp", "/o/Photo.webp", "/o/x/photo.webp", "/o/photo.webp"]
        #expect(OutputCollisions.groups(planned) == [[0, 2, 4]])
        #expect(OutputCollisions.groups(["/o/a.png", "/o/b.png"]).isEmpty)
    }

    @Test("Les suivantes sont numérotées, sans prendre un nom déjà prévu")
    func collisionSuffixes() {
        #expect(OutputCollisions.suffixes(["/o/a.png", "/o/b.png"]) == ["", ""])
        #expect(OutputCollisions.suffixes(["/o/a.png", "/o/a.png", "/o/a.png"]) == ["", " 2", " 3"])
        // `a 2.png` is already the name of another input's result: the copy takes 3.
        #expect(OutputCollisions.suffixes(["/o/a.png", "/o/a 2.png", "/o/a.png"]) == ["", "", " 3"])
        #expect(OutputCollisions.suffixes(["/o/dossier", "/o/dossier"]) == ["", " 2"])
    }

    // MARK: Métadonnées et résolution

    @Test("--keep / --strip : catégories et leurs autres noms")
    func metadataCategories() {
        #expect(CLIMetadataFlags.categories("gps,camera") == [.location, .camera])
        #expect(CLIMetadataFlags.categories("icc date serial thumbnail orientation copyright") ==
                [.colorProfile, .dateTime, .identifiers, .thumbnail, .orientation, .copyright])
        #expect(CLIMetadataFlags.categories("gps,camra") == nil)
        #expect(CLIMetadataFlags.unknownWord("gps,camra") == "camra")
        #expect(CLIMetadataFlags.categories("") == nil)
        #expect(CLICatalog.metadataCategories.allSatisfy { CLIMetadataFlags.category($0) != nil })
        #expect(Set(CLICatalog.metadataCategories.compactMap(CLIMetadataFlags.category)) == Set(MetadataCategory.allCases))
    }

    @Test("--keep seul, --strip seul, les deux")
    func metadataKept() {
        let all = Set(MetadataCategory.allCases)
        #expect(CLIMetadataFlags.kept(keep: [.camera], strip: nil) == [.camera])
        #expect(CLIMetadataFlags.kept(keep: nil, strip: [.location]) == all.subtracting([.location]))
        #expect(CLIMetadataFlags.kept(keep: [.camera, .location], strip: [.location]) == [.camera])
        #expect(CLIMetadataFlags.mode("stripall") == .stripAll)
        #expect(CLIMetadataFlags.mode("essential") == .keepEssential)
        #expect(CLIMetadataFlags.mode("keep-all") == .keepAll)
        #expect(CLIMetadataFlags.mode("tout-sauf") == nil)
    }

    @Test("--resolution : 4k à 360p, original")
    func resolution() {
        #expect(CLIVideoResolution.height("4k") == 2160)
        #expect(CLIVideoResolution.height("1440p") == 1440)
        #expect(CLIVideoResolution.height("1080") == 1080)
        #expect(CLIVideoResolution.height("720P") == 720)
        #expect(CLIVideoResolution.height("480p") == 480)
        #expect(CLIVideoResolution.height("360p") == 360)
        #expect(CLIVideoResolution.height("original") == 0)
        #expect(CLIVideoResolution.height("999p") == nil)
        #expect(CLIVideoResolution.choices.allSatisfy { CLIVideoResolution.height($0) != nil })
    }

    // MARK: Catalogue, aide, complétion

    @Test("Chaque outil a sa commande, une seule fois")
    func catalogCoversTools() {
        let names = CLICatalog.commands.map(\.name)
        #expect(Set(names).count == names.count)
        for t in ToolID.allCases {
            guard let c = t.cliCommand else { Issue.record("\(t) sans commande"); continue }
            #expect(names.contains(c), "\(c) manque au catalogue")
            #expect(ToolID.resolve(c) == t)
        }
        for c in ["optimize", "run", "request", "drop", "history", "undo", "estimate", "watch", "presets", "finder", "completion"] {
            #expect(names.contains(c))
        }
    }

    @Test("--pattern seulement là où chaque entrée donne son résultat")
    func patternWhereItMakesSense() {
        for c in CLICatalog.commands {
            let has = c.options.contains { $0.names.contains("--pattern") }
            let tool = ToolID.allCases.first { $0.cliCommand == c.name }
            if let tool { #expect(has == tool.takesNamePattern, "\(c.name)") } else { #expect(!has, "\(c.name)") }
        }
    }

    @Test("Complétion zsh : toutes les commandes, sous-commandes et options")
    func zshCompletion() {
        let script = CLICatalog.zshCompletion(formats: ["jpg", "webp"], presets: ["balanced"])
        #expect(script.hasPrefix("#compdef forma"))
        for c in CLICatalog.commands {
            #expect(script.contains("\n    \(c.name))\n"), "\(c.name) manque")
            #expect(script.contains("'\(c.name):"), "\(c.name) n'est pas décrite")
        }
        #expect(script.contains("--pattern"))
        #expect(script.contains("--ndjson"))
        #expect(script.contains("(jpg webp)"))
        #expect(script.contains("add)") && script.contains("remove)"))
        #expect(!script.contains("''"))
    }

    @Test("Aide générée : usage, options, codes de sortie pour les commandes de fichiers")
    func generatedHelp() {
        let undo = CLICatalog.help("undo")
        #expect(undo?.contains("forma undo") == true)
        #expect(undo?.contains("--last") == true)
        #expect(CLICatalog.help("convert")?.contains("Codes de sortie") == true)
        #expect(CLICatalog.help("drop", sub: "rm")?.hasPrefix("forma drop rm") == true)
        #expect(CLICatalog.help("inconnue") == nil)
        #expect(CLICatalog.commonHelp(for: "crop").contains("--pattern"))
        #expect(!CLICatalog.commonHelp(for: "combine-pdfs").contains("--pattern"))
    }

    @Test("--help ou -h après une commande : l'aide, rien d'autre")
    func helpIntercepted() {
        #expect(CLIHelp.wantsHelp("undo", ["--help"]))
        #expect(CLIHelp.wantsHelp("drop", ["rm", "-h"]))
        #expect(CLIHelp.wantsHelp("watch", ["remove", "/tmp/x", "--help"]))
        #expect(CLIHelp.wantsHelp("history", ["-h"]))
        #expect(!CLIHelp.wantsHelp("undo", []))
        #expect(!CLIHelp.wantsHelp("convert", ["a.jpg", "--to", "webp"]))
        #expect(!CLIHelp.wantsHelp("help", ["-h"]))
    }
}
