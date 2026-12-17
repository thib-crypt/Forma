import Foundation

// Every `forma` command with its options, in one table (Foundation only, tested). The zsh completion is generated from
// it; the parsers stay in Forma/CLI. A new command or option goes here too, so that the completion keeps up.

extension ToolID {
    /// The tool's own command (`remove-background`), nil for the window-only ones.
    var cliCommand: String? {
        switch self {
        case .convert: "convert"
        case .compress: "compress"
        case .crop: "crop"
        case .transcribe: "transcribe"
        case .removeBackground: "remove-background"
        case .upscale: "upscale"
        case .vectorize: "vectorize"
        case .appIcons: "app-icons"
        case .combineVideos: "combine-videos"
        case .slideshow: "slideshow"
        case .videoDownload: "download"
        case .mergeAudio: "merge-audio"
        case .splitChapters: "split-chapters"
        case .combinePDFs: "combine-pdfs"
        case .splitPDF: "split-pdf"
        case .organizePages: "organize-pages"
        case .imagesToPDF: "images-to-pdf"
        }
    }

    /// The tools whose results are named after one input each: `--pattern` applies to them.
    var takesNamePattern: Bool { [.convert, .compress, .upscale, .crop, .removeBackground, .vectorize, .transcribe].contains(self) }

    /// Base name and extension of the result a per-file tool writes for `input` with these options (the first one
    /// for the tools that write several), to find two inputs of a batch that would get the same name. nil for the
    /// tools that make one file of several, and the ones named after what they read inside the file.
    func plannedResult(for input: URL, options: [String: JSONValue] = [:]) -> (base: String, ext: String)? {
        switch self {
        case .crop: (ToolNaming.cropped(input), ToolNaming.croppedExtension(input))
        case .removeBackground: (ToolNaming.cutout(input), options["format"]?.stringValue ?? CutoutFormat.png.ext)
        case .vectorize: (ToolNaming.vectorized(input), "svg")
        case .appIcons: (ToolNaming.appIconsFolder(input), "")
        case .transcribe: (ToolNaming.base(input), options["format"]?.stringValue ?? TranscriptFormat.txt.ext)
        case .splitPDF: (ToolNaming.base(input), "pdf")
        default: nil
        }
    }
}

/// One option of a command.
struct CLIOptionSpec: Sendable {
    enum Value: Sendable {
        case flag
        case text(String)
        case choices([String])
        case file
        case folder
        /// Output formats (filled by the caller from the format catalog).
        case format
        /// Preset ids (filled by the caller).
        case preset
    }
    var names: [String]
    var help: String
    var value: Value = .flag
    /// May be given several times (`-i a -i b`).
    var repeats = false

    init(_ names: [String], _ help: String, _ value: Value = .flag, repeats: Bool = false) {
        self.names = names; self.help = help; self.value = value; self.repeats = repeats
    }
}

/// One command (or subcommand).
struct CLICommandSpec: Sendable {
    enum Operands: Sendable {
        case none
        case files
        case folder
        case links
        case words(String, [String])
    }
    var name: String
    var help: String
    var options: [CLIOptionSpec] = []
    var operands: Operands = .files
    var subcommands: [CLICommandSpec] = []
}

enum CLICatalog {
    // MARK: Shared groups

    /// Options of every command that reads files and writes results.
    static let io: [CLIOptionSpec] = [
        CLIOptionSpec(["-i", "--input"], "fichier ou dossier à traiter, - pour lire les chemins sur l'entrée", .file, repeats: true),
        CLIOptionSpec(["-o", "--out", "--output"], "dossier (ou fichier) de sortie ; un dossier en entrée y garde son arborescence", .folder),
        CLIOptionSpec(["--overwrite"], "remplace un fichier existant (il part à la Corbeille)"),
        CLIOptionSpec(["--json"], "un document JSON à la fin"),
        CLIOptionSpec(["--ndjson"], "un événement JSON par ligne, même dans un terminal"),
        CLIOptionSpec(["--text"], "du texte, même quand la sortie est redirigée"),
        CLIOptionSpec(["--quiet"], "n'affiche que les erreurs"),
        CLIOptionSpec(["--origin"], "origine notée dans l'historique", .choices(["cli", "copia", "ledge", "shortcut"])),
        CLIOptionSpec(["-h", "--help"], "aide de la commande"),
    ]

    static let pattern = CLIOptionSpec(["--pattern"], "motif des noms : {original} {date} {sequence:3}…", .text("motif"))

    static let metadata: [CLIOptionSpec] = [
        CLIOptionSpec(["--strip", "--strip-metadata"], "retire les métadonnées (toutes, ou les catégories données)"),
        CLIOptionSpec(["--keep"], "ne garde que ces catégories", .text("catégories")),
        CLIOptionSpec(["--keep-metadata"], "garde toutes les métadonnées"),
        CLIOptionSpec(["--metadata"], "préréglage des métadonnées", .choices(["stripall", "essential", "keepall"])),
        CLIOptionSpec(["--copyright"], "mention de copyright écrite dans chaque image", .text("texte")),
        CLIOptionSpec(["--artist"], "auteur", .text("nom")),
        CLIOptionSpec(["--credit"], "ligne de crédit", .text("texte")),
        CLIOptionSpec(["--contact"], "contact ou adresse web", .text("contact")),
    ]

    static let metadataCategories = ["location", "camera", "date", "copyright", "icc", "orientation", "serial", "thumbnail"]

    static let pipeline: [CLIOptionSpec] = [
        CLIOptionSpec(["-q", "--quality"], "qualité 1-100", .text("qualité")),
        CLIOptionSpec(["-p", "--preset"], "préréglage", .preset),
        CLIOptionSpec(["--target-size"], "poids visé, ex. 500KB", .text("taille")),
        CLIOptionSpec(["-r", "--resize"], "redimensionner : LxH, L ou N%", .text("taille")),
        CLIOptionSpec(["--replace"], "remplace les originaux (compression)"),
        CLIOptionSpec(["--codec"], "codec vidéo", .choices(["h264", "hevc", "av1", "vp9", "prores"])),
        CLIOptionSpec(["--resolution"], "hauteur maximale de la vidéo", .choices(CLIVideoResolution.choices)),
        CLIOptionSpec(["--no-hw"], "sans l'encodeur matériel"),
        CLIOptionSpec(["--drop"], "envoie chaque résultat sur Drop"),
        CLIOptionSpec(["--expiry"], "durée du lien Drop", .choices(["1h", "1d", "7d", "30d", "never"])),
        CLIOptionSpec(["--direct"], "lien Drop direct"),
    ]

    // MARK: Commands

    static var commands: [CLICommandSpec] {
        let fileIO = io
        return [
            CLICommandSpec(name: "convert", help: "convertit des fichiers",
                           options: [CLIOptionSpec(["-t", "--to"], "format de sortie", .format)] + pipeline + metadata + fileIO + [pattern]),
            CLICommandSpec(name: "compress", help: "compresse des fichiers", options: pipeline + metadata + fileIO + [pattern]),
            CLICommandSpec(name: "upscale", help: "agrandit des images ×2 ou ×4",
                           options: [CLIOptionSpec(["--factor", "--scale"], "facteur", .choices(["2", "4"])),
                                     CLIOptionSpec(["-t", "--to"], "format de sortie", .format)] + metadata + fileIO + [pattern]),
            CLICommandSpec(name: "crop", help: "rogne des images ou des PDF",
                           options: [CLIOptionSpec(["--top"], "marge du haut", .text("px ou mm")),
                                     CLIOptionSpec(["--bottom"], "marge du bas", .text("px ou mm")),
                                     CLIOptionSpec(["--left"], "marge de gauche", .text("px ou mm")),
                                     CLIOptionSpec(["--right"], "marge de droite", .text("px ou mm")),
                                     CLIOptionSpec(["--margins"], "les quatre marges", .text("px ou mm")),
                                     CLIOptionSpec(["--auto-trim"], "coupe les bords vides"),
                                     CLIOptionSpec(["--fuzz"], "tolérance des bords en %", .text("0-50")),
                                     CLIOptionSpec(["--ratio"], "proportions L:H", .choices(["1:1", "4:5", "3:4", "2:3", "9:16", "16:9", "4:3", "3:2"])),
                                     CLIOptionSpec(["--anchor"], "partie gardée", .choices(["center", "top", "bottom", "left", "right", "smart"]))]
                           + fileIO + [pattern]),
            CLICommandSpec(name: "remove-background", help: "supprime l'arrière-plan",
                           options: [CLIOptionSpec(["--crop"], "recadre au sujet"),
                                     CLIOptionSpec(["--background"], "couleur de fond", .text("#RRGGBB")),
                                     CLIOptionSpec(["--format"], "format", .choices(["png", "heic"]))] + fileIO + [pattern]),
            CLICommandSpec(name: "vectorize", help: "vectorise des images en SVG",
                           options: [CLIOptionSpec(["--style"], "style de tracé", .choices(["logo", "photo", "bw"]))] + fileIO + [pattern]),
            CLICommandSpec(name: "app-icons", help: "crée des icônes d'app",
                           options: [CLIOptionSpec(["--macos"], "AppIcon.icns"), CLIOptionSpec(["--windows"], "AppIcon.ico"),
                                     CLIOptionSpec(["--ios"], "AppIcon.appiconset"),
                                     CLIOptionSpec(["--shape"], "forme", .choices(["none", "continuous"]))] + fileIO),
            CLICommandSpec(name: "transcribe", help: "transcrit de l'audio ou de la vidéo",
                           options: [CLIOptionSpec(["-l", "--language"], "langue", .text("auto, fr, en…")),
                                     CLIOptionSpec(["-f", "--format"], "format", .choices(["txt", "srt", "vtt"])),
                                     CLIOptionSpec(["-m", "--model"], "modèle", .choices(["rapide", "hq"])),
                                     CLIOptionSpec(["--terms"], "noms et termes", .text("noms"))] + fileIO + [pattern]),
            CLICommandSpec(name: "download", help: "télécharge des vidéos",
                           options: [CLIOptionSpec(["-q", "--quality"], "qualité", .choices(["best", "2160", "1440", "1080", "720", "480", "360", "audio"])),
                                     CLIOptionSpec(["--subs"], "ajoute une transcription"),
                                     CLIOptionSpec(["-f", "--format"], "format de la transcription", .choices(["txt", "srt", "vtt"])),
                                     CLIOptionSpec(["-m", "--model"], "modèle", .choices(["rapide", "hq"])),
                                     CLIOptionSpec(["-l", "--language"], "langue", .text("code")),
                                     CLIOptionSpec(["--check"], "état de yt-dlp"), CLIOptionSpec(["--install"], "installe ou met à jour yt-dlp")]
                           + fileIO.filter { !$0.names.contains("--overwrite") },
                           operands: .links),
            CLICommandSpec(name: "combine-videos", help: "assemble des vidéos",
                           options: [CLIOptionSpec(["--format"], "format", .choices(["keep", "mp4", "mov", "mkv"])),
                                     CLIOptionSpec(["--name"], "nom du résultat", .text("nom"))] + fileIO),
            CLICommandSpec(name: "merge-audio", help: "fusionne des fichiers audio",
                           options: [CLIOptionSpec(["--chapters"], "un chapitre par fichier"), CLIOptionSpec(["--no-chapters"], "sans chapitres"),
                                     CLIOptionSpec(["--format"], "format", .choices(["keep", "m4b", "m4a", "mp3", "flac", "wav"])),
                                     CLIOptionSpec(["--name"], "nom du résultat", .text("nom"))] + fileIO),
            CLICommandSpec(name: "split-chapters", help: "découpe un livre audio par chapitres",
                           options: [CLIOptionSpec(["--format"], "format", .choices(["keep", "m4a", "m4b", "mp3", "flac", "wav"]))] + fileIO),
            CLICommandSpec(name: "slideshow", help: "fait un diaporama",
                           options: [CLIOptionSpec(["--duration"], "secondes par image", .text("secondes")),
                                     CLIOptionSpec(["--resolution"], "définition", .choices(["720p", "1080p", "4k", "match"])),
                                     CLIOptionSpec(["--aspect"], "format L:H", .choices(["16:9", "4:3", "1:1", "9:16", "3:2"])),
                                     CLIOptionSpec(["--fit"], "cadrage", .choices(["fit", "fill"])),
                                     CLIOptionSpec(["--margin"], "marge en %", .text("0-40")),
                                     CLIOptionSpec(["--corner-radius"], "coins en %", .text("0-50")),
                                     CLIOptionSpec(["--background"], "couleur du fond", .text("#RRGGBB")),
                                     CLIOptionSpec(["--codec"], "codec", .choices(["h264", "hevc"])),
                                     CLIOptionSpec(["--mute"], "sans le son des vidéos"),
                                     CLIOptionSpec(["--trim"], "découpe DÉBUT:FIN", .text("début:fin"), repeats: true),
                                     CLIOptionSpec(["--device"], "cadre d'appareil, ou image d'une maquette", .choices(["none", "phone", "pill", "punch-hole"])),
                                     CLIOptionSpec(["--mockup"], "maquette d'appareil (PNG)", .file),
                                     CLIOptionSpec(["--mockup-screen"], "écran de la maquette", .text("X,Y,L,H[,R]")),
                                     CLIOptionSpec(["--finish"], "finition", .choices(["black", "silver", "natural"])),
                                     CLIOptionSpec(["--camera"], "caméra", .choices(["pill", "hole"])),
                                     CLIOptionSpec(["--name"], "nom du résultat", .text("nom"))] + fileIO),
            CLICommandSpec(name: "combine-pdfs", help: "combine des PDF",
                           options: [CLIOptionSpec(["--name"], "nom du résultat", .text("nom"))] + fileIO),
            CLICommandSpec(name: "split-pdf", help: "divise un PDF",
                           options: [CLIOptionSpec(["--pages"], "plages, ex. 1-3,5,8-", .text("plages"))] + fileIO),
            CLICommandSpec(name: "organize-pages", help: "réordonne les pages d'un PDF",
                           options: [CLIOptionSpec(["--pages"], "pages dans l'ordre voulu", .text("pages")),
                                     CLIOptionSpec(["--rotate"], "rotation", .choices(["90", "180", "270", "-90"])),
                                     CLIOptionSpec(["--name"], "nom du résultat", .text("nom"))] + fileIO),
            CLICommandSpec(name: "images-to-pdf", help: "met des images en PDF",
                           options: [CLIOptionSpec(["--page-size"], "taille de page", .choices(["fit", "a4", "letter"])),
                                     CLIOptionSpec(["-q", "--quality"], "qualité 40-100", .text("qualité")),
                                     CLIOptionSpec(["--password"], "mot de passe", .text("mot de passe")),
                                     CLIOptionSpec(["--name"], "nom du résultat", .text("nom"))] + fileIO),
            CLICommandSpec(name: "optimize", help: "règles du presse-papiers sur des images",
                           options: [CLIOptionSpec(["--app"], "app source", .text("bundle id")), CLIOptionSpec(["--force"], "même sans règle")]
                           + fileIO),
            CLICommandSpec(name: "estimate", help: "taille estimée avant traitement",
                           options: [CLIOptionSpec(["-t", "--to"], "format", .format),
                                     CLIOptionSpec(["--mode"], "mode", .choices(["compress", "convert"])),
                                     CLIOptionSpec(["--verify"], "compare au vrai résultat"), CLIOptionSpec(["--json"], "JSON"),
                                     CLIOptionSpec(["-i", "--input"], "fichier, ou - pour lire les chemins sur l'entrée", .file, repeats: true)]),
            CLICommandSpec(name: "run", help: "applique une recette",
                           options: [CLIOptionSpec(["--list"], "liste les recettes"), CLIOptionSpec(["--dry-run"], "montre ce que ferait la recette")]
                           + fileIO.filter { !["-o", "--overwrite"].contains($0.names[0]) }),
            CLICommandSpec(name: "request", help: "confie un travail à Forma",
                           options: [CLIOptionSpec(["-t", "--to"], "format", .format), CLIOptionSpec(["--recipe"], "recette", .text("nom")),
                                     CLIOptionSpec(["-p", "--preset"], "préréglage", .preset), CLIOptionSpec(["-q", "--quality"], "qualité", .text("1-100")),
                                     CLIOptionSpec(["--max"], "côté maximal", .text("px")),
                                     CLIOptionSpec(["--dest"], "destination", .text("alongside, clipboard, default ou dossier")),
                                     CLIOptionSpec(["--only"], "types", .text("image,video…")), CLIOptionSpec(["--drop"], "envoie sur Drop"),
                                     CLIOptionSpec(["--expiry"], "durée du lien", .choices(["1h", "1d", "7d", "30d", "never"])),
                                     CLIOptionSpec(["--no-recursive"], "sans les sous-dossiers"), CLIOptionSpec(["--reveal"], "montre les résultats"),
                                     CLIOptionSpec(["--option", "-O"], "option d'outil clé=valeur", .text("clé=valeur"), repeats: true),
                                     CLIOptionSpec(["--options"], "options d'outil en JSON", .text("json")),
                                     CLIOptionSpec(["--dry-run"], "montre la demande sans l'envoyer"),
                                     CLIOptionSpec(["--here"], "exécute la demande dans ce terminal")] + fileIO.filter { $0.names[0] == "-i" },
                           operands: .words("action", ["convert", "compress", "upscale", "recipe", "open", "undo", "clipboard", "watch", "upload", "tool"]
                                             + ToolID.allCases.filter { $0.engine == .runner }.compactMap(\.cliCommand))),
            CLICommandSpec(name: "drop", help: "envoie sur Drop",
                           options: [CLIOptionSpec(["--expiry"], "durée du lien", .choices(["1h", "1d", "7d", "30d", "never"])),
                                     CLIOptionSpec(["--direct"], "lien direct"), CLIOptionSpec(["--name"], "nom sur Drop", .text("nom")),
                                     CLIOptionSpec(["--no-copy"], "sans copier le lien"), CLIOptionSpec(["--open"], "ouvre le lien")]
                           + fileIO.filter { !["--overwrite", "-o", "--origin"].contains($0.names[0]) },
                           subcommands: [
                               CLICommandSpec(name: "login", help: "enregistre le mot de passe", options: [CLIOptionSpec(["--password-stdin"], "mot de passe sur l'entrée"), CLIOptionSpec(["--url"], "adresse", .text("url"))], operands: .none),
                               CLICommandSpec(name: "logout", help: "oublie le mot de passe", operands: .none),
                               CLICommandSpec(name: "status", help: "état de la connexion", operands: .none),
                               CLICommandSpec(name: "list", help: "derniers envois", options: [CLIOptionSpec(["-n"], "nombre", .text("n")), CLIOptionSpec(["--all"], "tout"), CLIOptionSpec(["--remote"], "tout le serveur"), CLIOptionSpec(["--json"], "JSON")], operands: .none),
                               CLICommandSpec(name: "rm", help: "supprime de Drop", operands: .words("lien", [])),
                               CLICommandSpec(name: "expire", help: "change la durée de vie", operands: .words("lien", [])),
                           ]),
            CLICommandSpec(name: "history", help: "derniers traitements",
                           options: [CLIOptionSpec(["-n", "--limit"], "nombre", .text("n")), CLIOptionSpec(["--all"], "tout"), CLIOptionSpec(["--json"], "JSON")],
                           operands: .none),
            CLICommandSpec(name: "undo", help: "annule le dernier lot (ou les entrées données)",
                           options: [CLIOptionSpec(["--last"], "le dernier lot (par défaut)")], operands: .words("entrée", [])),
            CLICommandSpec(name: "formats", help: "formats de sortie", operands: .none),
            CLICommandSpec(name: "tools", help: "état des moteurs", operands: .none),
            CLICommandSpec(name: "version", help: "versions de Forma et des moteurs", options: [CLIOptionSpec(["--json"], "JSON")], operands: .none),
            CLICommandSpec(name: "info", help: "type et taille de fichiers"),
            CLICommandSpec(name: "finder", help: "extensions Finder et Partager", operands: .none,
                           subcommands: ["status", "enable", "disable", "reset"].map { CLICommandSpec(name: $0, help: $0, operands: .none) }
                           + [CLICommandSpec(name: "menu", help: "menu Finder pour ces fichiers",
                                             options: [CLIOptionSpec(["--container"], "dans une fenêtre"), CLIOptionSpec(["--toolbar"], "barre d'outils")])]),
            CLICommandSpec(name: "watch", help: "dossiers surveillés", operands: .none, subcommands: [
                CLICommandSpec(name: "list", help: "dossiers surveillés", options: [CLIOptionSpec(["--json"], "JSON")], operands: .none),
                CLICommandSpec(name: "add", help: "surveille un dossier",
                               options: [CLIOptionSpec(["--action", "-a"], "action",
                                                       .choices(ProcessMode.allCases.map(\.rawValue) + ToolID.allCases.filter(\.isWatchable).compactMap(\.cliCommand))),
                                         CLIOptionSpec(["--to", "-t"], "format de conversion", .format),
                                         CLIOptionSpec(["-r", "--recursive"], "avec les sous-dossiers"),
                                         CLIOptionSpec(["-o", "--output"], "sous-dossier ou dossier des résultats", .folder),
                                         CLIOptionSpec(["--same-folder"], "résultats dans le dossier surveillé"),
                                         CLIOptionSpec(["--prefix"], "préfixe", .text("texte")), CLIOptionSpec(["--suffix"], "suffixe", .text("texte")),
                                         CLIOptionSpec(["--strip"], "retire les métadonnées"), CLIOptionSpec(["--compress"], "compresse après conversion"),
                                         CLIOptionSpec(["--preset", "-p"], "préréglage", .preset),
                                         CLIOptionSpec(["--types"], "types", .text("image,video…")),
                                         CLIOptionSpec(["--min-size"], "taille minimale", .text("taille")), CLIOptionSpec(["--max-size"], "taille maximale", .text("taille")),
                                         CLIOptionSpec(["--ratio"], "Rogner : proportions du dossier", .choices(WatchToolOptions.cropRatios)),
                                         CLIOptionSpec(["--anchor"], "Rogner, avec --ratio : partie gardée", .choices(CropAnchor.allCases.map(\.rawValue))),
                                         CLIOptionSpec(["--format", "-f"], "Transcrire : format des transcriptions (ailleurs, comme --to)",
                                                       .choices(TranscriptFormat.allCases.map(\.rawValue))),
                                         CLIOptionSpec(["--style"], "Vectoriser : style", .choices(["logo", "photo", "bw"])),
                                         CLIOptionSpec(["--existing"], "traite les fichiers déjà là"),
                                         CLIOptionSpec(["--delete-originals"], "originaux à la Corbeille"),
                                         CLIOptionSpec(["--window"], "secondes de regroupement", .text("secondes")),
                                         CLIOptionSpec(["--disabled"], "ajouté en pause"), CLIOptionSpec(["--json"], "JSON")],
                               operands: .folder),
                CLICommandSpec(name: "remove", help: "ne surveille plus un dossier", options: [CLIOptionSpec(["--yes"], "sans confirmation")], operands: .folder),
            ]),
            CLICommandSpec(name: "presets", help: "préréglages", operands: .none, subcommands: [
                CLICommandSpec(name: "list", help: "liste", options: [CLIOptionSpec(["--kind"], "type", .choices(["image", "video", "audio"])), CLIOptionSpec(["--json"], "JSON")], operands: .none),
                CLICommandSpec(name: "show", help: "détail", options: [CLIOptionSpec(["--json"], "JSON")], operands: .words("préréglage", [])),
            ]),
            CLICommandSpec(name: "completion", help: "complétion du shell", operands: .words("shell", ["zsh"])),
            CLICommandSpec(name: "help", help: "aide", operands: .none),
        ]
    }

    static func command(_ name: String) -> CLICommandSpec? { commands.first { $0.name == name } }

    /// The help of a command, or of one of its subcommands (`drop rm`), from the table: a usage line, then one line
    /// per option. nil for a command the table does not know.
    static func help(_ name: String, sub: String? = nil) -> String? {
        guard let c = command(name) else { return nil }
        let s = sub.flatMap { word in c.subcommands.first { $0.name == word } }
        let spec = s ?? c
        let title = s.map { "\(name) \($0.name)" } ?? name
        func operand(_ o: CLICommandSpec.Operands) -> String {
            switch o {
            case .none: ""
            case .files: " <fichiers ou dossiers…>"
            case .folder: " <dossier>"
            case .links: " <liens…>"
            case .words(let label, let words): words.isEmpty ? " [\(label)]" : " <\(words.joined(separator: "|"))>"
            }
        }
        var lines = ["forma \(title) — \(spec.help)", "",
                     "Usage : forma \(title)\(spec.subcommands.isEmpty ? "" : " <\(spec.subcommands.map(\.name).joined(separator: "|"))>")"
                     + (spec.options.isEmpty ? "" : " [options]") + operand(spec.operands)]
        if !spec.subcommands.isEmpty {
            lines += ["", "Sous-commandes :"] + spec.subcommands.map { "  \($0.name.padding(toLength: 22, withPad: " ", startingAt: 0)) \($0.help)" }
        }
        if !spec.options.isEmpty {
            lines += ["", "Options :"]
            for o in spec.options {
                var head = o.names.joined(separator: ", ")
                switch o.value {
                case .flag: break
                case .text(let hint): head += " <\(hint)>"
                case .choices(let c): head += " <\(c.joined(separator: "|"))>"
                case .file: head += " <chemin>"
                case .folder: head += " <dossier>"
                case .format: head += " <format>"
                case .preset: head += " <préréglage>"
                }
                lines.append("  \(head.padding(toLength: max(22, head.count), withPad: " ", startingAt: 0)) \(o.help)")
            }
        }
        if spec.options.contains(where: { $0.names.contains("--input") }) {
            lines += ["", "Codes de sortie :"] + CLIExitCode.allCases.map { "  \(String($0.rawValue).padding(toLength: 3, withPad: " ", startingAt: 0)) \($0.label)" }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: zsh

    /// The `#compdef forma` script. `formats` and `presets` fill the options that take a format or a preset; `tools`
    /// are the commands `forma request tool` accepts.
    static func zshCompletion(formats: [String], presets: [String]) -> String {
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "'", with: "’").replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
                .replacingOccurrences(of: ":", with: " ")
        }
        func valueSpec(_ v: CLIOptionSpec.Value) -> String {
            switch v {
            case .flag: ""
            case .text(let hint): ":\(clean(hint)):"
            case .choices(let c): ":valeur:(\(c.joined(separator: " ")))"
            case .file: ":fichier:_files"
            case .folder: ":dossier:_files -/"
            case .format: ":format:(\(formats.joined(separator: " ")))"
            case .preset: ":préréglage:(\(presets.joined(separator: " ")))"
            }
        }
        func spec(_ o: CLIOptionSpec) -> String {
            let star = o.repeats ? "'*'" : ""
            if o.names.count == 1 {
                return "\(o.repeats ? "'*" : "'")\(o.names[0])[\(clean(o.help))]\(valueSpec(o.value))'"
            }
            let exclusion = o.repeats ? "" : "'(\(o.names.joined(separator: " ")))'"
            return "\(star)\(exclusion){\(o.names.joined(separator: ","))}'[\(clean(o.help))]\(valueSpec(o.value))'"
        }
        func operands(_ o: CLICommandSpec.Operands) -> String? {
            switch o {
            case .none: nil
            case .files: "'*:fichier:_files'"
            case .folder: "'1:dossier:_files -/'"
            case .links: "'*:lien:_urls'"
            case .words(let label, let words):
                words.isEmpty ? "'*:\(clean(label)):'" : "'1:\(clean(label)):(\(words.joined(separator: " ")))' '*:fichier:_files'"
            }
        }
        func arguments(_ c: CLICommandSpec, indent: String) -> String {
            let lines = c.options.map(spec) + [operands(c.operands)].compactMap { $0 }
            guard !lines.isEmpty else { return "\(indent)_message 'pas d’option'" }
            return "\(indent)_arguments -s \\\n" + lines.map { "\(indent)  \($0)" }.joined(separator: " \\\n")
        }

        var cases: [String] = []
        for c in commands {
            if c.subcommands.isEmpty {
                cases.append("""
                    \(c.name))
                      shift words; (( CURRENT-- ))
                \(arguments(c, indent: "      ")) ;;
                """)
            } else {
                let subNames = c.subcommands.map(\.name).joined(separator: " ")
                let subCases = c.subcommands.map { s in
                    """
                            \(s.name))
                              shift 2 words; (( CURRENT -= 2 ))
                    \(arguments(s, indent: "          ")) ;;
                    """
                }.joined(separator: "\n")
                let fallback = c.options.isEmpty ? "_files" : "shift words; (( CURRENT-- )); _arguments -s \(c.options.map(spec).joined(separator: " ")) '*:fichier:_files'"
                cases.append("""
                    \(c.name))
                      if (( CURRENT == 3 )); then
                        _alternative 'sous-commande:sous-commande:(\(subNames))' \(c.name == "drop" ? "'fichiers:fichier:_files'" : "")
                        return
                      fi
                      case $words[3] in
                \(subCases)
                        *) \(fallback) ;;
                      esac ;;
                """)
            }
        }
        let commandLines = commands.map { "    '\($0.name):\(clean($0.help))'" }.joined(separator: "\n")
        return """
        #compdef forma
        # Complétion zsh de forma, générée par `forma completion zsh` à partir du catalogue des commandes.

        _forma() {
          local -a commands
          commands=(
        \(commandLines)
          )
          if (( CURRENT == 2 )); then
            _describe -t commands 'commande forma' commands
            return
          fi
          case $words[2] in
        \(cases.joined(separator: "\n"))
            *) _files ;;
          esac
        }

        if [[ $zsh_eval_context[-1] == loadautofunc ]]; then
          _forma "$@"
        else
          compdef _forma forma
        fi
        """
    }
}

extension CLICatalog {
    /// The shared options and the exit codes, under a command's own help text.
    static func commonHelp(for name: String) -> String {
        let withPattern = command(name)?.options.contains { $0.names.contains("--pattern") } ?? false
        let lines = (io + (withPattern ? [pattern] : [])).filter { !$0.names.contains("--help") }.map { o -> String in
            var head = o.names.joined(separator: ", ")
            if case .flag = o.value {} else { head += " …" }
            return "  \(head.padding(toLength: max(24, head.count), withPad: " ", startingAt: 0)) \(o.help)"
        }
        return (["Options communes :"] + lines
                + ["  Sortie redirigée : un événement JSON par ligne (start, progress, done, skipped, failed, completed)."]
                + ["", "Codes de sortie :"]
                + CLIExitCode.allCases.map { "  \(String($0.rawValue).padding(toLength: 3, withPad: " ", startingAt: 0)) \($0.label)" })
            .joined(separator: "\n")
    }
}

/// `--help` or `-h` after a command (anywhere, `forma drop rm --help` too) shows the help and runs nothing.
enum CLIHelp {
    static func wantsHelp(_ command: String, _ rest: [String]) -> Bool {
        guard !["help", "--help", "-h", "completion"].contains(command) else { return false }
        return rest.contains { $0 == "--help" || $0 == "-h" }
    }
}
