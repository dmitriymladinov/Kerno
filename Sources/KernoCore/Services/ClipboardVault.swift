import AppKit
import AVFoundation
import Foundation
import ImageIO
import os

// MARK: - Clipboard Item Model (Backward-Compatible with Existing History JSON)

public enum ClipboardItemKind: String, Codable, Sendable {
    case text
    case image
    case files
}

public struct ClipboardEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var kind: ClipboardItemKind
    public var text: String
    public var filePaths: [String]?
    public var imageFileName: String?
    public var sourceBundleID: String?
    public var copiedAt: Date
    public var isPinned: Bool?
    /// An old entry gets a full new term after it is unpinned.
    var unpinnedAt: Date?

    public init(
        id: UUID = UUID(),
        kind: ClipboardItemKind,
        text: String = "",
        filePaths: [String]? = nil,
        imageFileName: String? = nil,
        sourceBundleID: String? = nil,
        copiedAt: Date = Date(),
        isPinned: Bool? = nil
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.filePaths = filePaths
        self.imageFileName = imageFileName
        self.sourceBundleID = sourceBundleID
        self.copiedAt = copiedAt
        self.isPinned = isPinned
    }

    public var pinned: Bool { isPinned ?? false }

    func isExpired(now: Date = Date()) -> Bool {
        !pinned && now.timeIntervalSince(max(copiedAt, unpinnedAt ?? copiedAt)) > HistoryStore.lifetime
    }

    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "gif", "tiff", "tif", "bmp"
    ]

    public static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "mkv", "avi"
    ]

    /// True for copied screenshots/images and copied image files so Clipboard History shows a large preview.
    public var hasImagePreview: Bool {
        if kind == .image { return true }
        if kind == .files, let first = filePaths?.first {
            let ext = (first as NSString).pathExtension.lowercased()
            return Self.imageExtensions.contains(ext)
        }
        return false
    }

    /// True for copied video files so row thumbnails show a real video frame.
    public var hasVideoPreview: Bool {
        guard kind == .files, let first = filePaths?.first else { return false }
        let ext = (first as NSString).pathExtension.lowercased()
        return Self.videoExtensions.contains(ext)
    }

    // Search can cover several megabytes. Run on a cooperative worker and drop superseded results.
    static func matchingIDs(in entries: [ClipboardEntry], query: String) async throws -> Set<UUID> {
        var matches = Set<UUID>()
        for entry in entries {
            try Task.checkCancellation()
            if entry.previewLine.range(of: query, options: .caseInsensitive) != nil ||
                entry.text.range(of: query, options: .caseInsensitive) != nil ||
                entry.filePaths?.dropFirst().contains(where: {
                    ($0 as NSString).lastPathComponent.range(of: query, options: .caseInsensitive) != nil
                }) == true {
                matches.insert(entry.id)
            }
        }
        return matches
    }

    /// Spotlight-style primary title: filename for files, clean single line for text,
    /// and friendly timestamp ("Сегодня, 11:55") for unnamed pasted screenshots.
    public var spotlightTitle: String {
        switch kind {
        case .image:
            return Self.formatHeadlineDate(copiedAt)
        case .text, .files:
            return previewLine
        }
    }

    /// Clean content type label without clock timestamp ("Изображение PNG", "Видео MPEG-4", "Текст").
    public var spotlightTypeLabel: String {
        Self.kindDisplayLabel(kind: kind, filePaths: filePaths)
    }

    /// Compact relative age displayed at the right edge of clipboard rows ("сейчас", "5м", "1ч", "2д").
    public static func shortRelativeTime(for date: Date, now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        if elapsed < 60 {
            return AppStrings.t("сейчас", "now")
        }
        let minutes = elapsed / 60
        if minutes < 60 {
            return AppStrings.t("\(minutes)м", "\(minutes)m")
        }
        let hours = minutes / 60
        if hours < 24 {
            return AppStrings.t("\(hours)ч", "\(hours)h")
        }
        let days = hours / 24
        return AppStrings.t("\(days)д", "\(days)d")
    }

    public static func kindDisplayLabel(kind: ClipboardItemKind, filePaths: [String]?) -> String {
        kindDisplayLabel(kind: kind, filePaths: filePaths) { path in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }
    }

    // The UI can provide a cached directory lookup instead of blocking on a network volume.
    static func kindDisplayLabel(kind: ClipboardItemKind, filePaths: [String]?, isDirectory: (String) -> Bool) -> String {
        switch kind {
        case .text:
            return AppStrings.t("Текст", "Text")
        case .image:
            return AppStrings.t("Изображение PNG", "PNG Image")
        case .files:
            let paths = filePaths ?? []
            if paths.count > 1 {
                return AppStrings.t("Файлы (\(paths.count))", "Files (\(paths.count))")
            }
            guard let first = paths.first else {
                return AppStrings.t("Файл", "File")
            }
            let ext = (first as NSString).pathExtension.lowercased()
            switch ext {
            case "png": return AppStrings.t("Изображение PNG", "PNG Image")
            case "jpg", "jpeg": return AppStrings.t("Изображение JPEG", "JPEG Image")
            case "heic", "heif": return AppStrings.t("Изображение HEIC", "HEIC Image")
            case "webp": return AppStrings.t("Изображение WebP", "WebP Image")
            case "gif": return AppStrings.t("Изображение GIF", "GIF Image")
            case "tiff", "tif": return AppStrings.t("Изображение TIFF", "TIFF Image")
            case "bmp": return AppStrings.t("Изображение BMP", "BMP Image")
            case "svg": return AppStrings.t("Изображение SVG", "SVG Image")
            case "mp4", "m4v": return AppStrings.t("Видео MPEG-4", "MPEG-4 Movie")
            case "mov": return AppStrings.t("Видео QuickTime", "QuickTime Movie")
            case "webm", "mkv", "avi": return AppStrings.t("Видео", "Video")
            case "mp3", "m4a", "wav", "aac", "flac": return AppStrings.t("Аудио", "Audio")
            case "pdf": return AppStrings.t("Документ PDF", "PDF Document")
            case "zip", "tar", "gz", "7z", "rar", "dmg": return AppStrings.t("Архив", "Archive")
            case "app": return AppStrings.t("Приложение", "Application")
            default:
                if isDirectory(first) {
                    return AppStrings.t("Папка", "Folder")
                }
                return ext.isEmpty
                    ? AppStrings.t("Файл", "File")
                    : AppStrings.t("Файл \(ext.uppercased())", "\(ext.uppercased()) File")
            }
        }
    }

    private static func formatHeadlineDate(_ date: Date) -> String {
        let cal = Calendar.current
        let hm = formatHHMM(date)
        if cal.isDateInToday(date) {
            return "\(AppStrings.t("Сегодня", "Today")), \(hm)"
        }
        if cal.isDateInYesterday(date) {
            return "\(AppStrings.t("Вчера", "Yesterday")), \(hm)"
        }
        let day = date.formatted(Date.FormatStyle(locale: AppStrings.locale).day().month(.abbreviated))
        return "\(day), \(hm)"
    }

    private static func formatHHMM(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }

    /// Fast pre-cleaned single-line preview (computed on demand without regex overhead).
    public var previewLine: String {
        Self.computePreview(kind: kind, text: text, filePaths: filePaths)
    }

    public static func computePreview(kind: ClipboardItemKind, text: String, filePaths: [String]?) -> String {
        switch kind {
        case .text:
            let slice = text.prefix(220)
            var out = ""
            out.reserveCapacity(min(220, slice.utf8.count))
            var prevSpace = true
            for ch in slice {
                if ch == "\n" || ch == "\r" || ch == "\t" || ch == " " {
                    if !prevSpace {
                        out.append(" ")
                        prevSpace = true
                    }
                } else {
                    out.append(ch)
                    prevSpace = false
                }
            }
            if out.last == " " { out.removeLast() }
            return out.isEmpty ? AppStrings.t("Пустой текст", "Empty text") : out
        case .image:
            return AppStrings.t("Изображение", "Image")
        case .files:
            let paths = filePaths ?? []
            if paths.count == 1, let first = paths.first {
                return (first as NSString).lastPathComponent
            }
            if paths.count > 1, let first = paths.first {
                let name = (first as NSString).lastPathComponent
                return "\(name) +\(paths.count - 1)"
            }
            return AppStrings.t("Файлы", "Files")
        }
    }
}

// MARK: - Async Downscaled Thumbnail Cache (Zero Main-Thread Image Decoding Lag)

public final class ClipboardThumbnailCache: @unchecked Sendable {
    public static let shared = ClipboardThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()
    private let fullCache = NSCache<NSString, NSImage>()
    private let directoryCache = NSCache<NSUUID, NSNumber>()
    private let names = NSCache<NSString, NSString>()
    private let appIconCache = NSCache<NSString, NSImage>()
    private let stateLock = OSAllocatedUnfairLock<CacheState>(initialState: CacheState())
    // Bounded, so a long history of large photos or videos cannot decode all at once.
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.kerno.clipboard-thumbs"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 6
        return queue
    }()

    private struct CacheState: Sendable {
        var missingBundleIDs: Set<String> = []
        var inFlightThumbs: [String: [@MainActor @Sendable (NSImage?) -> Void]] = [:]
        var inFlightFull: [String: [@MainActor @Sendable (NSImage?) -> Void]] = [:]
        var inFlightAppIcons: [String: [@MainActor @Sendable (NSImage?) -> Void]] = [:]
    }

    /// Crisp macOS Spotlight-style miniature white document page icon for text clipboard items.
    public let textDocumentIcon: NSImage = ClipboardThumbnailCache.makeTextDocumentIcon()

    private init() {
        cache.countLimit = 120
        cache.totalCostLimit = 10 * 1024 * 1024
        fullCache.countLimit = 8
        fullCache.totalCostLimit = 32 * 1024 * 1024
        appIconCache.countLimit = 64
        names.countLimit = 96
        directoryCache.countLimit = 256
    }

    func typeLabel(for entry: ClipboardEntry, onFolder: @escaping @MainActor @Sendable () -> Void) -> String {
        let id = entry.id
        return ClipboardEntry.kindDisplayLabel(kind: entry.kind, filePaths: entry.filePaths) { path in
            if let known = directoryCache.object(forKey: id as NSUUID) { return known.boolValue }
            queue.addOperation { [weak self] in
                var isDir: ObjCBool = false
                let folder = FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
                self?.directoryCache.setObject(NSNumber(value: folder), forKey: id as NSUUID)
                if folder { Task { @MainActor in onFolder() } }
            }
            return false
        }
    }

    func cachedSourceName(_ bundleID: String?) -> String? {
        guard let bundleID else { return nil }
        return names.object(forKey: bundleID as NSString) as String?
    }

    func sourceName(_ bundleID: String?, onLoad: @escaping @MainActor @Sendable (String) -> Void) -> String? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if let name = names.object(forKey: bundleID as NSString) { return name as String }
        loadSourceAppIcon(for: bundleID) { [weak self] _ in
            if let name = self?.names.object(forKey: bundleID as NSString) { onLoad(name as String) }
        }
        return nil
    }

    /// O(1) memory-only cache lookup for a source-app badge icon (zero IPC on main thread).
    public func cachedSourceAppIcon(for bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        return appIconCache.object(forKey: bundleID as NSString)
    }

    /// Resolves a source-app icon off the main thread with negative caching & in-flight deduplication.
    public func loadSourceAppIcon(for bundleID: String?, completion: @escaping @MainActor @Sendable (NSImage?) -> Void) {
        guard let bundleID, !bundleID.isEmpty else {
            Task { @MainActor in completion(nil) }
            return
        }
        if let hit = appIconCache.object(forKey: bundleID as NSString) {
            Task { @MainActor in completion(hit) }
            return
        }
        enum Action { case alreadyMissing, joined, start }
        let action = stateLock.withLock { st -> Action in
            if st.missingBundleIDs.contains(bundleID) { return .alreadyMissing }
            if st.inFlightAppIcons[bundleID] != nil {
                st.inFlightAppIcons[bundleID]?.append(completion)
                return .joined
            }
            st.inFlightAppIcons[bundleID] = [completion]
            return .start
        }
        switch action {
        case .alreadyMissing:
            Task { @MainActor in completion(nil) }
            return
        case .joined:
            return
        case .start:
            break
        }

        queue.addOperation { [weak self] in
            var resolved: NSImage?
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let display = FileManager.default.displayName(atPath: url.path)
                let name = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
                self?.names.setObject(name as NSString, forKey: bundleID as NSString)
                let raw = NSWorkspace.shared.icon(forFile: url.path)
                if let copy = raw.copy() as? NSImage {
                    copy.size = NSSize(width: 18, height: 18)
                    resolved = copy
                } else {
                    resolved = raw
                }
            }
            guard let self else { return }
            let finalImage = resolved
            let isMissing = (finalImage == nil)
            if let finalImage {
                self.appIconCache.setObject(finalImage, forKey: bundleID as NSString)
            }
            let callbacks = self.stateLock.withLock { st -> [@MainActor @Sendable (NSImage?) -> Void] in
                if isMissing { st.missingBundleIDs.insert(bundleID) }
                return st.inFlightAppIcons.removeValue(forKey: bundleID) ?? []
            }
            Task { @MainActor in
                for cb in callbacks { cb(finalImage) }
            }
        }
    }

    public func preloadSourceAppIcon(for bundleID: String?) {
        guard let bundleID, !bundleID.isEmpty, appIconCache.object(forKey: bundleID as NSString) == nil else { return }
        loadSourceAppIcon(for: bundleID) { _ in }
    }

    private static func makeTextDocumentIcon() -> NSImage {
        let size = NSSize(width: 28, height: 32)
        let img = NSImage(size: size, flipped: false) { rect in
            let pageRect = NSRect(x: 3.0, y: 1.5, width: 22.0, height: 29.0)
            let fold: CGFloat = 6.0

            // White rounded document sheet with subtle folded top-right corner
            let path = NSBezierPath()
            let r: CGFloat = 3.2
            path.move(to: NSPoint(x: pageRect.minX + r, y: pageRect.minY))
            path.line(to: NSPoint(x: pageRect.maxX - r, y: pageRect.minY))
            path.curve(
                to: NSPoint(x: pageRect.maxX, y: pageRect.minY + r),
                controlPoint1: NSPoint(x: pageRect.maxX, y: pageRect.minY),
                controlPoint2: NSPoint(x: pageRect.maxX, y: pageRect.minY)
            )
            path.line(to: NSPoint(x: pageRect.maxX, y: pageRect.maxY - fold))
            path.line(to: NSPoint(x: pageRect.maxX - fold, y: pageRect.maxY))
            path.line(to: NSPoint(x: pageRect.minX + r, y: pageRect.maxY))
            path.curve(
                to: NSPoint(x: pageRect.minX, y: pageRect.maxY - r),
                controlPoint1: NSPoint(x: pageRect.minX, y: pageRect.maxY),
                controlPoint2: NSPoint(x: pageRect.minX, y: pageRect.maxY)
            )
            path.line(to: NSPoint(x: pageRect.minX, y: pageRect.minY + r))
            path.curve(
                to: NSPoint(x: pageRect.minX + r, y: pageRect.minY),
                controlPoint1: NSPoint(x: pageRect.minX, y: pageRect.minY),
                controlPoint2: NSPoint(x: pageRect.minX, y: pageRect.minY)
            )
            path.close()

            NSColor(white: 0.96, alpha: 0.96).setFill()
            path.fill()

            NSColor.black.withAlphaComponent(0.14).setStroke()
            path.lineWidth = 0.6
            path.stroke()

            // Corner fold crease
            let foldPath = NSBezierPath()
            foldPath.move(to: NSPoint(x: pageRect.maxX - fold, y: pageRect.maxY))
            foldPath.line(to: NSPoint(x: pageRect.maxX - fold, y: pageRect.maxY - fold))
            foldPath.line(to: NSPoint(x: pageRect.maxX, y: pageRect.maxY - fold))
            foldPath.close()
            NSColor(white: 0.84, alpha: 0.95).setFill()
            foldPath.fill()

            // Miniature ruled text lines matching macOS Spotlight's text page glyph
            NSColor(white: 0.45, alpha: 0.55).setFill()
            let lineYs: [(CGFloat, CGFloat)] = [
                (pageRect.maxY - 9.5, 10.0),
                (pageRect.maxY - 12.8, 15.0),
                (pageRect.maxY - 16.1, 15.0),
                (pageRect.maxY - 19.4, 15.0),
                (pageRect.maxY - 22.7, 13.0),
                (pageRect.maxY - 26.0, 9.0)
            ]
            for (y, w) in lineYs {
                let bar = NSBezierPath(roundedRect: NSRect(x: pageRect.minX + 3.5, y: y, width: w, height: 1.35), xRadius: 0.65, yRadius: 0.65)
                bar.fill()
            }
            return true
        }
        return img
    }

    public func clearFullPreviews() {
        fullCache.removeAllObjects()
    }

    public func preloadFullPreview(for entry: ClipboardEntry, imageURL: URL?) {
        guard entry.hasImagePreview else { return }
        let key = entry.id.uuidString
        if fullCache.object(forKey: key as NSString) != nil { return }
        loadFullPreview(for: entry, imageURL: imageURL) { _ in }
    }

    public func cachedImage(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    public func cachedFullPreview(for key: String) -> NSImage? {
        fullCache.object(forKey: key as NSString)
    }

    public func loadThumbnail(for entry: ClipboardEntry, imageURL: URL?, completion: @escaping @MainActor @Sendable (NSImage?) -> Void) {
        let key = entry.id.uuidString
        if let hit = cache.object(forKey: key as NSString) {
            Task { @MainActor in completion(hit) }
            return
        }
        let shouldStart = stateLock.withLock { st -> Bool in
            if st.inFlightThumbs[key] != nil {
                st.inFlightThumbs[key]?.append(completion)
                return false
            }
            st.inFlightThumbs[key] = [completion]
            return true
        }
        guard shouldStart else { return }

        let kind = entry.kind
        let firstPath = entry.filePaths?.first

        queue.addOperation { [weak self] in
            let rendered: NSImage?
            if kind == .image, let url = imageURL {
                rendered = Self.decodeThumbnail(HistoryStore.shared.imageSource(url), maxPixel: 96)
            } else if kind == .files, let path = firstPath {
                let url = URL(fileURLWithPath: path)
                let ext = url.pathExtension.lowercased()
                if ClipboardEntry.imageExtensions.contains(ext),
                   let thumb = Self.decodeThumbnail(Self.fileSource(url), maxPixel: 96) {
                    rendered = thumb
                } else if ClipboardEntry.videoExtensions.contains(ext),
                          let frame = Self.decodeVideoThumbnail(at: url, maxPixel: 96) {
                    rendered = frame
                } else {
                    let icon = NSWorkspace.shared.icon(forFile: path)
                    icon.size = NSSize(width: 32, height: 32)
                    rendered = icon
                }
            } else {
                rendered = nil
            }
            guard let self else { return }
            if let rendered {
                self.cache.setObject(rendered, forKey: key as NSString, cost: Self.estimatedByteCost(rendered))
            }
            let callbacks = self.stateLock.withLock { st in
                st.inFlightThumbs.removeValue(forKey: key) ?? []
            }
            Task { @MainActor in
                for cb in callbacks { cb(rendered) }
            }
        }
    }

    private static func decodeVideoThumbnail(at url: URL, maxPixel: Int) -> NSImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        let time = CMTime(seconds: 0.1, preferredTimescale: 600)
        guard let cg = try? gen.copyCGImage(at: time, actualTime: nil) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// High-resolution async preview for Hold-Space Quick Look in Clipboard History (deduplicated).
    public func loadFullPreview(for entry: ClipboardEntry, imageURL: URL?, completion: @escaping @MainActor @Sendable (NSImage?) -> Void) {
        let key = entry.id.uuidString
        if let hit = fullCache.object(forKey: key as NSString) {
            Task { @MainActor in completion(hit) }
            return
        }
        let targetURL: URL?
        if entry.kind == .image {
            targetURL = imageURL
        } else if entry.kind == .files, let firstPath = entry.filePaths?.first {
            targetURL = URL(fileURLWithPath: firstPath)
        } else {
            targetURL = nil
        }
        guard let url = targetURL else {
            Task { @MainActor in completion(nil) }
            return
        }

        let shouldStart = stateLock.withLock { st -> Bool in
            if st.inFlightFull[key] != nil {
                st.inFlightFull[key]?.append(completion)
                return false
            }
            st.inFlightFull[key] = [completion]
            return true
        }
        guard shouldStart else { return }

        queue.addOperation { [weak self] in
            let rendered = if entry.hasVideoPreview {
                Self.decodeVideoThumbnail(at: url, maxPixel: 720)
            } else {
                Self.decodeThumbnail(entry.kind == .image ? HistoryStore.shared.imageSource(url) : Self.fileSource(url),
                                     maxPixel: 1280)
            }
            guard let self else { return }
            if let rendered {
                self.fullCache.setObject(rendered, forKey: key as NSString, cost: Self.estimatedByteCost(rendered))
            }
            let callbacks = self.stateLock.withLock { st in
                st.inFlightFull.removeValue(forKey: key) ?? []
            }
            Task { @MainActor in
                for cb in callbacks { cb(rendered) }
            }
        }
    }

    private static func fileSource(_ url: URL) -> CGImageSource? {
        CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    private static func decodeThumbnail(_ src: CGImageSource?, maxPixel: Int) -> NSImage? {
        guard let src else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private static func estimatedByteCost(_ image: NSImage) -> Int {
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(1024, cg.bytesPerRow * cg.height)
        }
        return max(1024, Int(image.size.width * image.size.height * 4))
    }
}

// MARK: - Pure Store Helper (Unit-Tested)

public enum ClipboardDeduplicator {
    public static func insert(
        _ entry: ClipboardEntry,
        into list: [ClipboardEntry],
        limit: Int
    ) -> [ClipboardEntry] {
        func isSame(_ existing: ClipboardEntry) -> Bool {
            if existing.kind != entry.kind { return false }
            switch entry.kind {
            case .text:
                return existing.text == entry.text
            case .files:
                return existing.filePaths == entry.filePaths
            case .image:
                return false
            }
        }
        var result = list
        if let slot = list.firstIndex(where: { $0.pinned && isSame($0) }) {
            // Copying a pinned item again must not unpin it or move it.
            var fresh = entry
            fresh.isPinned = true
            result[slot] = fresh
            result.removeAll { $0.id != fresh.id && isSame($0) }
        } else {
            result.removeAll(where: isSame)
            result.insert(entry, at: 0)
        }
        let pinned = result.filter(\.pinned)
        let regular = result.filter { !$0.pinned }
        let cappedRegular = Array(regular.prefix(max(1, limit)))
        return pinned + cappedRegular
    }
}

// MARK: - Observable Clipboard Vault

@MainActor
public final class ClipboardVault: ObservableObject {
    public static let shared = ClipboardVault()

    @Published public private(set) var entries: [ClipboardEntry] = []
    @Published public var maxEntries: Int = 50 {
        didSet { UserDefaults.standard.set(maxEntries, forKey: "clipboard.maxEntries") }
    }

    private let store: HistoryStore
    private let historyURL: URL
    private let imagesDirectory: URL
    /// Plain copies of images for apps that need a real file (drag, share). Short-lived.
    private let exportDirectory: URL
    private var lastCleanup = Date.distantPast
    private let saveQueue = DispatchQueue(label: "com.kerno.clipboard-save", qos: .utility)
    private var pollTimer: Timer?
    private var currentPollInterval: TimeInterval = 0
    private var lastActivityUptime: TimeInterval = 0
    private var isMonitoringActive = false
    private var isDisplayAsleep = false
    private nonisolated(unsafe) var sleepObservers: [NSObjectProtocol] = []
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var pausedUntil: TimeInterval = 0

    /// Adaptive pasteboard poll cadence: crisp 0.65s right after copies, relaxing to 1.5s and 2.5s
    /// during idle periods so background wakeups stay near zero.
    public nonisolated static func adaptivePollInterval(idleSeconds: TimeInterval) -> (interval: TimeInterval, tolerance: TimeInterval) {
        if idleSeconds < 15.0 {
            return (0.65, 0.25)
        } else if idleSeconds < 60.0 {
            return (1.50, 0.50)
        } else {
            return (2.50, 0.85)
        }
    }

    public func bumpActivity() {
        lastActivityUptime = ProcessInfo.processInfo.systemUptime
        guard isMonitoringActive, !isDisplayAsleep else { return }
        checkPasteboard()
        reschedulePollTimerIfNeeded(now: lastActivityUptime)
    }

    /// Records a copy that the slow idle poll has not seen yet, then ignores the clipboard for a while.
    public func pauseMonitoring(for seconds: TimeInterval) {
        if isMonitoringActive, !isDisplayAsleep { checkPasteboard() }
        pausedUntil = max(pausedUntil, ProcessInfo.processInfo.systemUptime + seconds)
    }

    /// Ends the pause with the current contents marked as seen, so the user's next copy is recorded.
    public func resumeMonitoring() {
        syncChangeCount()
        pausedUntil = 0
    }

    /// Synchronizes the stored pasteboard change counter after programmatic clipboard restoration
    /// so restored items are never re-recorded as duplicates even if timers coalesce.
    public func syncChangeCount() {
        lastChangeCount = NSPasteboard.general.changeCount
    }

    private static let concealedTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword"
    ]

    public init(supportDirectory: URL? = nil) {
        self.store = supportDirectory.map { HistoryStore(directory: $0) } ?? .shared
        let dir = store.directory
        self.exportDirectory = supportDirectory?.appendingPathComponent("Export", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("com.kerno.app.export", isDirectory: true)
        self.historyURL = dir.appendingPathComponent("ClipboardHistory.json")
        self.imagesDirectory = dir.appendingPathComponent("ClipboardImages", isDirectory: true)

        let savedLimit = UserDefaults.standard.integer(forKey: "clipboard.maxEntries")
        if savedLimit >= 10 && savedLimit <= 200 {
            self.maxEntries = savedLimit
        }
        loadFromDisk()
    }

    public func startMonitoring() {
        lastChangeCount = NSPasteboard.general.changeCount
        lastActivityUptime = ProcessInfo.processInfo.systemUptime
        isMonitoringActive = true
        isDisplayAsleep = false
        removeExports(olderThan: 0)
        installSleepObserversIfNeeded()
        reschedulePollTimerIfNeeded(now: lastActivityUptime, force: true)
    }

    public func stopMonitoring() {
        isMonitoringActive = false
        pollTimer?.invalidate()
        pollTimer = nil
        currentPollInterval = 0
        let wnc = NSWorkspace.shared.notificationCenter
        for obs in sleepObservers {
            wnc.removeObserver(obs)
        }
        sleepObservers.removeAll()
    }

    private func installSleepObserversIfNeeded() {
        guard sleepObservers.isEmpty else { return }
        let wnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            sleepObservers.append(
                wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let vault = self else { return }
                        vault.isDisplayAsleep = true
                        vault.pollTimer?.invalidate()
                        vault.pollTimer = nil
                        vault.currentPollInterval = 0
                    }
                }
            )
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            sleepObservers.append(
                wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let vault = self else { return }
                        vault.isDisplayAsleep = false
                        guard vault.isMonitoringActive else { return }
                        let now = ProcessInfo.processInfo.systemUptime
                        vault.checkPasteboard()
                        vault.reschedulePollTimerIfNeeded(now: now, force: true)
                    }
                }
            )
        }
    }

    private func reschedulePollTimerIfNeeded(now: TimeInterval, force: Bool = false) {
        guard isMonitoringActive, !isDisplayAsleep else { return }
        let idle = max(0, now - lastActivityUptime)
        let cadence = Self.adaptivePollInterval(idleSeconds: idle)
        guard force || pollTimer == nil || abs(currentPollInterval - cadence.interval) > 0.05 else { return }
        pollTimer?.invalidate()
        let t = Timer(timeInterval: cadence.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkPasteboard()
            }
        }
        t.tolerance = cadence.tolerance
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
        currentPollInterval = cadence.interval
    }

    public func imageURL(for entry: ClipboardEntry) -> URL? {
        guard let file = entry.imageFileName, !file.isEmpty else { return nil }
        return imagesDirectory.appendingPathComponent(file)
    }

    /// Dragging and sharing need a real file, and the stored one is encrypted.
    func exportImage(for entry: ClipboardEntry) -> URL? {
        guard let source = imageURL(for: entry) else { return nil }
        let target = exportDirectory.appendingPathComponent(source.lastPathComponent)
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
            return target
        }
        guard let data = store.read(source) else { return nil }
        try? fm.createDirectory(at: exportDirectory, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        return (try? data.write(to: target, options: .atomic)) == nil ? nil : target
    }

    /// A file that is still on the clipboard stays, otherwise the next paste would find nothing.
    func removeExports(olderThan age: TimeInterval, now: Date = Date(), pasteboard: NSPasteboard = .general) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: exportDirectory, includingPropertiesForKeys: [.contentModificationDateKey]),
              !files.isEmpty else { return }
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let inUse = Set(urls.map(\.lastPathComponent))
        for file in files where !inUse.contains(file.lastPathComponent) {
            let saved = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if now.timeIntervalSince(saved ?? .distantPast) >= age { try? fm.removeItem(at: file) }
        }
    }

    /// Runs from the clipboard poll, so it needs no timer of its own.
    private func cleanUpHourly(now: Date = Date()) {
        guard abs(now.timeIntervalSince(lastCleanup)) > 3600 else { return }
        lastCleanup = now
        removeExpired(now: now)
        removeExports(olderThan: 3600, now: now)
    }

    func removeExpired(now: Date = Date()) {
        let expired = entries.filter { $0.isExpired(now: now) }
        guard !expired.isEmpty else { return }
        entries.removeAll { $0.isExpired(now: now) }
        for url in expired.compactMap(imageURL) { try? FileManager.default.removeItem(at: url) }
        saveToDisk()
    }

    public func togglePin(_ entry: ClipboardEntry) {
        guard let idx = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entries
        updated[idx].unpinnedAt = updated[idx].pinned ? Date() : nil
        updated[idx].isPinned = !updated[idx].pinned
        entries = updated.filter(\.pinned) + updated.filter { !$0.pinned }
        saveToDisk()
    }

    public func delete(_ entry: ClipboardEntry) {
        entries.removeAll { $0.id == entry.id }
        if let url = imageURL(for: entry) {
            try? FileManager.default.removeItem(at: url)
        }
        saveToDisk()
    }

    public func clearUnpinned() {
        let removed = entries.filter { !$0.pinned }
        for item in removed {
            if let url = imageURL(for: item) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        entries = entries.filter(\.pinned)
        saveToDisk()
    }

    public func restore(_ entry: ClipboardEntry, autoPaste: Bool, dismissPanel: (() -> Void)? = nil) {
        let writers: [NSPasteboardWriting]
        switch entry.kind {
        case .text:
            writers = [entry.text as NSString]
        case .image:
            guard let url = imageURL(for: entry), let data = store.read(url), let img = NSImage(data: data) else {
                NSSound.beep()
                return
            }
            writers = [img]
        case .files:
            writers = ClipboardTransfer(entries: [entry], imageURL: exportImage).writers
        }
        restore(writers, autoPaste: autoPaste, dismissPanel: dismissPanel)
    }

    func restore(_ writers: [NSPasteboardWriting], autoPaste: Bool, dismissPanel: (() -> Void)?) {
        guard !writers.isEmpty else { return }
        Self.writeAndDismiss(writers, to: .general,
                             destination: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
                             onWrite: { self.lastChangeCount = $0 }, dismiss: dismissPanel,
                             paste: autoPaste && AXIsProcessTrusted() ? { Self.sendCommandV() } : nil)
    }

    // Use the active editor from before the write. A new copy or a change of app cancels the keystroke.
    static func writeAndDismiss(_ writers: [NSPasteboardWriting], to pb: NSPasteboard,
                                destination: @escaping () -> pid_t?, onWrite: (Int) -> Void,
                                dismiss: (() -> Void)?, paste: (() -> Void)?) {
        let editor = destination()
        pb.clearContents()
        guard pb.writeObjects(writers) else { return }
        let revision = pb.changeCount
        onWrite(revision)
        dismiss?()
        guard let paste, let editor else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            guard pb.changeCount == revision, destination() == editor else { return }
            paste()
        }
    }

    private func checkPasteboard() {
        cleanUpHourly()
        let now = ProcessInfo.processInfo.systemUptime
        let pb = NSPasteboard.general
        let currentCount = pb.changeCount
        guard currentCount != lastChangeCount else {
            reschedulePollTimerIfNeeded(now: now)
            return
        }
        lastChangeCount = currentCount
        lastActivityUptime = now
        reschedulePollTimerIfNeeded(now: now)

        if now < pausedUntil {
            return
        }

        let types = Set((pb.types ?? []).map(\.rawValue))
        if !types.isDisjoint(with: Self.concealedTypes) { return }

        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let paths = urls.map(\.path)
            let entry = ClipboardEntry(kind: .files, text: "", filePaths: paths, sourceBundleID: frontBundle)
            record(entry)
            return
        }

        if let str = pb.string(forType: .string), !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let entry = ClipboardEntry(kind: .text, text: str, sourceBundleID: frontBundle)
            record(entry)
            return
        }

        // Fast path: write raw PNG bytes directly off the main thread, or decode TIFF/JPEG/HEIC off the main thread
        let rawPNG = pb.data(forType: .png)
        let rawEncodedImage: Data? = rawPNG == nil
            ? (pb.data(forType: .tiff)
                ?? pb.data(forType: NSPasteboard.PasteboardType("public.jpeg"))
                ?? pb.data(forType: NSPasteboard.PasteboardType("public.heic")))
            : nil
        if rawPNG != nil || rawEncodedImage != nil {
            let id = UUID()
            let copiedAt = Date()
            let name = "\(id.uuidString).png"
            let store = store
            let targetURL = imagesDirectory.appendingPathComponent(name)
            Task.detached(priority: .utility) { [weak self] in
                let pngBytes: Data?
                if let rawPNG, !rawPNG.isEmpty {
                    pngBytes = rawPNG
                } else if let rawEncodedImage, !rawEncodedImage.isEmpty {
                    pngBytes = autoreleasepool { Self.encodePNGOffMainThread(fromImageData: rawEncodedImage) }
                } else {
                    pngBytes = nil
                }
                guard let pngBytes, !pngBytes.isEmpty else { return }
                guard (try? store.write(pngBytes, to: targetURL)) != nil else { return }
                await MainActor.run { [weak self] in
                    let entry = ClipboardEntry(id: id, kind: .image, text: "", imageFileName: name,
                                               sourceBundleID: frontBundle, copiedAt: copiedAt)
                    self?.record(entry)
                }
            }
        }
    }

    private nonisolated static func encodePNGOffMainThread(fromImageData imageData: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private func record(_ entry: ClipboardEntry) {
        let previous = entries
        let next = ClipboardDeduplicator.insert(entry, into: previous, limit: maxEntries)
        entries = next
        if entry.kind != .text {
            ClipboardThumbnailCache.shared.loadThumbnail(for: entry, imageURL: imageURL(for: entry)) { _ in }
        }
        ClipboardThumbnailCache.shared.preloadSourceAppIcon(for: entry.sourceBundleID)
        let keptIDs = Set(next.map(\.id))
        let evictedURLs = previous.compactMap { old -> URL? in
            guard !keptIDs.contains(old.id) else { return nil }
            return imageURL(for: old)
        }
        if !evictedURLs.isEmpty {
            Task.detached(priority: .utility) {
                let fm = FileManager.default
                for url in evictedURLs {
                    try? fm.removeItem(at: url)
                }
            }
        }
        saveToDisk()
    }

    public func loadFromDisk() {
        store.removeOldDamagedFiles()
        guard let saved = store.decode([ClipboardEntry].self, from: historyURL) else { return }
        let decoded = saved.filter { !$0.isExpired() }
        entries = decoded
        // The first start after an update also encrypts the history of the older version.
        if decoded.count != saved.count || !HistoryStore.isSealed(at: historyURL) { saveToDisk() }
        // Prime just the first screen, including history when many items are pinned.
        let pinned = decoded.lazy.filter(\.pinned).prefix(5)
        let history = decoded.lazy.filter { !$0.pinned }.prefix(9)
        for entry in Array(pinned) + history {
            if entry.kind != .text {
                ClipboardThumbnailCache.shared.loadThumbnail(for: entry, imageURL: imageURL(for: entry)) { _ in }
            }
            ClipboardThumbnailCache.shared.preloadSourceAppIcon(for: entry.sourceBundleID)
        }
        // Clean up any orphaned PNGs left over from previous runs
        let validFiles = Set(decoded.compactMap(\.imageFileName))
        let dir = imagesDirectory
        let store = store
        let loadedAt = Date()
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let keys: Set<URLResourceKey> = [.contentModificationDateKey]
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)) else { return }
            for file in files where validFiles.contains(file.lastPathComponent) && !HistoryStore.isSealed(at: file) {
                if let plain = try? Data(contentsOf: file) { try? store.write(plain, to: file) }
            }
            for file in files where !validFiles.contains(file.lastPathComponent) {
                // An image copied after the history was read is not in the list yet.
                guard let saved = try? file.resourceValues(forKeys: keys).contentModificationDate,
                      saved < loadedAt else { continue }
                try? fm.removeItem(at: file)
            }
        }
    }

    public func saveToDisk() {
        let snapshot = entries
        let url = historyURL
        saveQueue.async { [store] in
            if let data = try? JSONEncoder().encode(snapshot) { try? store.write(data, to: url) }
        }
    }

    /// Waits for the queued write, so quitting right after a copy does not lose it.
    public func flushToDisk() {
        saveQueue.sync {}
    }

    private static func sendCommandV() {
        guard let src = CGEventSource(stateID: .privateState) else { return }
        let keyV: CGKeyCode = 9
        let down = CGEvent(keyboardEventSource: src, virtualKey: keyV, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: keyV, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
