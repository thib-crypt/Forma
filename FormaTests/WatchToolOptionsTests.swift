import Foundation
import Testing

@Suite("Dossiers surveillés · outils et options")
struct WatchToolOptionsTests {
    @Test("Les outils de fichiers se surveillent, pas les pages d'un PDF ni les liens")
    func watchable() {
        let expected: Set<ToolID> = [.crop, .removeBackground, .vectorize, .appIcons, .transcribe, .combineVideos, .mergeAudio,
                                     .splitChapters, .slideshow, .combinePDFs, .splitPDF, .imagesToPDF]
        #expect(Set(ToolID.allCases.filter(\.isWatchable)) == expected)
        #expect(!ToolID.organizePages.isWatchable)
        #expect(!ToolID.videoDownload.isWatchable)
        #expect(!ToolID.convert.isWatchable)
    }

    @Test("Proportions de Rogner : passe l'outil en « Proportions », « Celles de l'outil » rend tout")
    func cropRatio() {
        let o = WatchToolOptions.settingCropRatio("4:5", in: nil)
        #expect(o?["ratio"] == .string("4:5"))
        #expect(o?["mode"] == .string("aspectRatio"))
        #expect(WatchToolOptions.anchorApplies(o))
        let anchored = WatchToolOptions.setting("anchor", "top", in: o)
        #expect(anchored?["anchor"] == .string("top"))
        #expect(WatchToolOptions.settingCropRatio("", in: anchored) == nil)
        #expect(WatchToolOptions.settingCropRatio("pas un ratio", in: ["quality": .int(80)]) == ["quality": .int(80)])
        #expect(!WatchToolOptions.anchorApplies(nil))
        #expect(WatchToolOptions.cropRatios.allSatisfy { AspectRatio($0) != nil })
    }

    @Test("Une option à « celle de l'outil » est retirée ; rien de propre : nil")
    func settingText() {
        let o = WatchToolOptions.setting("format", "srt", in: nil)
        #expect(o == ["format": .string("srt")])
        #expect(WatchToolOptions.setting("format", "", in: o) == nil)
        #expect(WatchToolOptions.setting("style", nil, in: ["format": .string("vtt")]) == ["format": .string("vtt")])
    }

    @Test("Les clés montrées existent dans les options des outils")
    func keysExist() throws {
        func keys<T: Encodable>(_ v: T) throws -> Set<String> {
            let data = try JSONEncoder().encode(v)
            return Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys)
        }
        #expect(Set(WatchToolOptions.keys(for: .crop)).isSubset(of: try keys(CropOptions())))
        #expect(Set(WatchToolOptions.keys(for: .vectorize)).isSubset(of: try keys(VectorizeOptions())))
        #expect(WatchToolOptions.keys(for: .transcribe) == ["format"])
        #expect(WatchToolOptions.keys(for: .convert).isEmpty)
    }

    // MARK: forma watch add

    typealias CLI = WatchToolOptions.CLIValues

    func problem(_ tool: ToolID?, _ v: CLI) -> String? {
        do { _ = try WatchToolOptions.options(for: tool, cli: v); return nil } catch { return error.localizedDescription }
    }

    @Test("watch add, Rogner : mêmes valeurs que l'éditeur du dossier")
    func cliCrop() throws {
        // A ratio alone: the editor's result (« Proportions », the tool's anchor).
        #expect(try WatchToolOptions.options(for: .crop, cli: CLI(ratio: "4:5")) == WatchToolOptions.settingCropRatio("4:5", in: nil))
        // With an anchor, written as the editor writes it.
        let anchored = try WatchToolOptions.options(for: .crop, cli: CLI(ratio: "16x9", anchor: "Haut"))
        #expect(anchored == ["ratio": .string("16:9"), "mode": .string("aspectRatio"), "anchor": .string("top")])
        #expect(anchored == WatchToolOptions.setting("anchor", "top", in: WatchToolOptions.settingCropRatio("16:9", in: nil)))
        // Spellings of `forma crop --anchor`.
        for (text, anchor) in [("center", CropAnchor.center), ("centre", .center), ("middle", .center), ("bas", .bottom),
                               ("gauche", .left), ("droite", .right), ("smart", .smart), ("auto", .smart), ("intelligent", .smart)] {
            #expect(WatchToolOptions.cropAnchor(cli: text) == anchor, "\(text)")
        }
        #expect(WatchToolOptions.cropAnchor(cli: "milieu") == nil)
        // Only the ratios the editor offers, an anchor only with a ratio.
        #expect(problem(.crop, CLI(ratio: "21:9"))?.contains("1:1, 4:5") == true)
        #expect(problem(.crop, CLI(ratio: "carré")) != nil)
        #expect(problem(.crop, CLI(anchor: "top")) == "--anchor s'utilise avec --ratio.")
        #expect(problem(.crop, CLI(ratio: "1:1", anchor: "nord")) != nil)
        #expect(WatchToolOptions.cropRatios.allSatisfy { (try? WatchToolOptions.options(for: .crop, cli: CLI(ratio: $0))) != nil })
    }

    @Test("watch add, Transcrire et Vectoriser : format et style")
    func cliTranscribeVectorize() throws {
        #expect(try WatchToolOptions.options(for: .transcribe, cli: CLI(format: "SRT")) == ["format": .string("srt")])
        #expect(problem(.transcribe, CLI(format: "docx")) == "--format attend txt, srt ou vtt.")
        #expect(try WatchToolOptions.options(for: .vectorize, cli: CLI(style: "bw")) == ["style": .string("blackWhite")])
        #expect(try WatchToolOptions.options(for: .vectorize, cli: CLI(style: "logo")) == ["style": .string("logo")])
        #expect(problem(.vectorize, CLI(style: "aquarelle")) == "--style attend logo, photo ou bw.")
        // The stored values are those the tools read.
        #expect(TranscriptFormat(rawValue: "srt") == .srt && VectorizeStyle(rawValue: "blackWhite") == .blackWhite)
    }

    @Test("watch add : rien de donné, celles de l'outil ; une option d'un autre outil est refusée")
    func cliDefaultsAndOwners() throws {
        let tools: [ToolID?] = [.crop, .transcribe, .vectorize, .imagesToPDF, nil]
        for tool in tools {
            #expect(try WatchToolOptions.options(for: tool, cli: CLI()) == nil)
        }
        #expect(problem(nil, CLI(ratio: "1:1")) == "--ratio s'utilise avec --action crop.")
        #expect(problem(.vectorize, CLI(ratio: "1:1")) == "--ratio s'utilise avec --action crop.")
        #expect(problem(.crop, CLI(style: "logo")) == "--style s'utilise avec --action vectorize.")
        #expect(problem(.crop, CLI(format: "srt")) == "--format s'utilise avec --action transcribe.")
        // --format is the transcripts' format only with Transcrire; elsewhere it stays the conversion format.
        #expect(WatchToolOptions.formatIsTranscript(flag: "--format", tool: .transcribe))
        #expect(WatchToolOptions.formatIsTranscript(flag: "-f", tool: .transcribe))
        #expect(!WatchToolOptions.formatIsTranscript(flag: "--to", tool: .transcribe))
        #expect(!WatchToolOptions.formatIsTranscript(flag: "--format", tool: nil))
        #expect(!WatchToolOptions.formatIsTranscript(flag: "--format", tool: .crop))
    }

    @Test("Résumé d'un dossier : ses propres options, rien quand il suit l'outil")
    func summary() {
        let crop = WatchToolOptions.setting("anchor", "top", in: WatchToolOptions.settingCropRatio("16:9", in: nil))
        #expect(WatchToolOptions.summary(for: .crop, crop) == ["16:9 (haut)"])
        #expect(WatchToolOptions.summary(for: .crop, WatchToolOptions.settingCropRatio("1:1", in: nil)) == ["1:1"])
        #expect(WatchToolOptions.summary(for: .transcribe, ["format": .string("vtt")]) == ["VTT"])
        #expect(WatchToolOptions.summary(for: .vectorize, ["style": .string("blackWhite")]) == ["style noir et blanc"])
        #expect(WatchToolOptions.summary(for: .crop, nil).isEmpty)
        #expect(WatchToolOptions.summary(for: .vectorize, ["style": .string("inconnu")]).isEmpty)
        #expect(WatchToolOptions.summary(for: .imagesToPDF, ["pageSize": .string("a4")]).isEmpty)
    }

    @Test("Aide et complétion de watch add : les options des outils")
    func catalog() throws {
        let add = try #require(CLICatalog.command("watch")?.subcommands.first { $0.name == "add" })
        let names = Set(add.options.flatMap(\.names))
        #expect(names.isSuperset(of: ["--ratio", "--anchor", "--format", "-f", "--style"]))
        let help = try #require(CLICatalog.help("watch", sub: "add"))
        #expect(help.contains("--ratio <1:1|4:5|3:4|2:3|9:16|16:9|4:3|3:2>"))
        #expect(help.contains("--anchor <center|top|bottom|left|right|smart>"))
        #expect(help.contains("--format, -f <txt|srt|vtt>"))
        #expect(help.contains("--style <logo|photo|bw>"))
        let script = CLICatalog.zshCompletion(formats: ["jpg"], presets: [])
        #expect(script.contains("'--style[Vectoriser   style]:valeur:(logo photo bw)'"))
        #expect(script.contains("{--format,-f}'[Transcrire"))
        #expect(script.contains("'--anchor[Rogner, avec --ratio   partie gardée]:valeur:(center top bottom left right smart)'"))
    }
}
