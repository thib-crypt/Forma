import Foundation

/// Apple's AAC encoder (ffmpeg's `aac_at`) refuses to open above a bitrate that depends on the sample rate and the
/// channels: a mono 22,05 kHz voice recording at the usual 160 kb/s fails ("AudioToolbox cookie error"), and so does
/// any rate above 48 kHz or below 8 kHz. Pure (Foundation only), for the tests.
enum AudioEncoderLimits {
    /// The highest bitrate in kb/s `aac_at` takes for this sample rate and channel count, nil when either is unknown.
    /// Measured with ffmpeg 8 on macOS 26 (VBR, CBR and ABR): per channel 24 kb/s under 11 kHz, 32 under 16 kHz,
    /// 48 under 22 kHz, 64 under 32 kHz, 96 under 44,1 kHz, then 256 for mono and 160 per channel otherwise.
    static func appleAACMaxBitrate(sampleRate: Int, channels: Int) -> Int? {
        guard sampleRate > 0, channels > 0 else { return nil }
        let perChannel: Int
        switch sampleRate {
        case ..<11_025: perChannel = 24
        case ..<16_000: perChannel = 32
        case ..<22_050: perChannel = 48
        case ..<32_000: perChannel = 64
        case ..<44_100: perChannel = 96
        default: perChannel = channels == 1 ? 256 : 160
        }
        return perChannel * channels
    }

    /// The bitrate to ask `aac_at` for: the one chosen, lowered to what the encoder takes for the source.
    static func appleAACBitrate(_ requested: Int, sampleRate: Int, channels: Int) -> Int {
        guard let cap = appleAACMaxBitrate(sampleRate: sampleRate, channels: channels) else { return requested }
        return min(requested, cap)
    }

    /// ffmpeg failed because Apple's AAC encoder would not open (a rate or a channel layout it does not take): worth
    /// one more try with ffmpeg's own AAC encoder.
    static func appleAACRefused(stderr: String) -> Bool {
        guard stderr.contains("aac_at") else { return false }
        return stderr.contains("AudioToolbox") || stderr.contains("opening encoder") || stderr.contains("open encoder")
    }

    /// The same ffmpeg arguments with ffmpeg's own AAC encoder in place of Apple's (and without its options).
    static func nativeAAC(_ arguments: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < arguments.count {
            let a = arguments[i]
            if (a == "-aac_at_mode" || a == "-aac_at_quality"), i + 1 < arguments.count {
                i += 2
                continue
            }
            out.append(a == "aac_at" && i > 0 && arguments[i - 1].hasPrefix("-c:a") ? "aac" : a)
            i += 1
        }
        return out
    }
}
