import AppKit
import SwiftUI
import XCTest
@testable import KernoCore

final class PanelTests: XCTestCase {
    func testSelectionAndDragUseVisibleOrder() {
        let ids = (0..<7).map { _ in UUID() }
        var selection = ClipboardSelection()
        selection.select(ids[4], in: ids, modifiers: [])
        selection.select(ids[1], in: ids, modifiers: .shift)
        XCTAssertEqual(selection.ids, Set(ids[1...4]))
        selection.select(ids[3], in: ids, modifiers: .shift)
        XCTAssertEqual(selection.ids, Set(ids[3...4]))
        selection.select(ids[6], in: ids, modifiers: .command)
        selection.prepareDrag(ids[4], in: ids, modifiers: [])
        XCTAssertEqual(selection.ids, [ids[3], ids[4], ids[6]])
        selection.select(ids[5], in: ids, modifiers: [.command, .shift])
        XCTAssertEqual(selection.ids, Set(ids[3...6]))
        selection.select(ids[4], in: ids, modifiers: .command)
        XCTAssertEqual(selection.ids, [ids[3], ids[5], ids[6]])
        selection.retainVisible([ids[3], ids[5]])
        XCTAssertNil(selection.anchor)
        XCTAssertEqual(selection.ids, [ids[3], ids[5]])
        selection.prepareDrag(ids[0], in: ids, modifiers: [])
        XCTAssertEqual(selection.ids, [ids[0]])
        selection.select(ids[0], in: ids, modifiers: .command)
        XCTAssertTrue(selection.ids.isEmpty)
    }

    @MainActor
    func testFileDragIncludesEveryURLOnceAndLeavesSourceIntact() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = ["скрин 1.png", "test #2.txt", "photo.png"].map { dir.appendingPathComponent($0) }
        for file in files { try Data([1, 2]).write(to: file) }
        let entries = [
            ClipboardEntry(kind: .files, filePaths: [files[0].path, files[1].path], isPinned: true),
            ClipboardEntry(kind: .files, filePaths: [files[1].path, dir.appendingPathComponent("missing").path]),
            ClipboardEntry(kind: .image, imageFileName: "photo.png")
        ]
        XCTAssertEqual(ClipboardTransfer.itemCount(entries), 4)
        let transfer = ClipboardTransfer(entries: entries) { _ in files[2] }
        XCTAssertEqual(transfer.files, files)
        XCTAssertEqual(transfer.missing, 1)
        let items = transfer.draggingItems(at: .init(x: 20, y: 40))
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items.first?.draggingFrame.midX, 20)
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        XCTAssertTrue(pb.writeObjects(transfer.writers))
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(urls?.map(\.path), files.map(\.path))
        for file in files { XCTAssertEqual(try Data(contentsOf: file), Data([1, 2])) }
    }

    @MainActor
    func testSettingsPersistAndOnlyReleasePanelBinding() throws {
        let suite = "KernoTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["translator", "keyboard", "translator", "obsolete"], forKey: PanelSettings.orderKey)
        let settings = PanelSettings(defaults: defaults)
        XCTAssertEqual(settings.order, [.translator, .keyboard, .cleaner, .uninstaller, .clipboard])
        settings.move(.clipboard, to: 0)
        settings.move(.keyboard, to: 4)
        XCTAssertEqual(settings.order, [.clipboard, .translator, .cleaner, .uninstaller, .keyboard])
        var active: [PanelShortcut: ShortcutBinding] = [:]
        settings.connect { key, binding in active[key] = binding; return true }
        XCTAssertEqual(active.count, 3)
        settings.setEnabled(false)
        XCTAssertNil(active[.quickPanel])
        XCTAssertEqual(active[.clipboard], .defaultClipboard)
        XCTAssertEqual(active[.translate], .defaultSelectionTranslate)
        let newQuick = try XCTUnwrap(ShortcutBinding.captured(code: 18, modifiers: [.option, .command, .capsLock]))
        settings.assign(newQuick, to: .quickPanel)
        XCTAssertNil(active[.quickPanel])
        XCTAssertEqual(newQuick.displayText, "⌥⌘1")
        let saved = PanelSettings(defaults: defaults)
        XCTAssertFalse(saved.enabled)
        XCTAssertEqual(saved.binding(.quickPanel), newQuick)
        XCTAssertEqual(saved.order, settings.order)
        settings.setEnabled(true)
        XCTAssertEqual(active[.quickPanel], newQuick)
        settings.resetOrder()
        XCTAssertEqual(PanelSettings(defaults: defaults).order, QuickButton.allCases)
    }

    @MainActor
    func testReplacingAndReleasingCarbonShortcut() throws {
        let center = HotkeyCenter.shared
        defer { center.unregister(id: 81); center.unregister(id: 82) }
        let modifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        let first = try XCTUnwrap(ShortcutBinding.captured(code: 64, modifiers: modifiers))
        let second = try XCTUnwrap(ShortcutBinding.captured(code: 79, modifiers: modifiers))
        XCTAssertTrue(center.register(id: 81, binding: first) {})
        XCTAssertTrue(center.register(id: 81, binding: second) {})
        XCTAssertTrue(center.register(id: 82, binding: first) {})
        XCTAssertFalse(center.register(id: 81, binding: first) {})
        center.unregister(id: 82)
        XCTAssertFalse(center.register(id: 82, binding: second) {})
        center.unregister(id: 81)
        XCTAssertTrue(center.register(id: 82, binding: second) {})
    }

    @MainActor
    func testRecordingAndFailedReplacement() throws {
        let suite = "KernoTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PanelSettings(defaults: defaults)
        settings.connect { _, binding in binding?.displayText != "⌘T" }
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
        }
        settings.toggleRecording(.clipboard)
        for event in try [key(17, .shift), key(17, .command), key(17, [.control, .command]), key(11, [.control, .command]), key(9, .command)] {
            settings.capture(event)
            XCTAssertEqual(settings.recording, .clipboard)
            XCTAssertNotNil(settings.warning)
            XCTAssertEqual(settings.binding(.clipboard), .defaultClipboard)
        }
        settings.capture(try key(53, []))
        XCTAssertNil(settings.recording)
        XCTAssertNil(settings.warning)
        settings.toggleRecording(.clipboard)
        settings.capture(try key(8, [.shift, .command]))
        XCTAssertNil(settings.recording)
        XCTAssertEqual(settings.binding(.clipboard).displayText, "⇧⌘C")
        XCTAssertEqual(PanelSettings(defaults: defaults).binding(.clipboard).displayText, "⇧⌘C")
    }

    @MainActor
    func testNativeClipboardClicksAcrossPinnedAndHistory() async throws {
        let entries = ["Pinned.txt", "First.png", "Second.jpg", "Third.pdf", "Fourth.zip"].enumerated().map {
            ClipboardEntry(kind: .files, filePaths: ["/tmp/" + $0.element], isPinned: $0.offset == 0)
        }
        let panel = BorderlessGlassPanel(size: ClipboardPanelView.panelSize)
        var pasted = [UUID]()
        var view = ClipboardPanelView(entriesOverride: entries, onDismiss: { XCTFail("Unexpected dismissal") }, onTranslateText: { _ in })
        view.pasteOverride = { pasted = $0.map(\.id) }
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        let all = descendants(host)
        let table = try XCTUnwrap(all.first(where: { $0 is NSTableView }) as? NSTableView)
        let pinned = try XCTUnwrap(all.first { String(describing: type(of: $0)) == "PinnedClipboardTileView" })
        XCTAssertEqual(table.numberOfRows, 4)
        func click(_ view: NSView, flags: NSEvent.ModifierFlags) async throws {
            let location = view.convert(NSPoint(x: 38, y: view.bounds.midY), to: nil)
            let hit = try XCTUnwrap(host.hitTest(location))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: flags,
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { hit.mouseDown(with: event) } else { hit.mouseUp(with: event) }
            }
            try await Task.sleep(for: .milliseconds(35))
            host.layoutSubtreeIfNeeded()
        }
        func cell(_ row: Int) throws -> NSView {
            try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true))
        }
        func isHighlighted(_ layer: CALayer) -> Bool {
            var systemColor: CGColor?
            host.effectiveAppearance.performAsCurrentDrawingAppearance {
                systemColor = NSColor.controlAccentColor.withAlphaComponent(0.20).cgColor
            }
            guard let systemColor, layer.backgroundColor == systemColor else { return false }
            XCTAssertEqual(layer.borderWidth, 0)
            XCTAssertNil(layer.borderColor)
            return true
        }
        func selected(_ row: Int) throws -> Bool {
            try cell(row).layer?.sublayers?.contains(where: isHighlighted) == true
        }
        try await click(pinned, flags: [])
        XCTAssertEqual(pasted, [entries[0].id])
        pasted = []
        try await click(pinned, flags: .command)
        XCTAssertTrue(isHighlighted(try XCTUnwrap(pinned.layer)))
        try await click(cell(2), flags: .shift)
        XCTAssertEqual(try (0..<4).map(selected), [true, true, true, false])
        try await click(cell(1), flags: .command)
        XCTAssertEqual(try (0..<4).map(selected), [true, false, true, false])
        // Simulate stale resolved colors in a still-open panel. Repainting must keep all selection IDs.
        let pinnedLayer = try XCTUnwrap(pinned.layer)
        let rowLayer = try XCTUnwrap(try cell(0).layer?.sublayers?.first(where: isHighlighted))
        pinnedLayer.backgroundColor = NSColor.clear.cgColor
        rowLayer.backgroundColor = NSColor.clear.cgColor
        NotificationCenter.default.post(name: NSColor.systemColorsDidChangeNotification, object: nil)
        XCTAssertTrue(isHighlighted(pinnedLayer))
        XCTAssertTrue(isHighlighted(rowLayer))
        XCTAssertEqual(try (0..<4).map(selected), [true, false, true, false])
        XCTAssertTrue(pasted.isEmpty)
        try await click(cell(2), flags: [])
        XCTAssertEqual(pasted, [entries[0].id, entries[1].id, entries[3].id])
        try writeSnapshot(host, name: "Clipboard")
        host.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(isHighlighted(pinnedLayer))
        XCTAssertTrue(isHighlighted(rowLayer))
    }

    @MainActor
    func testSplitPreviewSelectionAndFileProperties() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = URL(fileURLWithPath: "/System/Library/Desktop Pictures/.thumbnails/Big Sur Coastline.heic")
        let album = dir.appendingPathComponent("Кадры для монтажа")
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let photo: URL
        if FileManager.default.fileExists(atPath: source.path) {
            photo = dir.appendingPathComponent("Побережье.heic")
            try FileManager.default.copyItem(at: source, to: photo)
        } else {
            photo = dir.appendingPathComponent("Побережье.png")
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 40,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: photo)
        }
        let info = await ClipboardFileInfo.read(photo, image: true)
        XCTAssertEqual(info.bytes, try Data(contentsOf: photo).count)
        XCTAssertNotNil(info.dimensions)
        let folder = await ClipboardFileInfo.read(dir, image: false)
        XCTAssertTrue(folder.folder)
        let missing = await ClipboardFileInfo.read(dir.appendingPathComponent("absent"), image: false)
        XCTAssertTrue(missing.missing)

        func ago(_ minutes: Int) -> Date { Date().addingTimeInterval(-Double(minutes * 60)) }
        let entries = [
            ClipboardEntry(kind: .text, text: "Заметки к встрече\n\nОбсудить обложку и варианты кадрирования.", sourceBundleID: "com.apple.Notes", copiedAt: ago(2)),
            ClipboardEntry(kind: .text, text: "https://developer.apple.com/design", sourceBundleID: "com.apple.Safari", copiedAt: ago(5)),
            ClipboardEntry(kind: .files, filePaths: [photo.path], sourceBundleID: "com.apple.finder", copiedAt: ago(7)),
            ClipboardEntry(kind: .files, filePaths: [dir.appendingPathComponent("Презентация проекта.pdf").path], sourceBundleID: "com.apple.Preview", copiedAt: ago(12)),
            ClipboardEntry(kind: .text, text: "Обложка для альбома", sourceBundleID: "com.tdesktop.Telegram", copiedAt: ago(26)),
            ClipboardEntry(kind: .files, filePaths: ["/System/Library/Desktop Pictures/.thumbnails/Catalina Evening.heic"], sourceBundleID: "com.apple.Photos", copiedAt: ago(38)),
            ClipboardEntry(kind: .text, text: "https://apple.com/mac", sourceBundleID: "com.apple.Safari", copiedAt: ago(60)),
            ClipboardEntry(kind: .files, filePaths: [album.path], sourceBundleID: "com.apple.finder", copiedAt: ago(120))
        ]
        XCTAssertTrue(entries[1].isWebLink)
        XCTAssertEqual(entries[0].historyTitle, "Заметки к встрече")
        XCTAssertEqual(entries[1].historyTitle, "developer.apple.com/design")
        let panel = BorderlessGlassPanel(size: ClipboardPanelView.panelSize)
        let controller = ClipboardPreviewController()
        var view = ClipboardPanelView(previewController: controller, entriesOverride: entries,
                                      onDismiss: { XCTFail("Preview should stay open") }, onTranslateText: { _ in })
        var pasted = [UUID]()
        view.pasteOverride = { pasted.append(contentsOf: $0.map(\.id)) }
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        func findTable(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews {
                if let table = findTable(child) { return table }
            }
            return nil
        }
        let table = try XCTUnwrap(findTable(host))
        XCTAssertEqual(table.numberOfRows, entries.count)
        XCTAssertEqual(table.bounds.width, 440, accuracy: 0.01)
        XCTAssertEqual(host.bounds.size, ClipboardPanelView.panelSize)
        XCTAssertEqual(host.bounds.width, 880)
        func move(_ index: Int, click: Bool = false) async throws {
            let row = try XCTUnwrap(table.view(atColumn: 0, row: index, makeIfNecessary: true))
            let point = row.convert(NSPoint(x: 90, y: row.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            table.mouseMoved(with: try event(.mouseMoved))
            try await Task.sleep(for: .milliseconds(80))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(controller.hover.id, entries[index].id)
            if click {
                let hit = try XCTUnwrap(host.hitTest(point))
                hit.mouseDown(with: try event(.leftMouseDown))
                hit.mouseUp(with: try event(.leftMouseUp))
            }
        }
        // Compare the actual glyphs of the two shared labels through fast hover changes.
        func labelPixels() throws -> Data {
            let rect = NSRect(x: host.bounds.midX + 20, y: host.isFlipped ? 380 : 120, width: 105, height: 50)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
            host.cacheDisplay(in: rect, to: bitmap)
            let bytes = try XCTUnwrap(bitmap.bitmapData)
            return Data(bytes: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        }
        let initialLabels = try labelPixels()
        try writeSnapshot(host, name: "Kerno-Idle")
        try await move(2)
        for _ in 0..<30 where ClipboardThumbnailCache.shared.cachedFullPreview(for: entries[2].id.uuidString) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(ClipboardThumbnailCache.shared.cachedFullPreview(for: entries[2].id.uuidString))
        XCTAssertEqual(try labelPixels(), initialLabels)
        try writeSnapshot(host, name: "Kerno-Preview")
        for layout in ClipboardWidth.allCases {
            let sample = BorderlessGlassPanel(size: layout.size)
            let state = ClipboardPreviewController()
            let root = ClipboardPanelView(previewController: state, entriesOverride: entries, layout: layout,
                                          onDismiss: { XCTFail("Preview should stay open") }, translateAt: { _, _ in })
            let surface = NSHostingView(rootView: root.background(Color(nsColor: .windowBackgroundColor)))
            surface.appearance = NSAppearance(named: .darkAqua)
            sample.contentView = surface
            surface.layoutSubtreeIfNeeded()
            let list = try XCTUnwrap(findTable(surface))
            let point = list.convert(NSPoint(x: 90, y: list.rect(ofRow: 2).midY), to: nil)
            list.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: sample.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0)))
            try await Task.sleep(for: .milliseconds(90))
            surface.layoutSubtreeIfNeeded()
            XCTAssertEqual(state.hover.id, entries[2].id)
            XCTAssertEqual(surface.bounds.size, layout.size)
            XCTAssertEqual(list.bounds.width, surface.bounds.midX, accuracy: 0.01)
            try writeSnapshot(surface, name: "Kerno-\(layout.rawValue)")
        }
        for index in [3, 2, 0, 1, 3, 4, 2, 2] {
            controller.setHoveredEntry(entries[index], fromPinned: false)
            try await Task.sleep(for: .milliseconds(14))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(try labelPixels(), initialLabels)
        }
        try await move(0)
        try writeSnapshot(host, name: "Kerno-Text")
        XCTAssertTrue(pasted.isEmpty)
        try await move(4, click: true)
        XCTAssertEqual(pasted, [entries[4].id])
        controller.sharing.open([entries[4]], imageURL: { _ in nil })
        try await Task.sleep(for: .milliseconds(220))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.sharing.menu?.transfer.text, entries[4].text)
        try writeSnapshot(host, name: "Kerno-Share")
        controller.sharing.close()
        controller.openSearch()
        try await Task.sleep(for: .milliseconds(40))
        controller.closeSearch()
        host.appearance = NSAppearance(named: .aqua)
        try await move(1)
        try writeSnapshot(host, name: "Kerno-Link")
    }

    @MainActor
    func testLocalClipboardTranslationIfRequested() async throws {
        guard ProcessInfo.processInfo.environment["KERNO_TEST_LOCAL_PILL"] == "1" else { return }
        let result: String = try await withCheckedThrowingContinuation { continuation in
            TranslatorEngine.shared.translateAdHoc(text: "Доброе утро", preferredTarget: .english,
                                                  recordInHistory: false) { response in
                continuation.resume(with: response.map { $0.translated })
            }
        }
        XCTAssertFalse(result.isEmpty)
        XCTAssertNotEqual(result, "Доброе утро")
        XCTAssertTrue(SelectionTranslatePopupView.measurePillSize(for: result).width >= 160)
    }

    @MainActor
    func testTranslationAnchorAndLockedPreview() async throws {
        let entries = [ClipboardEntry(kind: .text, text: "First"), ClipboardEntry(kind: .text, text: "Second")]
        let controller = ClipboardPreviewController()
        let view = ClipboardPanelView(previewController: controller, entriesOverride: entries,
                                      onDismiss: { XCTFail("Panel dismissed") }, onTranslateText: { _ in })
        let host = NSHostingView(rootView: view)
        let panel = BorderlessGlassPanel(size: ClipboardPanelView.panelSize)
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        controller.setHoveredEntry(entries[1], fromPinned: false)
        try await Task.sleep(for: .milliseconds(60))
        func marker(_ view: NSView) -> NSView? {
            if view is ClipboardButtonMarker.Marker { return view }
            for child in view.subviews {
                if let found = marker(child) { return found }
            }
            return nil
        }
        let anchor = ClipboardButtonAnchor()
        anchor.view = try XCTUnwrap(marker(host))
        let button = try XCTUnwrap(anchor.screenRect)
        XCTAssertEqual(button.width, 30, accuracy: 1)
        XCTAssertEqual(button.height, 30, accuracy: 1)
        XCTAssertEqual(button.midX - panel.frame.midX, 73, accuracy: 1)
        XCTAssertEqual(button.midY - panel.frame.minY, 39.5, accuracy: 1)
        for size in [SelectionTranslatePopupView.initialSize, CGSize(width: 460, height: 310)] {
            let frame = SelectionCapture.popupFrame(anchorRect: button, cursor: .zero,
                                                   visibleScreen: panel.frame, size: size)
            XCTAssertEqual(frame.midX, button.midX, accuracy: 1)
            XCTAssertEqual(frame.minY - button.maxY, 12, accuracy: 1)
        }
        controller.hover.detail(true)
        controller.hover.lockDetail(true)
        controller.hover.detail(false)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(controller.hover.id, entries[1].id)
        controller.hover.lockDetail(false)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertNil(controller.hover.id)
    }

    func testWidthPreferenceAndSmallDisplayFallback() throws {
        let name = "kerno.tests.width." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(ClipboardWidth.preferred(in: defaults, available: 1440), .wide)
        defaults.set(800, forKey: ClipboardWidth.key)
        XCTAssertEqual(ClipboardWidth.preferred(in: defaults, available: 1440), .balanced)
        defaults.set(880, forKey: ClipboardWidth.key)
        XCTAssertEqual(ClipboardWidth.preferred(in: defaults, available: 1440), .wide)
        XCTAssertEqual(ClipboardWidth.preferred(in: defaults, available: 850), .balanced)
        XCTAssertEqual(ClipboardWidth.preferred(in: defaults, available: 760), .compact)
    }

    @MainActor
    func testHoverCrossingDividerAndReset() async throws {
        let controller = ClipboardPreviewController()
        let hover = controller.hover
        let entries = ["first", "second", "pinned"].map { ClipboardEntry(kind: .text, text: $0) }
        controller.setHoveredEntry(entries[1], fromPinned: false)
        controller.setHoveredEntry(entries[2], fromPinned: true)
        controller.setHoveredEntry(nil, fromPinned: false)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(hover.id, entries[2].id)
        controller.setHoveredEntry(nil, fromPinned: true)
        hover.detail(true)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(hover.id, entries[2].id)
        hover.detail(false)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(hover.id)
        XCTAssertEqual(hover.targets(entries: entries, selected: []).first?.id, entries[0].id)
        hover.point(at: entries[1].id)
        controller.reset()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertNil(hover.id)
    }

    @MainActor
    func testAutoPasteAfterDismissOnlyIntoOriginalEditor() async throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        var editor: pid_t = 54
        var events = [String]()
        func simulateClick() {
            ClipboardVault.writeAndDismiss(["тест" as NSString], to: pb, destination: { editor },
                onWrite: { XCTAssertEqual($0, pb.changeCount) }, dismiss: { events.append("closed") },
                paste: { events.append(pb.string(forType: .string) ?? "nil") })
        }
        simulateClick()
        XCTAssertEqual(events, ["closed"])
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(events, ["closed", "тест"])
        simulateClick()
        editor = 12
        try await Task.sleep(for: .milliseconds(120))
        simulateClick()
        pb.clearContents()
        pb.setString("другой текст", forType: .string)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(events, ["closed", "тест", "closed", "closed"])
    }

    @MainActor
    func testClipboardGrowsFromItsMiddleWithoutStretching() throws {
        let size = ClipboardPanelView.panelSize
        let window = FloatingShadowHost(cardView: NSView(), cardSize: size, cornerRadius: 20)
        let menu = NSHostingView(rootView: Color.clear)
        menu.wantsLayer = true
        menu.setFrameSize(NSSize(width: 244, height: 263))
        for (view, start) in [(window, ClipboardMotion.windowScale), (menu, 0.978)] as [(NSView, CGFloat)] {
            let panel = BorderlessGlassPanel(size: view.frame.size)
            panel.contentView?.addSubview(view)
            let layer = try XCTUnwrap(view.layer)
            let rest = layer.frame
            let offset = CGPoint(x: (0.5 - layer.anchorPoint.x) * layer.bounds.width, y: (0.5 - layer.anchorPoint.y) * layer.bounds.height)
            let group = ClipboardMotion.entrance(from: start, offset: offset, duration: 0.24)
            XCTAssertEqual(group.preferredFrameRateRange.preferred, 60)
            let grow = try XCTUnwrap(group.animations?.compactMap { $0 as? CABasicAnimation }.first { $0.keyPath == "transform" })
            XCTAssertLessThanOrEqual(try XCTUnwrap(group.animations?.map(\.duration).max()), group.duration)
            XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(grow.toValue as? NSValue).caTransform3DValue))
            layer.transform = try XCTUnwrap(grow.fromValue as? NSValue).caTransform3DValue
            XCTAssertEqual(layer.frame.midX, rest.midX, accuracy: 0.01)
            XCTAssertEqual(layer.frame.midY, rest.midY, accuracy: 0.01)
            XCTAssertEqual(layer.frame.width, rest.width * start, accuracy: 0.01)
            XCTAssertEqual(layer.frame.height, rest.height * start, accuracy: 0.01)
            layer.transform = CATransform3DIdentity
        }
    }

    func testClipboardOpensInTheMiddleOfTheScreen() {
        let size = ClipboardPanelView.panelSize
        // Dock below, on the left, and hidden; the second screen starts at a negative origin.
        for (screen, visible) in [
            (CGRect(x: 0, y: 0, width: 1710, height: 1112), CGRect(x: 0, y: 99, width: 1710, height: 975)),
            (CGRect(x: 0, y: 0, width: 1710, height: 1112), CGRect(x: 90, y: 0, width: 1620, height: 1074)),
            (CGRect(x: -1920, y: -200, width: 1920, height: 1080), CGRect(x: -1920, y: -200, width: 1920, height: 1055))
        ] {
            let frame = PanelPlacement.middleFrame(screen: screen, visibleScreen: visible, size: size)
            XCTAssertEqual(frame.midX, screen.midX)
            XCTAssertEqual(frame.midY, screen.midY)
            XCTAssertEqual(frame.size, size)
        }
        // A small screen with a tall Dock: the window stays clear of it.
        let visible = CGRect(x: 0, y: 110, width: 1024, height: 634)
        let tight = PanelPlacement.middleFrame(screen: CGRect(x: 0, y: 0, width: 1024, height: 768), visibleScreen: visible, size: size)
        XCTAssertTrue(visible.contains(tight))
        XCTAssertEqual(tight.midX, 512)
    }

    func testClipboardSearchLooksPastPreviewAndInsideFileGroups() async throws {
        let long = ClipboardEntry(kind: .text, text: String(repeating: "ё", count: 50_000) + " ОтЧёТ")
        let files = ClipboardEntry(kind: .files, filePaths: ["/tmp/First.png", "/tmp/Отчёт.pdf"])
        let multiLine = ClipboardEntry(kind: .text, text: "Первая\n   строка")
        let entries = [long, files, multiLine]
        XCTAssertEqual(long.previewLine, String(repeating: "ё", count: 220))
        let deep = try await ClipboardEntry.matchingIDs(in: entries, query: "отчёт")
        XCTAssertEqual(deep, [long.id, files.id])
        let visible = try await ClipboardEntry.matchingIDs(in: entries, query: "первая строка")
        XCTAssertEqual(visible, [multiLine.id])
        let none = try await ClipboardEntry.matchingIDs(in: entries, query: "missing")
        XCTAssertTrue(none.isEmpty)
    }

    @MainActor
    func testPinnedStripOnlyBuildsVisibleTilesAndScrollsToLast() async throws {
        let entries = (0..<100).map { ClipboardEntry(kind: .text, text: "Clip \($0)", isPinned: true) }
        let panel = BorderlessGlassPanel(size: ClipboardPanelView.panelSize)
        let host = NSHostingView(rootView: ClipboardPanelView(entriesOverride: entries, onDismiss: {}, onTranslateText: { _ in }))
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(40))
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, (scroll.documentView?.bounds.width ?? 0) > 1_000 { return scroll }
            for child in view.subviews {
                if let found = findScroll(child) { return found }
            }
            return nil
        }
        let scroll = try XCTUnwrap(findScroll(host))
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertLessThanOrEqual(document.subviews.count, 7)
        XCTAssertTrue(document.subviews.contains { $0.toolTip == "Clip 0" })
        let first = document.subviews.first { $0.toolTip == "Clip 0" }
        for fraction in [0.1, 0.5, 0.95, 1.0, 0.0] {
            let x = (document.bounds.width - scroll.contentView.bounds.width) * fraction
            scroll.contentView.scroll(to: NSPoint(x: x, y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(12))
            XCTAssertLessThanOrEqual(document.subviews.count, 7)
            XCTAssertTrue(document.subviews.contains { $0.frame.intersects(scroll.contentView.bounds) })
            if fraction == 1 {
                XCTAssertNil(first?.superview)
                XCTAssertTrue(document.subviews.contains { $0.toolTip == "Clip 99" })
            }
        }
        XCTAssertTrue(document.subviews.contains { $0.toolTip == "Clip 0" })
    }

    @MainActor
    func testSettingsButtonClickNeedsReleaseOnTheSameButton() {
        func clicked(_ start: CGPoint, _ end: CGPoint) -> Int? {
            QuickButtonReorderView.clicked(from: start, to: end, count: 5)
        }
        XCTAssertEqual(clicked(CGPoint(x: 10, y: 30), CGPoint(x: 40, y: 20)), 0)
        XCTAssertEqual(clicked(CGPoint(x: 250, y: 30), CGPoint(x: 279, y: 59)), 4)
        XCTAssertNil(clicked(CGPoint(x: 50, y: 30), CGPoint(x: 60, y: 30)))
        XCTAssertNil(clicked(CGPoint(x: 10, y: 30), CGPoint(x: 10, y: 80)))
        XCTAssertNil(clicked(CGPoint(x: 250, y: 30), CGPoint(x: 290, y: 30)))
    }

    @MainActor
    func testSettingsLayout() throws {
        let actions = MainPanelActions(activateApp: { _ in }, toggleLaunchAtLogin: { false }, readLaunchAtLogin: { false }, quitApp: {})
        let nav = MainPanelNavigationState(initialTab: .settings)
        let view = MainPanelView(navigation: nav, actions: actions)
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(x: 0, y: 0, width: JouleStyle.panelWidth, height: JouleStyle.panelHeight)
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(host.hasAmbiguousLayout)
        try writeSnapshot(host, name: "Settings")
    }

    @MainActor
    func testCleaningOverlayWindowAndKeyboardLockFallbackModes() throws {
        let targetFrame = NSRect(x: 0, y: 0, width: 1710, height: 1112)
        let overlay = CleaningOverlayWindow(screenFrame: targetFrame)
        XCTAssertFalse(overlay.isReleasedWhenClosed)
        XCTAssertTrue(overlay.canBecomeKey)
        XCTAssertTrue(overlay.canBecomeMain)
        XCTAssertEqual(overlay.constrainFrameRect(targetFrame, to: NSScreen.main), targetFrame)
        overlay.close()

        // 1. When CGEventTap is unavailable (e.g. TCC denied / stale), cleaning mode must still
        //    activate via local Kiosk fallback, swallow keys, unlock on Esc × 5, and restore options.
        var triedMasks: [CGEventMask] = []
        var presentationOptions: NSApplication.PresentationOptions = []
        var activatedApp = false
        var localHandler: ((NSEvent) -> NSEvent?)?
        var monitorRemoved = false
        var openedSettings = false
        var lockStates: [Bool] = []

        let fallbackService = KeyboardLockService(environment: .init(
            createEventTap: { mask, _, _ in
                triedMasks.append(mask)
                return nil
            },
            installTap: { _ in nil },
            removeTap: { _, _ in },
            addLocalMonitor: { handler in
                localHandler = handler
                return NSObject()
            },
            removeLocalMonitor: { _ in
                monitorRemoved = true
                localHandler = nil
            },
            showOverlays: { _ in
                ([], NSRect(x: 100, y: 46, width: 176, height: 40), NSRect(x: 50, y: 38, width: 480, height: 132), nil)
            },
            getPresentationOptions: { presentationOptions },
            setPresentationOptions: { presentationOptions = $0 },
            activateApp: { activatedApp = true },
            openAccessibilitySettings: { openedSettings = true }
        ))
        fallbackService.onLockStateChanged = { lockStates.append($0) }

        XCTAssertTrue(fallbackService.activate())
        XCTAssertEqual(triedMasks, [
            KeyboardLockService.fullEventMask,
            KeyboardLockService.standardEventMask,
            KeyboardLockService.keyboardOnlyMask
        ])
        XCTAssertTrue(fallbackService.isLocked)
        XCTAssertTrue(fallbackService.permissionNeeded)
        XCTAssertEqual(fallbackService.activeMode, .localFallback)
        XCTAssertTrue(activatedApp)
        XCTAssertEqual(presentationOptions, KeyboardLockService.fallbackPresentationOptions)
        XCTAssertNotNil(localHandler)
        XCTAssertEqual(lockStates, [true])

        // Non-Escape keyDown must be swallowed and keep lock active.
        let letterEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0
        ))
        XCTAssertNil(localHandler?(letterEvent))
        XCTAssertTrue(fallbackService.isLocked)
        XCTAssertEqual(fallbackService.unlockProgress, 0)

        // Five Escape keyDowns must unlock cleanly and restore presentationOptions.
        for i in 0..<5 {
            let unlocked = fallbackService.processKeyDown(keyCode: 53, isAutoRepeat: false, timestamp: 10.0 + Double(i) * 0.2)
            XCTAssertEqual(unlocked, i == 4)
        }
        XCTAssertFalse(fallbackService.isLocked)
        XCTAssertNil(fallbackService.activeMode)
        XCTAssertTrue(monitorRemoved)
        XCTAssertEqual(presentationOptions, [])
        XCTAssertEqual(lockStates, [true, false])

        // Clicking Accessibility helper from overlay must deactivate and open settings.
        XCTAssertTrue(fallbackService.activate())
        XCTAssertTrue(fallbackService.isLocked)
        fallbackService.openAccessibilitySettingsFromOverlay()
        XCTAssertFalse(fallbackService.isLocked)
        XCTAssertTrue(openedSettings)

        // 2. When full mask with media-key bit 14 fails but standard mask succeeds, activate in .eventTap mode.
        var tapMasks: [CGEventMask] = []
        var tapRemoved = false
        let fakePort = CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, nil, nil)
        let tapService = KeyboardLockService(environment: .init(
            createEventTap: { mask, _, _ in
                tapMasks.append(mask)
                return mask == KeyboardLockService.standardEventMask ? fakePort : nil
            },
            installTap: { _ in nil },
            removeTap: { _, _ in tapRemoved = true },
            addLocalMonitor: { _ in XCTFail("Should not add local monitor in eventTap mode"); return nil },
            removeLocalMonitor: { _ in },
            showOverlays: { _ in ([], .zero, .zero, nil) },
            getPresentationOptions: { [] },
            setPresentationOptions: { _ in XCTFail("Should not override presentationOptions in eventTap mode") },
            activateApp: {},
            openAccessibilitySettings: {}
        ))
        XCTAssertTrue(tapService.activate())
        XCTAssertEqual(tapMasks, [KeyboardLockService.fullEventMask, KeyboardLockService.standardEventMask])
        XCTAssertEqual(tapService.activeMode, .eventTap)
        XCTAssertFalse(tapService.permissionNeeded)
        tapService.deactivate()
        XCTAssertTrue(tapRemoved)
        XCTAssertFalse(tapService.isLocked)
    }

    @MainActor
    func testQuickPanelKeyboardButtonDismissesAndStartsCleaning() async throws {
        var events: [String] = []
        let nav = QuickPanelNavigationState()
        let view = QuickPanelView(
            nav: nav,
            onDismiss: { events.append("dismiss") },
            onStartKeyboardCleaning: { events.append("clean") },
            onOpenClipboard: {},
            onOpenTranslator: {}
        )
        let card = GlassSurfaceFactory.makeCard(rootView: view, size: QuickPanelView.barSize, cornerRadius: 39, interactive: true)
        let panel = BorderlessGlassPanel(size: QuickPanelView.barSize, level: .floating)
        let host = FloatingShadowHost(cardView: card, cardSize: QuickPanelView.barSize, cornerRadius: 39)
        panel.setFrame(FloatingShadowHost.windowFrame(for: NSRect(origin: .zero, size: QuickPanelView.barSize)), display: true)
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(host.hasAmbiguousLayout)

        let order = PanelSettings.shared.order
        let kbIndex = try XCTUnwrap(order.firstIndex(of: .keyboard))
        let buttonCenterX = FloatingShadowHost.padding + 18 + CGFloat(kbIndex) * 64 + 25
        let buttonCenterY = FloatingShadowHost.padding + QuickPanelView.barSize.height / 2
        XCTAssertNotNil(host.hitTest(NSPoint(x: buttonCenterX, y: buttonCenterY)))

        view.run(.keyboard)
        XCTAssertEqual(events, ["dismiss"])
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(events, ["dismiss", "clean"])
    }

    @MainActor
    private func writeSnapshot(_ host: NSView, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["KERNO_PANEL_SNAPSHOTS"] else { return }
        let folder = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
    }
}
