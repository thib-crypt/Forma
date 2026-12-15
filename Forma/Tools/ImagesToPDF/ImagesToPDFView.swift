import SwiftUI

/// Bottom bar of « Images en PDF »: page size, JPEG quality, password, output name.
struct ImagesToPDFBar: View {
    @Bindable var store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    private var options: ImagesToPDFOptions { prefs.prefs.tools.imagesToPDF }

    private var status: String {
        let n = store.items.count
        return "\(n) image\(n > 1 ? "s" : "") · \(n) page\(n > 1 ? "s" : "")"
    }

    private var summary: String {
        var parts = [options.pageSize == .custom
                     ? "\(Int(options.customWidthMM)) × \(Int(options.customHeightMM)) mm"
                     : options.pageSize.label,
                     "JPEG \(options.clampedQuality) %"]
        if !store.password.isEmpty { parts.append("mot de passe") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        @Bindable var prefs = prefs
        ToolStoreBar(store: store, status: status, verb: "Créer le PDF", verbSymbol: ToolID.imagesToPDF.symbol,
                     optionsSummary: summary) {
            ToolOptionsForm(title: "Images en PDF") {
                ToolOptionField(label: "Nom du PDF",
                                placeholder: store.items.first.map { "\(ToolNaming.imagesPDF(first: $0.url)).pdf" } ?? "Nom de la première image",
                                text: $prefs.prefs.tools.imagesToPDF.outputName,
                                help: "Enregistré à côté de la première image. Vide : son nom.")

                VStack(alignment: .leading, spacing: 6) {
                    Text("Taille des pages").font(.subheadline.weight(.medium))
                    Picker("Taille des pages", selection: $prefs.prefs.tools.imagesToPDF.pageSize) {
                        ForEach(PDFPageSizeKind.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    if options.pageSize == .custom {
                        HStack(spacing: 6) {
                            TextField("Largeur", value: $prefs.prefs.tools.imagesToPDF.customWidthMM, format: .number.precision(.fractionLength(0...1)))
                                .frame(width: 64)
                            Text("×")
                            TextField("Hauteur", value: $prefs.prefs.tools.imagesToPDF.customHeightMM, format: .number.precision(.fractionLength(0...1)))
                                .frame(width: 64)
                            Text("mm").foregroundStyle(.secondary)
                        }
                        .textFieldStyle(.roundedBorder)
                    }
                    Text(pageHelp).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Qualité JPEG").font(.subheadline.weight(.medium))
                        Spacer()
                        Text("\(options.clampedQuality) %").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(get: { Double(options.clampedQuality) },
                                          set: { prefs.prefs.tools.imagesToPDF.quality = Int($0.rounded()) }),
                           in: 40...100, step: 1)
                    Text("Plus bas, le PDF est plus léger.").font(.caption).foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Mot de passe (facultatif)").font(.subheadline.weight(.medium))
                    SecureField("Mot de passe", text: $store.password, prompt: Text("Aucun"))
                        .textFieldStyle(.roundedBorder)
                    Text("Demandé pour ouvrir le PDF. Gardé jusqu'à la fermeture de Forma, jamais enregistré.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var pageHelp: String {
        switch options.pageSize {
        case .fitToImage: "Chaque page a exactement la taille de son image."
        case .a4, .letter: "L'image est centrée sans être rognée ; la page passe en paysage pour une image en largeur."
        case .custom: "L'image est centrée sans être rognée."
        }
    }
}
