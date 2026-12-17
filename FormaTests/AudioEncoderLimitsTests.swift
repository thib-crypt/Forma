import Foundation
import Testing

@Suite("Audio · encodeur AAC d'Apple")
struct AudioEncoderLimitsTests {
    @Test func highestBitrates() {
        #expect(AudioEncoderLimits.appleAACMaxBitrate(sampleRate: 22_050, channels: 1) == 64)
        #expect(AudioEncoderLimits.appleAACMaxBitrate(sampleRate: 22_050, channels: 2) == 128)
        #expect(AudioEncoderLimits.appleAACMaxBitrate(sampleRate: 16_000, channels: 1) == 48)
        #expect(AudioEncoderLimits.appleAACMaxBitrate(sampleRate: 8_000, channels: 1) == 24)
        #expect(AudioEncoderLimits.appleAACMaxBitrate(sampleRate: 32_000, channels: 2) == 192)
        #expect(AudioEncoderLimits.appleAACMaxBitrate(sampleRate: 44_100, channels: 1) == 256)
        #expect(AudioEncoderLimits.appleAACMaxBitrate(sampleRate: 48_000, channels: 2) == 320)
        #expect(AudioEncoderLimits.appleAACMaxBitrate(sampleRate: 0, channels: 2) == nil)
        #expect(AudioEncoderLimits.appleAACMaxBitrate(sampleRate: 48_000, channels: 0) == nil)
    }

    @Test func bitrateLoweredOnlyWhenNeeded() {
        #expect(AudioEncoderLimits.appleAACBitrate(160, sampleRate: 22_050, channels: 1) == 64)   // the voice recording
        #expect(AudioEncoderLimits.appleAACBitrate(160, sampleRate: 48_000, channels: 2) == 160)
        #expect(AudioEncoderLimits.appleAACBitrate(160, sampleRate: 0, channels: 0) == 160)
    }

    @Test func refusalIsRecognised() {
        let refused = """
        [aac_at @ 0x7734c4ca80] AudioToolbox init error: 1718449215
        [aost#0:0/aac_at @ 0x7735088000] [enc:aac_at @ 0x7735038770] Error while opening encoder - maybe incorrect parameters
        Conversion failed!
        """
        #expect(AudioEncoderLimits.appleAACRefused(stderr: refused))
        #expect(AudioEncoderLimits.appleAACRefused(stderr: "[aac_at @ 0x1] AudioToolbox cookie error: 560226676"))
        #expect(!AudioEncoderLimits.appleAACRefused(stderr: "[h264_videotoolbox @ 0x1] Error while opening encoder"))
        #expect(!AudioEncoderLimits.appleAACRefused(stderr: "Invalid data found when processing input"))
    }

    @Test func ffmpegOwnEncoderInstead() {
        let args = ["-i", "in.mp4", "-c:v", "copy", "-c:a", "aac_at", "-b:a", "64k", "-aac_at_mode", "cvbr", "-aac_at_quality", "0", "out.mp4"]
        #expect(AudioEncoderLimits.nativeAAC(args) == ["-i", "in.mp4", "-c:v", "copy", "-c:a", "aac", "-b:a", "64k", "out.mp4"])
        #expect(AudioEncoderLimits.nativeAAC(["-i", "aac_at.mp4"]) == ["-i", "aac_at.mp4"])
    }
}
