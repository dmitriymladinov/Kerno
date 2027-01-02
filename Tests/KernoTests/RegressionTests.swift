import AppKit
import XCTest
@testable import KernoCore

/// One test per defect found in the December 2026 audit.
final class RegressionTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kerno-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: - System tab

    func testProcessListIsCompleteAndFindsChildren() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["20"]
        try child.run()
        defer { child.terminate(); child.waitUntilExit() }

        let pids = ProcessList.allPIDs()
        XCTAssertEqual(Set(pids).count, pids.count)
        XCTAssertTrue(pids.contains(getpid()))
        XCTAssertTrue(pids.contains(child.processIdentifier))
        XCTAssertTrue(ProcessList.descendants(of: getpid()).contains(child.processIdentifier))
        XCTAssertFalse(ProcessList.descendants(of: getpid()).contains(getpid()))
    }

    func testVolumeCapacityForDisksWithoutPurgeableFigure() {
        let apfs = VolumeCapacity.resolve(important: 120, raw: 100)
        XCTAssertEqual(apfs.available, 120)
        XCTAssertEqual(apfs.purgeable, 20)
        // ExFAT sticks and network shares report 0 for the "important" figure.
        let stick = VolumeCapacity.resolve(important: 0, raw: 64)
        XCTAssertEqual(stick.available, 64)
        XCTAssertEqual(stick.purgeable, 0)
        let unknown = VolumeCapacity.resolve(important: nil, raw: nil)
        XCTAssertEqual(unknown.available, 0)
        XCTAssertEqual(unknown.purgeable, 0)
    }

    // MARK: - Uninstaller

    func testLeftoversNeverBelongToAnotherApp() {
        XCTAssertTrue(LeftoverMatcher.contains("com.foo.bar.plist", bundleID: "com.foo.bar"))
        XCTAssertFalse(LeftoverMatcher.contains("com.foo.barista.plist", bundleID: "com.foo.bar"))
        XCTAssertFalse(LeftoverMatcher.contains("anything", bundleID: ""))

        func chrome(_ file: String) -> Bool {
            LeftoverMatcher.belongs(fileName: file, bundleID: "com.google.Chrome", appName: "Google Chrome",
                                    otherBundleIDs: ["com.google.Chrome.canary", "com.apple.Safari"])
        }
        XCTAssertTrue(chrome("com.google.Chrome.plist"))
        XCTAssertTrue(chrome("com.google.Chrome.savedState"))
        XCTAssertTrue(chrome("Google Chrome"))
        XCTAssertFalse(chrome("com.google.Chrome.canary.plist"))
        XCTAssertFalse(chrome("com.google.ChromeRemoteDesktop.plist"))
        XCTAssertFalse(chrome("com.apple.Safari.plist"))
        // A very short name must not match unrelated folders.
        XCTAssertFalse(LeftoverMatcher.belongs(fileName: "Arc Data", bundleID: "company.thebrowser.Browser",
                                               appName: "Arc", otherBundleIDs: []))
    }

    // MARK: - Mixer

    func testRenderKeepsSurroundChannelsSilentAndMixesMono() {
        let frames = 4
        let left = [Float](repeating: 0.4, count: frames)
        let right = [Float](repeating: 0.2, count: frames)
        func render(channels: Int, offset: Int, total: Int, gain: Float = 1) -> [Float] {
            var out = [Float](repeating: 9, count: frames * channels)
            _ = AudioGainMath.render(left: left, right: right, sourceStride: 1, frames: frames, into: &out,
                                     channels: channels, channelOffset: offset, totalChannels: total,
                                     gain: gain, target: gain)
            return out
        }
        XCTAssertEqual(Array(render(channels: 2, offset: 0, total: 2).prefix(2)), [0.4, 0.2])
        XCTAssertEqual(Array(render(channels: 6, offset: 0, total: 6).prefix(6)), [0.4, 0.2, 0, 0, 0, 0])
        XCTAssertEqual(render(channels: 1, offset: 0, total: 1)[0], 0.3, accuracy: 0.0001)
        // Separate buffers per channel: the second one carries only the right side.
        XCTAssertEqual(render(channels: 1, offset: 1, total: 2)[0], 0.2, accuracy: 0.0001)
        XCTAssertTrue(render(channels: 2, offset: 0, total: 2, gain: 40).allSatisfy { abs($0) <= 1 })
    }

    func testRenderReadsInterleavedSourceAndGlidesToSilence() {
        let source: [Float] = (0..<2048).map { $0 % 2 == 0 ? 0.5 : -0.5 }
        var out = [Float](repeating: 0, count: 2048)
        let end = source.withUnsafeBufferPointer { buffer in
            AudioGainMath.render(left: buffer.baseAddress!, right: buffer.baseAddress! + 1, sourceStride: 2,
                                 frames: 1024, into: &out, channels: 2, channelOffset: 0, totalChannels: 2,
                                 gain: 1, target: 0)
        }
        XCTAssertGreaterThan(out[0], 0.45)
        XCTAssertLessThan(out[1], -0.45)
        XCTAssertLessThan(abs(out[2046]), 0.001)
        XCTAssertLessThan(end, 0.001)
    }

    @MainActor
    func testVolumesOfAppsWithoutIdentifierAreNotStored() {
        XCTAssertTrue(AudioEngine.isTransientAppID("pid:4312"))
        XCTAssertFalse(AudioEngine.isTransientAppID("com.apple.Music"))
    }

    // MARK: - Clipboard

    func testCopyingPinnedItemAgainKeepsPinAndPlace() {
        let first = ClipboardEntry(kind: .text, text: "A", isPinned: true)
        let second = ClipboardEntry(kind: .text, text: "B", isPinned: true)
        let recent = ClipboardEntry(kind: .text, text: "C")
        let again = ClipboardEntry(kind: .text, text: "B")
        let list = ClipboardDeduplicator.insert(again, into: [first, second, recent], limit: 10)
        XCTAssertEqual(list.map(\.text), ["A", "B", "C"])
        XCTAssertEqual(list.map(\.pinned), [true, true, false])
        XCTAssertEqual(list[1].id, again.id)

        let repeated = ClipboardDeduplicator.insert(ClipboardEntry(kind: .text, text: "C"),
                                                    into: list + [ClipboardEntry(kind: .text, text: "D")], limit: 10)
        XCTAssertEqual(repeated.map(\.text), ["A", "B", "C", "D"])
    }

    @MainActor
    func testUnreadableHistoryIsKeptAside() throws {
        let dir = try temporaryDirectory()
        let broken = Data("[{\"id\": broken".utf8)
        try broken.write(to: dir.appendingPathComponent("ClipboardHistory.json"))
        let vault = ClipboardVault(supportDirectory: dir)
        XCTAssertTrue(vault.entries.isEmpty)
        XCTAssertEqual(HistoryStore(directory: dir).read(dir.appendingPathComponent("ClipboardHistory.damaged.json")), broken)
    }

    @MainActor
    func testHistorySurvivesQuitRightAfterChange() throws {
        let dir = try temporaryDirectory()
        let entries = ["one", "two"].map { ClipboardEntry(kind: .text, text: $0) }
        try JSONEncoder().encode(entries).write(to: dir.appendingPathComponent("ClipboardHistory.json"))
        let vault = ClipboardVault(supportDirectory: dir)
        vault.togglePin(entries[1])
        vault.flushToDisk()
        let reopened = ClipboardVault(supportDirectory: dir)
        XCTAssertEqual(reopened.entries.map(\.text), ["two", "one"])
        XCTAssertEqual(reopened.entries.map(\.pinned), [true, false])
    }

    @MainActor
    func testVaultIsReleasedWhileMonitoring() throws {
        let dir = try temporaryDirectory()
        weak var released: ClipboardVault?
        autoreleasepool {
            let vault = ClipboardVault(supportDirectory: dir)
            vault.startMonitoring()
            released = vault
            vault.stopMonitoring()
        }
        XCTAssertNil(released)
    }

    // MARK: - Translator

    func testCancelledDownloadIsNotAnInstalledModel() throws {
        let dir = try temporaryDirectory()
        func write(_ name: String, _ text: String = "{}") throws {
            try Data(text.utf8).write(to: dir.appendingPathComponent(name))
        }
        XCTAssertFalse(OfflineModelFiles.isComplete(at: dir))
        try write("config.json")
        XCTAssertFalse(OfflineModelFiles.isComplete(at: dir))
        try write("model.safetensors.index.json",
                  "{\"weight_map\": {\"a\": \"model-1.safetensors\", \"b\": \"model-2.safetensors\"}}")
        try write("model-1.safetensors")
        XCTAssertFalse(OfflineModelFiles.isComplete(at: dir))
        try write("model-2.safetensors")
        XCTAssertTrue(OfflineModelFiles.isComplete(at: dir))
    }

    func testModelDownloadProgressLines() {
        XCTAssertEqual(ModelDownloadProgress.parse("PROGRESS:50:200")?.done, 50)
        XCTAssertEqual(ModelDownloadProgress.parse("PROGRESS:50:200")?.total, 200)
        XCTAssertEqual(ModelDownloadProgress.parse("PROGRESS:300:200")?.done, 200)
        for line in ["STAGE:model", "PROGRESS:1:0", "PROGRESS:-1:5", "PROGRESS:1", "PROGRESS:a:b", "ERROR: no network"] {
            XCTAssertNil(ModelDownloadProgress.parse(line), line)
        }
    }

    func testModelDownloadTimeLeft() throws {
        var progress = ModelDownloadProgress()
        XCTAssertNil(progress.secondsLeft)
        XCTAssertEqual(progress.percent, 0)

        // 10 MB a second out of 2000 MB.
        for second in 0...4 { progress.add(done: Int64(second) * 10_000_000, total: 2_000_000_000, at: Double(second)) }
        XCTAssertNil(progress.secondsLeft, "Too early to promise a time")
        for second in 5...50 { progress.add(done: Int64(second) * 10_000_000, total: 2_000_000_000, at: Double(second)) }
        XCTAssertEqual(try XCTUnwrap(progress.secondsLeft), 150, accuracy: 0.5)
        XCTAssertEqual(progress.percent, 25)

        // Smaller numbers never move the bar back, a pause makes the estimate longer.
        progress.add(done: 1, total: 2_000_000_000, at: 60)
        XCTAssertEqual(progress.done, 500_000_000)
        XCTAssertGreaterThan(try XCTUnwrap(progress.secondsLeft), 150)

        // Nothing for more than a minute: no made-up time.
        for second in 61...125 { progress.add(done: 500_000_000, total: 2_000_000_000, at: Double(second)) }
        XCTAssertNil(progress.secondsLeft)

        progress.add(done: 1_999_999_999, total: 2_000_000_000, at: 126)
        XCTAssertEqual(progress.percent, 99)
        progress.add(done: 2_000_000_000, total: 2_000_000_000, at: 127)
        XCTAssertEqual(progress.percent, 100)
        XCTAssertNil(progress.secondsLeft)
    }

    func testTranslationTicketCancels() {
        let ticket = TranslationTicket()
        XCTAssertFalse(ticket.isCancelled)
        ticket.cancel()
        XCTAssertTrue(ticket.isCancelled)
    }

    // MARK: - Cleaning mode

    @MainActor
    func testUnlockNeedsPressAndReleaseOnButton() async throws {
        let button = NSRect(x: 100, y: 46, width: 176, height: 40)
        let inside = NSPoint(x: 150, y: 60), outside = NSPoint(x: 500, y: 500)
        var restored = 0
        let service = Self.lockService(button: { button }, screens: { [] }, restore: { restored += 1 })
        XCTAssertTrue(service.activate())

        for (down, up) in [(outside, inside), (inside, outside), (outside, outside)] {
            service.handlePointer(isUp: false, at: down)
            service.handlePointer(isUp: true, at: up)
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertTrue(service.isLocked)
        }
        // The click that opened the mode is released after the overlay appears.
        service.handlePointer(isUp: true, at: inside)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(service.isLocked)

        service.handlePointer(isUp: false, at: inside)
        service.handlePointer(isUp: true, at: inside)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(service.isLocked)
        XCTAssertEqual(restored, 1, "The app used before must get the keyboard back")
    }

    @MainActor
    func testNewDisplayIsCoveredWhileLocked() async throws {
        var screens = [NSRect(x: 0, y: 0, width: 1000, height: 700)]
        var button = NSRect(x: 100, y: 46, width: 176, height: 40)
        var built = 0
        let service = Self.lockService(button: { built += 1; return button }, screens: { screens }, restore: {})
        service.screensDidChange()
        XCTAssertEqual(built, 0, "Nothing to cover when unlocked")
        XCTAssertTrue(service.activate())
        XCTAssertEqual(built, 1)
        service.screensDidChange()
        XCTAssertEqual(built, 1, "The same screens must not rebuild the overlay")

        screens.append(NSRect(x: 1000, y: 0, width: 1920, height: 1080))
        button.origin.x = 900
        service.screensDidChange()
        XCTAssertEqual(built, 2)
        service.handlePointer(isUp: false, at: NSPoint(x: 950, y: 60))
        service.handlePointer(isUp: true, at: NSPoint(x: 950, y: 60))
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(service.isLocked)
    }

    @MainActor
    func testLockServiceIsReleasedAfterUse() {
        weak var released: KeyboardLockService?
        autoreleasepool {
            let service = Self.lockService(button: { .zero }, screens: { [] }, restore: {})
            service.activate()
            service.deactivate()
            released = service
        }
        XCTAssertNil(released)
    }

    @MainActor
    private static func lockService(button: @escaping () -> NSRect, screens: @escaping () -> [NSRect],
                                    restore: @escaping () -> Void) -> KeyboardLockService {
        KeyboardLockService(environment: .init(
            createEventTap: { _, _, _ in nil },
            installTap: { _ in nil },
            removeTap: { _, _ in },
            addLocalMonitor: { _ in NSObject() },
            removeLocalMonitor: { _ in },
            showOverlays: { _ in ([], button(), .zero, nil) },
            getPresentationOptions: { [] },
            setPresentationOptions: { _ in },
            activateApp: {},
            openAccessibilitySettings: {},
            restorePreviousApp: restore,
            screenFrames: screens
        ))
    }
}
