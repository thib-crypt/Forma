import Foundation

/// Upgrades of the stored preferences (`forma.preferences.v1`, a JSON object) that a merge over the defaults cannot do.
/// Runs on the raw JSON before decoding, so the app and the CLI read the same result. Pure, shared with the tests.
enum PreferencesMigration {

    /// Every upgrade, in order. Running it twice changes nothing.
    static func upgrade(_ stored: [String: Any]) -> [String: Any] {
        var p = stored
        if var processing = p["processing"] as? [String: Any] {
            var presets = p["imagePresets"] as? [[String: Any]] ?? []
            migrateWatermarks(&processing, imageSettingsList: &presets)
            p["processing"] = processing
            if p["imagePresets"] != nil { p["imagePresets"] = presets }
        }
        if var jobs = p["scheduledJobs"] as? [[String: Any]] {
            for i in jobs.indices {
                guard var snap = jobs[i]["snapshot"] as? [String: Any] else { continue }
                var none: [[String: Any]] = []
                migrateWatermarks(&snap, imageSettingsList: &none)
                jobs[i]["snapshot"] = snap
            }
            p["scheduledJobs"] = jobs
        }
        migrateWatchedFolderOriginals(&p)
        return p
    }

    /// Forma ≤ 1.5: watched folders followed the global « Supprimer les originaux » (`processing.output.deleteOriginals`).
    /// Forma 2.0 gives each folder its own (`options.deleteOriginals`, off by default). In preferences written by 1.x
    /// (no `tools` key), each folder without options of its own gets the global setting, so it keeps doing what it did.
    /// A folder that has options (set in 2.0) is never touched, and once 2.0 has saved the preferences this no longer runs.
    static func migrateWatchedFolderOriginals(_ p: inout [String: Any]) {
        guard p["tools"] == nil, var folders = p["watchedFolders"] as? [[String: Any]],
              let output = (p["processing"] as? [String: Any])?["output"] as? [String: Any],
              output["deleteOriginals"] as? Bool == true else { return }
        for i in folders.indices where folders[i]["options"] == nil || folders[i]["options"] is NSNull {
            folders[i]["options"] = ["schemaVersion": 1, "deleteOriginals": true] as [String: Any]
        }
        p["watchedFolders"] = folders
    }

    /// Forma ≤ 1.5 had one watermark inside the image settings. Forma 2.0 keeps a library in the processing settings
    /// (`watermarks`) and the image settings point to the active one (`watermark.activeID`). Each distinct old watermark
    /// (current settings and saved image presets, in `imageSettingsList[i]["value"]`) becomes a library entry.
    static func migrateWatermarks(_ snapshot: inout [String: Any], imageSettingsList: inout [[String: Any]]) {
        guard snapshot["watermarks"] == nil else { return }
        var library: [[String: Any]] = []
        var byKey: [String: String] = [:]

        func entryID(for wm: [String: Any]) -> String? {
            guard let path = wm["imagePath"] as? String, !path.isEmpty else { return nil }
            let position = wm["position"] as? String ?? "bottomRight"
            let opacity = (wm["opacity"] as? NSNumber)?.doubleValue ?? 0.6
            let size = (wm["relativeSize"] as? NSNumber)?.doubleValue ?? 0.18
            let margin = (wm["margin"] as? NSNumber)?.doubleValue ?? 0.03
            let videos = (wm["applyToVideos"] as? NSNumber)?.boolValue ?? false
            let key = "\(path)|\(position)|\(opacity)|\(size)|\(margin)|\(videos)"
            if let id = byKey[key] { return id }
            let preset = WatermarkPreset.migrated(imagePath: path, position: position, opacity: opacity,
                                                  relativeSize: size, margin: margin, applyToVideos: videos)
            guard let data = try? JSONEncoder().encode(preset),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            library.append(dict)
            byKey[key] = preset.id.uuidString
            return preset.id.uuidString
        }

        func point(_ image: inout [String: Any]) {
            guard var wm = image["watermark"] as? [String: Any], wm["activeID"] == nil, let id = entryID(for: wm) else { return }
            wm["activeID"] = id
            image["watermark"] = wm
        }

        if var image = snapshot["image"] as? [String: Any] {
            point(&image)
            snapshot["image"] = image
        }
        for i in imageSettingsList.indices {
            guard var value = imageSettingsList[i]["value"] as? [String: Any] else { continue }
            point(&value)
            imageSettingsList[i]["value"] = value
        }
        snapshot["watermarks"] = library
    }

    /// Recursive merge: `over` wins, nested objects are merged key by key (arrays are replaced).
    static func merge(_ base: [String: Any], _ over: [String: Any]) -> [String: Any] {
        var out = base
        for (k, v) in over {
            if let b = base[k] as? [String: Any], let o = v as? [String: Any], !isOtherEnumCase(b, o) {
                out[k] = merge(b, o)
            } else {
                out[k] = v
            }
        }
        return out
    }

    /// An enum with associated values is encoded as a one-key object named after its case (`{"folder":{"_0":"/x"}}`).
    /// Merging another case over the default one would give two keys, which no longer decodes: the stored case
    /// replaces the default one instead.
    static func isOtherEnumCase(_ base: [String: Any], _ over: [String: Any]) -> Bool {
        guard base.count == 1, over.count == 1, let b = base.first, let o = over.first else { return false }
        return b.key != o.key && b.value is [String: Any] && o.value is [String: Any]
    }

    /// Arrays are not merged by `merge`: an element saved by an older version (an image preset, a scheduled job) lacks
    /// the keys added since, and one such element would make the whole preferences unreadable. Each element of
    /// `stored[key]` gets `field` (or itself when `field` is nil) merged over `defaults`.
    static func fillElements(_ stored: inout [String: Any], key: String, field: String?, defaults: [String: Any]) {
        guard let list = stored[key] as? [[String: Any]] else { return }
        stored[key] = list.map { element -> [String: Any] in
            guard let field else { return merge(defaults, element) }
            var e = element
            if let value = e[field] as? [String: Any] { e[field] = merge(defaults, value) }
            return e
        }
    }
}
