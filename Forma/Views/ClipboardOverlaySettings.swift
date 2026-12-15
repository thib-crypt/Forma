import SwiftUI

/// Réglages › Presse-papiers: the glass panel shown at each copy (Services/ClipboardOverlay.swift).
struct ClipboardOverlaySection: View {
    @Environment(PreferencesStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Afficher un panneau à chaque copie optimisée", isOn: $store.prefs.clipboard.overlay)
            if store.prefs.clipboard.overlay {
                Picker("Disparaît après", selection: $store.prefs.clipboard.overlayDismissSeconds) {
                    ForEach([3, 5, 8, 15, 30], id: \.self) { Text("\($0) s").tag($0) }
                }
                Toggle("Copier l'image optimisée sans attendre", isOn: $store.prefs.clipboard.autoCopy)
            }
        } header: {
            Text("Panneau")
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        guard store.prefs.clipboard.overlay else {
            return "Sans panneau, l'image optimisée remplace toujours l'originale dans le presse-papiers."
        }
        let copy = store.prefs.clipboard.autoCopy
            ? "L'image optimisée remplace l'originale dès qu'elle est prête ; le bouton Copier la remet si besoin."
            : "L'originale reste dans le presse-papiers ; le bouton Copier du panneau la remplace par l'image optimisée."
        return "En haut à droite de l'écran : l'avancement, puis le poids avant et après. Le panneau reste tant que le pointeur est dessus et remplace la bulle. " + copy
    }
}
