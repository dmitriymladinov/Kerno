import AppKit
import CryptoKit
import XCTest
@testable import KernoCore

final class HistoryStoreTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("KernoStore-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func png(_ width: Int, _ height: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func mode(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    func testSealedFilesOpenAfterRestartAndHideTheText() throws {
        let secret = Data("пароль-из-заметок hunter2".utf8)
        // With the chip key and with the fallback for a Mac without one.
        for enclave in Set([SecureEnclave.isAvailable, false]) {
            let dir = try temporaryDirectory()
            let file = dir.appendingPathComponent("ClipboardHistory.json")
            try HistoryStore(directory: dir, useEnclave: enclave).write(secret, to: file)
            let raw = try Data(contentsOf: file)
            XCTAssertTrue(HistoryStore.isSealed(raw))
            XCTAssertNil(raw.range(of: Data("hunter2".utf8)))
            XCTAssertEqual(HistoryStore(directory: dir, useEnclave: enclave).read(file), secret)
            let key = dir.appendingPathComponent("History.key")
            XCTAssertEqual(try mode(file), 0o600)
            XCTAssertEqual(try mode(key), 0o600)
            XCTAssertEqual(try key.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, !enclave)

            // A changed byte must be noticed, not shown as text.
            var changed = raw
            changed[changed.count - 1] ^= 1
            try changed.write(to: file)
            XCTAssertNil(HistoryStore(directory: dir, useEnclave: enclave).read(file))
        }
    }

    func testFilesDoNotOpenWithAnotherKeyAndNothingIsWrittenWithoutOne() throws {
        let first = try temporaryDirectory(), second = try temporaryDirectory()
        let file = first.appendingPathComponent("a")
        try HistoryStore(directory: first).write(Data("x".utf8), to: file)
        XCTAssertNil(HistoryStore(directory: second).read(file))

        // The directory path is an ordinary file, so a key cannot be saved.
        let blocked = second.appendingPathComponent("file")
        try Data().write(to: blocked)
        let target = second.appendingPathComponent("history")
        XCTAssertThrowsError(try HistoryStore(directory: blocked).write(Data("x".utf8), to: target))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    @MainActor
    func testBrokenKeyKeepsOldFilesAsideAndStartsAgain() throws {
        let dir = try temporaryDirectory()
        let history = dir.appendingPathComponent("ClipboardHistory.json")
        let old = [ClipboardEntry(kind: .text, text: "old")]
        try HistoryStore(directory: dir).write(JSONEncoder().encode(old), to: history)
        let sealed = try Data(contentsOf: history)
        let key = dir.appendingPathComponent("History.key")
        let keyBefore = try Data(contentsOf: key)
        try Data("{}".utf8).write(to: key)

        let vault = ClipboardVault(supportDirectory: dir)
        XCTAssertTrue(vault.entries.isEmpty)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("ClipboardHistory.damaged.json")), sealed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("History.damaged.key").path))
        XCTAssertNotEqual(try Data(contentsOf: key), keyBefore)
        vault.saveToDisk()
        vault.flushToDisk()
        XCTAssertEqual(HistoryStore(directory: dir).read(history), Data("[]".utf8))

        let store = HistoryStore(directory: dir)
        store.removeOldDamagedFiles(now: Date().addingTimeInterval(13 * 86400))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("History.damaged.key").path))
        store.removeOldDamagedFiles(now: Date().addingTimeInterval(15 * 86400))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("damaged") }, [])
    }

    @MainActor
    func testPlainHistoryAndImagesOfOlderVersionAreEncrypted() async throws {
        let dir = try temporaryDirectory()
        let images = dir.appendingPathComponent("ClipboardImages")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        let picture = try png(40, 20)
        let image = images.appendingPathComponent("a.png")
        try picture.write(to: image)
        let entries = [ClipboardEntry(kind: .text, text: "hello"), ClipboardEntry(kind: .image, imageFileName: "a.png")]
        let history = dir.appendingPathComponent("ClipboardHistory.json")
        try JSONEncoder().encode(entries).write(to: history)

        let vault = ClipboardVault(supportDirectory: dir)
        XCTAssertEqual(vault.entries, entries)
        vault.flushToDisk()
        XCTAssertTrue(HistoryStore.isSealed(at: history))
        for _ in 0..<200 where !HistoryStore.isSealed(at: image) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(HistoryStore.isSealed(at: image))
        XCTAssertEqual(HistoryStore(directory: dir).read(image), picture)
        XCTAssertEqual(ClipboardVault(supportDirectory: dir).entries, entries)
    }

    @MainActor
    func testUnpinnedEntriesLeaveAfterFourteenDays() throws {
        let dir = try temporaryDirectory()
        let store = HistoryStore(directory: dir)
        let day: TimeInterval = 86400
        let now = Date()
        func entry(_ text: String, days: Double, pinned: Bool = false) -> ClipboardEntry {
            ClipboardEntry(kind: .text, text: text, copiedAt: now.addingTimeInterval(-days * day), isPinned: pinned)
        }
        let photo = dir.appendingPathComponent("ClipboardImages/old.png")
        try store.write(Data([1]), to: photo)
        var oldImage = entry("", days: 13.5)
        oldImage.kind = .image
        oldImage.imageFileName = "old.png"
        let list = [entry("pinned", days: 90, pinned: true), entry("13", days: 13), oldImage, entry("15", days: 15)]
        try store.write(JSONEncoder().encode(list), to: dir.appendingPathComponent("ClipboardHistory.json"))

        let vault = ClipboardVault(supportDirectory: dir)
        XCTAssertEqual(vault.entries.map(\.text), ["pinned", "13", ""])
        vault.removeExpired(now: now.addingTimeInterval(0.75 * day))
        XCTAssertEqual(vault.entries.map(\.text), ["pinned", "13"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.path))

        // Unpinning by mistake must not delete an old entry at once.
        vault.togglePin(vault.entries[0])
        vault.removeExpired(now: now.addingTimeInterval(2 * day))
        XCTAssertEqual(vault.entries.map(\.text), ["pinned"])
        vault.flushToDisk()
        let reopened = ClipboardVault(supportDirectory: dir)
        XCTAssertEqual(reopened.entries.map(\.text), ["pinned"])
        reopened.removeExpired(now: now.addingTimeInterval(15 * day))
        XCTAssertTrue(reopened.entries.isEmpty)
    }

    @MainActor
    func testStoredImageIsSharedAsAPlainFileForAShortTime() async throws {
        let dir = try temporaryDirectory()
        let picture = try png(30, 10)
        let entry = ClipboardEntry(kind: .image, imageFileName: "\(UUID().uuidString).png")
        let vault = ClipboardVault(supportDirectory: dir)
        try HistoryStore(directory: dir).write(picture, to: XCTUnwrap(vault.imageURL(for: entry)))
        let transfer = ClipboardTransfer(entries: [entry], imageURL: vault.exportImage)
        let file = try XCTUnwrap(transfer.files.first)
        XCTAssertEqual(try Data(contentsOf: file), picture)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        vault.removeExports(olderThan: 3600, pasteboard: pb)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        pb.clearContents()
        pb.writeObjects(transfer.writers)
        vault.removeExports(olderThan: 0, pasteboard: pb)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "still on the clipboard")
        pb.clearContents()
        vault.removeExports(olderThan: 0, pasteboard: pb)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(vault.exportImage(for: ClipboardEntry(kind: .image, imageFileName: "absent.png")))
    }

    @MainActor
    func testStoredImagesShowPreviewAndProperties() async throws {
        let store = HistoryStore.shared
        XCTAssertTrue(store.directory.path.hasPrefix(FileManager.default.temporaryDirectory.path),
                      "tests must not touch the user's history")
        let picture = try png(300, 200)
        let entry = ClipboardEntry(kind: .image, imageFileName: "\(UUID().uuidString).png")
        let url = try XCTUnwrap(ClipboardVault.shared.imageURL(for: entry))
        try store.write(picture, to: url)
        let info = await ClipboardFileInfo.read(url, image: true, stored: true)
        XCTAssertEqual(info.bytes, picture.count)
        XCTAssertEqual(info.dimensions, "300 × 200")
        let full: NSImage? = await withCheckedContinuation { done in
            ClipboardThumbnailCache.shared.loadFullPreview(for: entry, imageURL: url) { done.resume(returning: $0) }
        }
        XCTAssertEqual(full?.size, NSSize(width: 300, height: 200))
        let thumb: NSImage? = await withCheckedContinuation { done in
            ClipboardThumbnailCache.shared.loadThumbnail(for: entry, imageURL: url) { done.resume(returning: $0) }
        }
        XCTAssertEqual(thumb?.size, NSSize(width: 96, height: 64))
    }
}
