import Foundation

// « Rapide » (Apple's transcription) keeps the language models of at most `AssetInventory.maximumReservedLocales`
// languages per app (5 on macOS 26): past that, installing a new language fails. Forma notes when it last used each
// language and, before reserving one more at the limit, gives back the one it used least recently. « Automatique »
// only tries languages already installed. Pure parts (Foundation only) and an abstraction of the inventory, for the
// tests; Engines/Transcriber.swift plugs in Apple's `AssetInventory`.

/// What Forma needs of Apple's asset inventory.
protocol SpeechLocaleInventory: Sendable {
    var maximumReserved: Int { get }
    func reserved() async -> [Locale]
    /// Gives back the reservation of `locale` (the system removes its model later). False when it was not reserved.
    func release(_ locale: Locale) async -> Bool
}

enum SpeechReservations {
    /// One spelling per locale, for comparisons and the usage file: "en-IN", "fr-FR".
    static func key(_ locale: Locale) -> String { locale.identifier(.bcp47) }

    /// The reserved locale to give back so that `needed` fits, or nil when there is room, when `needed` is reserved
    /// already, or when every reservation is in use right now. The least recently used goes first; a reservation
    /// Forma never noted (made before the notes were kept) counts as the oldest. Ties: by name, so the choice is stable.
    static func toRelease(reserved: [String], needed: String, maximum: Int, lastUse: [String: Date],
                          inUse: Set<String> = []) -> String? {
        guard maximum > 0, !reserved.contains(needed), reserved.count >= maximum else { return nil }
        return reserved.filter { !inUse.contains($0) && $0 != needed }.min {
            let a = lastUse[$0] ?? .distantPast, b = lastUse[$1] ?? .distantPast
            return a != b ? a < b : $0 < $1
        }
    }

    /// Makes room for `locale` before it is reserved: releases the least recently used reservation when the app is at
    /// its limit. Returns the locale released, nil when nothing was.
    @discardableResult
    static func makeRoom(for locale: Locale, in inventory: some SpeechLocaleInventory, lastUse: [String: Date],
                         inUse: Set<String> = []) async -> Locale? {
        let reserved = await inventory.reserved()
        let keys = reserved.map(key)
        guard let victim = toRelease(reserved: keys, needed: key(locale), maximum: inventory.maximumReserved,
                                     lastUse: lastUse, inUse: inUse),
              let release = reserved.first(where: { key($0) == victim }) else { return nil }
        return await inventory.release(release) ? release : nil
    }

    /// The languages « Automatique » tries, in order: the Mac's language and English, among those whose model is
    /// already installed. When neither is (first use), the Mac's language alone: the transcription will most likely
    /// need it anyway. Languages « Rapide » does not cover are left out.
    static func trialLanguages(system: String, supported: Set<String>, installed: Set<String>) -> [String] {
        let wanted = [system, "en"].reduce(into: [String]()) { if !$0.contains($1), supported.contains($1) { $0.append($1) } }
        let ready = wanted.filter { installed.contains($0) }
        return ready.isEmpty ? Array(wanted.prefix(1)) : ready
    }

    // MARK: Usage notes

    /// The notes file: { "fr-FR": "2026-12-17T09:30:00Z", … }.
    static func encode(_ uses: [String: Date]) -> Data {
        let f = ISO8601DateFormatter()
        let strings = uses.mapValues { f.string(from: $0) }
        return (try? JSONSerialization.data(withJSONObject: strings, options: [.sortedKeys, .prettyPrinted])) ?? Data()
    }

    /// Reads the notes file; anything unreadable counts as no note.
    static func decode(_ data: Data?) -> [String: Date] {
        guard let data, let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
        let f = ISO8601DateFormatter()
        return dict.compactMapValues { f.date(from: $0) }
    }
}
