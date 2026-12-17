import Foundation

/// A downloaded link: the video (playable by QuickTime), its transcript if one was asked, and what to tell the user.
struct DownloadedVideo: Sendable {
    enum TranscriptSource: Sendable { case captions, onDevice }
    var file: URL
    var transcript: URL?
    var transcriptSource: TranscriptSource?
    var warning: String?
    var historyID: UUID?
}

/// One link, end to end, the same for the window and the CLI: read the link (unless already read), download it in
/// its own folder, make it playable by QuickTime, move it to `folder` under a free name from the title, save the
/// transcript (the site's subtitles, otherwise a transcription on this Mac), and record it in the history.
enum DownloadJob {
    static func run(link: String, probe given: VideoProbe?, quality: DownloadQuality, folder: URL,
                    transcript: TranscribeOptions?, binary: YtDlpBinary, ctx: ToolContext,
                    onProgress: @escaping @Sendable (VideoDownloader.Progress) -> Void) async throws -> DownloadedVideo {
        let started = Date()
        let probe: VideoProbe
        if let given { probe = given } else {
            onProgress(.init(stage: .downloading, fraction: nil, label: "Lecture du lien…"))
            probe = try await VideoDownloader.probe(link, binary: binary)
        }
        try ctx.checkCancelled()
        let fm = FileManager.default
        let subtitleLanguage = transcript != nil ? probe.subtitleLanguage(preferred: Locale.preferredLanguages) : nil
        let request = VideoDownloader.Request(link: link, quality: quality, subtitleLanguage: subtitleLanguage,
                                              subtitleFormat: transcript?.format == .vtt ? "vtt" : "srt")
        let workspace = try VideoDownloader.Workspace.open(for: request)
        // A stop or a failure before the video is in place leaves the folder, and its partial files, for the next
        // attempt. Once the video is in place, the folder goes.
        var placed = false
        defer { workspace.close(keep: !placed) }
        let outcome = try await ctx.cancellable {
            try await VideoDownloader.download(request, in: workspace, binary: binary,
                                               estimate: probe.estimatedSize(quality, av1: YtDlp.av1Playable), onProgress: onProgress)
        }
        let playable = try await VideoDownloader.ensurePlayable(outcome.file, in: workspace, onProgress: onProgress)
        // "<titre>.mp4" (and "<titre>.srt"), or "<titre> 2.mp4"… when one of them is taken: nothing is replaced.
        let exts = [playable.pathExtension.lowercased()] + (transcript.map { [$0.format.ext] } ?? [])
        let base = DownloadNaming.freeBase(DownloadNaming.base(title: probe.title), exts: exts) {
            fm.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        let file = try VideoDownloader.place(playable, in: folder, base: base)
        placed = true
        let ext = file.pathExtension.lowercased()
        var result = DownloadedVideo(file: file)
        var outputs = [file]

        if let options = transcript {
            do {
                if let sub = outcome.subtitles.first {
                    result.transcript = try saveCaptions(sub, as: options.format, next: file, ctx: ctx)
                    result.transcriptSource = .captions
                } else {
                    onProgress(.init(stage: .transcribing, fraction: 0, label: "Transcription…"))
                    let r = try await Transcription.run(file, options, onPhase: { phase in
                        onProgress(.init(stage: .transcribing, fraction: phase.fraction, label: phase.label))
                    }, shouldStop: { ctx.isCancelled })
                    try ctx.checkCancelled()
                    if r.hasSpeech {
                        result.transcript = try TranscribeRunner().write(r, of: file, format: options.format, ctx: ctx)
                        result.transcriptSource = .onDevice
                    } else {
                        result.warning = "Pas de parole : aucune transcription"
                    }
                }
            } catch is CancellationError {
                // Stopped during the transcription: the video is there, and stays in the history (undo works).
                result.warning = "Transcription arrêtée"
            } catch {
                // The video is there: a transcript that fails does not undo it.
                result.warning = "Transcription impossible : \(error.localizedDescription)"
            }
        }
        if let t = result.transcript { outputs.append(t) }
        var note = link
        if let h = probe.resultHeight(quality, av1: YtDlp.av1Playable), quality != .audioOnly { note += " · \(h)p" }
        if result.transcriptSource == .captions { note += " · sous-titres du site" }
        result.historyID = ctx.record(inputs: [file], outputs: outputs, formatName: ext.uppercased(), note: note, started: started)
        return result
    }

    /// The site's subtitles (`video.<lang>.srt`, in the download's folder) as `<name>.<format>` beside the video,
    /// rewritten in the transcript format (plain text for TXT).
    static func saveCaptions(_ sub: URL, as format: TranscriptFormat, next video: URL, ctx: ToolContext) throws -> URL {
        let text = (try? String(contentsOf: sub, encoding: .utf8)) ?? ""
        let cues = CaptionReader.cues(text)
        let body: String
        switch format {
        case .srt: body = CaptionWriter.srt(cues)
        case .vtt: body = CaptionWriter.vtt(cues)
        case .txt: body = CaptionWriter.text(CaptionReader.words(cues))
        }
        let destination = try ctx.destination(base: ToolNaming.base(video), ext: format.ext, near: video)
        let temp = ctx.temporary(for: destination)
        defer { ctx.cleanUp() }
        try body.write(to: temp, atomically: false, encoding: .utf8)
        let out = try ctx.commit(temp, to: destination)
        try? FileManager.default.removeItem(at: sub)
        return out
    }
}

/// « Télécharger une vidéo » as a runner (registry, requests): each input is a web link. Options are the tool's own
/// (`Preferences.tools.videoDownload`); the transcript, when asked, uses the options of « Transcrire ».
/// The CLI calls `DownloadJob` itself, to report link by link.
struct VideoDownloadRunner: ToolRunner {
    static let tool = ToolID.videoDownload
    static var defaults: VideoDownloadOptions { VideoDownloadOptions() }

    func run(_ inputs: [URL], _ options: VideoDownloadOptions, _ ctx: ToolContext) async throws -> [URL] {
        let links = inputs.filter { !$0.isFileURL }
        guard !links.isEmpty else { throw ToolError("Télécharger une vidéo prend des liens web, pas des fichiers.") }
        guard let binary = await YtDlp.locate() else { throw DownloadError(failure: .toolMissing, detail: "") }
        let folder = ctx.outputOverride ?? options.destination
        let transcription = options.includeTranscript ? PreferencesStore.loadSnapshot().tools.transcribe : nil
        var written: [URL] = []
        for link in links {
            try ctx.checkCancelled()
            let r = try await DownloadJob.run(link: link.absoluteString, probe: nil, quality: options.quality, folder: folder,
                                              transcript: transcription, binary: binary, ctx: ctx, onProgress: { _ in })
            written.append(r.file)
            if let t = r.transcript { written.append(t) }
        }
        return written
    }
}
