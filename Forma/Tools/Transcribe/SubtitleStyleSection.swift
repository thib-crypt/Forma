import SwiftUI
import AppKit

/// « Style des sous-titres » in Réglages › Vidéo: size, colour and position of burned-in subtitles, with a preview.
struct SubtitleStyleSection: View {
    @Environment(PreferencesStore.self) private var store

    var body: some View {
        @Bindable var store = store
        let style = store.prefs.processing.video.subtitleStyle
        Section {
            LabeledContent("Taille") {
                HStack(spacing: 10) {
                    Slider(value: Binding(
                        get: { Double(style.fontSize) },
                        set: { store.prefs.processing.video.subtitleStyle.fontSize = Int($0.rounded()) }
                    ), in: Double(SubtitleStyle.sizeRange.lowerBound)...Double(SubtitleStyle.sizeRange.upperBound), step: 1)
                    .frame(maxWidth: 200)
                    Text("\(style.fontSize)").monospacedDigit().frame(width: 26, alignment: .trailing)
                }
            }
            ColorPicker("Couleur", selection: Binding(
                get: { Self.color(style) },
                set: { store.prefs.processing.video.subtitleStyle.colorHex = Self.hex($0) }
            ), supportsOpacity: false)
            Picker("Position", selection: $store.prefs.processing.video.subtitleStyle.position) {
                ForEach(SubtitlePosition.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            SubtitlePreview(style: style)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            if style != SubtitleStyle() {
                Button("Revenir au style par défaut") { store.prefs.processing.video.subtitleStyle = SubtitleStyle() }
            }
        } header: {
            Text("Style des sous-titres")
        } footer: {
            Text("Pour les sous-titres .srt et .vtt incrustés dans l'image. Les fichiers .ass gardent leur propre style.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    static func color(_ style: SubtitleStyle) -> Color {
        let c = style.rgb
        return Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
    }

    static func hex(_ color: Color) -> String {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        return SubtitleStyle.hex(r: Int((ns.redComponent * 255).rounded()), g: Int((ns.greenComponent * 255).rounded()),
                                 b: Int((ns.blueComponent * 255).rounded()))
    }
}

/// A 16:9 picture with a subtitle drawn as ffmpeg will (size relative to the picture's height, thin dark outline).
struct SubtitlePreview: View {
    let style: SubtitleStyle

    var body: some View {
        GeometryReader { geo in
            let size = max(6, Double(style.fontSize) / SubtitleStyle.referenceHeight * geo.size.height)
            ZStack(alignment: alignment) {
                LinearGradient(colors: [Color(red: 0.32, green: 0.45, blue: 0.62), Color(red: 0.16, green: 0.2, blue: 0.27)],
                               startPoint: .top, endPoint: .bottom)
                Image(systemName: "mountain.2.fill")
                    .font(.system(size: geo.size.height * 0.45))
                    .foregroundStyle(.black.opacity(0.25))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                Text("Voici vos sous-titres")
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(SubtitleStyleSection.color(style))
                    .shadow(color: .black, radius: 0, x: 1, y: 1)
                    .shadow(color: .black, radius: 0.6)
                    .padding(.vertical, geo.size.height * 10 / SubtitleStyle.referenceHeight + 2)
                    .padding(.horizontal, 8)
                    .multilineTextAlignment(.center)
            }
            .clipShape(.rect(cornerRadius: 8))
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxWidth: 360)
        .accessibilityLabel("Aperçu des sous-titres")
    }

    private var alignment: Alignment {
        switch style.position {
        case .top: .top
        case .center: .center
        case .bottom: .bottom
        }
    }
}
