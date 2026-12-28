import AppKit

/// IDs survive reordering, filtering, new copies and cell reuse.
struct ClipboardSelection {
    private(set) var ids = Set<UUID>()
    private(set) var anchor: UUID?

    mutating func retainVisible(_ visible: [UUID]) {
        ids.formIntersection(visible)
        if let anchor, !ids.contains(anchor) { self.anchor = nil }
    }

    mutating func select(_ id: UUID, in order: [UUID], modifiers: NSEvent.ModifierFlags) {
        guard let index = order.firstIndex(of: id) else { return }
        let additive = modifiers.contains(.command)
        if modifiers.contains(.shift), let anchor, let start = order.firstIndex(of: anchor) {
            let range = order[min(start, index)...max(start, index)]
            if additive { ids.formUnion(range) } else { ids = Set(range) }
        } else if additive {
            if ids.remove(id) == nil {
                ids.insert(id)
                anchor = id
            } else if id == anchor {
                anchor = order.first(where: ids.contains)
            }
        } else {
            ids = [id]
            anchor = id
        }
    }

    mutating func prepareDrag(_ id: UUID, in order: [UUID], modifiers: NSEvent.ModifierFlags) {
        // Don't collapse the group when the drag starts on an already selected row.
        if !ids.contains(id) { select(id, in: order, modifiers: modifiers) }
    }
}

/// Keep each URL as its own pasteboard item (one history entry can hold many files).
struct ClipboardTransfer {
    private(set) var files: [URL] = []
    private(set) var text: String?
    private(set) var missing = 0

    // Count files in a copied group individually without touching disk while rendering.
    static func itemCount(_ entries: [ClipboardEntry]) -> Int {
        var paths = Set<String>()
        var count = 0
        for entry in entries {
            if entry.kind == .files {
                paths.formUnion(entry.filePaths ?? [])
            } else {
                count += 1
            }
        }
        return count + paths.count
    }

    init(entries: [ClipboardEntry], imageURL: (ClipboardEntry) -> URL?) {
        var seen = Set<String>()
        var strings: [String] = []
        for entry in entries {
            let urls: [URL]
            switch entry.kind {
            case .text:
                strings.append(entry.text)
                continue
            case .files:
                urls = (entry.filePaths ?? []).map { URL(fileURLWithPath: $0) }
            case .image:
                urls = [imageURL(entry)].compactMap { $0 }
            }
            if urls.isEmpty { missing += 1 }
            for url in urls where seen.insert(url.path).inserted {
                if FileManager.default.fileExists(atPath: url.path) {
                    files.append(url)
                } else {
                    missing += 1
                }
            }
        }
        if !strings.isEmpty { text = strings.joined(separator: "\n") }
    }

    var writers: [NSPasteboardWriting] {
        var items: [NSPasteboardWriting] = files.map { $0 as NSURL }
        if let text { items.append(text as NSString) }
        return items
    }

    @MainActor
    func draggingItems(at point: NSPoint) -> [NSDraggingItem] {
        let frame = NSRect(x: point.x - 18, y: point.y - 18, width: 36, height: 36)
        return writers.map { writer in
            let item = NSDraggingItem(pasteboardWriter: writer)
            let image: NSImage
            if let url = writer as? URL {
                image = NSWorkspace.shared.icon(forFile: url.path)
            } else {
                image = ClipboardThumbnailCache.shared.textDocumentIcon
            }
            item.setDraggingFrame(frame, contents: image)
            return item
        }
    }
}

@MainActor
final class ClipboardDragSource: NSObject, NSDraggingSource {
    static let shared = ClipboardDragSource()

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}
