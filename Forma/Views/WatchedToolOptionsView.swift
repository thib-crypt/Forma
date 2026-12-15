import SwiftUI

/// A watched folder's own options for Rogner, Transcrire and Vectoriser, over the tool's saved ones: « Celle de
/// l'outil » keeps what the tool window has.
struct WatchedToolOptionsView: View {
    let tool: ToolID
    @Binding var options: [String: JSONValue]?

    var body: some View {
        switch tool {
        case .crop:
            Picker("Proportions", selection: Binding(get: { options?["ratio"]?.stringValue ?? "" },
                                                     set: { options = WatchToolOptions.settingCropRatio($0, in: options) })) {
                Text("Celles de l'outil").tag("")
                ForEach(WatchToolOptions.cropRatios, id: \.self) { Text($0).tag($0) }
            }
            if WatchToolOptions.anchorApplies(options) {
                Picker("Partie gardée", selection: text("anchor")) {
                    Text("Celle de l'outil").tag("")
                    ForEach(CropAnchor.allCases) { Text($0.label).tag($0.rawValue) }
                }
            }
        case .transcribe:
            Picker("Format", selection: text("format")) {
                Text("Celui de l'outil").tag("")
                ForEach(TranscriptFormat.allCases) { Text("\($0.label) · \($0.detail)").tag($0.rawValue) }
            }
        case .vectorize:
            Picker("Style", selection: text("style")) {
                Text("Celui de l'outil").tag("")
                ForEach(VectorizeStyle.allCases) { Text($0.label).tag($0.rawValue) }
            }
        default:
            EmptyView()
        }
    }

    private func text(_ key: String) -> Binding<String> {
        Binding(get: { options?[key]?.stringValue ?? "" }, set: { options = WatchToolOptions.setting(key, $0, in: options) })
    }
}
