import Foundation
import Observation

/// Per-file preset of the Convertir / Compresser tables: the raw value of the preset of the file's kind.
enum RowPreset {
    struct Option: Identifiable, Hashable {
        let id: String
        let label: String
    }

    static func options(for kind: MediaKind) -> [Option] {
        switch kind {
        case .image, .document:
            CompressionPreset.allCases.filter { $0 != .custom }.map { Option(id: $0.rawValue, label: $0.label) }
        case .video:
            VideoPreset.allCases.filter { $0 != .custom }.map { Option(id: $0.rawValue, label: $0.label) }
        case .audio:
            AudioPreset.allCases.filter { $0 != .custom }.map { Option(id: $0.rawValue, label: $0.label) }
        case .office:
            []
        }
    }

    static func label(_ id: String?, kind: MediaKind) -> String? {
        guard let id else { return nil }
        return options(for: kind).first { $0.id == id }?.label
    }

    /// The preset of the general settings for this kind.
    static func current(kind: MediaKind, snapshot s: ProcessingSnapshot) -> String {
        switch kind {
        case .image, .document: s.image.preset.label
        case .video: s.video.preset.label
        case .audio: s.audio.preset.label
        case .office: ""
        }
    }

    /// Applies a file's preset. In Convertir, choosing one also compresses that file (« Compresser en convertissant »).
    static func apply(_ id: String?, kind: MediaKind, mode: ProcessMode, to s: inout ProcessingSnapshot) {
        guard let id else { return }
        switch kind {
        case .image, .document:
            guard let p = CompressionPreset(rawValue: id) else { return }
            s.image.preset = p
        case .video:
            guard let p = VideoPreset(rawValue: id) else { return }
            s.video.preset = p
        case .audio:
            guard let p = AudioPreset(rawValue: id) else { return }
            s.audio.preset = p
        case .office:
            return
        }
        if mode == .convert { s.compressWhileConverting = true }
    }
}

/// Estimated sizes of the rows, computed in the background (`SizeEstimator`) and kept by settings.
@MainActor
@Observable
final class EstimateStore {
    static let shared = EstimateStore()

    enum State: Equatable {
        case running
        case done(SizeEstimator.Estimate)
        case unavailable
    }

    private(set) var states: [String: State] = [:]
    @ObservationIgnored private var settingsCache: (ProcessingSnapshot, Int)?
    /// Few at a time, apart from the processing slots: the list stays fluid and a batch is not slowed down much.
    @ObservationIgnored private let images = AsyncLimiter(3)
    @ObservationIgnored private let media = AsyncLimiter(2)

    func snapshot(for item: FileItem, mode: ProcessMode, base: ProcessingSnapshot) -> ProcessingSnapshot {
        var s = base
        RowPreset.apply(item.presetOverride, kind: item.kind, mode: mode, to: &s)
        // Subtitles burned into this video only: a re-encode, never a stream copy.
        if item.kind == .video, let sub = item.subtitle { s.video.burnSubtitles = sub.burn }
        return s
    }

    /// Identifies an estimate: file, mode, format, preset, settings. A change of any of them gives a new key.
    /// `base` is the general settings (the file's preset is part of the key), so the cache is hit by every row.
    func key(for item: FileItem, mode: ProcessMode, base: ProcessingSnapshot) -> String {
        let settings: Int
        if let c = settingsCache, c.0 == base { settings = c.1 } else {
            settings = ((try? JSONEncoder().encode(base)) ?? Data()).hashValue
            settingsCache = (base, settings)
        }
        let subtitles = item.subtitle.map { $0.burn ? "burn" : "track" } ?? ""
        return "\(item.url.path)|\(item.size)|\(mode.rawValue)|\(item.targetOverride ?? "")|\(item.presetOverride ?? "")|\(settings)|\(subtitles)"
    }

    func state(_ key: String) -> State? { states[key] }

    /// Called from the row's `.task(id: key)`: SwiftUI cancels it when the key changes or the row leaves the screen.
    func estimate(_ item: FileItem, key: String, mode: ProcessMode, snapshot: ProcessingSnapshot) async {
        if states[key] != nil { return }
        states[key] = .running
        let url = item.url, override = item.overrideFormat
        let limiter = item.kind == .image || item.kind == .document ? images : media
        let result: Result<SizeEstimator.Estimate?, Error> = await limiter.run {
            if Task.isCancelled { return .failure(CancellationError()) }
            do { return .success(try await SizeEstimator.estimate(input: url, mode: mode, snapshot: snapshot, format: override)) }
            catch { return .failure(error) }
        }
        switch result {
        case .success(let e): states[key] = e.map { .done($0) } ?? .unavailable
        case .failure: states[key] = Task.isCancelled ? nil : .unavailable
        }
    }
}
