import AppKit
import Foundation

// MARK: - System Cleaner Models & Engine

public struct CleanupCategory: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let symbolName: String
    public var urls: [URL]
    public var totalBytes: Int64
    public var isSelected: Bool
    public let moveToTrash: Bool
}

@MainActor
public final class SystemCleanerService: ObservableObject {
    public static let shared = SystemCleanerService()

    public enum Phase: Equatable {
        case idle
        case scanning
        case ready
        case cleaning
        case finished(freedBytes: Int64, removedCount: Int)
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public var categories: [CleanupCategory] = []

    private init() {}

    /// Set when the panel closed mid-scan, so a days-old list is never shown as current.
    private var discardsScan = false

    /// The panel closed: forget old results so the next visit shows a fresh scan.
    public func panelDidClose() {
        switch phase {
        case .scanning: discardsScan = true
        case .idle, .cleaning: return
        case .ready, .finished:
            categories = []
            phase = .idle
        }
    }

    public var selectedBytes: Int64 {
        categories.filter(\.isSelected).reduce(0) { $0 + $1.totalBytes }
    }

    public func toggleCategory(_ id: String) {
        guard let idx = categories.firstIndex(where: { $0.id == id }) else { return }
        categories[idx].isSelected.toggle()
    }

    public func scan() {
        discardsScan = false
        guard phase != .scanning && phase != .cleaning else { return }
        phase = .scanning
        Task.detached(priority: .utility) {
            let found = Self.performScan()
            await MainActor.run {
                let svc = SystemCleanerService.shared
                svc.categories = svc.discardsScan ? [] : found
                svc.phase = svc.discardsScan ? .idle : .ready
            }
        }
    }

    public func cleanSelected() {
        guard phase == .ready else { return }
        let selected = categories.filter { $0.isSelected && !$0.urls.isEmpty }
        guard !selected.isEmpty else { return }
        phase = .cleaning
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var freed: Int64 = 0
            var count = 0
            for cat in selected {
                for url in cat.urls {
                    autoreleasepool {
                        let sz = Self.itemSize(url)
                        do {
                            if cat.moveToTrash {
                                try fm.trashItem(at: url, resultingItemURL: nil)
                            } else {
                                try fm.removeItem(at: url)
                            }
                            freed += sz
                            count += 1
                        } catch {
                            // In use or protected: leave it and don't count it as freed.
                        }
                    }
                }
            }
            let totalFreed = freed
            let totalCount = count
            await MainActor.run {
                let svc = SystemCleanerService.shared
                svc.categories = []
                svc.phase = .finished(freedBytes: totalFreed, removedCount: totalCount)
            }
        }
    }

    private nonisolated static func performScan() -> [CleanupCategory] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        var result: [CleanupCategory] = []

        // 1. User Caches (non-Apple app caches)
        let cachesDir = home.appendingPathComponent("Library/Caches")
        let cacheItems = safeChildren(of: cachesDir).filter { url in
            let name = url.lastPathComponent
            return !name.hasPrefix("com.apple.") && !name.hasPrefix("CloudKit") && name != "com.kerno.app"
                && name != "org.swift.swiftpm" // counted under Developer Caches below
        }
        let cacheSize = cacheItems.reduce(Int64(0)) { $0 + itemSize($1) }
        if cacheSize > 0 {
            result.append(CleanupCategory(
                id: "userCaches",
                title: AppStrings.t("Кэш приложений", "App Caches"),
                subtitle: AppStrings.cacheFolders(cacheItems.count),
                symbolName: "archivebox",
                urls: cacheItems,
                totalBytes: cacheSize,
                isSelected: true,
                moveToTrash: false
            ))
        }

        // 2. App Logs
        let logsDir = home.appendingPathComponent("Library/Logs")
        let logItems = safeChildren(of: logsDir)
        let logSize = logItems.reduce(Int64(0)) { $0 + itemSize($1) }
        if logSize > 0 {
            result.append(CleanupCategory(
                id: "logs",
                title: AppStrings.t("Журналы и логи", "Application Logs"),
                subtitle: AppStrings.items(logItems.count),
                symbolName: "doc.text",
                urls: logItems,
                totalBytes: logSize,
                isSelected: true,
                moveToTrash: false
            ))
        }

        // 3. Developer Caches (Xcode DerivedData / SwiftPM)
        let devPaths = [
            home.appendingPathComponent("Library/Developer/Xcode/DerivedData"),
            home.appendingPathComponent("Library/Caches/org.swift.swiftpm")
        ]
        var devItems: [URL] = []
        for p in devPaths { devItems.append(contentsOf: safeChildren(of: p)) }
        let devSize = devItems.reduce(Int64(0)) { $0 + itemSize($1) }
        if devSize > 0 {
            result.append(CleanupCategory(
                id: "devCaches",
                title: AppStrings.t("Кэш разработки", "Developer Caches"),
                subtitle: "Xcode DerivedData, SwiftPM",
                symbolName: "hammer",
                urls: devItems,
                totalBytes: devSize,
                isSelected: true,
                moveToTrash: false
            ))
        }

        // 4. Trash
        let trashDir = home.appendingPathComponent(".Trash")
        let trashItems = safeChildren(of: trashDir)
        let trashSize = trashItems.reduce(Int64(0)) { $0 + itemSize($1) }
        if trashSize > 0 {
            result.append(CleanupCategory(
                id: "trash",
                title: AppStrings.t("Корзина", "Trash"),
                subtitle: AppStrings.items(trashItems.count),
                symbolName: "trash",
                urls: trashItems,
                totalBytes: trashSize,
                isSelected: true,
                moveToTrash: false
            ))
        }

        // 5. Old Disk Images / Installers in Downloads (> 14 days, unchecked by default for safety)
        let downloadsDir = home.appendingPathComponent("Downloads")
        let cutoff = Date().addingTimeInterval(-14 * 86400)
        let oldInstallers = safeChildren(of: downloadsDir).filter { url in
            let ext = url.pathExtension.lowercased()
            guard ext == "dmg" || ext == "pkg" else { return false }
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            return (vals?.contentModificationDate ?? Date()) < cutoff
        }
        let installerSize = oldInstallers.reduce(Int64(0)) { $0 + itemSize($1) }
        if installerSize > 0 {
            result.append(CleanupCategory(
                id: "installers",
                title: AppStrings.t("Старые установщики", "Old Installers"),
                subtitle: AppStrings.t("DMG и PKG старше 14 дней", "DMG & PKG older than 14 days"),
                symbolName: "opticaldiscdrive",
                urls: oldInstallers,
                totalBytes: installerSize,
                isSelected: false,
                moveToTrash: true
            ))
        }

        return result.sorted { $0.totalBytes > $1.totalBytes }
    }

    nonisolated static func safeChildren(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
    }

    /// Space taken on disk, including what sits inside packages such as `.app` bundles.
    nonisolated static func itemSize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]
        func size(of file: URL) -> Int64 {
            guard let rv = try? file.resourceValues(forKeys: keys), rv.isRegularFile == true else { return 0 }
            return Int64(rv.totalFileAllocatedSize ?? rv.fileSize ?? 0)
        }
        // A link counts as nothing: removing it does not free what it points to.
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return size(of: url) }
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: []) else { return 0 }
        var total: Int64 = 0
        // Folders can hold hundreds of thousands of files; free the temporaries as we go.
        while autoreleasepool(invoking: {
            guard let file = enumerator.nextObject() as? URL else { return false }
            total += size(of: file)
            return true
        }) {}
        return total
    }
}

// MARK: - App Uninstaller Service

public struct InstalledAppRecord: Identifiable, @unchecked Sendable {
    public let id: String
    public let name: String
    public let bundleID: String
    public let url: URL
    public let icon: NSImage
    public let sizeBytes: Int64
}

public struct LeftoverItem: Identifiable, Sendable {
    public let id: String
    public let url: URL
    public let label: String
    public let sizeBytes: Int64
    public var isSelected: Bool
}

/// Decides which Library items belong to the app being removed.
enum LeftoverMatcher {
    /// `id` appears in `name` as a whole dotted part: "com.foo.bar.plist" matches "com.foo.bar",
    /// "com.foo.barista.plist" does not. Both must be lowercased.
    static func contains(_ name: String, bundleID id: String) -> Bool {
        guard !id.isEmpty else { return false }
        func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "-" || c == "_" }
        var searchStart = name.startIndex
        while let range = name.range(of: id, range: searchStart..<name.endIndex) {
            let cleanStart = range.lowerBound == name.startIndex || !isWordCharacter(name[name.index(before: range.lowerBound)])
            let cleanEnd = range.upperBound == name.endIndex || !isWordCharacter(name[range.upperBound])
            if cleanStart && cleanEnd { return true }
            searchStart = name.index(after: range.lowerBound)
        }
        return false
    }

    static func belongs(fileName: String, bundleID: String, appName: String, otherBundleIDs: [String]) -> Bool {
        let file = fileName.lowercased()
        let id = bundleID.lowercased()
        let name = appName.lowercased()
        let compactName = name.replacingOccurrences(of: " ", with: "")

        let matchesBundle = id.count >= 6 && contains(file, bundleID: id)
        let matchesName = name.count >= 4
            && (file == name || file == compactName || file.hasPrefix(name + ".") || file.hasPrefix(compactName + "."))
        guard matchesBundle || matchesName else { return false }

        // Another installed app can claim it with a more precise id: Chrome Canary
        // ("com.google.chrome.canary") must keep its data when plain Chrome is removed.
        return !otherBundleIDs.contains { other in
            let otherID = other.lowercased()
            guard otherID.count >= 6, otherID != id, contains(file, bundleID: otherID) else { return false }
            return !matchesBundle || otherID.count > id.count
        }
    }
}

@MainActor
public final class AppUninstallerService: ObservableObject {
    public static let shared = AppUninstallerService()

    @Published public private(set) var apps: [InstalledAppRecord] = []
    @Published public private(set) var isLoadingApps = false
    @Published public var selectedApp: InstalledAppRecord?
    @Published public var leftovers: [LeftoverItem] = []
    @Published public private(set) var isScanningLeftovers = false
    @Published public private(set) var isUninstalling = false
    @Published public private(set) var lastRemovedSummary: String?
    @Published public private(set) var lastRemovalFailed = false

    private var releaseWork: DispatchWorkItem?

    private init() {}

    public func panelDidOpen() {
        releaseWork?.cancel()
        releaseWork = nil
    }

    /// Keep the list briefly for a quick return, then drop it: it holds an icon for every
    /// installed app, and a list kept for days would miss newly installed ones.
    public func panelDidClose() {
        if !isUninstalling {
            selectedApp = nil
            leftovers = []
            isScanningLeftovers = false
            lastRemovedSummary = nil
        }
        releaseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isUninstalling else { return }
            self.apps = []
            self.releaseWork = nil
        }
        releaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: work)
    }

    private struct RawAppEntry: Sendable {
        let id: String
        let name: String
        let bundleID: String
        let url: URL
        let sizeBytes: Int64
    }

    public func loadApps() {
        guard !isLoadingApps else { return }
        isLoadingApps = true
        lastRemovedSummary = nil
        Task.detached(priority: .utility) {
            let rawList = Self.scanInstalledAppsRaw()
            await MainActor.run {
                let svc = AppUninstallerService.shared
                svc.apps = rawList.map { raw in
                    let icon = NSWorkspace.shared.icon(forFile: raw.url.path)
                    icon.size = NSSize(width: 24, height: 24)
                    return InstalledAppRecord(
                        id: raw.id,
                        name: raw.name,
                        bundleID: raw.bundleID,
                        url: raw.url,
                        icon: icon,
                        sizeBytes: raw.sizeBytes
                    )
                }
                svc.isLoadingApps = false
            }
        }
    }

    public func inspectApp(_ app: InstalledAppRecord) {
        selectedApp = app
        leftovers = []
        isScanningLeftovers = true
        lastRemovedSummary = nil
        // A second copy of the same app still needs its data, so nothing is preselected then.
        let hasOtherCopy = apps.contains { $0.id != app.id && $0.bundleID == app.bundleID }
        let otherIDs = apps.map(\.bundleID).filter { $0 != app.bundleID }
        Task.detached(priority: .utility) {
            let found = Self.findLeftovers(for: app, otherBundleIDs: otherIDs, preselect: !hasOtherCopy)
            await MainActor.run {
                let svc = AppUninstallerService.shared
                if svc.selectedApp?.id == app.id {
                    svc.leftovers = found
                    svc.isScanningLeftovers = false
                }
            }
        }
    }

    public func toggleLeftover(_ id: String) {
        guard let idx = leftovers.firstIndex(where: { $0.id == id }) else { return }
        leftovers[idx].isSelected.toggle()
    }

    public func uninstallSelectedApp() {
        guard !isUninstalling, let app = selectedApp else { return }
        isUninstalling = true
        let itemsToTrash = leftovers.filter(\.isSelected)
        let appURL = app.url
        let appName = app.name
        let bundleID = app.bundleID
        let appID = app.id
        let appSize = app.sizeBytes

        Task.detached(priority: .userInitiated) {
            // Gracefully terminate if running and wait briefly until the process actually exits
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            for ra in running where !ra.isTerminated {
                ra.terminate()
            }
            var stillRunning = !running.isEmpty
            for _ in 0..<60 where stillRunning {
                try? await Task.sleep(for: .milliseconds(50))
                stillRunning = !running.allSatisfy(\.isTerminated)
            }
            if stillRunning {
                await MainActor.run {
                    AppUninstallerService.shared.reportFailure(AppStrings.t(
                        "«\(appName)» ещё работает. Закройте программу и повторите.",
                        "\"\(appName)\" is still running. Quit it and try again."
                    ))
                }
                return
            }

            // The app goes first: if it can't be moved, its data must stay intact.
            guard await Self.moveToTrash(appURL) else {
                await MainActor.run {
                    AppUninstallerService.shared.reportFailure(AppStrings.t(
                        "Не удалось удалить «\(appName)». Ничего не изменено.",
                        "Couldn't remove \"\(appName)\". Nothing was changed."
                    ))
                }
                return
            }

            let fm = FileManager.default
            var freed = appSize
            var skipped = 0
            for item in itemsToTrash {
                if (try? fm.trashItem(at: item.url, resultingItemURL: nil)) != nil {
                    freed += item.sizeBytes
                } else if fm.fileExists(atPath: item.url.path) {
                    skipped += 1
                }
            }

            let totalFreed = freed
            let skippedCount = skipped
            await MainActor.run {
                let svc = AppUninstallerService.shared
                svc.isUninstalling = false
                svc.selectedApp = nil
                svc.leftovers = []
                svc.apps.removeAll { $0.id == appID }
                svc.lastRemovalFailed = false
                var summary = AppStrings.t(
                    "«\(appName)» перемещено в Корзину (\(AppStrings.formatBytes(totalFreed)))",
                    "Moved \"\(appName)\" to Trash (\(AppStrings.formatBytes(totalFreed)))"
                )
                if skippedCount > 0 {
                    summary += AppStrings.t(". Осталось связанных файлов: \(skippedCount)", ". Files left behind: \(skippedCount)")
                }
                svc.lastRemovedSummary = summary
            }
        }
    }

    private func reportFailure(_ message: String) {
        isUninstalling = false
        lastRemovalFailed = true
        lastRemovedSummary = message
    }

    /// Apps from the App Store belong to the system, so a plain move is refused.
    /// Finder's own "Move to Trash" can ask for the password in that case.
    private nonisolated static func moveToTrash(_ url: URL) async -> Bool {
        if (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) != nil { return true }
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle([url]) { _, error in
                continuation.resume(returning: error == nil && !FileManager.default.fileExists(atPath: url.path))
            }
        }
    }

    private nonisolated static func scanInstalledAppsRaw() -> [RawAppEntry] {
        let fm = FileManager.default
        let dirs = [
            URL(fileURLWithPath: "/Applications"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ]
        let ownID = Bundle.main.bundleIdentifier ?? "com.kerno.app"
        var records: [RawAppEntry] = []

        for dir in dirs {
            let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for url in items where url.pathExtension.lowercased() == "app" {
                let bundle = Bundle(url: url)
                let bid = bundle?.bundleIdentifier ?? url.deletingPathExtension().lastPathComponent
                if bid == ownID { continue }
                let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                let size = autoreleasepool { SystemCleanerService.itemSize(url) }
                records.append(RawAppEntry(id: url.path, name: name, bundleID: bid, url: url, sizeBytes: size))
            }
        }

        return records.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private nonisolated static func findLeftovers(
        for app: InstalledAppRecord,
        otherBundleIDs: [String],
        preselect: Bool
    ) -> [LeftoverItem] {
        let fm = FileManager.default
        let lib = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        let searchRoots: [(String, String)] = [
            ("Application Support", AppStrings.t("Данные", "Support")),
            ("Caches", AppStrings.t("Кэш", "Cache")),
            ("Preferences", AppStrings.t("Настройки", "Prefs")),
            ("Logs", AppStrings.t("Логи", "Logs")),
            ("Containers", AppStrings.t("Контейнер", "Container")),
            ("Saved Application State", AppStrings.t("Состояние", "Saved State")),
            ("HTTPStorages", "HTTP"),
            ("WebKit", "WebKit")
        ]

        var found: [LeftoverItem] = []

        for (subpath, kindLabel) in searchRoots {
            let root = lib.appendingPathComponent(subpath)
            let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for child in children {
                if LeftoverMatcher.belongs(
                    fileName: child.lastPathComponent,
                    bundleID: app.bundleID,
                    appName: app.name,
                    otherBundleIDs: otherBundleIDs
                ) {
                    let sz = SystemCleanerService.itemSize(child)
                    found.append(LeftoverItem(
                        id: child.path,
                        url: child,
                        label: "\(kindLabel): \(child.lastPathComponent)",
                        sizeBytes: sz,
                        isSelected: preselect
                    ))
                }
            }
        }

        return found.sorted { $0.sizeBytes > $1.sizeBytes }
    }
}
