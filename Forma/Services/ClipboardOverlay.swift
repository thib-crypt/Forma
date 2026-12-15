import SwiftUI
import AppKit

// Clipboard panel: a small glass card, top right, at each copy the optimizer handles. It shows the work in progress,
// then the result (sizes before and after), « déjà optimale » or the error, with a Copier button. It never takes the
// focus, goes away after a few seconds and waits while the pointer is over it. Several copies stack (3 at most).

@MainActor
@Observable
final class ClipboardOverlayItem: Identifiable {
    enum State: Equatable {
        case optimizing
        case done(before: Int64, after: Int64, format: String)
        case alreadyOptimal(bytes: Int64)
        case failed(String)
    }

    let id = UUID()
    let app: String
    var state: State = .optimizing
    /// The result is in the clipboard.
    var copied = false
    var hovering = false
    @ObservationIgnored var copy: (() -> Void)?

    init(app: String) { self.app = app }
}

@MainActor
@Observable
final class ClipboardOverlay {
    static let shared = ClipboardOverlay()

    private(set) var items: [ClipboardOverlayItem] = []
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var host: NSHostingView<ClipboardOverlayStack>?
    @ObservationIgnored private var dismissals: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingShow: [UUID: Task<Void, Never>] = [:]

    /// Starts a card for a copy being handled. It appears only if the work takes more than a moment, so copies that
    /// the rules skip right away never show anything.
    func begin(app: String) -> ClipboardOverlayItem {
        let item = ClipboardOverlayItem(app: app)
        pendingShow[item.id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.pendingShow[item.id] = nil
            self.insert(item)
        }
        return item
    }

    /// The outcome: the card shows it (appearing now if it was not shown yet), then goes away after the delay.
    func finish(_ item: ClipboardOverlayItem, _ state: ClipboardOverlayItem.State, copied: Bool = false, copy: (() -> Void)? = nil) {
        pendingShow.removeValue(forKey: item.id)?.cancel()
        item.state = state
        item.copied = copied
        item.copy = copy
        if !items.contains(where: { $0.id == item.id }) { insert(item) }
        scheduleDismiss(item)
    }

    /// Nothing to show (a rule skipped the image): the card goes away, or never appears.
    func drop(_ item: ClipboardOverlayItem) {
        pendingShow.removeValue(forKey: item.id)?.cancel()
        remove(item)
    }

    func copy(_ item: ClipboardOverlayItem) {
        item.copy?()
        item.copied = true
    }

    func remove(_ item: ClipboardOverlayItem) {
        dismissals.removeValue(forKey: item.id)?.cancel()
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        withAnimation(Self.animation) { _ = items.remove(at: i) }
        layout()
    }

    // MARK: Panel

    static var animation: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .spring(duration: 0.32, bounce: 0.18)
    }

    private func insert(_ item: ClipboardOverlayItem) {
        withAnimation(Self.animation) {
            items.insert(item, at: 0)
            while items.count > 3 { dismissals.removeValue(forKey: items.removeLast().id)?.cancel() }
        }
        layout()
    }

    private func scheduleDismiss(_ item: ClipboardOverlayItem) {
        dismissals[item.id]?.cancel()
        let seconds = Double(max(2, PreferencesStore.shared.prefs.clipboard.overlayDismissSeconds))
        dismissals[item.id] = Task { [weak self] in
            var left = seconds
            while left > 0 {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
                if !item.hovering { left -= 0.25 }
            }
            self?.remove(item)
        }
    }

    /// The panel's size follows the cards; it leaves the screen when there are none.
    private func layout() {
        if items.isEmpty {
            // Let the last card's exit play before the panel goes.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, self.items.isEmpty else { return }
                self.panel?.orderOut(nil)
            }
            return
        }
        let panel = self.panel ?? makePanel()
        DispatchQueue.main.async { [weak self] in
            guard let self, let host = self.host, let screen = NSScreen.main else { return }
            let size = host.fittingSize
            let frame = screen.visibleFrame
            panel.setFrame(NSRect(x: frame.maxX - size.width - 8, y: frame.maxY - size.height - 4, width: size.width, height: size.height),
                           display: true)
            panel.orderFrontRegardless()
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 376, height: 100),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: ClipboardOverlayStack(overlay: self))
        host.sizingOptions = [.intrinsicContentSize]
        p.contentView = host
        self.host = host
        panel = p
        return p
    }
}

// MARK: - Views

struct ClipboardOverlayStack: View {
    let overlay: ClipboardOverlay

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(overlay.items) { item in
                ClipboardOverlayCard(item: item, overlay: overlay)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
            }
        }
        .padding(12)
        .frame(width: 376, alignment: .topTrailing)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ClipboardOverlayCard: View {
    let item: ClipboardOverlayItem
    let overlay: ClipboardOverlay

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: 352)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .overlay(alignment: .topLeading) {
            if item.hovering {
                Button { overlay.remove(item) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular, in: .circle)
                .offset(x: -6, y: -6)
                .accessibilityLabel("Fermer")
            }
        }
        .onHover { item.hovering = $0 }
        .animation(ClipboardOverlay.animation, value: item.state)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var icon: some View {
        switch item.state {
        case .optimizing: ProgressView().controlSize(.small)
        case .done: Image(systemName: "sparkles").font(.system(size: 17, weight: .semibold)).foregroundStyle(.tint)
        case .alreadyOptimal: Image(systemName: "checkmark.seal").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 16)).foregroundStyle(.orange)
        }
    }

    private var title: String {
        switch item.state {
        case .optimizing: "Optimisation de l'image…"
        case .done(_, _, let format): "Image optimisée en \(format)"
        case .alreadyOptimal: "Déjà optimale"
        case .failed: "Optimisation impossible"
        }
    }

    private var detail: String {
        switch item.state {
        case .optimizing: "Copiée depuis \(item.app)"
        case .done(let before, let after, _):
            "\(before.formattedBytes) → \(after.formattedBytes), −\(Self.percent(before, after)) %"
        case .alreadyOptimal(let bytes): "\(bytes.formattedBytes) : rien à gagner, l'original reste"
        case .failed(let message): message
        }
    }

    @ViewBuilder private var trailing: some View {
        if case .done = item.state {
            Button { overlay.copy(item) } label: {
                Label(item.copied ? "Copiée" : "Copier", systemImage: item.copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .help(item.copied ? "L'image optimisée est dans le presse-papiers. Cliquer la copie à nouveau." : "Mettre l'image optimisée dans le presse-papiers")
        }
    }

    static func percent(_ before: Int64, _ after: Int64) -> Int {
        Int(((1 - Double(after) / Double(max(1, before))) * 100).rounded())
    }
}
