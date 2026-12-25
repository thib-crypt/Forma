import Foundation
import Testing

@Suite("Moteurs · résolution")
struct EngineLocatorTests {
    let helpers = "/Applications/Forma.app/Contents/Helpers"
    let brew = "/opt/homebrew/bin/ffmpeg"

    private func find(_ name: String, prefer: Bool = false, helpers: String?, present: Set<String>) -> LocatedEngine? {
        EngineLocator(helpers: helpers, preferHomebrew: prefer)
            .locate(name, installed: EngineLocator.standardLocations(name), isExecutable: present.contains)
    }

    @Test func embeddedWinsOverHomebrew() {
        #expect(find("ffmpeg", helpers: helpers, present: ["\(helpers)/ffmpeg", brew])
                == LocatedEngine(path: "\(helpers)/ffmpeg", source: .embedded))
    }

    @Test func missingEmbeddedFallsBackToHomebrew() {
        #expect(find("ffmpeg", helpers: helpers, present: [brew]) == LocatedEngine(path: brew, source: .homebrew))
        #expect(find("ffmpeg", helpers: nil, present: ["\(helpers)/ffmpeg", brew])?.source == .homebrew)
        #expect(find("ffmpeg", helpers: helpers, present: ["/opt/local/bin/ffmpeg"])?.source == .other)
        #expect(find("ffmpeg", helpers: helpers, present: []) == nil)
    }

    @Test func preferringHomebrewKeepsTheEmbeddedOneAsFallback() {
        #expect(find("ffmpeg", prefer: true, helpers: helpers, present: ["\(helpers)/ffmpeg", brew])?.source == .homebrew)
        #expect(find("ffmpeg", prefer: true, helpers: helpers, present: ["\(helpers)/ffmpeg"])?.source == .embedded)
    }

    @Test func onlyShippedEnginesAreLookedForInTheApp() {
        #expect(find("gs", helpers: helpers, present: ["\(helpers)/gs"]) == nil)
    }

    @Test func searchPathFollowsTheSameOrder() {
        #expect(EngineLocator(helpers: "/H").searchPath(current: "/x") == "/H:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/x")
        #expect(EngineLocator(helpers: "/H", preferHomebrew: true).searchPath(current: nil) == "/opt/homebrew/bin:/usr/local/bin:/H:/usr/bin:/bin")
        #expect(EngineLocator(helpers: nil).searchPath(current: "") == "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin")
    }
}

@Suite("Moteurs · x264 et x265 absents")
struct SoftwareEncodersTests {
    @Test func h264GoesToVideoToolboxAtTheSameQuality() {
        // MediaEngine writes quality 70 as crf 23 (40 − 0.24 × 70, truncated).
        let a = ["-i", "in.mov", "-vf", "format=yuv420p", "-c:v", "libx264", "-crf", "23", "-preset", "medium", "-c:a", "aac_at", "out.mp4"]
        #expect(SoftwareEncoders.needsGPL(a))
        #expect(SoftwareEncoders.videoToolbox(a) == ["-i", "in.mov", "-vf", "format=yuv420p", "-c:v", "h264_videotoolbox", "-q:v", "71",
                                                    "-allow_sw", "1", "-realtime", "0", "-c:a", "aac_at", "out.mp4"])
    }

    @Test func hevcDropsTheX265Parameters() {
        let a = ["-c:v", "libx265", "-crf", "22", "-preset", "fast", "-tag:v", "hvc1", "-x265-params", "log-level=error", "o.mp4"]
        #expect(SoftwareEncoders.videoToolbox(a) == ["-c:v", "hevc_videotoolbox", "-q:v", "83", "-allow_sw", "1", "-realtime", "0",
                                                    "-profile:v", "main", "-tag:v", "hvc1", "o.mp4"])
    }

    @Test func otherCommandsAreUntouched() {
        let a = ["-c:v", "libsvtav1", "-crf", "32", "-preset", "8", "o.mkv"]
        #expect(!SoftwareEncoders.needsGPL(a))
        #expect(SoftwareEncoders.videoToolbox(a) == a)
    }
}

@Suite("Moteurs · conseil d'installation")
struct InstallAdviceTests {
    @Test func brewCommandOnlyWithHomebrew() {
        #expect(InstallAdvice.make(formula: "ghostscript", hasHomebrew: true) == .brew(command: "brew install ghostscript"))
        #expect(InstallAdvice.make(formula: "ghostscript", hasHomebrew: false) == .homebrewFirst(command: "brew install ghostscript"))
    }

    @Test func officialInstallerWithoutHomebrew() {
        for formula in ["pandoc", "--cask libreoffice"] {
            let advice = InstallAdvice.make(formula: formula, hasHomebrew: false)
            #expect(advice.page != nil)
            #expect(!advice.text.contains("brew"))
            #expect(InstallAdvice.make(formula: formula, hasHomebrew: true).page == nil)
        }
    }
}
