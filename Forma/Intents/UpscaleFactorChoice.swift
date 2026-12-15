import AppIntents

/// The factor of « Agrandir des images » in Shortcuts.
enum UpscaleFactorChoice: String, AppEnum {
    case x2, x4

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Facteur d'agrandissement"
    static let caseDisplayRepresentations: [UpscaleFactorChoice: DisplayRepresentation] = [
        .x2: DisplayRepresentation(title: "×2", subtitle: "Images jusqu'à 50 Mpx"),
        .x4: DisplayRepresentation(title: "×4", subtitle: "Images jusqu'à 12 Mpx"),
    ]

    var factor: UpscaleFactor { self == .x4 ? .x4 : .x2 }
}
