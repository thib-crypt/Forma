import Foundation
import Testing

@Suite("Télécharger une vidéo · yt-dlp")
struct YtDlpArgumentTests {
    @Test func qualitiesFromTheCLI() {
        #expect(DownloadQuality(cli: "720") == .p720)
        #expect(DownloadQuality(cli: "720p") == .p720)
        #expect(DownloadQuality(cli: "best") == .best)
        #expect(DownloadQuality(cli: "audio") == .audioOnly)
        #expect(DownloadQuality(cli: "4k") == .p2160)
        #expect(DownloadQuality(cli: "999") == nil)
        #expect(DownloadQuality.p1080.height == 1080)
        #expect(DownloadQuality.best.height == nil)
    }

    @Test func formatSelectionByHeightForQuickTime() {
        let a = YtDlpArguments.formatSelection(.p720, av1: false)
        #expect(a == ["-f", "bv*[vcodec~='^(avc1|hvc1|hev1)']+ba[acodec^=mp4a]/b[vcodec~='^(avc1|hvc1|hev1)'][acodec^=mp4a]/bv*+ba/b",
                      "-S", "res:720,vcodec:h264,acodec:m4a", "--merge-output-format", "mp4"])
        let best = YtDlpArguments.formatSelection(.best, av1: true)
        #expect(best[1].contains("av01"))
        #expect(best[3] == "res,vcodec:h264,acodec:m4a")
        let audio = YtDlpArguments.formatSelection(.audioOnly, av1: true)
        #expect(audio.contains("-x") && audio.contains("m4a"))
        #expect(!audio.contains("--merge-output-format"))
    }

    @Test func downloadArguments() {
        let a = YtDlpArguments.download("https://example.com/v", quality: .p480, av1: false,
                                        folder: "/cache/Downloads/abc", subtitleLanguage: "en",
                                        jsRuntime: ("node", "/opt/homebrew/bin/node"), ffmpeg: "/opt/homebrew/bin/ffmpeg",
                                        cacheDir: "/cache")
        #expect(a.prefix(3) == ["--ignore-config", "--no-playlist", "--color"])
        #expect(a.suffix(2) == ["--", "https://example.com/v"])
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).map { a[$0 + 1] } }
        #expect(value("--js-runtimes") == "node:/opt/homebrew/bin/node")
        #expect(value("--ffmpeg-location") == "/opt/homebrew/bin/ffmpeg")
        #expect(value("--cache-dir") == "/cache")
        // Everything in the download's own folder, under a fixed name: never the destination, never the title.
        #expect(value("-o") == "video.%(ext)s")
        #expect(value("-P") == "home:/cache/Downloads/abc")
        #expect(a.filter { $0 == "-P" }.count == 1)
        #expect(!a.contains { $0.hasPrefix("temp:") })
        #expect(a.contains("--continue") && a.contains("--newline") && !a.contains("--no-part"))
        #expect(value("--sub-langs") == "en")
        #expect(value("--convert-subs") == "srt")
        #expect(a.contains("--write-subs"))
        #expect(a.contains("after_move:FORMA-FILE %(filepath)s"))
        let none = YtDlpArguments.download("https://example.com/v", quality: .best, av1: false, folder: "/o",
                                           subtitleLanguage: nil, jsRuntime: nil, ffmpeg: nil)
        #expect(!none.contains("--write-subs") && !none.contains("--js-runtimes"))
        #expect(YtDlpArguments.probe("https://e.com/v", jsRuntime: nil, ffmpeg: nil).suffix(3) == ["-J", "--", "https://e.com/v"])
    }

    @Test func jsRuntimesOnlyForAYtDlpThatKnowsTheOption() {
        let recent = """
            --plugin-dirs DIR               Path to an additional directory
            --js-runtimes RUNTIME[:PATH]    Additional JavaScript runtime to enable
            --no-js-runtimes                Clear JavaScript runtimes to enable
        """
        #expect(YtDlpArguments.helpListsJSRuntimes(recent))
        let old = """
            --plugin-dirs PATH              Path to an additional directory
            --no-js-runtimes                (not a real option, but must not count)
        """
        #expect(!YtDlpArguments.helpListsJSRuntimes(old))
        #expect(!YtDlpArguments.helpListsJSRuntimes(""))
    }

    @Test func progressLines() {
        let line = #"FORMA-DL {"status":"downloading","downloaded_bytes":1048576,"total_bytes":4194304,"speed":524288.5,"eta":6}"#
        #expect(YtDlpProgressParser.parse(line) == .progress(downloaded: 1_048_576, total: 4_194_304, speed: 524288.5, eta: 6, finished: false))
        let estimate = #"FORMA-DL {"status":"finished","downloaded_bytes":2000,"total_bytes_estimate":2100.5,"speed":null,"eta":null}"#
        #expect(YtDlpProgressParser.parse(estimate) == .progress(downloaded: 2000, total: 2100, speed: nil, eta: nil, finished: true))
        #expect(YtDlpProgressParser.parse("FORMA-PP started Merger") == .postprocess(name: "Merger", started: true))
        #expect(YtDlpProgressParser.parse("FORMA-PP finished Merger") == .postprocess(name: "Merger", started: false))
        #expect(YtDlpProgressParser.parse("FORMA-FILE /Users/x/Downloads/Ma vidéo.mp4") == .file("/Users/x/Downloads/Ma vidéo.mp4"))
        #expect(YtDlpProgressParser.parse("[youtube] abc: Downloading webpage") == nil)
        #expect(YtDlpProgressParser.parse("FORMA-DL {broken") == nil)
        #expect(YtDlpProgressParser.label(postprocessor: "Merger").hasPrefix("Assemblage"))
    }

    @Test func versions() {
        let a = YtDlpVersion("2026.12.12")!, b = YtDlpVersion("2024.11.18\n")!, n = YtDlpVersion("2026.12.12.232453")!
        #expect(a > b)
        #expect(n > a)
        #expect(YtDlpVersion("abc") == nil)
        #expect(b.description == "2024.11.18")
    }

    @Test func outdatedVersionsAreDatedWithoutTheNetwork() {
        let utc = TimeZone(identifier: "UTC")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 17))!
        let old = YtDlpVersion("2024.11.18")!
        #expect(old.releaseDate == calendar.date(from: DateComponents(year: 2024, month: 11, day: 18)))
        #expect(old.isOutdated(now: now))
        #expect(!YtDlpVersion("2026.12.12")!.isOutdated(now: now))
        #expect(!YtDlpVersion("2026.11.01.232453")!.isOutdated(now: now))
        #expect(YtDlpVersion("2026.10.01")!.isOutdated(now: now))
        #expect(YtDlpVersion("1.2.3")?.releaseDate == nil)
        #expect(YtDlpVersion("1.2.3")?.isOutdated(now: now) == false)
    }

    @Test func theNewestYtDlpIsUsedFormasCopyWinsATie() {
        let managed = YtDlpVersion("2026.12.12"), path = YtDlpVersion("2024.11.18"), brew = YtDlpVersion("2026.12.13")
        #expect(YtDlpVersion.newest([managed, path]) == 0)
        #expect(YtDlpVersion.newest([managed, brew, path]) == 1)
        #expect(YtDlpVersion.newest([YtDlpVersion("2026.12.12"), YtDlpVersion("2026.12.12")]) == 0)
        // Forma's copy gave no version (broken): a working one is used instead.
        #expect(YtDlpVersion.newest([nil, path]) == 1)
        #expect(YtDlpVersion.newest([nil]) == 0)
        #expect(YtDlpVersion.newest([]) == nil)
        #expect(YtDlpVersion.newest([path, nil]) == 0)
    }

    @Test func checksumsListing() {
        let sums = """
        b5d1b1a6c7a2f0f0b3b98a1c9d3e2f4a5b6c7d8e9f0a1b2c3d4e5f6a7b8c9d0e  yt-dlp
        29148CE37B511C90C7DF1972B0C42746B20EEF22DFC307224A1364CA3B5E1991  yt-dlp_macos.zip
        1111111111111111111111111111111111111111111111111111111111111111 *yt-dlp.exe
        """
        #expect(Checksums.sha256(for: "yt-dlp_macos.zip", in: sums) == "29148ce37b511c90c7df1972b0c42746b20eef22dfc307224a1364ca3b5e1991")
        #expect(Checksums.sha256(for: "yt-dlp.exe", in: sums)?.hasPrefix("1111") == true)
        #expect(Checksums.sha256(for: "yt-dlp_macos", in: sums) == nil)
    }

    @Test func sha256OfAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("forma-sha-\(UUID().uuidString).txt")
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try Checksums.sha256(of: url) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}

@Suite("Télécharger une vidéo · erreurs en français")
struct DownloadFailureTests {
    @Test(arguments: [
        ("ERROR: [youtube] abc: Private video. Sign in if you've been granted access to this video", DownloadFailure.privateVideo),
        ("ERROR: [youtube] abc: The uploader has not made this video available in your country", .region),
        ("ERROR: [youtube] abc: Join this channel to get access to members-only content like this video", .members),
        ("ERROR: [youtube] abc: Video unavailable. This video has been removed by the uploader", .removed),
        ("ERROR: unable to download video data: HTTP Error 429: Too Many Requests", .rateLimit),
        ("ERROR: [youtube] abc: Sign in to confirm you’re not a bot. Use --cookies-from-browser", .botCheck),
        ("ERROR: [generic] dash: This video is DRM protected", .drm),
        ("ERROR: [youtube] abc: Sign in to confirm your age. This video may be inappropriate for some users.", .ageRestricted),
        ("ERROR: Unsupported URL: https://example.com/", .unsupported),
        ("ERROR: [youtube] abc: Requested format is not available. Use --list-formats", .qualityUnavailable),
        ("ERROR: [youtube] abc: No video formats found!; please report this issue on  https://github.com/yt-dlp/yt-dlp/issues", .noFormats),
        ("ERROR: [youtube] abc: This live event will begin in 3 hours.", .notLive),
        ("ERROR: Unable to download webpage: <urlopen error [Errno 8] nodename nor servname provided>", .network),
        ("ERROR: something new", .other),
    ])
    func classify(_ stderr: String, _ expected: DownloadFailure) {
        #expect(DownloadFailure.classify(stderr) == expected)
        #expect(!expected.message.isEmpty)
    }

    @Test func drmWinsOverEverythingElse() {
        #expect(DownloadFailure.classify("WARNING: HTTP Error 429\nERROR: This video is DRM protected") == .drm)
    }

    /// A yt-dlp of November 2024 on YouTube: « Requested format is not available » while it only read the link.
    @Test func anOldYtDlpIsBlamedRatherThanTheQuality() {
        let youtube = "ERROR: [youtube] abc: Requested format is not available. Use --list-formats for a list of available formats"
        #expect(DownloadFailure.classify(youtube, reading: true, outdated: true) == .outdatedTool)
        #expect(DownloadFailure.classify(youtube, reading: false, outdated: true) == .outdatedTool)
        #expect(DownloadFailure.classify(youtube, reading: true, outdated: false) == .noFormats)
        #expect(DownloadFailure.classify(youtube, reading: false, outdated: false) == .qualityUnavailable)
        #expect(DownloadFailure.classify("ERROR: unable to download video data: HTTP Error 403: Forbidden", reading: false, outdated: true) == .outdatedTool)
    }

    @Test func anOldYtDlpDoesNotHideWhatIsWrongWithTheVideo() {
        for (stderr, expected) in [("ERROR: [youtube] abc: Private video", DownloadFailure.privateVideo),
                                   ("ERROR: This video is DRM protected", .drm),
                                   ("ERROR: Unsupported URL: https://example.com/", .unsupported),
                                   ("ERROR: Unable to download webpage: timed out", .network)] {
            #expect(DownloadFailure.classify(stderr, reading: true, outdated: true) == expected)
        }
    }

    @Test func detailIsTheLastErrorWithoutItsPrefix() {
        let stderr = "WARNING: something\nERROR: [youtube] abc123: Video unavailable\n"
        #expect(DownloadFailure.detail(stderr) == "Video unavailable")
        #expect(DownloadFailure.detail("plain line") == "plain line")
    }

    @Test func messagesAreFrench() {
        #expect(DownloadFailure.privateVideo.message.contains("privée"))
        #expect(DownloadFailure.drm.message.contains("protégée"))
    }
}

@Suite("Télécharger une vidéo · liens, noms, estimation")
struct DownloadLinkTests {
    @Test func linksFromPastedText() {
        let text = """
        Regarde https://youtu.be/abc et aussi
        www.vimeo.com/123
        https://youtu.be/abc
        pas un lien
        """
        #expect(DownloadLinks.extract(text) == ["https://youtu.be/abc", "http://www.vimeo.com/123"] ||
                DownloadLinks.extract(text) == ["https://youtu.be/abc", "https://www.vimeo.com/123"])
        #expect(DownloadLinks.extract("youtube.com/watch?v=x") == ["https://youtube.com/watch?v=x"])
        #expect(DownloadLinks.extract("ftp://e.com/f").isEmpty)
    }

    @Test func sitesAndSymbols() {
        #expect(DownloadLinks.site("https://www.youtube.com/watch?v=x") == "youtube")
        #expect(DownloadLinks.site("https://youtu.be/x") == "youtube")
        #expect(DownloadLinks.site("https://x.com/a/status/1") == "x")
        #expect(DownloadLinks.site("https://example.com/v") == nil)
        #expect(DownloadLinks.symbol(site: nil) == "globe")
    }

    @Test func fileNamesFromTitles() {
        #expect(DownloadNaming.base(title: "Avant/après : la suite") == "Avant-après - la suite")
        #expect(DownloadNaming.base(title: "  ..caché\n  titre  ") == "caché titre")
        #expect(DownloadNaming.base(title: nil) == "Vidéo")
        #expect(DownloadNaming.base(title: String(repeating: "é", count: 200)).utf8.count <= 180)
    }

    private var probeJSON: Data {
        Data("""
        {"title":"Une conférence","duration":600,"extractor_key":"Youtube","language":"en",
         "subtitles":{"live_chat":[],"en":[],"fr":[]},
         "formats":[
           {"format_id":"140","vcodec":"none","acodec":"mp4a.40.2","tbr":129.5,"filesize":9700000},
           {"format_id":"251","vcodec":"none","acodec":"opus","tbr":140},
           {"format_id":"136","vcodec":"avc1.4d401f","acodec":"none","height":720,"tbr":800,"filesize":40000000},
           {"format_id":"247","vcodec":"vp9","acodec":"none","height":720,"tbr":700},
           {"format_id":"398","vcodec":"av01.0.05M.08","acodec":"none","height":720,"tbr":600,"filesize":30000000},
           {"format_id":"137","vcodec":"avc1.640028","acodec":"none","height":1080,"tbr":2000,"filesize_approx":150000000},
           {"format_id":"313","vcodec":"vp9","acodec":"none","height":2160,"tbr":12000},
           {"format_id":"18","vcodec":"avc1.42001E","acodec":"mp4a.40.2","height":360,"tbr":500}
         ]}
        """.utf8)
    }

    @Test func probeReadsTheEssentials() throws {
        let p = try VideoProbe(json: probeJSON)
        #expect(p.title == "Une conférence")
        #expect(p.maxHeight == 2160)
        #expect(p.subtitleLanguages == ["en", "fr"])
        #expect(!p.allProtected && !p.isPlaylist && !p.isLive)
        #expect(p.subtitleLanguage(preferred: ["fr-FR"]) == "en")   // the language spoken first
    }

    @Test func pickFollowsTheSelector() throws {
        let p = try VideoProbe(json: probeJSON)
        #expect(p.pick(.p720, av1: false).video?.id == "136")
        #expect(p.pick(.p720, av1: false).audio?.id == "140")
        #expect(p.pick(.best, av1: false).video?.id == "137")     // 2160 is VP9 only: QuickTime would not play it
        #expect(p.pick(.p480, av1: false).video?.height == 360)
        #expect(p.pick(.audioOnly, av1: false).audio?.id == "140")
        #expect(p.estimatedSize(.p720, av1: false) == 49_700_000)
        #expect(p.estimatedSize(.p1080, av1: false) == 159_700_000)
        #expect(p.resultHeight(.best, av1: true) == 1080)
    }

    @Test func protectedFormatsAreRefused() throws {
        let json = #"{"title":"Sintel","formats":[{"format_id":"v","vcodec":"avc1","height":720,"has_drm":true},{"format_id":"a","acodec":"mp4a","vcodec":"none","has_drm":true}]}"#
        let p = try VideoProbe(json: Data(json.utf8))
        #expect(p.allProtected)
        #expect(p.pick(.best, av1: false).video == nil)
    }
}

@Suite("Télécharger une vidéo · dossier de travail et noms")
struct DownloadWorkspaceTests {
    @Test func eachLinkAndQualityHasItsOwnFolder() {
        let a = "https://www.youtube.com/watch?v=dQw4w9WgXcQ", b = "https://www.youtube.com/watch?v=dQw4w9WgXcR"
        let key = DownloadWorkspace.key(link: a, quality: .p720)
        #expect(key.count == 64 && key.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(key == DownloadWorkspace.key(link: a, quality: .p720))
        // Same site, same long prefix: the old key (36 bytes of the link) gave both links one folder.
        #expect(key != DownloadWorkspace.key(link: b, quality: .p720))
        // One link at two qualities: two folders (the old key ignored the quality).
        #expect(key != DownloadWorkspace.key(link: a, quality: .p1080))
        #expect(DownloadWorkspace.key(link: a, quality: .audioOnly) != DownloadWorkspace.key(link: a, quality: .best))
    }

    @Test func leftFoldersThatCanGo() {
        let key = DownloadWorkspace.key(link: "https://e.com/v", quality: .best)
        let hour: TimeInterval = 3_600, day: TimeInterval = 86_400
        // A key folder waits a month for its download to be resumed.
        #expect(!DownloadWorkspace.isStale(name: key, idle: 29 * day))
        #expect(DownloadWorkspace.isStale(name: key, idle: 31 * day))
        // Old names (base64 of the link, before SHA-256) and folders of their own go after an hour without change.
        let old = "aHR0cHM6Ly93d3cueW91dHViZS5jb20vd2F0Y2g_dj1kUXc0"
        #expect(!DownloadWorkspace.isStale(name: old, idle: 0.5 * hour))
        #expect(DownloadWorkspace.isStale(name: old, idle: 2 * hour))
        #expect(DownloadWorkspace.isStale(name: key + "." + UUID().uuidString, idle: 2 * hour))
        #expect(!DownloadWorkspace.isStale(name: key.uppercased(), idle: 0))
    }

    @Test func theResultIsExactlyVideoDotContainer() {
        // Partial files, streams waiting for the merge, subtitles and Forma's own files are not the result.
        let names = [".lock", "video.f137.mp4", "video.f140.m4a.part", "video.fr.srt", "video.mp4.ytdl", ".forma-1.mp4",
                     "video.webm"]
        #expect(DownloadWorkspace.result(in: names) == "video.webm")
        #expect(DownloadWorkspace.result(in: names + ["video.mp4"]) == "video.mp4")
        #expect(DownloadWorkspace.result(in: ["video.mp4.part", "video.f137.mp4", "Live.webm"]) == nil)
        #expect(DownloadWorkspace.result(in: ["video.m4a"]) == "video.m4a")
        #expect(DownloadWorkspace.result(in: ["video.txt"]) == nil)
    }

    @Test func subtitlesOfTheDownloadOnly() {
        let names = ["video.fr.srt", "video.en.vtt", "video.fr.srt.part", "video.mp4", "Live.fr.srt", "video.srt", "autre.fr.srt"]
        #expect(DownloadWorkspace.subtitles(in: names, format: "srt") == ["video.fr.srt"])
        #expect(DownloadWorkspace.subtitles(in: names, format: "vtt") == ["video.en.vtt"])
        #expect(DownloadWorkspace.isSubtitle("video.pt-BR.vtt"))
        #expect(!DownloadWorkspace.isSubtitle("video.f137.mp4"))
        #expect(!DownloadWorkspace.isSubtitle("video.fr.srt.part"))
        #expect(!DownloadWorkspace.isSubtitle("Live.fr.srt"))
    }

    @Test func onlyPathsInsideTheFolderAreTrusted() {
        let folder = "/Users/u/Library/Caches/Forma/Downloads/abc"
        #expect(DownloadWorkspace.contains(folder: folder, path: folder + "/video.mp4"))
        #expect(DownloadWorkspace.contains(folder: folder + "/", path: folder + "/video.mp4"))
        #expect(!DownloadWorkspace.contains(folder: folder, path: "/Users/u/Downloads/Live.webm"))
        #expect(!DownloadWorkspace.contains(folder: folder, path: folder + "/../abd/video.mp4"))
        #expect(!DownloadWorkspace.contains(folder: folder, path: folder + "x/video.mp4"))
        #expect(!DownloadWorkspace.contains(folder: folder, path: folder))
    }

    @Test func theVideoAndItsTranscriptShareAFreeName() {
        // The user's « Live.webm » and « Live.fr.srt » do not matter: Forma writes « Live.mp4 » and « Live.srt ».
        var taken: Set<String> = ["live.webm", "live.fr.srt"]
        func free(_ exts: [String]) -> String { DownloadNaming.freeBase("Live", exts: exts) { taken.contains($0.lowercased()) } }
        #expect(free(["mp4", "srt"]) == "Live")
        // « Live.srt » taken: the video moves to « Live 2 » as well, so that both keep one name.
        taken.insert("live.srt")
        #expect(free(["mp4", "srt"]) == "Live 2")
        #expect(free(["mp4"]) == "Live")
        taken.formUnion(["live.mp4", "live 2.mp4"])
        #expect(free(["mp4"]) == "Live 3")
        #expect(free(["m4a"]) == "Live")
    }
}

@Suite("Téléchargements · rythme de la progression")
struct ProgressGateTests {
    @Test func atMostTenUpdatesASecondAndAlwaysTheLast() {
        var gate = ProgressGate(interval: 0.1)
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000)
        // 1 000 chunks over one second: about ten updates, not a thousand.
        var sent = 0
        for i in 0..<1_000 where gate.allows(at: t0.addingTimeInterval(Double(i) / 1_000)) { sent += 1 }
        #expect(sent >= 9 && sent <= 11)
        // The last step goes through even right after another one.
        let last = gate.allows(at: t0.addingTimeInterval(1.0001), final: true)
        let tooSoon = gate.allows(at: t0.addingTimeInterval(1.001))
        let later = gate.allows(at: t0.addingTimeInterval(1.2))
        #expect(last && !tooSoon && later)
    }

    @Test func theFirstUpdateGoesThrough() {
        var gate = ProgressGate()
        let first = gate.allows()
        #expect(first)
    }
}
