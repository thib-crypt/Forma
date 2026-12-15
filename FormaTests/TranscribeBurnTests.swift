import Foundation
import Testing

@Suite("Convertir · Transcrire et incruster")
struct TranscribeBurnTests {
    private typealias Row = TranscribeAndBurn.Row<Int>

    // MARK: Rows taken

    @Test func onlyWaitingVideosToAVideoFormatAreTaken() {
        let rows = [
            Row(id: 1, isVideo: true, outputIsVideo: true, isWaiting: true),
            Row(id: 2, isVideo: false, outputIsVideo: false, isWaiting: true),                       // audio file
            Row(id: 3, isVideo: true, outputIsVideo: false, isWaiting: true),                        // video → MP3 or GIF
            Row(id: 4, isVideo: true, outputIsVideo: true, isWaiting: false),                        // converted already
            Row(id: 5, isVideo: true, outputIsVideo: true, isWaiting: true, isTranscribing: true),   // under way
            Row(id: 6, isVideo: true, outputIsVideo: true, isWaiting: true, hasSubtitles: true),
        ]
        #expect(TranscribeAndBurn.eligible(rows) == [1, 6])
        #expect(TranscribeAndBurn.eligible([Row]()).isEmpty)
    }

    @Test func refusalsSayWhy() {
        #expect(TranscribeAndBurn.refusal(Row(id: 0, isVideo: false, outputIsVideo: false, isWaiting: true)) == .notVideo)
        #expect(TranscribeAndBurn.refusal(Row(id: 0, isVideo: true, outputIsVideo: false, isWaiting: true)) == .outputNotVideo)
        #expect(TranscribeAndBurn.refusal(Row(id: 0, isVideo: true, outputIsVideo: true, isWaiting: false)) == .notWaiting)
        // A transcription under way is what the row shows first, even once the row has started converting.
        #expect(TranscribeAndBurn.refusal(Row(id: 0, isVideo: true, outputIsVideo: true, isWaiting: false, isTranscribing: true)) == .transcribing)
        #expect(TranscribeAndBurn.refusal(Row(id: 0, isVideo: true, outputIsVideo: true, isWaiting: true)) == nil)
        for r in [TranscribeAndBurn.Refusal.notVideo, .outputNotVideo, .notWaiting, .transcribing] {
            #expect(!r.reason.isEmpty)
        }
    }

    @Test func subtitlesAlreadyThereAreAskedAboutOnlyForRowsTaken() {
        let rows = [
            Row(id: 1, isVideo: true, outputIsVideo: true, isWaiting: true, hasSubtitles: true),
            Row(id: 2, isVideo: true, outputIsVideo: true, isWaiting: true),
            Row(id: 3, isVideo: true, outputIsVideo: true, isWaiting: false, hasSubtitles: true),   // not taken
        ]
        #expect(TranscribeAndBurn.replacing(rows) == [1])
    }

    @Test func menuTitleCountsVideos() {
        #expect(TranscribeAndBurn.menuTitle(count: 1) == "Transcrire et incruster les sous-titres")
        #expect(TranscribeAndBurn.menuTitle(count: 0) == "Transcrire et incruster les sous-titres")
        #expect(TranscribeAndBurn.menuTitle(count: 3) == "Transcrire et incruster les sous-titres (3 vidéos)")
    }

    @Test func attachableExtensions() {
        for name in ["a.srt", "a.VTT", "a.ass", "a.Ssa"] { #expect(SubtitleAttachment.accepts(URL(fileURLWithPath: "/x/\(name)"))) }
        for name in ["a.txt", "a.mp4", "a"] { #expect(!SubtitleAttachment.accepts(URL(fileURLWithPath: "/x/\(name)"))) }
        #expect(SubtitleAttachment(url: URL(fileURLWithPath: "/x/a.srt"), burn: true, source: .transcript).isTranscript)
        #expect(!SubtitleAttachment(url: URL(fileURLWithPath: "/x/a.srt"), burn: true, source: .file).isTranscript)
    }

    // MARK: Cache path

    @Test func cacheLivesInFormaCaches() {
        let caches = URL(fileURLWithPath: "/Users/u/Library/Caches", isDirectory: true)
        #expect(SubtitleCache.folder(caches: caches).path == "/Users/u/Library/Caches/Forma/Subtitles")
        #expect(SubtitleCache.folder.path.hasSuffix("/Library/Caches/Forma/Subtitles"))
    }

    @Test func transcriptFileNameIsSafeForFFmpegAndUnique() {
        let folder = URL(fileURLWithPath: "/tmp/cache", isDirectory: true)
        let video = URL(fileURLWithPath: "/Movies/L'été, à Paris: [final] (2).mov")
        let id = UUID(uuidString: "A1B2C3D4-0000-0000-0000-000000000000")!
        let url = SubtitleCache.newFile(for: video, in: folder, id: id)
        #expect(url.deletingLastPathComponent().path == "/tmp/cache")
        #expect(url.lastPathComponent == "L__t_____Paris___final___2_-a1b2c3d4.srt")
        // Nothing that ffmpeg's filter syntax would read: quotes, colons, commas, brackets, spaces.
        #expect(url.lastPathComponent.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) })
        #expect(SubtitleCache.newFile(for: video, in: folder) != SubtitleCache.newFile(for: video, in: folder))
        #expect(!SubtitleCache.newFile(for: video, in: folder).path.hasPrefix("/Movies"))   // never next to the video
    }

    @Test func safeNames() {
        #expect(SubtitleCache.safeName("interview_2026-12") == "interview_2026-12")
        #expect(SubtitleCache.safeName("été") == "_t_")
        #expect(SubtitleCache.safeName("日本語") == "video")
        #expect(SubtitleCache.safeName("") == "video")
        #expect(SubtitleCache.safeName(String(repeating: "a", count: 100)).count == 48)
    }

    // MARK: Cleanup

    private func makeFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("forma-subtitle-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("1\n00:00:00,000 --> 00:00:01,000\nBonjour\n".utf8).write(to: url)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func containsOnlyWhatIsInside() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("Subtitles", isDirectory: true)
        #expect(SubtitleCache.contains(cache.appendingPathComponent("a.srt"), folder: cache))
        #expect(!SubtitleCache.contains(root.appendingPathComponent("Subtitles-old/a.srt"), folder: cache))
        #expect(!SubtitleCache.contains(root.appendingPathComponent("a.srt"), folder: cache))
        #expect(!SubtitleCache.contains(cache.appendingPathComponent("../a.srt"), folder: cache))
        #expect(!SubtitleCache.contains(cache, folder: cache))
    }

    @Test func removeDeletesTranscriptsAndNeverAFileChosenByHand() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("Subtitles", isDirectory: true)
        let transcript = cache.appendingPathComponent("talk-1234abcd.srt")
        let chosen = root.appendingPathComponent("Movies/talk.srt")
        try touch(transcript)
        try touch(chosen)
        let removed = SubtitleCache.remove([transcript, chosen], folder: cache)
        #expect(removed == [transcript])
        #expect(!exists(transcript))
        #expect(exists(chosen))
        // Already gone: nothing to report, no error.
        #expect(SubtitleCache.remove([transcript], folder: cache).isEmpty)
    }

    @Test func purgeEmptiesTheCacheButKeepsWhatRowsStillUse() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("Subtitles", isDirectory: true)
        let a = cache.appendingPathComponent("a-00000001.srt"), b = cache.appendingPathComponent("b-00000002.srt")
        let c = cache.appendingPathComponent("c-00000003.srt")
        let outside = root.appendingPathComponent("keep.srt")
        for u in [a, b, c, outside] { try touch(u) }
        #expect(SubtitleCache.purge(folder: cache, keeping: [b]) == 2)
        #expect(!exists(a) && exists(b) && !exists(c))
        #expect(exists(outside))
        #expect(SubtitleCache.purge(folder: cache) == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: cache.path).isEmpty)
        // A cache never made: nothing to do.
        #expect(SubtitleCache.purge(folder: root.appendingPathComponent("missing")) == 0)
    }
}
