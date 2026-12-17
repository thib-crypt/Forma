import Foundation
import AVFoundation
import CoreMedia
import NaturalLanguage
import Speech
import os

// « Transcrire »: the audio of a file (audio or video, read by AVFoundation) → timed words. Two backends:
// - « Rapide »: Apple's SpeechAnalyzer / SpeechTranscriber (macOS 26), language models managed by the system
//   (AssetInventory). No language detection there: « Automatique » transcribes a short trial in the system's language
//   and in English, checks the text with NLLanguageRecognizer, and switches if needed.
// - « Haute qualité »: whisper.cpp (WhisperEngine.swift), the model downloaded once (TranscriptionModels.swift).
// Files AVFoundation does not open (MKV, WebM, AVI…) are read through ffmpeg first (`ReadableSound`).
// Compiles on its own with swiftc (with Forma/Shared and Core/Tools.swift) for measurements.

enum TranscriptionError: LocalizedError, Equatable {
    case noAudio(String)
    case unreadable(String, String)
    case unsupportedLanguage(String)
    /// With the language the text seems to be in when its model is not installed yet (« Automatique » only tries
    /// installed languages).
    case languageNotDetected(String?)
    case modelInstallFailed(String)
    case whisperMissing
    case modelMissing
    case whisperFailed(String)

    var errorDescription: String? {
        switch self {
        case .noAudio(let name): "« \(name) » n'a pas de piste audio."
        case .unreadable(let name, let detail): "Impossible de lire le son de « \(name) »\(detail.isEmpty ? "" : " : \(detail)")."
        case .unsupportedLanguage(let code):
            "« Rapide » ne connaît pas le \(TranscriptionLanguages.name(code).lowercased()). Passez en « Haute qualité » (99 langues)."
        case .languageNotDetected(nil):
            "Langue non reconnue parmi celles de « Rapide ». Choisissez la langue dans les options, ou passez en « Haute qualité »."
        case .languageNotDetected(let code?):
            "La langue semble être : \(TranscriptionLanguages.name(code).lowercased()). Son modèle n'est pas encore installé : choisissez « \(TranscriptionLanguages.name(code)) » dans les options, il s'installera une fois pour toutes."
        case .modelInstallFailed(let detail): "Le modèle de langue d'Apple n'a pas pu s'installer : \(detail)"
        case .whisperMissing: "whisper-cli n'est pas installé. Dans le Terminal : brew install whisper-cpp"
        case .modelMissing: "Le modèle « Haute qualité » n'est pas sur ce Mac. Téléchargez-le depuis l'outil Transcrire."
        case .whisperFailed(let detail): "La transcription s'est arrêtée sur une erreur : \(detail)"
        }
    }
}

extension TranscriptionError {
    /// The same error, about `name` when it was about `temporary` (the sound decoded from it by ffmpeg).
    func about(_ name: String, insteadOf temporary: String) -> TranscriptionError {
        switch self {
        case .noAudio(let n) where n == temporary: .noAudio(name)
        case .unreadable(let n, let detail) where n == temporary: .unreadable(name, detail)
        default: self
        }
    }
}

/// What a transcription gives: words with their times, the language used, and how many words « Noms et termes »
/// corrected.
struct TranscriptionResult: Sendable {
    var words: [CaptionWord]
    var language: String
    var duration: Double
    var corrections = 0
    var hasSpeech: Bool { CaptionWriter.hasSpeech(words) }
}

// MARK: - Audio

/// Reads the first audio track of an audio or video file as PCM, buffer by buffer (pull: nothing is read ahead of the
/// consumer), in the format asked for.
final class AudioPCMReader: @unchecked Sendable {
    let duration: Double
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let format: AVAudioFormat
    private let lock = NSLock()
    private var finished = false
    private(set) var position: Double = 0
    var shouldStop: @Sendable () -> Bool = { false }

    init(url: URL, format: AVAudioFormat, range: CMTimeRange? = nil) async throws {
        let asset = AVURLAsset(url: url)
        let name = url.lastPathComponent
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .audio) } catch {
            throw TranscriptionError.unreadable(name, error.localizedDescription)
        }
        guard let track = tracks.first else { throw TranscriptionError.noAudio(name) }
        duration = (try? await asset.load(.duration).seconds).flatMap { $0.isFinite ? $0 : nil } ?? 0
        do { reader = try AVAssetReader(asset: asset) } catch {
            throw TranscriptionError.unreadable(name, error.localizedDescription)
        }
        let isFloat = format.commonFormat == .pcmFormatFloat32
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: isFloat ? 32 : 16,
            AVLinearPCMIsFloatKey: isFloat,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: !format.isInterleaved && format.channelCount > 1,
        ]
        output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        if let range { reader.timeRange = range }
        self.format = format
        guard reader.startReading() else {
            throw TranscriptionError.unreadable(name, reader.error?.localizedDescription ?? "")
        }
    }

    /// The next buffer and its time in the file, or nil at the end (or once `shouldStop`).
    func next() -> (buffer: AVAudioPCMBuffer, start: CMTime)? {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return nil }
        while true {
            if shouldStop() { finish(); return nil }
            guard let sample = output.copyNextSampleBuffer() else { finish(); return nil }
            let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { continue }
            buffer.frameLength = frames
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                                      into: buffer.mutableAudioBufferList)
            guard status == noErr else { continue }
            let start = CMSampleBufferGetPresentationTimeStamp(sample)
            position = start.seconds + Double(frames) / format.sampleRate
            return (buffer, start)
        }
    }

    private func finish() {
        finished = true
        if reader.status == .reading { reader.cancelReading() }
    }

    func cancel() { lock.withLock { finish() } }

    /// Length of the sound of `url`: read by AVFoundation, else by ffprobe (MKV, WebM…). Throws `noAudio` when the
    /// file has no audio stream at all, `unreadable` when it cannot be read.
    static func audioDuration(_ url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        if let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty {
            let d = (try? await asset.load(.duration).seconds) ?? 0
            return d.isFinite ? d : 0
        }
        return try await FFSound.probe(url)
    }

    /// AVFoundation opens the file and can decode its first audio track.
    static func avFoundationReads(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return false }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        guard reader.canAdd(output) else { return false }
        reader.add(output)
        defer { reader.cancelReading() }
        return reader.startReading()
    }

    /// Writes the audio of `url` as a 16 kHz mono 16-bit WAV (what whisper.cpp reads).
    static func writeWhisperWAV(from url: URL, to wav: URL, progress: @escaping @Sendable (Double) -> Void,
                                shouldStop: @escaping @Sendable () -> Bool) async throws -> Double {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        let reader = try await AudioPCMReader(url: url, format: format)
        reader.shouldStop = shouldStop
        let file = try AVAudioFile(forWriting: wav, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        while let (buffer, _) = reader.next() {
            try file.write(from: buffer)
            if reader.duration > 0 { progress(min(1, reader.position / reader.duration)) }
        }
        if shouldStop() { throw CancellationError() }
        return reader.duration
    }
}

// MARK: - Sound AVFoundation does not open

/// The sound of a file in a form AVFoundation reads. AVFoundation opens neither MKV nor WebM (nor AVI, MPEG-TS…):
/// when ffprobe sees an audio stream in them, ffmpeg decodes it into a temporary 16 kHz mono WAV — what both
/// transcribers use anyway —, padded with silence where its timestamps say so, so the times stay those of the file.
struct ReadableSound: Sendable {
    /// The file itself, or the temporary WAV.
    let url: URL
    /// The temporary folder of the WAV, removed by `discard()`.
    let temporary: URL?

    func discard() {
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
    }

    /// `progress`: 0…1 while ffmpeg decodes (only for the files AVFoundation does not open).
    static func prepare(_ url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in },
                        shouldStop: @escaping @Sendable () -> Bool = { false }) async throws -> ReadableSound {
        if await AudioPCMReader.avFoundationReads(url) { return ReadableSound(url: url, temporary: nil) }
        let name = url.lastPathComponent
        let duration = try await FFSound.probe(url)      // no audio stream, or not readable at all: says so
        guard let ffmpeg = Tool.ffmpeg.path else {
            throw TranscriptionError.unreadable(name, "macOS ne lit pas ce format ; installez FFmpeg (brew install ffmpeg)")
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("forma-sound-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let wav = folder.appendingPathComponent("sound.wav")
        let args = ["-hide_banner", "-nostdin", "-y", "-v", "error", "-progress", "pipe:1", "-nostats", "-i", url.path,
                    "-map", "0:a:0", "-vn", "-sn", "-dn", "-af", "aresample=async=1:first_pts=0",
                    "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", "-f", "wav", wav.path]
        let result: ProcessRunner.Result
        do {
            result = try await ProcessRunner.run(ffmpeg, args, timeout: max(1800, duration)) { line in
                if line.hasPrefix("out_time_us="), duration > 0, let us = Double(line.dropFirst(12)) {
                    progress(min(1, us / 1_000_000 / duration))
                }
            }
        } catch {
            try? fm.removeItem(at: folder)
            if shouldStop() || error is CancellationError { throw CancellationError() }
            throw TranscriptionError.unreadable(name, error.localizedDescription)
        }
        if shouldStop() || Task.isCancelled {
            try? fm.removeItem(at: folder)
            throw CancellationError()
        }
        guard result.status == 0, wav.fileSize > 44 else {
            try? fm.removeItem(at: folder)
            let detail = result.stderr.split(whereSeparator: \.isNewline).last.map { String($0.prefix(200)) } ?? ""
            throw TranscriptionError.unreadable(name, detail.isEmpty ? "FFmpeg n'a pas pu décoder le son" : detail)
        }
        progress(1)
        return ReadableSound(url: wav, temporary: folder)
    }
}

/// ffprobe's view of a file's sound.
enum FFSound {
    /// The length of the file's sound. Throws `noAudio` when it has no audio stream, `unreadable` when ffprobe cannot
    /// read it (or is missing: then nothing tells a silent file from an unreadable one).
    static func probe(_ url: URL) async throws -> Double {
        let name = url.lastPathComponent
        guard let ffprobe = Tool.ffprobe.path else {
            throw TranscriptionError.unreadable(name, "macOS ne lit pas ce format ; installez FFmpeg (brew install ffmpeg)")
        }
        let r = try await ProcessRunner.run(ffprobe, ["-v", "error", "-select_streams", "a", "-show_entries",
                                                      "stream=index,duration:format=duration", "-of", "json", url.path],
                                            timeout: 60)
        guard r.status == 0, let json = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any] else {
            throw TranscriptionError.unreadable(name, "fichier abîmé ou format inconnu")
        }
        guard let stream = (json["streams"] as? [[String: Any]])?.first else { throw TranscriptionError.noAudio(name) }
        let format = json["format"] as? [String: Any]
        let d = Double(stream["duration"] as? String ?? "") ?? Double(format?["duration"] as? String ?? "") ?? 0
        return d.isFinite && d > 0 ? d : 0
    }
}

// MARK: - « Rapide »: Apple's SpeechTranscriber

enum AppleTranscriber {
    /// Language codes Apple's transcriber covers on this Mac ("fr", "en", "de"…).
    static func supportedLanguages() async -> Set<String> {
        Set(await SpeechTranscriber.supportedLocales.compactMap { $0.language.languageCode?.identifier })
    }

    /// Language codes whose model is already on this Mac.
    static func installedLanguages() async -> [String] {
        var seen = Set<String>()
        return await SpeechTranscriber.installedLocales.compactMap { $0.language.languageCode?.identifier }
            .filter { seen.insert($0).inserted }.sorted()
    }

    /// The transcriber's locale for a language code, preferring the Mac's own region ("fr" → fr-FR here, fr-CA in
    /// Québec), then the language's usual region ("en" → en-US, "de" → de-DE, "pt" → pt-BR). nil when the language is
    /// not covered.
    ///
    /// `supportedLocale(equivalentTo:)` answers a region it does not have with any variant of the language (en-FR →
    /// en-IN, de-FR → de-AT, es-FR → es-US): a regional answer counts only when its region is the one asked for.
    static func locale(for code: String) async -> Locale? {
        let preferred = Locale.preferredLanguages.compactMap { Locale(identifier: $0) }
            .first { $0.language.languageCode?.identifier == code }
        let usual = Locale.Language(identifier: Locale.Language(identifier: code).maximalIdentifier).region?.identifier
        let regions = [preferred?.region?.identifier, Locale.current.region?.identifier, usual].compactMap { $0 }
        var seen = Set<String>()
        for region in regions where seen.insert(region).inserted {
            if let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "\(code)_\(region)")),
               l.region?.identifier == region { return l }
        }
        if let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: code)) { return l }
        return await SpeechTranscriber.supportedLocales.first { $0.language.languageCode?.identifier == code }
    }

    /// The model of this language is installed for Forma (reserved and on this Mac): « Automatique » tries it
    /// without installing anything.
    static func isInstalled(_ code: String) async -> Bool {
        guard let locale = await locale(for: code) else { return false }
        let module = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        return await AssetInventory.status(forModules: [module]) == .installed
    }

    /// Installs the language model if the system does not have it yet (a one-time download by macOS). At the limit of
    /// reserved languages, the one Forma used least recently gives its place first.
    static func ensureAssets(_ module: SpeechTranscriber, locale: Locale, progress: (@Sendable (Double) -> Void)?) async throws {
        do {
            // A language that needs a place of its own (not reserved yet; an unsupported one would fail anyway).
            if await AssetInventory.status(forModules: [module]) == .supported {
                let others = SpeechLanguageUse.inUse.subtracting([SpeechReservations.key(locale)])
                await SpeechReservations.makeRoom(for: locale, in: AppleAssetInventory(), lastUse: SpeechLanguageUse.load(),
                                                  inUse: others)
            }
            guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else { return }
            let watcher = Task {
                while !Task.isCancelled {
                    progress?(request.progress.fractionCompleted)
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            defer { watcher.cancel() }
            try await request.downloadAndInstall()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TranscriptionError.modelInstallFailed(error.localizedDescription)
        }
    }

    struct Phase: Sendable {
        /// "Installation du modèle de langue…", "Détection de la langue…", "Transcription…"
        var label: String
        var fraction: Double
    }

    /// Transcribes the audio of `url`. `language`: a code or `auto`.
    static func transcribe(_ url: URL, language: String, onPhase: @escaping @Sendable (Phase) -> Void = { _ in },
                           shouldStop: @escaping @Sendable () -> Bool = { false }) async throws -> TranscriptionResult {
        let locale: Locale
        if language == TranscriptionLanguages.auto {
            onPhase(Phase(label: "Détection de la langue…", fraction: 0))
            locale = try await detectLocale(url, onPhase: onPhase, shouldStop: shouldStop)
        } else {
            guard let l = await self.locale(for: language) else { throw TranscriptionError.unsupportedLanguage(language) }
            locale = l
        }
        let code = locale.language.languageCode?.identifier ?? language
        let run = try await analyze(url, locale: locale, range: nil, confidence: false, onPhase: onPhase, shouldStop: shouldStop)
        return TranscriptionResult(words: run.words, language: code, duration: run.duration)
    }

    struct Run: Sendable {
        var words: [CaptionWord]
        var duration: Double
        var confidence: Double
        var text: String { words.map(\.text).joined() }
    }

    /// One pass of the analyzer over the file (or `range` of it).
    static func analyze(_ url: URL, locale: Locale, range: CMTimeRange?, confidence: Bool,
                        onPhase: @escaping @Sendable (Phase) -> Void, shouldStop: @escaping @Sendable () -> Bool) async throws -> Run {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: confidence ? [.audioTimeRange, .transcriptionConfidence] : [.audioTimeRange])
        SpeechLanguageUse.begin(locale)
        defer { SpeechLanguageUse.end(locale) }
        if range == nil {
            try await ensureAssets(transcriber, locale: locale) { onPhase(Phase(label: "Installation du modèle de langue…", fraction: $0)) }
        } else {
            try await ensureAssets(transcriber, locale: locale, progress: nil)
        }
        SpeechLanguageUse.note(locale)
        if shouldStop() { throw CancellationError() }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw TranscriptionError.modelInstallFailed("aucun format audio compatible")
        }
        let reader = try await AudioPCMReader(url: url, format: format, range: range)
        reader.shouldStop = shouldStop
        let total = range.map { $0.duration.seconds } ?? reader.duration
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .whileInUse))

        let collector = Task { () throws -> (fragments: [(String, Double?, Double?)], confidence: Double) in
            var fragments: [(String, Double?, Double?)] = []
            var weighted = 0.0, weight = 0.0
            for try await result in transcriber.results where result.isFinal {
                let text = result.text
                for run in text.runs {
                    let s = String(text[run.range].characters)
                    if let r = run.audioTimeRange {
                        fragments.append((s, r.start.seconds, r.end.seconds))
                    } else {
                        fragments.append((s, nil, nil))
                    }
                    if confidence, let c = run.transcriptionConfidence {
                        let w = Double(s.trimmingCharacters(in: .whitespaces).count)
                        weighted += c * w
                        weight += w
                    }
                }
                if range == nil, total > 0 {
                    onPhase(Phase(label: "Transcription…", fraction: min(0.99, result.range.end.seconds / total)))
                }
            }
            return (fragments, weight > 0 ? weighted / weight : 0)
        }

        let input = AsyncStream<AnalyzerInput> {
            guard let (buffer, start) = reader.next() else { return nil }
            return AnalyzerInput(buffer: buffer, bufferStartTime: start)
        }
        do {
            let last = try await analyzer.analyzeSequence(input)
            if shouldStop() {
                await analyzer.cancelAndFinishNow()
                collector.cancel()
                throw CancellationError()
            }
            if let last { try await analyzer.finalizeAndFinish(through: last) } else { await analyzer.cancelAndFinishNow() }
        } catch {
            reader.cancel()
            await analyzer.cancelAndFinishNow()
            collector.cancel()
            if shouldStop() || error is CancellationError { throw CancellationError() }
            throw TranscriptionError.unreadable(url.lastPathComponent, error.localizedDescription)
        }
        let collected = try await collector.value
        let words = CaptionSegmenter.words(from: collected.fragments.map { (text: $0.0, start: $0.1, end: $0.2) })
        return Run(words: words, duration: reader.duration, confidence: collected.confidence)
    }

    // MARK: Language

    /// « Automatique »: 20 s of the file (taken a little after the start, past any jingle) transcribed in the Mac's
    /// language and in English; the text of each is checked with NLLanguageRecognizer. The language that both reads
    /// as itself and has the higher recognition confidence wins; a third language that the text clearly is gets one
    /// trial of its own. Only languages already installed are tried (a trial never downloads a model nor takes one
    /// of the app's few reserved places), except the Mac's language on first use, when none is installed.
    static func detectLocale(_ url: URL, onPhase: @escaping @Sendable (Phase) -> Void,
                             shouldStop: @escaping @Sendable () -> Bool) async throws -> Locale {
        let duration = try await AudioPCMReader.audioDuration(url)
        let supported = await supportedLanguages()
        let system = Locale.preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier } ?? "en"
        var installed = Set<String>()
        for code in Set([system, "en"]) where supported.contains(code) {
            if await isInstalled(code) { installed.insert(code) }
        }
        let candidates = SpeechReservations.trialLanguages(system: system, supported: supported, installed: installed)
        guard !candidates.isEmpty else { throw TranscriptionError.languageNotDetected(nil) }

        let windows = trialWindows(duration: duration)
        var trials: [String: Trial] = [:]
        func trial(_ code: String) async throws -> Trial? {
            if let t = trials[code] { return t }
            guard let locale = await locale(for: code) else { return nil }
            var best: Trial?
            for w in windows {
                if shouldStop() { throw CancellationError() }
                let run = try await analyze(url, locale: locale, range: w, confidence: true, onPhase: { _ in }, shouldStop: shouldStop)
                let t = Trial(code: code, locale: locale, text: run.text, confidence: run.confidence)
                best = t
                if t.wordCount >= 8 { break }   // enough to judge; otherwise try the next window
            }
            trials[code] = best
            return best
        }

        for code in candidates { _ = try await trial(code) }
        // A third language the text clearly is (Spanish heard by the French model still reads as Spanish).
        let others = Set(trials.values.compactMap { t -> String? in
            guard let (lang, p) = t.dominant, p >= 0.6, lang != t.code, supported.contains(lang) else { return nil }
            return lang
        }).subtracting(trials.keys)
        var notInstalled: String?
        for code in others.sorted() {
            if await isInstalled(code) { _ = try await trial(code) } else if notInstalled == nil { notInstalled = code }
        }

        if trials.values.allSatisfy({ $0.wordCount == 0 }) {
            // Nothing heard in the trial windows: the full pass will tell whether there is speech at all.
            return trials[candidates[0]]!.locale
        }
        let agreeing = trials.values.filter { $0.agrees }
        if let best = agreeing.max(by: { $0.confidence < $1.confidence }), best.confidence >= 0.3 {
            return best.locale
        }
        throw TranscriptionError.languageNotDetected(notInstalled)
    }

    struct Trial: Sendable {
        var code: String
        var locale: Locale
        var text: String
        var confidence: Double
        var wordCount: Int { text.split(separator: " ").count }
        var dominant: (String, Double)? {
            let r = NLLanguageRecognizer()
            r.processString(text)
            guard let (lang, p) = r.languageHypotheses(withMaximum: 1).first else { return nil }
            return (lang.rawValue.split(separator: "-").first.map(String.init) ?? lang.rawValue, p)
        }
        /// The text reads as the language it was transcribed in.
        var agrees: Bool {
            guard let (lang, p) = dominant else { return false }
            return lang == code && p >= 0.5
        }
    }

    /// Where to listen for the trial: 20 s starting at 10 % of the file (at most 1 min in), then the next 20 s.
    static func trialWindows(duration: Double) -> [CMTimeRange] {
        guard duration > 25 else { return [CMTimeRange(start: .zero, duration: CMTime(seconds: max(1, duration), preferredTimescale: 600))] }
        let start = min(60, duration * 0.1)
        return [start, start + 20].filter { $0 < duration - 5 }.map {
            CMTimeRange(start: CMTime(seconds: $0, preferredTimescale: 600), duration: CMTime(seconds: min(20, duration - $0), preferredTimescale: 600))
        }
    }

    // MARK: Reserved languages

    /// Apple's inventory, as `SpeechReservations` sees it.
    struct AppleAssetInventory: SpeechLocaleInventory {
        var maximumReserved: Int { AssetInventory.maximumReservedLocales }
        func reserved() async -> [Locale] { await AssetInventory.reservedLocales }
        func release(_ locale: Locale) async -> Bool { await AssetInventory.release(reservedLocale: locale) }
    }

    // MARK: Noms et termes

    /// The correction pass of « Noms et termes », with the language's own words left alone (word embeddings of
    /// NaturalLanguage, available offline for the main languages).
    static func correctTerms(_ words: [CaptionWord], terms: [String], language: String) -> TermCorrector.Result {
        guard !terms.isEmpty else { return TermCorrector.Result(words: words, replacements: 0) }
        let embedding = NLEmbedding.wordEmbedding(for: NLLanguage(rawValue: language))
        return TermCorrector.correct(words, terms: terms) { word in
            guard let embedding else { return false }
            return embedding.contains(word)
        }
    }
}

/// When Forma last used each of Apple's language models (Application Support/Forma/speech-languages.json), and which
/// ones are in use right now: when a new language needs a place, the least recently used one gives its own.
enum SpeechLanguageUse {
    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Forma/speech-languages.json")
    }

    private static let running = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])
    private static let writing = NSLock()

    static func load() -> [String: Date] {
        SpeechReservations.decode(try? Data(contentsOf: file))
    }

    /// Notes that `locale` was used now (the app and the CLI share the file; the last write wins, which is enough).
    static func note(_ locale: Locale) {
        writing.withLock {
            var uses = load()
            uses[SpeechReservations.key(locale)] = Date()
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? SpeechReservations.encode(uses).write(to: file, options: .atomic)
        }
    }

    static func begin(_ locale: Locale) {
        running.withLock { $0[SpeechReservations.key(locale), default: 0] += 1 }
    }

    static func end(_ locale: Locale) {
        running.withLock {
            let k = SpeechReservations.key(locale)
            if let n = $0[k], n > 1 { $0[k] = n - 1 } else { $0[k] = nil }
        }
    }

    /// Languages a transcription of this process is using: never given back under its feet.
    static var inUse: Set<String> { running.withLock { Set($0.keys) } }
}
