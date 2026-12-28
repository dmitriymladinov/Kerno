import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt

// MARK: - Built-In Display Brightness Controller (DisplayServices.framework)

public enum BuiltInDisplayBrightness {
    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let displayServices = SystemLibrary(
        path: "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    )
    private static let getFn: GetBrightnessFn? = displayServices.function("DisplayServicesGetBrightness")
    private static let setFn: SetBrightnessFn? = displayServices.function("DisplayServicesSetBrightness")

    public static func builtInDisplayID() -> CGDirectDisplayID {
        var total: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &total)
        var displays = Array(repeating: kCGNullDirectDisplay, count: Int(total))
        CGGetActiveDisplayList(total, &displays, &total)
        return displays.first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
    }

    public static func current() -> Float? {
        guard let getFn else { return nil }
        var value: Float = -1
        let status = getFn(builtInDisplayID(), &value)
        guard status == 0, value.isFinite else { return nil }
        return min(1.0, max(0.0, value))
    }

    @discardableResult
    public static func set(_ level: Float) -> Bool {
        guard let setFn else { return false }
        let clamped = min(1.0, max(0.0, level))
        return setFn(builtInDisplayID(), clamped) == 0
    }
}

// MARK: - MacBook Hardware Lid Sensor (`IOPMrootDomain` -> `AppleClamshellState`)

@MainActor
public final class ClamshellLidMonitor {
    private var notifyPort: IONotificationPortRef?
    private var runLoopSource: CFRunLoopSource?
    private var notificationObject: io_object_t = 0
    private var fallbackTimer: Timer?
    private nonisolated(unsafe) var systemObservers: [NSObjectProtocol] = []
    private var lastClosed: Bool?
    private var onStateChange: ((Bool) -> Void)?

    public init() {}

    /// Reads the live MacBook lid sensor (`true` = lid closed, `false` = lid open, `nil` = desktop Mac without lid).
    public nonisolated static func isLidClosed() -> Bool? {
        RegistryNode.first(ofClass: "IOPMrootDomain")?.value("AppleClamshellState")
    }

    public func start(onChange: @escaping (Bool) -> Void) {
        stop()
        self.onStateChange = onChange
        self.lastClosed = Self.isLidClosed()

        // Subscribe to instant IOKit interest notifications on IOPMrootDomain
        if let powerRoot = RegistryNode.first(ofClass: "IOPMrootDomain") {
            if let port = IONotificationPortCreate(kIOMainPortDefault) {
                let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

                var notif: io_object_t = 0
                let refCon = Unmanaged.passUnretained(self).toOpaque()
                let status = powerRoot.use { root in
                    IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, _, _ in
                        guard let context else { return }
                        let monitor = Unmanaged<ClamshellLidMonitor>.fromOpaque(context).takeUnretainedValue()
                        MainActor.assumeIsolated { monitor.pollAndNotify() }
                    }, refCon, &notif)
                }
                if status == KERN_SUCCESS {
                    self.notifyPort = port
                    self.runLoopSource = source
                    self.notificationObject = notif
                } else {
                    CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
                    IONotificationPortDestroy(port)
                }
            }
        }

        // Subscribe to wake & display-reconfiguration events as zero-wakeup backup triggers
        let wnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            systemObservers.append(
                wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.pollAndNotify() }
                }
            )
        }
        systemObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollAndNotify() }
            }
        )

        // Pure event-driven when IOKit IOPMrootDomain interest notification succeeds (0 polling timers!);
        // only fall back to a timer if IOKit registration failed.
        if notificationObject == 0 {
            let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pollAndNotify()
                }
            }
            timer.tolerance = 0.6
            RunLoop.main.add(timer, forMode: .common)
            self.fallbackTimer = timer
        }

        if let closed = lastClosed, closed {
            onChange(true)
        }
    }

    public func stop() {
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        let wnc = NSWorkspace.shared.notificationCenter
        for obs in systemObservers {
            wnc.removeObserver(obs)
            NotificationCenter.default.removeObserver(obs)
        }
        systemObservers.removeAll()
        if notificationObject != 0 {
            IOObjectRelease(notificationObject)
            notificationObject = 0
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let port = notifyPort {
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
        onStateChange = nil
        lastClosed = nil
    }

    private func pollAndNotify() {
        guard let closed = Self.isLidClosed() else { return }
        if lastClosed != closed {
            lastClosed = closed
            onStateChange?(closed)
        }
    }
}

// MARK: - Keep Awake & Closed-Lid Mode Service

/// Manages Keep Awake (IOKit power assertions) and Closed-Lid Mode (`pmset -a disablesleep 1/0` + lid-triggered auto-dim/restore brightness).
@MainActor
public final class PowerStayAwakeService: ObservableObject {
    public static let shared = PowerStayAwakeService()

    private static let savedBrightnessKey = "kerno.closedLidSavedBrightness"
    private static let managedSleepKey = "kerno.closedLidManagedByApp"

    @Published public private(set) var keepAwakeActive = false
    @Published public private(set) var closedLidActive = false
    @Published public private(set) var closedLidBusy = false

    private var displayAssertion: IOPMAssertionID = 0
    private var systemAssertion: IOPMAssertionID = 0
    /// Kept on disk, so a crash cannot leave the Mac unable to sleep: the next clean quit still undoes it.
    private var managedSleepDisable: Bool {
        get { UserDefaults.standard.bool(forKey: Self.managedSleepKey) }
        set {
            if newValue {
                UserDefaults.standard.set(true, forKey: Self.managedSleepKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.managedSleepKey)
            }
        }
    }
    private var savedBrightness: Float?
    private var dimmedByLidClose = false
    private let lidMonitor = ClamshellLidMonitor()

    private init() {
        if UserDefaults.standard.object(forKey: Self.savedBrightnessKey) != nil {
            savedBrightness = UserDefaults.standard.float(forKey: Self.savedBrightnessKey)
        }
        refreshClosedLidState()
    }

    // MARK: - Keep Awake (Prevent Display & System Idle Sleep — No Password Needed)

    public func toggleKeepAwake() {
        if keepAwakeActive {
            disableKeepAwake()
        } else {
            enableKeepAwake()
        }
    }

    public func enableKeepAwake() {
        guard !keepAwakeActive else { return }
        acquireAssertions()
        keepAwakeActive = (displayAssertion != 0 || systemAssertion != 0)
    }

    public func disableKeepAwake() {
        keepAwakeActive = false
        if !closedLidActive {
            releaseAssertions()
        }
    }

    // MARK: - Closed-Lid Mode (One-Time Auth + Lid-Triggered Brightness Dim / Restore)

    public func toggleClosedLid() {
        guard !closedLidBusy else { return }
        let target = !closedLidActive
        closedLidBusy = true

        Task.detached(priority: .userInitiated) {
            let ok = Self.applyDisableSleep(target)
            let actual = Self.readSleepDisabled()
            await MainActor.run {
                let svc = PowerStayAwakeService.shared
                svc.closedLidBusy = false
                if ok || actual == target {
                    svc.closedLidActive = target
                    svc.managedSleepDisable = target
                    if target {
                        svc.acquireAssertions()
                        svc.startLidBrightnessWatcher()
                    } else {
                        svc.stopLidBrightnessWatcher(restoreIfDimmed: true)
                        if !svc.keepAwakeActive {
                            svc.releaseAssertions()
                        }
                    }
                } else {
                    svc.closedLidActive = actual
                }
            }
        }
    }

    public func refreshClosedLidState() {
        Task.detached(priority: .utility) {
            let disabled = Self.readSleepDisabled()
            await MainActor.run {
                let svc = PowerStayAwakeService.shared
                // A toggle that started meanwhile knows the newer state.
                guard !svc.closedLidBusy else { return }
                svc.closedLidActive = disabled
                if disabled {
                    if svc.managedSleepDisable { svc.acquireAssertions() }
                    svc.startLidBrightnessWatcher()
                } else {
                    svc.managedSleepDisable = false
                    // Recover display brightness if a prior crash/reboot left the screen dimmed to 0%
                    if let saved = svc.savedBrightness {
                        if let current = BuiltInDisplayBrightness.current(), current <= 0.02 {
                            BuiltInDisplayBrightness.set(saved)
                        }
                        svc.savedBrightness = nil
                        UserDefaults.standard.removeObject(forKey: Self.savedBrightnessKey)
                    }
                    svc.stopLidBrightnessWatcher(restoreIfDimmed: false)
                }
            }
        }
    }

    /// Cleanly stops lid monitoring, restores display brightness if dimmed, releases assertions, and re-enables sleep if we enabled closed-lid mode.
    public func shutdown() {
        keepAwakeActive = false
        stopLidBrightnessWatcher(restoreIfDimmed: true)
        releaseAssertions()
        if managedSleepDisable {
            closedLidActive = false
            if Self.runPasswordlessPmset(value: "0") { managedSleepDisable = false }
        }
    }

    // MARK: - Lid-Triggered Built-In Display Brightness Dim & Restore

    private func startLidBrightnessWatcher() {
        lidMonitor.start { [weak self] isClosed in
            Task { @MainActor in
                self?.handleLidStateChanged(isClosed: isClosed)
            }
        }
    }

    private func stopLidBrightnessWatcher(restoreIfDimmed: Bool) {
        lidMonitor.stop()
        if restoreIfDimmed && (dimmedByLidClose || savedBrightness != nil) {
            restoreDisplayBrightness()
        }
        dimmedByLidClose = false
    }

    private func handleLidStateChanged(isClosed: Bool) {
        guard closedLidActive else { return }
        if isClosed {
            dimDisplayOnLidClose()
        } else {
            restoreDisplayBrightness()
        }
    }

    private func dimDisplayOnLidClose() {
        if savedBrightness == nil {
            if let current = BuiltInDisplayBrightness.current(), current > 0.01 {
                savedBrightness = current
                UserDefaults.standard.set(current, forKey: Self.savedBrightnessKey)
            }
        }
        dimmedByLidClose = true
        BuiltInDisplayBrightness.set(0.0)
    }

    private func restoreDisplayBrightness() {
        if let saved = savedBrightness {
            BuiltInDisplayBrightness.set(saved)
        } else if dimmedByLidClose, let current = BuiltInDisplayBrightness.current(), current <= 0.01 {
            BuiltInDisplayBrightness.set(0.5)
        }
        dimmedByLidClose = false
        savedBrightness = nil
        UserDefaults.standard.removeObject(forKey: Self.savedBrightnessKey)
    }

    // MARK: - IOKit Assertions

    private func acquireAssertions() {
        if displayAssertion == 0 {
            var id: IOPMAssertionID = 0
            let res = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Kerno Keep Awake" as CFString,
                &id
            )
            if res == kIOReturnSuccess { displayAssertion = id }
        }
        if systemAssertion == 0 {
            var id: IOPMAssertionID = 0
            let res = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Kerno Keep System Awake" as CFString,
                &id
            )
            if res == kIOReturnSuccess { systemAssertion = id }
        }
    }

    private func releaseAssertions() {
        if displayAssertion != 0 {
            IOPMAssertionRelease(displayAssertion)
            displayAssertion = 0
        }
        if systemAssertion != 0 {
            IOPMAssertionRelease(systemAssertion)
            systemAssertion = 0
        }
    }

    // MARK: - pmset & One-Time Minimal Sudoers Setup

    public nonisolated static func sudoersRuleLine(for username: String) -> String? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard !username.isEmpty,
              username.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return nil
        }
        return "\(username) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
    }

    private nonisolated static func readSleepDisabled() -> Bool {
        // Fast zero-spawn IOKit read on IOPMrootDomain first
        if let disabled = RegistryNode.first(ofClass: "IOPMrootDomain")?.value("SleepDisabled", as: NSNumber.self) {
            return disabled.boolValue
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        defer {
            if p.isRunning { p.terminate() }
            p.waitUntilExit()
        }
        try? pipe.fileHandleForWriting.close()
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        let out = String(decoding: data, as: UTF8.self)
        for line in out.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("SleepDisabled") {
                return trimmed.hasSuffix("1")
            }
        }
        return false
    }

    private nonisolated static func applyDisableSleep(_ disable: Bool) -> Bool {
        let val = disable ? "1" : "0"
        if runPasswordlessPmset(value: val) { return true }

        // One-time administrator authorization: installs a strictly-scoped two-command sudoers rule
        // (validated with visudo -cf) so toggling Closed-Lid Mode never asks for a password again.
        let shellCmd: String
        if let rule = sudoersRuleLine(for: NSUserName()) {
            shellCmd = """
            tmp=$(/usr/bin/mktemp /tmp/kerno-pmset.XXXXXX) && \
            printf '%s\\n' '\(rule)' > "$tmp" && \
            /bin/chmod 440 "$tmp" && \
            /usr/sbin/visudo -cf "$tmp" >/dev/null 2>&1 && \
            /usr/sbin/chown root:wheel "$tmp" && \
            /bin/mv -f "$tmp" /etc/sudoers.d/kerno-pmset; \
            /bin/rm -f "$tmp"; \
            /usr/bin/pmset -a disablesleep \(val)
            """
        } else {
            shellCmd = "/usr/bin/pmset -a disablesleep \(val)"
        }

        let escaped = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    private nonisolated static func runPasswordlessPmset(value: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", value]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }
}
