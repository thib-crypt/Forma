import Foundation

/// How to get an engine that is missing: the Homebrew command on a Mac that has Homebrew, otherwise the engine's own
/// installer when there is one, otherwise Homebrew itself.
enum InstallAdvice: Equatable, Sendable {
    case brew(command: String)
    case download(page: String)
    case homebrewFirst(command: String)

    static let homebrewPage = "https://brew.sh/fr"
    /// Engines with an official macOS installer, by formula.
    static let installers = ["pandoc": "https://pandoc.org/installing.html",
                             "--cask libreoffice": "https://fr.libreoffice.org/download/telecharger-libreoffice/"]

    static func make(formula: String, hasHomebrew: Bool) -> InstallAdvice {
        let command = "brew install \(formula)"
        if hasHomebrew { return .brew(command: command) }
        if let page = installers[formula] { return .download(page: page) }
        return .homebrewFirst(command: command)
    }

    /// Looked up each time: Homebrew may be installed while Forma runs.
    static var hasHomebrew: Bool {
        EngineLocator.homebrewDirectories.contains { FileManager.default.isExecutableFile(atPath: "\($0)/brew") }
    }

    /// For the end of an error message or a line of `forma tools`.
    var text: String {
        switch self {
        case .brew(let command): "`\(command)`"
        case .download(let page): "à télécharger sur \(page)"
        case .homebrewFirst(let command): "installez d'abord Homebrew (\(Self.homebrewPage)), puis `\(command)`"
        }
    }
    var page: URL? {
        switch self {
        case .brew: nil
        case .download(let page): URL(string: page)
        case .homebrewFirst: URL(string: Self.homebrewPage)
        }
    }
}
