import AppKit
import SwiftUI
import XCTest
@testable import KernoCore

/// Drives the clipboard search line with real window events, the way a mouse and keyboard do.
final class SearchFocusTests: XCTestCase {
    @MainActor
    private final class Stage {
        let panel = BorderlessGlassPanel(size: ClipboardPanelView.panelSize)
        let controller = ClipboardPreviewController()
        let host: NSView
        var pasted = [UUID]()

        init(_ entries: [ClipboardEntry]) {
            var view = ClipboardPanelView(previewController: controller, entriesOverride: entries,
                                          onDismiss: { XCTFail("Unexpected dismissal") }, onTranslateText: { _ in })
            let box = Box()
            view.pasteOverride = { box.pasted?($0.map(\.id)) }
            let size = ClipboardPanelView.panelSize
            let radius = ClipboardPanelView.cornerRadius
            let card = GlassSurfaceFactory.makeCard(rootView: view, size: size, cornerRadius: radius)
            host = FloatingShadowHost(cardView: card, cardSize: size, cornerRadius: radius)
            panel.setFrame(FloatingShadowHost.windowFrame(for: NSRect(x: 300, y: 200, width: size.width, height: size.height)), display: false)
            panel.contentView = host
            box.pasted = { [unowned self] in pasted += $0 }
            panel.alphaValue = 0.01
            panel.layoutIfNeeded()
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(nil)
        }

        private final class Box { var pasted: (([UUID]) -> Void)? }

        /// The point is measured from the top left corner of the window.
        func click(_ x: CGFloat, _ y: CGFloat, flags: NSEvent.ModifierFlags = []) async throws {
            let pad = FloatingShadowHost.padding
            let location = NSPoint(x: pad + x, y: host.bounds.height - pad - y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        func type(_ text: String, keyCode: UInt16 = 0) throws {
            for character in text {
                panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, characters: String(character),
                    charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: keyCode)))
            }
        }

        func settle(_ ms: Int = 80) async throws {
            try await Task.sleep(for: .milliseconds(ms))
            host.layoutSubtreeIfNeeded()
        }

        var editor: NSTextView? {
            guard let text = panel.firstResponder as? NSTextView, text.isFieldEditor else { return nil }
            return text
        }

        func close() {
            panel.orderOut(nil)
            panel.contentView = nil
        }
    }

    @MainActor
    private func entries(pinned: Int = 0) -> [ClipboardEntry] {
        let rows = ["Первая запись", "Вторая запись", "Третья запись"].map { ClipboardEntry(kind: .text, text: $0) }
        return rows + (0..<pinned).map { ClipboardEntry(kind: .text, text: "Запись \($0)", isPinned: true) }
    }

    @MainActor
    func testClickAnywhereOnSearchLineStartsTyping() async throws {
        for (x, y) in [(300, 28), (28, 28), (300, 5), (300, 52)] as [(CGFloat, CGFloat)] {
            let stage = Stage(entries())
            defer { stage.close() }
            try await stage.settle()
            try await stage.click(x, y)
            try await stage.settle()
            XCTAssertTrue(stage.controller.isActivelyTypingInSearch, "\(x), \(y)")
            try stage.type("вторая")
            XCTAssertEqual(stage.editor?.string, "вторая", "\(x), \(y)")
            try await stage.settle(200)
            XCTAssertNotNil(stage.editor, "Results must not take the keyboard")
        }
    }

    @MainActor
    func testClickOnEmptyPlaceLeavesSearch() async throws {
        // Below the rows, preview labels, preview background, gap round the pinned tiles.
        let places: [(CGFloat, CGFloat, Int)] = [(200, 480, 0), (600, 500, 0), (870, 70, 0), (400, 90, 1), (200, 60, 1)]
        for (x, y, pinned) in places {
            let stage = Stage(entries(pinned: pinned))
            defer { stage.close() }
            try await stage.settle()

            stage.controller.openSearch()
            try await stage.settle()
            XCTAssertNotNil(stage.editor)
            try await stage.click(x, y)
            try await stage.settle()
            XCTAssertNil(stage.editor, "\(x), \(y)")
            XCTAssertFalse(stage.controller.isActivelyTypingInSearch)
            XCTAssertFalse(stage.controller.isSearchOpen, "An empty line turns back into the title")

            stage.controller.openSearch()
            try await stage.settle()
            try stage.type("за")
            try await stage.settle(200)
            try await stage.click(x, y)
            try await stage.settle()
            XCTAssertNil(stage.editor, "\(x), \(y)")
            XCTAssertTrue(stage.controller.isSearchOpen, "Typed text keeps filtering")

            try await stage.click(28, 28)
            try await stage.settle()
            try stage.type("п")
            XCTAssertEqual(stage.editor?.string, "зап", "A new click continues the same query")
            XCTAssertEqual(stage.pasted, [])
        }
    }

    @MainActor
    func testRowsKeepTheirClicksWhileSearching() async throws {
        let items = entries()
        let stage = Stage(items)
        defer { stage.close() }
        try await stage.settle()
        stage.controller.openSearch()
        try await stage.settle()
        try stage.type("запись")
        try await stage.settle(200)

        try await stage.click(200, 95, flags: .command)
        try await stage.click(200, 153, flags: .command)
        try await stage.settle()
        XCTAssertNotNil(stage.editor, "Marking rows must not stop the typing")
        try stage.type("\r", keyCode: 36)
        try await stage.settle()
        XCTAssertEqual(stage.pasted, [items[0].id, items[1].id])

        try await stage.click(200, 211)
        XCTAssertEqual(stage.pasted.suffix(1), [items[2].id])
        XCTAssertEqual(stage.pasted.count, 3)
    }

    @MainActor
    func testCloseButtonAndEmptyHistory() async throws {
        let stage = Stage(entries())
        defer { stage.close() }
        try await stage.settle()
        stage.controller.openSearch()
        try await stage.settle()
        try stage.type("нет такого")
        try await stage.settle(200)
        try await stage.click(400, 300)
        try await stage.settle()
        XCTAssertNil(stage.editor, "The empty result is an empty place too")
        try await stage.click(815, 28)
        try await stage.settle()
        XCTAssertFalse(stage.controller.isSearchOpen, "The button must not open the search again")
        XCTAssertNil(stage.editor)
    }
}
