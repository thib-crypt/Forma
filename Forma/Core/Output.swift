import Foundation
import ImageIO
import os

/// File-name patterns: {original} {date} {datetime} {year} {month} {day} {time} {camera} {iso} {width} {height} {format}
/// {index} {sequence} {sequence:N} {sequence:N+k}. The rendering itself is `NamingTokens` (shared, tested).
enum NamePattern {
    static var tokens: [(token: String, help: String)] { NamingTokens.catalog }

    typealias Context = NamingTokens.Values

    static func context(for url: URL, format: FormatDescriptor, index: Int) -> Context {
        var date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        var camera: String?
        var iso: Int?
        var w: Int?, h: Int?
        if let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            w = props[kCGImagePropertyPixelWidth] as? Int
            h = props[kCGImagePropertyPixelHeight] as? Int
            if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                camera = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
            }
            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                if let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                    let f = DateFormatter(); f.dateFormat = "yyyy:MM:dd HH:mm:ss"; f.locale = Locale(identifier: "en_US_POSIX")
                    if let d = f.date(from: s) { date = d }
                }
                iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.intValue
            }
        }
        return Context(original: url.deletingPathExtension().lastPathComponent, date: date, camera: camera, iso: iso,
                       width: w, height: h, format: format.ext, index: index)
    }

    static func render(_ pattern: String, _ c: Context) -> String { NamingTokens.render(pattern, c) }
}

enum OutputResolver {
    /// The pattern that names the results of `mode`.
    static func patternKey(for mode: ProcessMode, settings: OutputSettings) -> WritableKeyPath<OutputSettings, String> {
        switch mode {
        case .compress where !settings.samePatternForCompress: \.compressPattern
        case .upscale: \.upscalePattern
        default: \.convertPattern
        }
    }

    /// Where the result of `input` should go. Returns nil when the policy says to skip.
    static func destination(for input: URL, format: FormatDescriptor, mode: ProcessMode,
                            settings: OutputSettings, index: Int, suffix: String? = nil,
                            overrideFolder: URL? = nil, upscaleFactor: Int = 2) throws -> URL? {
        let fm = FileManager.default
        let (url, folder, base) = try planned(for: input, format: format, mode: mode, settings: settings, index: index, suffix: suffix,
                                              overrideFolder: overrideFolder, upscaleFactor: upscaleFactor)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        guard fm.fileExists(atPath: url.path) else { return url }
        switch settings.conflict {
        case .overwrite: return url
        case .skip: return nil
        case .rename:
            var n = 2
            while true {
                let candidate = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension(format.ext)
                if !fm.fileExists(atPath: candidate.path) { return candidate }
                n += 1
            }
        }
    }

    /// The place `destination` starts from, without looking at the disk: the CLI finds the results of a batch that
    /// would share a name with it. Returns the file, its folder and the base name before any fix.
    static func planned(for input: URL, format: FormatDescriptor, mode: ProcessMode, settings: OutputSettings, index: Int,
                        suffix: String? = nil, overrideFolder: URL? = nil, upscaleFactor: Int = 2) throws -> (URL, URL, String) {
        var folder: URL
        if let overrideFolder {
            folder = overrideFolder
        } else {
            switch settings.destination {
            case .alongside: folder = input.deletingLastPathComponent()
            case .subfolder: folder = input.deletingLastPathComponent().appendingPathComponent(settings.subfolderName.isEmpty ? "Forma" : settings.subfolderName)
            case .custom:
                guard let p = settings.customFolderPath else { throw ToolError("Dossier de sortie personnalisé non configuré.") }
                folder = URL(fileURLWithPath: p)
            }
        }
        let key = patternKey(for: mode, settings: settings)
        let pattern = mode == .upscale ? UpscaleNaming.pattern(settings[keyPath: key], factor: upscaleFactor) : settings[keyPath: key]
        var base = NamePattern.render(pattern, NamePattern.context(for: input, format: format, index: index))
        if let suffix { base += suffix }
        var url = folder.appendingPathComponent(base).appendingPathExtension(format.ext)

        // Never overwrite the source itself (unless "replace originals", handled by the pipeline via a temp file).
        if url.standardizedFileURL.path == input.standardizedFileURL.path {
            url = folder.appendingPathComponent(base + ["compress": "_compressed", "upscale": "_x\(upscaleFactor)"][mode.rawValue, default: "_converted"]).appendingPathExtension(format.ext)
        }
        return (url, folder, base)
    }

    /// A unique temp file in the same volume as `near` (so the final move is atomic and instant). The system makes a
    /// new folder for each `itemReplacementDirectory` call and never removes it: one folder per volume is made here
    /// and reused, and `removeTempDirectories()` takes the empty ones away when the app quits or a command ends.
    static func tempURL(ext: String, near: URL) -> URL {
        let fm = FileManager.default
        let parent = near.hasDirectoryPath ? near : near.deletingLastPathComponent()
        let volume = (try? parent.resourceValues(forKeys: [.volumeURLKey]))?.volume?.path
        let dir = tempDirectories.withLock { dirs -> URL in
            if let volume, let d = dirs[volume], fm.fileExists(atPath: d.path) { return d }
            let d = (try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: near, create: true))
                ?? fm.temporaryDirectory.appendingPathComponent("Forma", isDirectory: true)
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
            if let volume { dirs[volume] = d }
            return d
        }
        return dir.appendingPathComponent("forma-\(UUID().uuidString)").appendingPathExtension(ext)
    }

    private static let tempDirectories = OSAllocatedUnfairLock<[String: URL]>(initialState: [:])

    /// Removes the folders `tempURL` made, when nothing was left in them.
    static func removeTempDirectories() {
        let dirs = tempDirectories.withLock { dirs -> [URL] in
            defer { dirs = [:] }
            return Array(dirs.values)
        }
        let fm = FileManager.default
        for d in dirs where (try? fm.contentsOfDirectory(atPath: d.path))?.isEmpty == true {
            try? fm.removeItem(at: d)
        }
    }

    /// « Garder les dates d'origine »: creation, modification and « date d'ajout » of `src` given to `dst`.
    static func copyDates(from src: URL, to dst: URL) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: src.path) else { return }
        copyDates(attrs, added: addedDate(src), to: dst)
    }

    /// Same, from attributes read before the source moved (compression that replaces the original).
    static func copyDates(_ attrs: [FileAttributeKey: Any], added: Date?, to dst: URL) {
        var keep: [FileAttributeKey: Any] = [:]
        if let c = attrs[.creationDate] { keep[.creationDate] = c }
        if let m = attrs[.modificationDate] { keep[.modificationDate] = m }
        try? FileManager.default.setAttributes(keep, ofItemAtPath: dst.path)
        if let added { setAddedDate(added, of: dst) }
    }

    static func addedDate(_ url: URL) -> Date? {
        var u = url
        u.removeAllCachedResourceValues()
        return (try? u.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
    }

    /// The Finder's « Date d'ajout » (ATTR_CMN_ADDEDTIME), which FileManager cannot set.
    static func setAddedDate(_ date: Date, of url: URL) {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_ADDEDTIME)
        let t = date.timeIntervalSince1970
        var ts = timespec(tv_sec: Int(t.rounded(.down)), tv_nsec: Int((t - t.rounded(.down)) * 1_000_000_000))
        _ = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return setattrlist(path, &list, &ts, MemoryLayout<timespec>.size, 0)
        }
    }
}

extension Int64 {
    var formattedBytes: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

extension URL {
    /// Read from the file system every time: URL resource values are cached per instance, and a URL whose
    /// file was trashed then replaced (overwrite policy) would otherwise report the old size.
    var fileSize: Int64 { ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0 }
    var isDirectory: Bool { (try? resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false }
}
