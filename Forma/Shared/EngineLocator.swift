import Foundation

/// Where an engine comes from.
enum EngineSource: String, Sendable, CaseIterable {
    case embedded, homebrew, other

    var label: String {
        switch self {
        case .embedded: "Intégré"
        case .homebrew: "Homebrew"
        case .other: "Installé"
        }
    }
}

struct LocatedEngine: Equatable, Sendable {
    let path: String
    let source: EngineSource
}

/// Finds the command-line engines: the copy inside Forma.app (`Contents/Helpers`) first, then Homebrew's, then the
/// others. « Préférer les outils Homebrew » puts the embedded copy last. Pure, for the tests.
struct EngineLocator: Sendable {
    /// `Contents/Helpers`, nil when this process must not use it.
    var helpers: String?
    var preferHomebrew = false

    static let homebrewDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]
    /// The names of the engines Forma can ship (scripts/build-*.sh).
    static let embeddable: Set<String> = ["ffmpeg", "ffprobe", "magick", "cwebp", "cjxl", "whisper-cli"]

    static func standardLocations(_ name: String) -> [String] {
        (homebrewDirectories + ["/opt/local/bin"]).map { "\($0)/\(name)" }
    }

    /// Every place to look, in order. `installed`: where the engine may be outside the app.
    func candidates(_ name: String, installed: [String]) -> [LocatedEngine] {
        let outside = installed.map { LocatedEngine(path: $0, source: Self.source(ofInstalled: $0)) }
        guard let helpers, Self.embeddable.contains(name) else { return outside }
        let inside = [LocatedEngine(path: "\(helpers)/\(name)", source: .embedded)]
        return preferHomebrew ? outside + inside : inside + outside
    }

    func locate(_ name: String, installed: [String], isExecutable: (String) -> Bool) -> LocatedEngine? {
        candidates(name, installed: installed).first { isExecutable($0.path) }
    }

    /// The `PATH` of the child processes, in the same order.
    func searchPath(current: String?) -> String {
        var dirs = Self.homebrewDirectories
        if let helpers { dirs.insert(helpers, at: preferHomebrew ? dirs.endIndex : 0) }
        dirs += ["/usr/bin", "/bin"]
        if let current, !current.isEmpty { dirs.append(current) }
        return dirs.joined(separator: ":")
    }

    static func source(ofInstalled path: String) -> EngineSource {
        #if arch(arm64)
        path.hasPrefix("/opt/homebrew/") ? .homebrew : .other   // /usr/local: official installers (Pandoc)
        #else
        path.hasPrefix("/usr/local/") ? .homebrew : .other
        #endif
    }
}

/// The embedded ffmpeg is an LGPL build: it has neither x264 nor x265 (GPL). Commands written for them run on an
/// installed ffmpeg that has them, or go to Apple's encoders.
enum SoftwareEncoders {
    static let gpl: Set<String> = ["libx264", "libx265"]

    static func needsGPL(_ arguments: [String]) -> Bool { arguments.contains(where: gpl.contains) }

    /// `arguments` with VideoToolbox in place of x264 / x265, at the same quality: `-crf` is turned back into the 0–100
    /// scale it was computed from (MediaEngine: 40 − 0.24 q for H.264, 42 − 0.24 q for HEVC).
    static func videoToolbox(_ arguments: [String]) -> [String] {
        guard let i = arguments.firstIndex(where: gpl.contains) else { return arguments }
        let hevc = arguments[i] == "libx265"
        var out: [String] = [], quality = 70
        var k = 0
        while k < arguments.count {
            let a = arguments[k], value = k + 1 < arguments.count ? arguments[k + 1] : ""
            switch a {
            case "-crf":
                if let crf = Double(value) { quality = max(1, min(100, Int((((hevc ? 42 : 40) - crf) / 0.24).rounded()))) }
                k += 2
            case "-preset", "-x265-params": k += 2
            case "libx264", "libx265": out.append(hevc ? "hevc_videotoolbox" : "h264_videotoolbox"); k += 1
            default: out.append(a); k += 1
            }
        }
        guard let e = out.firstIndex(where: { $0.hasSuffix("_videotoolbox") }) else { return out }
        out.insert(contentsOf: ["-q:v", "\(quality)", "-allow_sw", "1", "-realtime", "0"] + (hevc ? ["-profile:v", "main"] : []), at: e + 1)
        return out
    }
}
