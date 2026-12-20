import SwiftUI
import AppKit

/// Main window: the tools in a sidebar, the open tool on the right.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columns) {
            ToolSidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } detail: {
            ToolPage(tool: model.tool)
                .id(model.tool)
        }
        .navigationTitle(model.tool.label)
        .sheet(isPresented: $model.showPalette) { ToolPalette() }
        .onChange(of: model.tool) { model.selection.removeAll() }
    }
}

// MARK: - Sidebar

struct ToolSidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // The footer sits under the list, not over it (`safeAreaInset`): without a background of its own, the tools
        // scrolled through its rows when the window is not tall enough for all of them.
        VStack(spacing: 0) {
            toolList
            SidebarFooter()
        }
    }

    private var toolList: some View {
        List(selection: Binding<ToolID?>(get: { model.tool }, set: { if let t = $0 { model.tool = t } })) {
            ForEach(ToolSection.allCases) { section in
                let tools = section.tools.filter(\.isAvailable)
                if !tools.isEmpty {
                    if let title = section.title {
                        Section(title) { rows(tools) }
                    } else {
                        Section { rows(tools) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func rows(_ tools: [ToolID]) -> some View {
        ForEach(tools) { tool in
            SidebarToolRow(tool: tool).tag(tool)
        }
    }
}

/// A tool in the sidebar: its activity while it works, its file count otherwise. Files dropped on it open the tool.
struct SidebarToolRow: View {
    @Environment(AppModel.self) private var model
    let tool: ToolID
    @State private var targeted = false

    var body: some View {
        let activity = model.activity(for: tool)
        HStack(spacing: 8) {
            Label(tool.label, systemImage: tool.symbol)
            Spacer(minLength: 4)
            if activity.working {
                ToolProgressRing(fraction: activity.progress)
                    .help(activity.paused ? "En pause" : "Traitement en cours")
            } else if activity.count > 0 {
                Text("\(activity.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .background {
            if targeted {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(.tint, lineWidth: 2)
                    .padding(-4)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.drop(urls, on: tool) > 0 || model.suggestion != nil
        } isTargeted: { targeted = $0 }
        .help(tool.shortcutDigit.map { "\(tool.label) (⌘\($0))" } ?? tool.label)
    }
}

/// Bottom of the sidebar: what is not a tool (recipes, history, Drop, settings).
struct SidebarFooter: View {
    @Environment(PreferencesStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Divider().padding(.bottom, 6)
            row("Recettes", symbol: "wand.and.stars", help: "Recettes du Finder et du menu Partager") {
                WindowRouter.shared.showSettings(tab: .finder)
            }
            row("Historique", symbol: "clock.arrow.circlepath", help: "Historique des traitements, avec annulation (⌘Y)") {
                AppDelegate.showHistory()
            }
            if DropServer.isConfigured(store.prefs.drop) {
                row("Drop", symbol: "arrow.up.circle", help: "Envois sur Drop (⇧⌘D)") { AppDelegate.showDrop() }
            }
            row("Réglages", symbol: "gearshape", help: "Réglages (⌘,)") { AppDelegate.showSettings() }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    private func row(_ title: String, symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarFooterButtonStyle())
        .help(help)
    }
}

private struct SidebarFooterButtonStyle: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.secondary)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.06 : 0))
            }
            .onHover { hovering = $0 }
    }
}

// MARK: - Tool page

/// The page of one tool. The pipeline tools keep their list and bottom bar.
struct ToolPage: View {
    @Environment(AppModel.self) private var model
    let tool: ToolID

    var body: some View {
        Group {
            if let mode = tool.processMode {
                ToolScaffold(tool: tool, isEmpty: model.items(for: mode).isEmpty,
                             onDrop: { model.drop($0, on: tool) > 0 || model.suggestion != nil }) {
                    FileListView()
                } bar: {
                    BottomBar()
                }
            } else if tool == .transcribe, let store = model.store(for: tool) {
                TranscribePage(store: store)
            } else if tool == .videoDownload {
                VideoDownloadPage()
            } else if let store = model.store(for: tool) {
                ToolStorePage(store: store)
            } else {
                ContentUnavailableView(tool.label, systemImage: tool.symbol, description: Text("Bientôt dans Forma."))
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { AddPanel.present(tool: tool) } label: { Label("Ajouter", systemImage: "plus") }
                    .help("Ajouter des fichiers ou des dossiers (⌘O)")
                Button { model.showPalette = true } label: { Label("Outils", systemImage: "command") }
                    .help("Aller à l'outil… (⌘K)")
            }
        }
    }
}

// MARK: - ⌘K palette

struct ToolPalette: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlighted: ToolID?
    @FocusState private var focused: Bool

    private var results: [ToolID] { ToolID.available.filter { $0.matches(query) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Aller à l'outil…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit { choose(highlighted ?? results.first) }
            }
            .padding(14)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(results) { tool in
                            row(tool).id(tool)
                        }
                        if results.isEmpty {
                            Text("Aucun outil ne correspond.")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 24)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: highlighted) { if let h = highlighted { proxy.scrollTo(h) } }
            }
            .frame(height: 260)
        }
        .frame(width: 440)
        .onAppear { focused = true; highlighted = results.first }
        .onChange(of: query) { highlighted = results.first }
        .onKeyPress(.downArrow) { step(1); return .handled }
        .onKeyPress(.upArrow) { step(-1); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    private func row(_ tool: ToolID) -> some View {
        Button { choose(tool) } label: {
            HStack(spacing: 10) {
                Image(systemName: tool.symbol).frame(width: 22).foregroundStyle(.tint)
                Text(tool.label)
                if let section = tool.section.title {
                    Text(section).foregroundStyle(.secondary)
                }
                Spacer()
                if let d = tool.shortcutDigit { Text("⌘\(d)").font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(highlighted == tool ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear))
            }
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = tool } }
    }

    private func step(_ delta: Int) {
        guard !results.isEmpty else { return }
        let i = highlighted.flatMap(results.firstIndex(of:)) ?? -delta
        highlighted = results[(i + delta + results.count) % results.count]
    }

    private func choose(_ tool: ToolID?) {
        guard let tool else { return }
        model.tool = tool
        dismiss()
    }
}
