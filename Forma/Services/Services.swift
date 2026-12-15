import Foundation
import AppKit
import UserNotifications
import ServiceManagement
import CoreServices

// MARK: - Notifications

enum Notifier {
    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
    static func post(title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

// MARK: - Launch at login

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) {
        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
        catch { NSLog("Forma login item: \(error)") }
    }
}

// MARK: - Command-line tool

enum CLIInstaller {
    static let linkPath = "/usr/local/bin/forma"
    static var executable: String { Bundle.main.executableURL?.path ?? "/Applications/Forma.app/Contents/MacOS/Forma" }
    static var isInstalled: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath)) == executable
    }

    @discardableResult
    static func install() -> String? {
        let fm = FileManager.default
        if fm.isWritableFile(atPath: "/usr/local/bin") {
            try? fm.removeItem(atPath: linkPath)
            do { try fm.createSymbolicLink(atPath: linkPath, withDestinationPath: executable); return nil }
            catch { return error.localizedDescription }
        }
        return runPrivileged("mkdir -p /usr/local/bin && ln -sf '\(executable)' '\(linkPath)'")
    }

    @discardableResult
    static func uninstall() -> String? {
        if (try? FileManager.default.removeItem(atPath: linkPath)) != nil { return nil }
        return runPrivileged("rm -f '\(linkPath)'")
    }

    private static func runPrivileged(_ cmd: String) -> String? {
        let script = "do shell script \"\(cmd.replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        return err?[NSAppleScript.errorMessage] as? String
    }
}

// MARK: - Finder Services (right-click → Services)

final class ServicesProvider: NSObject {
    /// « Ajouter » opens the window on the tool that takes the files (the open one if it does, otherwise Convertir).
    /// It only adds them, as in 1.x: « Démarrer au dépôt » is for drops, not for this service.
    @objc func addFiles(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = fileURLs(pboard)
        Task { @MainActor in
            guard !urls.isEmpty else { NSSound.beep(); return }
            LaunchContext.becomeInteractive()
            AppDelegate.showMainWindow()
            let model = AppModel.shared
            let files = Pipeline.expand(urls)
            let tool = !files.isEmpty && files.allSatisfy(model.tool.takes) ? model.tool : .convert
            if model.drop(urls, on: tool, autoStart: false) == 0 { Toast.show("Aucun fichier compatible dans la sélection", symbol: "exclamationmark.triangle") }
        }
    }
    /// Tools run in the background (`RequestAction.tool`), without a window, in Finder name order.
    @objc func combinePDFs(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        runTool(.combinePDFs, pboard)
    }
    @objc func imagesToPDF(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        runTool(.imagesToPDF, pboard)
    }
    @objc func combineVideos(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        runTool(.combineVideos, pboard)
    }
    @objc func mergeAudio(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        runTool(.mergeAudio, pboard)
    }
    private func runTool(_ tool: ToolID, _ pb: NSPasteboard) {
        let urls = fileURLs(pb)
        Task { @MainActor in
            guard !urls.isEmpty else { NSSound.beep(); return }
            JobCenter.shared.submit(.tool(tool, source: .service, paths: urls.map(\.path)))
        }
    }
    private func fileURLs(_ pb: NSPasteboard) -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    @objc func convertFiles(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        handle(pboard, mode: .convert, start: true)
    }
    @objc func compressFiles(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        handle(pboard, mode: .compress, start: true)
    }
    @objc func upscaleFiles(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        handle(pboard, mode: .upscale, start: true)
    }
    @objc func dropFiles(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        Task { @MainActor in
            guard !urls.isEmpty else { NSSound.beep(); return }
            DropActions.upload(urls, source: .service)
        }
    }
    /// "Ajouter" fills the window as before; the other services run in the background (`JobCenter`), without a window.
    private func handle(_ pb: NSPasteboard, mode: ProcessMode?, start: Bool) {
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        Task { @MainActor in
            guard start, let mode else {
                AppDelegate.showMainWindow()
                let n = AppModel.shared.add(urls, mode: mode, autoStart: start)
                if n == 0 { Toast.show("Aucun fichier compatible dans la sélection", symbol: "exclamationmark.triangle") }
                return
            }
            guard !urls.isEmpty else { NSSound.beep(); return }
            JobCenter.shared.submit(ExternalRequest(source: .service, mode: mode, paths: urls.map(\.path)))
        }
    }
}

// Watched folders: Automation/FolderWatcher.swift.

/// Simple async semaphore.
actor AsyncLimiter {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(_ n: Int) { available = n }
    func run<T: Sendable>(_ body: @Sendable () async -> T) async -> T {
        await acquire()
        let r = await body()
        release()
        return r
    }
    private func acquire() async {
        if available > 0 { available -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    private func release() {
        if waiters.isEmpty { available += 1 } else { waiters.removeFirst().resume() }
    }
}

// MARK: - Scheduled batches

@MainActor
final class Scheduler {
    static let shared = Scheduler()
    private var timer: Timer?

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in MainActor.assumeIsolated { self.tick() } }
        tick()
    }

    func schedule(paths: [URL], mode: ProcessMode, at date: Date) {
        let job = ScheduledJob(paths: paths.map(\.path), mode: mode, date: date, snapshot: PreferencesStore.shared.prefs.processing)
        PreferencesStore.shared.prefs.scheduledJobs.append(job)
    }

    func cancel(_ id: UUID) { PreferencesStore.shared.prefs.scheduledJobs.removeAll { $0.id == id } }

    private func tick() {
        let model = AppModel.shared
        guard !model.isRunning else { return }
        let now = Date()
        guard let job = PreferencesStore.shared.prefs.scheduledJobs.sorted(by: { $0.date < $1.date }).first(where: { $0.date <= now }) else { return }
        cancel(job.id)
        let urls = job.paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            Notifier.post(title: "Tâche planifiée", body: "Les fichiers planifiés ne sont plus disponibles.")
            return
        }
        model.add(urls, mode: job.mode, autoStart: false)
        model.start(mode: job.mode, snapshot: job.snapshot, origin: .schedule)
    }
}
