import AppKit
import ImageIO
import SwiftUI

extension ClipboardEntry {
    var isWebLink: Bool {
        guard kind == .text else { return false }
        let prefix = text.prefix(8).lowercased()
        return prefix.hasPrefix("https://") || prefix.hasPrefix("http://")
    }

    var historyTitle: String {
        guard kind == .text else { return spotlightTitle }
        let line = text.prefix(220).split(maxSplits: 1, whereSeparator: \.isNewline).first
        let title = line?.trimmingCharacters(in: .whitespaces) ?? ""
        if title.isEmpty { return spotlightTitle }
        if isWebLink, let scheme = title.range(of: "://"), scheme.upperBound < title.endIndex {
            return String(title[scheme.upperBound...])
        }
        return title
    }

    var compactType: String {
        if isWebLink { return AppStrings.t("Ссылка", "Link") }
        return Self.kindDisplayLabel(kind: kind, filePaths: filePaths, isDirectory: { _ in false })
    }
}

/// File properties are read off the main actor. Avoid decoding the original bitmap for its dimensions.
struct ClipboardFileInfo: Sendable {
    var bytes: Int?
    var dimensions: String?
    var folder = false
    var missing = false

    /// `stored` is an image from the history: encrypted, so its size and dimensions come from the open data.
    static func read(_ url: URL, image: Bool, stored: Bool = false) async -> Self {
        guard !Task.isCancelled,
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) else {
            return Self(missing: true)
        }
        if values.isDirectory == true { return Self(folder: true) }
        var result = Self(bytes: values.fileSize)
        guard image, !Task.isCancelled else { return result }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        var source: CGImageSource?
        if stored {
            guard let data = HistoryStore.shared.read(url) else { return Self(missing: true) }
            result.bytes = data.count
            source = CGImageSourceCreateWithData(data as CFData, options)
        } else {
            source = CGImageSourceCreateWithURL(url as CFURL, options)
        }
        guard let src = source,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return result }
        let rotated = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        result.dimensions = rotated ? "\(height) × \(width)" : "\(width) × \(height)"
        return result
    }
}

struct ClipboardDetailPane: View {
    let entry: ClipboardEntry
    let targets: [ClipboardEntry]
    let imageURL: (ClipboardEntry) -> URL?
    let sharing: ClipboardSharing
    let contentWidth: CGFloat
    let showPaste: Bool
    let onPaste, onPin, onDelete: () -> Void
    let onTranslate: (CGRect) -> Void
    let onClear: () -> Void

    @State private var anchor = ClipboardButtonAnchor()
    @State private var properties = ClipboardProperties()

    @State private var accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
    @Environment(\.colorScheme) private var scheme
    private var count: Int { ClipboardTransfer.itemCount(targets) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if targets.count > 1 {
                HStack {
                    Text(AppStrings.t("Выбрано записей", "Selected entries"))
                        .font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Text("\(targets.count)").monospacedDigit()
                }
                Divider().padding(.vertical, 12)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(targets) { item in
                            HStack(spacing: 9) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color(nsColor: .controlAccentColor))
                                Text(verbatim: item.historyTitle).lineLimit(1)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ClipboardEntryPreview(entry: entry, imageURL: imageURL(entry), width: contentWidth,
                                      properties: properties)
                    .transaction { $0.animation = nil; $0.disablesAnimations = true }
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                if targets.count == 1 {
                    tool(entry.pinned ? "pin.slash" : "pin",
                         entry.pinned ? AppStrings.t("Открепить", "Unpin") : AppStrings.t("Закрепить", "Pin"), onPin)
                    if entry.kind == .text {
                        tool("translate", AppStrings.t("Перевести", "Translate")) {
                            if let rect = anchor.screenRect { onTranslate(rect) }
                        }
                        .background(ClipboardButtonMarker(anchor: anchor))
                    }
                } else {
                    tool("xmark", AppStrings.t("Снять выделение", "Clear selection"), onClear)
                }
                tool("square.and.arrow.up", AppStrings.t("Поделиться", "Share"), share)
                if targets.count == 1 {
                    tool("trash", AppStrings.t("Убрать из истории", "Remove from history"), onDelete)
                }
                Spacer(minLength: 2)
                if showPaste {
                    Button(action: onPaste) {
                        HStack(spacing: 8) {
                            Text(count > 1 ? AppStrings.t("Вставить (\(count))", "Paste (\(count))") : AppStrings.t("Вставить", "Paste"))
                                .font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                            Image(systemName: "return").font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 15).frame(height: 31)
                        .foregroundStyle(pasteInk)
                        .background(Color(nsColor: accent), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: [])
                }
            }
            .frame(height: 31)
        }
        .frame(width: contentWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, ClipboardWidth.detailInset).padding(.top, 20).padding(.bottom, 24)
        .background(Color.black.opacity(scheme == .dark ? 0.13 : 0.045))
        .onReceive(NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)) { _ in
            accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        }
        .onChange(of: scheme) { _, _ in
            accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        }
    }

    private var pasteInk: Color {
        let color = accent
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        return luminance > 0.179 ? .black : .white
    }

    private func tool(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 14, weight: .medium))
                .frame(width: 30, height: 30)
                .background(Color.primary.opacity(0.10), in: Circle())
                .contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(label).help(label)
    }

    private func share() {
        sharing.open(targets, imageURL: ClipboardVault.shared.exportImage)
    }
}

@MainActor
final class ClipboardButtonAnchor {
    weak var view: NSView?
    var screenRect: CGRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

struct ClipboardButtonMarker: NSViewRepresentable {
    let anchor: ClipboardButtonAnchor
    final class Marker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        anchor.view = marker
        return marker
    }
    func updateNSView(_ view: Marker, context: Context) { anchor.view = view }
}

/// Lifetime is one open panel. No images or clipboard text in the properties cache.
@MainActor
private final class ClipboardProperties {
    var files: [UUID: ClipboardFileInfo] = [:]
    var lengths: [UUID: Int] = [:]
}

private struct ClipboardEntryPreview: View {
    let entry: ClipboardEntry
    let imageURL: URL?
    let width: CGFloat
    let properties: ClipboardProperties
    @State private var loaded: (id: UUID, info: ClipboardFileInfo, length: Int?)?
    private var paths: [String] { entry.filePaths ?? [] }
    private var info: ClipboardFileInfo {
        if let loaded, loaded.id == entry.id { return loaded.info }
        return properties.files[entry.id] ?? ClipboardFileInfo()
    }
    private var length: Int? {
        if let loaded, loaded.id == entry.id { return loaded.length }
        return properties.lengths[entry.id]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ClipboardMediaPreview(entry: entry, imageURL: imageURL, width: width, info: info)
                .id(entry.id)
                .frame(width: width, height: 216)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6))
            Text(verbatim: entry.historyTitle)
                .font(.system(size: 18, weight: .semibold)).lineLimit(1)
                .truncationMode(entry.kind == .files ? .middle : .tail)
                .padding(.top, 18)
            Text(info.folder ? AppStrings.t("Папка", "Folder") : entry.compactType)
                .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                .lineLimit(1).padding(.top, 4)
            Divider().padding(.vertical, 15)
            // Keep shared labels in the same positions even before the file read finishes.
            VStack(spacing: 8) {
                pair(AppStrings.t("Скопировано", "Copied"), entry.copiedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(AppStrings.locale)))
                HStack(spacing: 12) {
                    Text(AppStrings.t("Источник", "Source")).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    SourceValue(bundleID: entry.sourceBundleID).id(entry.sourceBundleID)
                }.font(.system(size: 13, weight: .medium)).frame(height: 17)
                if entry.kind == .text {
                    pair(AppStrings.t("Символов", "Characters"), length.map(String.init) ?? "—")
                } else if paths.count > 1 {
                    pair(AppStrings.t("Файлов", "Files"), String(paths.count))
                } else {
                    pair(AppStrings.t("Размер файла", "File size"), info.bytes.map { AppStrings.formatBytes(Int64($0)) } ?? "—")
                    if entry.hasImagePreview {
                        pair(AppStrings.t("Размеры", "Dimensions"), info.dimensions ?? "—")
                    }
                }
            }
            .frame(height: 92, alignment: .top)
        }
        .task(id: entry.id) {
            if entry.kind == .text {
                guard properties.lengths[entry.id] == nil else { return }
                let count = await Self.textLength(entry.text)
                guard !Task.isCancelled else { return }
                properties.lengths[entry.id] = count
                loaded = (entry.id, ClipboardFileInfo(), count)
                return
            }
            guard paths.count < 2 else { return }
            // Return visits start with cached values, then refresh to catch edits or removals.
            let url = imageURL ?? paths.first.map { URL(fileURLWithPath: $0, isDirectory: false) }
            var file = ClipboardFileInfo(missing: true)
            if let url { file = await ClipboardFileInfo.read(url, image: entry.hasImagePreview, stored: entry.kind == .image) }
            guard !Task.isCancelled else { return }
            properties.files[entry.id] = file
            loaded = (entry.id, file, nil)
        }
    }

    private nonisolated static func textLength(_ text: String) async -> Int { text.count }

    private func pair(_ name: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Text(name).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(verbatim: value).lineLimit(1).truncationMode(.middle)
        }.font(.system(size: 13, weight: .medium)).frame(height: 17)
    }
}

private struct SourceValue: View {
    let bundleID: String?
    @State private var name: String?
    var body: some View {
        Text(verbatim: name ?? ClipboardThumbnailCache.shared.cachedSourceName(bundleID) ?? "—")
            .lineLimit(1).truncationMode(.middle)
            .onAppear {
                name = ClipboardThumbnailCache.shared.sourceName(bundleID) { name = $0 }
            }
    }
}

/// Only the media surface is replaced when crossing rows. The labels above the toolbar stay mounted.
private struct ClipboardMediaPreview: View {
    let entry: ClipboardEntry
    let imageURL: URL?
    let width: CGFloat
    let info: ClipboardFileInfo
    @State private var decoded: NSImage?
    @State private var loading = true
    private var paths: [String] { entry.filePaths ?? [] }
    private var media: Bool { entry.hasImagePreview || entry.hasVideoPreview }
    private var picture: NSImage? {
        let cache = ClipboardThumbnailCache.shared
        let key = entry.id.uuidString
        return decoded ?? (media ? cache.cachedFullPreview(for: key) : nil) ?? cache.cachedImage(for: key)
    }

    var body: some View {
        preview.task(id: info.missing) {
            guard entry.kind != .text, paths.count < 2, !info.missing else { return }
            let cache = ClipboardThumbnailCache.shared
            let key = entry.id.uuidString
            if let hit = media ? cache.cachedFullPreview(for: key) : cache.cachedImage(for: key) {
                decoded = hit
                loading = false
                return
            }
            do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
            let result: NSImage? = await withCheckedContinuation { continuation in
                if media {
                    cache.loadFullPreview(for: entry, imageURL: imageURL) { continuation.resume(returning: $0) }
                } else {
                    cache.loadThumbnail(for: entry, imageURL: imageURL) { continuation.resume(returning: $0) }
                }
            }
            if !Task.isCancelled { decoded = result; loading = false }
        }
    }

    @ViewBuilder private var preview: some View {
        if entry.kind == .text {
            CopiedTextPane(text: entry.text, width: width)
        } else if paths.count > 1 {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(paths.indices, id: \.self) { index in
                        Label((paths[index] as NSString).lastPathComponent, systemImage: "doc")
                            .lineLimit(1).truncationMode(.middle)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        } else if info.missing {
            Label(AppStrings.t("Файл недоступен", "File unavailable"), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
        } else if let picture {
            let media = entry.hasImagePreview || entry.hasVideoPreview
            Image(nsImage: picture).resizable().scaledToFit()
                .frame(maxWidth: media ? width : 88, maxHeight: media ? 216 : 88)
        } else if loading {
            ProgressView().controlSize(.small)
        } else {
            Image(systemName: "doc").font(.system(size: 48)).foregroundStyle(.secondary)
        }
    }

}

/// TextKit lays out visible lines on demand even for multi-megabyte clipboard entries.
/// The enclosing preview is keyed by the immutable clipboard ID.
private struct CopiedTextPane: NSViewRepresentable {
    let text: String
    let width: CGFloat

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 216))
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = .width
        view.textContainerInset = NSSize(width: 10, height: 14)
        view.textContainer?.widthTracksTextView = true
        view.layoutManager?.allowsNonContiguousLayout = true
        view.font = .systemFont(ofSize: 14)
        view.textColor = .labelColor
        view.string = text
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}
