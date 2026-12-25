import AppKit
import UniformTypeIdentifiers

/// « Transcrire et incruster » on a row of Convertir: waiting its turn, transcribing, or the message it left
/// (no speech, an error).
enum SubtitleJob: Equatable {
    case queued
    case running(fraction: Double, phase: String)
    case message(String, isError: Bool)

    var isActive: Bool {
        switch self {
        case .queued, .running: true
        case .message: false
        }
    }
}

/// The subtitles of the videos of Convertir (« Options de la vidéo »): a file chosen by hand, « Transcrire et
/// incruster », or none. One transcription runs at a time, with the model, language and terms of « Transcrire »; the
/// others wait their turn. A transcript is an SRT in `SubtitleCache`, deleted with its row or when Forma quits.
@MainActor
final class RowSubtitleActions {
    static let shared = RowSubtitleActions()

    private struct Queued {
        let item: FileItem
        let options: TranscribeOptions
    }

    /// A stop asked from the window, read by the transcription from any thread.
    private final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    private var queue: [Queued] = []
    private var current: (item: FileItem, task: Task<Void, Never>, stop: StopFlag)?

    private var model: AppModel { AppModel.shared }
    private var prefs: Preferences { PreferencesStore.shared.prefs }

    // MARK: Rows

    /// What « Transcrire et incruster » needs to know about a row of Convertir. Looking for a sidecar file reads the
    /// disk: only the action itself asks for it (`withSubtitles`), not the menus that count the rows.
    func row(_ item: FileItem, withSubtitles: Bool = false) -> TranscribeAndBurn.Row<FileItem.ID> {
        let snapshot = prefs.processing
        let target = item.overrideFormat ?? snapshot.target(for: item.url, kind: item.kind, mode: .convert)
        let outputIsVideo: Bool = if let target, target.kind == .video, case .video = target.writer { true } else { false }
        return TranscribeAndBurn.Row(id: item.id, isVideo: item.kind == .video, outputIsVideo: outputIsVideo,
                                     isWaiting: item.status == .pending || item.status == .cancelled,
                                     isTranscribing: item.subtitleJob?.isActive == true,
                                     hasSubtitles: withSubtitles && item.kind == .video && sidecarOrAttached(item) != nil)
    }

    /// Why the action is off for this row, nil when it can run.
    func refusal(_ item: FileItem) -> TranscribeAndBurn.Refusal? { TranscribeAndBurn.refusal(row(item)) }

    /// The rows of `items` the action would take.
    func eligible(_ items: [FileItem]) -> [FileItem] {
        let ids = Set(TranscribeAndBurn.eligible(items.map { row($0) }))
        return items.filter { ids.contains($0.id) }
    }

    /// The subtitles the conversion of this video would use now: the row's own, else the sidecar file
    /// (when Réglages › Vidéo picks it up).
    func sidecarOrAttached(_ item: FileItem) -> URL? {
        if let s = item.subtitle { return s.url }
        return prefs.processing.video.autoAttachSubtitles ? MediaEngine.sidecarSubtitle(for: item.url) : nil
    }

    // MARK: Transcrire et incruster

    /// Transcribes the eligible videos of `items` one after the other, then attaches each SRT, burned in. Asks first
    /// when « Haute qualité » cannot run, and before replacing subtitles a video already has.
    func transcribeAndBurn(_ items: [FileItem]) {
        let rows = items.map { row($0, withSubtitles: true) }
        let ids = TranscribeAndBurn.eligible(rows)
        var targets = items.filter { ids.contains($0.id) }
        guard !targets.isEmpty else {
            NSSound.beep()
            return
        }
        let options = prefs.tools.transcribe
        if let problem = BurnTranscript.readinessProblem(options) {
            explain(problem)
            return
        }
        let replacing = Set(TranscribeAndBurn.replacing(rows))
        if !replacing.isEmpty {
            switch confirmReplace(targets.filter { replacing.contains($0.id) }, others: targets.count - replacing.count) {
            case .replace: break
            case .othersOnly: targets.removeAll { replacing.contains($0.id) }
            case .cancel: return
            }
        }
        for item in targets {
            item.subtitleJob = .queued
            queue.append(Queued(item: item, options: options))
        }
        pump()
    }

    /// Stops the transcription of this row (or takes it out of the queue). Nothing is attached.
    func stop(_ item: FileItem) {
        if let c = current, c.item === item {
            c.stop.set()
            c.task.cancel()
            return
        }
        queue.removeAll { $0.item === item }
        if item.subtitleJob?.isActive == true { item.subtitleJob = nil }
    }

    /// A transcription is under way or waiting its turn (quitting can ask first, as for the tools).
    var isBusy: Bool { current != nil || !queue.isEmpty }

    /// Stops every transcription (quitting): nothing is attached.
    func stopAll() {
        for q in queue where q.item.subtitleJob?.isActive == true { q.item.subtitleJob = nil }
        queue.removeAll()
        if let c = current {
            c.stop.set()
            c.task.cancel()
        }
    }

    /// Waits until the transcription of this row is over (the conversion of the row needs its subtitles).
    func waitUntilDone(_ item: FileItem) async {
        while item.subtitleJob?.isActive == true, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    private func pump() {
        guard current == nil else { return }
        while !queue.isEmpty {
            let next = queue.removeFirst()
            guard next.item.subtitleJob == .queued else { continue }
            start(next)
            return
        }
    }

    private func start(_ q: Queued) {
        let item = q.item, options = q.options, video = item.url
        let stop = StopFlag()
        let throttle = ProgressThrottle()
        item.subtitleJob = .running(fraction: 0, phase: "Transcription…")
        let task = Task { [weak self] in
            let outcome: Result<BurnTranscript.Outcome, Error>
            do {
                outcome = .success(try await BurnTranscript.make(for: video, options: options, onPhase: { phase in
                    guard throttle.shouldEmit(phase.fraction) else { return }
                    Task { @MainActor in
                        if case .running = item.subtitleJob { item.subtitleJob = .running(fraction: phase.fraction, phase: phase.label) }
                    }
                }, shouldStop: { stop.isSet }))
            } catch {
                outcome = .failure(error)
            }
            self?.finish(item, outcome, stopped: stop.isSet)
        }
        current = (item, task, stop)
    }

    private func finish(_ item: FileItem, _ outcome: Result<BurnTranscript.Outcome, Error>, stopped: Bool) {
        current = nil
        defer { pump() }
        // A row taken out of the list meanwhile, or a stop: nothing is attached, nothing stays in the cache.
        let stillListed = model.convertItems.contains { $0 === item }
        if stopped || !stillListed {
            if case .success(.subtitles(let url, _)) = outcome { SubtitleCache.remove([url], folder: SubtitleCache.folder) }
            if stillListed { item.subtitleJob = nil }
            return
        }
        switch outcome {
        case .success(.subtitles(let url, let note)):
            replace(item, with: SubtitleAttachment(url: url, burn: true, source: .transcript, note: note))
            item.subtitleJob = nil
        case .success(.noSpeech(let message)):
            item.subtitleJob = .message(message, isError: false)
        case .failure(let error) where error is CancellationError:
            item.subtitleJob = nil
        case .failure(let error):
            item.subtitleJob = .message(error.localizedDescription, isError: true)
        }
    }

    // MARK: Files

    /// « Choisir un fichier… »: subtitles picked by hand for this video (.srt, .vtt, .ass, .ssa). They burn in when
    /// Réglages › Vidéo says so; the switch of the popover changes it for this video.
    func chooseFile(for item: FileItem) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = SubtitleAttachment.extensions.compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = item.url.deletingLastPathComponent()
        panel.message = "Sous-titres pour « \(item.name) » (.srt, .vtt, .ass ou .ssa)"
        panel.prompt = "Joindre"
        guard panel.runModal() == .OK, let url = panel.url, SubtitleAttachment.accepts(url) else { return }
        stop(item)
        replace(item, with: SubtitleAttachment(url: url, burn: prefs.processing.video.burnSubtitles, source: .file))
        item.subtitleJob = nil
    }

    /// Burned in or kept as a track, for this video.
    func setBurn(_ burn: Bool, for item: FileItem) {
        item.subtitle?.burn = burn
    }

    /// « Retirer »: the video goes back to the sidecar file, if any. A transcript is deleted.
    func clear(_ items: [FileItem]) {
        for item in items {
            stop(item)
            replace(item, with: nil)
            item.subtitleJob = nil
        }
    }

    /// Rows taken out of the list: their transcriptions stop and their transcripts leave the cache.
    func discard(_ items: [FileItem]) {
        for item in items where item.subtitle != nil || item.subtitleJob != nil {
            stop(item)
            replace(item, with: nil)
        }
    }

    private func replace(_ item: FileItem, with attachment: SubtitleAttachment?) {
        if let old = item.subtitle, old.isTranscript, old.url != attachment?.url {
            SubtitleCache.remove([old.url], folder: SubtitleCache.folder)
        }
        item.subtitle = attachment
    }

    // MARK: Dialogs

    private enum ReplaceChoice { case replace, othersOnly, cancel }

    private func confirmReplace(_ having: [FileItem], others: Int) -> ReplaceChoice {
        let alert = NSAlert()
        if having.count == 1, let item = having.first {
            alert.messageText = "Remplacer les sous-titres de « \(item.name) » ?"
            let current = sidecarOrAttached(item)?.lastPathComponent ?? ""
            alert.informativeText = item.subtitle?.isTranscript == true
                ? "La nouvelle transcription prendra la place de la précédente."
                : "La transcription prendra la place de « \(current) » pour cette vidéo. Ce fichier n'est ni modifié ni supprimé."
        } else {
            alert.messageText = "\(having.count) vidéos ont déjà des sous-titres. Les remplacer ?"
            alert.informativeText = "Pour ces vidéos, la transcription prendra la place des sous-titres actuels. Les fichiers de sous-titres choisis ou trouvés à côté des vidéos ne sont ni modifiés ni supprimés."
        }
        alert.addButton(withTitle: "Remplacer")
        if others > 0 { alert.addButton(withTitle: others == 1 ? "Seulement l'autre vidéo" : "Seulement les \(others) autres") }
        alert.addButton(withTitle: "Annuler")
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn: return .replace
        case .alertSecondButtonReturn: return others > 0 ? .othersOnly : .cancel
        default: return .cancel
        }
    }

    /// « Haute qualité » chosen in Transcrire, but its model or whisper-cli is missing: say where to get it.
    private func explain(_ problem: TranscriptionError) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch problem {
        case .whisperMissing:
            alert.messageText = "whisper.cpp n'est pas installé"
            alert.informativeText = "La transcription « Haute qualité », choisie dans Transcrire, a besoin de whisper-cli. Pour l'obtenir : \(Tool.whisper.installAdvice.text). Ou choisissez « Rapide » dans les options de Transcrire."
            alert.addButton(withTitle: "Ouvrir Transcrire")
            alert.addButton(withTitle: "Annuler")
            if alert.runModal() == .alertFirstButtonReturn { model.open(.transcribe) }
        default:
            alert.messageText = "Le modèle « Haute qualité » n'est pas sur ce Mac"
            alert.informativeText = "« Transcrire et incruster » utilise le modèle et la langue choisis dans Transcrire. Téléchargez le modèle (574 Mo, une seule fois) depuis Transcrire ou Réglages › Audio, ou choisissez « Rapide » dans les options de Transcrire."
            alert.addButton(withTitle: "Ouvrir Transcrire")
            alert.addButton(withTitle: "Ouvrir les Réglages")
            alert.addButton(withTitle: "Annuler")
            switch alert.runModal() {
            case .alertFirstButtonReturn: model.open(.transcribe)
            case .alertSecondButtonReturn: WindowRouter.shared.showSettings(tab: .audio)
            default: break
            }
        }
    }
}
