import Foundation
import Testing

/// Apple's inventory, played by the test: reservations in memory, releases recorded. Nothing real is reserved.
private final class FakeInventory: SpeechLocaleInventory, @unchecked Sendable {
    let maximumReserved: Int
    private let lock = NSLock()
    private var locales: [Locale]
    private(set) var released: [Locale] = []

    init(maximum: Int, reserved: [String]) {
        maximumReserved = maximum
        locales = reserved.map(Locale.init(identifier:))
    }

    func reserved() async -> [Locale] { lock.withLock { locales } }

    func release(_ locale: Locale) async -> Bool {
        lock.withLock {
            guard let i = locales.firstIndex(of: locale) else { return false }
            locales.remove(at: i)
            released.append(locale)
            return true
        }
    }
}

@Suite("Transcrire · langues réservées de « Rapide »")
struct SpeechReservationsTests {
    private let day: TimeInterval = 86_400
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func keysAreBCP47() {
        #expect(SpeechReservations.key(Locale(identifier: "fr_FR")) == "fr-FR")
        #expect(SpeechReservations.key(Locale(identifier: "en-IN")) == "en-IN")
    }

    @Test func roomLeftOrAlreadyReservedReleasesNothing() {
        let reserved = ["fr-FR", "en-IN", "ja-JP", "es-US"]
        #expect(SpeechReservations.toRelease(reserved: reserved, needed: "de-DE", maximum: 5, lastUse: [:]) == nil)
        #expect(SpeechReservations.toRelease(reserved: reserved + ["it-IT"], needed: "ja-JP", maximum: 5, lastUse: [:]) == nil)
        #expect(SpeechReservations.toRelease(reserved: reserved, needed: "de-DE", maximum: 0, lastUse: [:]) == nil)
    }

    @Test func leastRecentlyUsedGivesItsPlace() {
        let reserved = ["fr-FR", "en-IN", "ja-JP", "es-US", "it-IT"]
        let uses = ["fr-FR": now, "en-IN": now - day, "ja-JP": now - 30 * day, "es-US": now - 2 * day, "it-IT": now - 3 * day]
        #expect(SpeechReservations.toRelease(reserved: reserved, needed: "de-DE", maximum: 5, lastUse: uses) == "ja-JP")
        // A language Forma never noted (reserved by an older version) goes first; ties are broken by name.
        var partial = uses
        partial["it-IT"] = nil
        #expect(SpeechReservations.toRelease(reserved: reserved, needed: "de-DE", maximum: 5, lastUse: partial) == "it-IT")
        #expect(SpeechReservations.toRelease(reserved: reserved, needed: "de-DE", maximum: 5, lastUse: [:]) == "en-IN")
        // Over the limit (the limit went down): still one release, the oldest.
        #expect(SpeechReservations.toRelease(reserved: reserved, needed: "de-DE", maximum: 4, lastUse: uses) == "ja-JP")
    }

    @Test func languagesInUseAreNeverReleased() {
        let reserved = ["fr-FR", "en-IN", "ja-JP"]
        let uses = ["fr-FR": now, "en-IN": now - day, "ja-JP": now - 30 * day]
        #expect(SpeechReservations.toRelease(reserved: reserved, needed: "de-DE", maximum: 3, lastUse: uses, inUse: ["ja-JP"]) == "en-IN")
        #expect(SpeechReservations.toRelease(reserved: reserved, needed: "de-DE", maximum: 3, lastUse: uses,
                                             inUse: Set(reserved)) == nil)
    }

    @Test func makeRoomReleasesThroughTheInventory() async {
        let full = FakeInventory(maximum: 5, reserved: ["fr_FR", "en_IN", "ja_JP", "es_US", "it_IT"])
        let uses = ["fr-FR": now, "en-IN": now - day, "ja-JP": now - 30 * day, "es-US": now - 2 * day, "it-IT": now - 3 * day]
        let released = await SpeechReservations.makeRoom(for: Locale(identifier: "de_DE"), in: full, lastUse: uses)
        #expect(released == Locale(identifier: "ja_JP"))
        #expect(full.released == [Locale(identifier: "ja_JP")])
        #expect(await full.reserved().count == 4)

        // Room left, or a language already reserved: nothing happens.
        let roomy = FakeInventory(maximum: 5, reserved: ["fr_FR", "en_IN"])
        #expect(await SpeechReservations.makeRoom(for: Locale(identifier: "de_DE"), in: roomy, lastUse: [:]) == nil)
        #expect(await SpeechReservations.makeRoom(for: Locale(identifier: "fr_FR"), in: full, lastUse: uses) == nil)
        #expect(roomy.released.isEmpty)
    }

    @Test func automaticTriesOnlyInstalledLanguages() {
        let supported: Set = ["fr", "en", "de", "es", "ja"]
        #expect(SpeechReservations.trialLanguages(system: "fr", supported: supported, installed: ["fr", "en"]) == ["fr", "en"])
        #expect(SpeechReservations.trialLanguages(system: "fr", supported: supported, installed: ["en"]) == ["en"])
        #expect(SpeechReservations.trialLanguages(system: "fr", supported: supported, installed: ["fr"]) == ["fr"])
        // First use: nothing installed, the Mac's language alone.
        #expect(SpeechReservations.trialLanguages(system: "fr", supported: supported, installed: []) == ["fr"])
        #expect(SpeechReservations.trialLanguages(system: "en", supported: supported, installed: []) == ["en"])
        // A Mac language « Rapide » does not cover.
        #expect(SpeechReservations.trialLanguages(system: "eu", supported: supported, installed: ["en"]) == ["en"])
        #expect(SpeechReservations.trialLanguages(system: "eu", supported: supported, installed: []) == ["en"])
        #expect(SpeechReservations.trialLanguages(system: "eu", supported: [], installed: []) == [])
    }

    @Test func usageNotesRoundTrip() {
        let uses = ["fr-FR": Date(timeIntervalSince1970: 1_800_000_000), "en-IN": Date(timeIntervalSince1970: 1_700_000_000)]
        #expect(SpeechReservations.decode(SpeechReservations.encode(uses)) == uses)
        #expect(SpeechReservations.decode(Data("not json".utf8)).isEmpty)
        #expect(SpeechReservations.decode(nil).isEmpty)
    }
}
