import AppKit
import Darwin
import Foundation
import IOKit
import NVMeSMARTBridge
import os

// MARK: - Telemetry Snapshot Models

public struct TopProcessSample: Identifiable, @unchecked Sendable {
    public let id: pid_t
    public let name: String
    public let cpuPercent: Double
    public let gpuPercent: Double
    public let memoryBytes: Int64
    public let icon: NSImage?
    public let runningApp: NSRunningApplication?
}

public struct BluetoothBatteryDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let batteryPercent: Int
    public let symbolName: String
}

public struct VolumeInfo: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let url: URL
    public let totalBytes: Int64
    public let availableBytes: Int64
    public let purgeableBytes: Int64
    public let fileSystem: String
    public let isEjectable: Bool
    public let isRoot: Bool

    public var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
    public var usedFraction: Double { totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0 }
}

public struct DiskHardwareInfo: Equatable, Sendable {
    public let modelName: String
    public let mediumType: String
    public let firmwareRevision: String
    public let isEncrypted: Bool
    public let sessionReadBytes: Int64
    public let sessionWriteBytes: Int64
    public let readOperations: UInt64
    public let writeOperations: UInt64
    public let ioErrors: UInt64
}

public struct DiskSMARTInfo: Equatable, Sendable {
    public let modelName: String
    public let isHealthy: Bool
    public let healthPercent: Int
    public let availableSparePercent: Int
    public let temperatureC: Int?
    public let totalReadBytes: Int64
    public let totalWrittenBytes: Int64
    public let powerCycles: UInt64
    public let powerOnHours: UInt64
    public let unsafeShutdowns: UInt64
    public let mediaErrors: UInt64
}

public enum MemoryStrain: Int, Equatable, Sendable {
    case normal = 1
    case warning = 2
    case critical = 4

    public var label: String {
        switch self {
        case .normal: return AppStrings.t("Норма", "Normal")
        case .warning: return AppStrings.t("Умеренная", "Moderate")
        case .critical: return AppStrings.t("Высокая", "High")
        }
    }
}

public struct SystemSnapshot: Sendable {
    public var cpuModel: String = ""
    public var cpuTotalPercent: Double = 0
    public var coreLoads: [Double] = []
    public var gpuPercent: Double?
    public var gpuMemoryBytes: Int64?

    // Detailed memory breakdown
    public var memoryTotalBytes: Int64 = 0
    public var memoryUsedBytes: Int64 = 0
    public var memoryAppBytes: Int64 = 0
    public var memoryWiredBytes: Int64 = 0
    public var memoryCompressedBytes: Int64 = 0
    public var memoryCachedBytes: Int64 = 0
    public var memorySwapUsedBytes: Int64 = 0
    public var memorySwapTotalBytes: Int64 = 0
    public var memoryPressure: MemoryStrain = .normal

    public var socTempC: Double?
    public var uptimeSeconds: TimeInterval = 0

    // Detailed disk, hardware I/O & SMART
    public var diskReadBytesPerSec: Double = 0
    public var diskWriteBytesPerSec: Double = 0
    public var volumes: [VolumeInfo] = []
    public var diskHardware: DiskHardwareInfo?
    public var diskSMART: DiskSMARTInfo?

    public var bluetoothDevices: [BluetoothBatteryDevice] = []
    public var topCPUApps: [TopProcessSample] = []
    public var topGPUApps: [TopProcessSample] = []
    public var topMemoryApps: [TopProcessSample] = []

    /// Returns true only when at least one user-visible metric changed, preventing idle
    /// SwiftUI & Liquid Glass re-composites when the Mac is quiet.
    public func hasVisibleChange(comparedTo other: SystemSnapshot) -> Bool {
        if cpuModel != other.cpuModel { return true }
        if Int(cpuTotalPercent.rounded()) != Int(other.cpuTotalPercent.rounded()) { return true }
        if gpuPercent.map({ Int($0.rounded()) }) != other.gpuPercent.map({ Int($0.rounded()) }) { return true }
        if gpuMemoryBytes.map({ $0 / (2 * 1024 * 1024) }) != other.gpuMemoryBytes.map({ $0 / (2 * 1024 * 1024) }) { return true }
        if socTempC.map({ Int($0.rounded()) }) != other.socTempC.map({ Int($0.rounded()) }) { return true }
        if Int(uptimeSeconds / 60.0) != Int(other.uptimeSeconds / 60.0) { return true }

        let memStep: Int64 = 10 * 1024 * 1024
        if memoryTotalBytes != other.memoryTotalBytes { return true }
        if (memoryUsedBytes / memStep) != (other.memoryUsedBytes / memStep) { return true }
        if (memoryAppBytes / memStep) != (other.memoryAppBytes / memStep) { return true }
        if (memoryWiredBytes / memStep) != (other.memoryWiredBytes / memStep) { return true }
        if (memoryCompressedBytes / memStep) != (other.memoryCompressedBytes / memStep) { return true }
        if (memoryCachedBytes / memStep) != (other.memoryCachedBytes / memStep) { return true }
        if (memorySwapUsedBytes / (2 * 1024 * 1024)) != (other.memorySwapUsedBytes / (2 * 1024 * 1024)) { return true }
        if memoryPressure != other.memoryPressure { return true }

        if coreLoads.count != other.coreLoads.count { return true }
        for i in coreLoads.indices {
            if Int((coreLoads[i] / 5.0).rounded()) != Int((other.coreLoads[i] / 5.0).rounded()) { return true }
        }

        let cpuPrefix = topCPUApps.prefix(2)
        let otherCPUPrefix = other.topCPUApps.prefix(2)
        if cpuPrefix.count != otherCPUPrefix.count { return true }
        for (a, b) in zip(cpuPrefix, otherCPUPrefix) {
            if a.id != b.id || Int((a.cpuPercent * 10.0).rounded()) != Int((b.cpuPercent * 10.0).rounded()) { return true }
        }

        let gpuPrefix = topGPUApps.prefix(2)
        let otherGPUPrefix = other.topGPUApps.prefix(2)
        if gpuPrefix.count != otherGPUPrefix.count { return true }
        for (a, b) in zip(gpuPrefix, otherGPUPrefix) {
            if a.id != b.id || Int((a.gpuPercent * 10.0).rounded()) != Int((b.gpuPercent * 10.0).rounded()) { return true }
        }

        let memPrefix = topMemoryApps.prefix(4)
        let otherMemPrefix = other.topMemoryApps.prefix(4)
        if memPrefix.count != otherMemPrefix.count { return true }
        for (a, b) in zip(memPrefix, otherMemPrefix) {
            if a.id != b.id || (a.memoryBytes / memStep) != (b.memoryBytes / memStep) { return true }
        }

        if Int(diskReadBytesPerSec / 1024.0) != Int(other.diskReadBytesPerSec / 1024.0) { return true }
        if Int(diskWriteBytesPerSec / 1024.0) != Int(other.diskWriteBytesPerSec / 1024.0) { return true }
        if volumes != other.volumes || diskHardware != other.diskHardware || diskSMART != other.diskSMART { return true }
        if bluetoothDevices != other.bluetoothDevices { return true }
        return false
    }
}

// MARK: - Thermal Sensor Bridge (Apple Silicon IOHID)

private enum AppleThermalProbe {
    // CoreFoundation Create/Copy C functions return +1 retained references; declare as Unmanaged
    // and call takeRetainedValue() so ARC releases every client, service list, property, and event.
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchFn = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyPropFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double

    private static let ioKit = SystemLibrary(path: "/System/Library/Frameworks/IOKit.framework/IOKit")
    private static let createFn: CreateFn? = ioKit.function("IOHIDEventSystemClientCreate")
    private static let setMatchFn: SetMatchFn? = ioKit.function("IOHIDEventSystemClientSetMatching")
    private static let copyServicesFn: CopyServicesFn? = ioKit.function("IOHIDEventSystemClientCopyServices")
    private static let copyPropFn: CopyPropFn? = ioKit.function("IOHIDServiceClientCopyProperty")
    private static let copyEventFn: CopyEventFn? = ioKit.function("IOHIDServiceClientCopyEvent")
    private static let getFloatFn: GetFloatFn? = ioKit.function("IOHIDEventGetFloatValue")

    private struct CachedClient: @unchecked Sendable {
        var client: CFTypeRef?
        var dieServices: [CFTypeRef] = []
    }
    private static let clientLock = OSAllocatedUnfairLock<CachedClient>(initialState: CachedClient())

    static func readSoCTemperature() -> Double? {
        guard let createFn, let setMatchFn, let copyServicesFn, let copyPropFn, let copyEventFn, let getFloatFn else {
            return nil
        }
        return clientLock.withLock { state -> Double? in
            if state.client == nil || state.dieServices.isEmpty {
                guard let created = createFn(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
                let matching: [String: Any] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]
                setMatchFn(created, matching as CFDictionary)
                guard let servicesArray = copyServicesFn(created)?.takeRetainedValue() else { return nil }
                let allServices = servicesArray as [CFTypeRef]
                var filtered: [CFTypeRef] = []
                for service in allServices {
                    let prop = copyPropFn(service, "Product" as CFString)?.takeRetainedValue()
                    let lower = ((prop as? String) ?? "").lowercased()
                    if lower.contains("tcal") { continue }
                    if lower.contains("tdie") || lower.contains("soc") || lower.contains("cpu") {
                        filtered.append(service)
                    }
                }
                state.client = created
                state.dieServices = filtered
            }
            guard !state.dieServices.isEmpty else { return nil }

            var dieReadings: [Double] = []
            dieReadings.reserveCapacity(state.dieServices.count)
            let tempEventType: Int64 = 15

            for service in state.dieServices {
                guard let ev = copyEventFn(service, tempEventType, 0, 0)?.takeRetainedValue() else { continue }
                let val = getFloatFn(ev, Int32(tempEventType) << 16)
                guard val.isFinite, val > 10.0, val < 120.0 else { continue }
                dieReadings.append(val)
            }

            if dieReadings.isEmpty {
                // Force sensor rediscovery on next cycle if cached handles went stale
                state.client = nil
                state.dieServices = []
                return nil
            }
            return dieReadings.reduce(0, +) / Double(dieReadings.count)
        }
    }
}

// MARK: - Telemetry Smoothing & Ranking Helpers (Unit-Tested)

public enum TelemetrySmoothing {
    /// Exponential moving average that eliminates abrupt jitter while staying responsive,
    /// snapping tiny near-zero decay tails to 0 so idle displays stop updating cleanly.
    public nonisolated static func ema(previous: Double?, current: Double, alpha: Double) -> Double {
        guard let previous, previous.isFinite else { return current }
        let a = min(1.0, max(0.05, alpha))
        let next = previous + (current - previous) * a
        return (current == 0 && next < 0.05) ? 0 : next
    }

    /// Activity Monitor parity memory formula: accounts for Apple Silicon SoC/GPU/framebuffer RAM
    /// outside `vm.pages` by computing `total - freeExcludingSpeculative - cached` (clamped at least
    /// to `app + wired + compressed`).
    public nonisolated static func computeActivityMonitorUsedBytes(
        totalBytes: Int64,
        appBytes: Int64,
        wiredBytes: Int64,
        compressedBytes: Int64,
        cachedBytes: Int64,
        freeExcludingSpeculativeBytes: Int64
    ) -> Int64 {
        let floorUsed = max(0, appBytes) + max(0, wiredBytes) + max(0, compressedBytes)
        let physicalUsed = max(0, totalBytes - max(0, freeExcludingSpeculativeBytes) - max(0, cachedBytes))
        return min(totalBytes, max(floorUsed, physicalUsed))
    }

    /// Strict weak ordering by displayed tenths (e.g. 0.3% strictly beats 0.2%), never inverting formatted values.
    public nonisolated static func rankByMetric(
        lhsMetric: Double,
        rhsMetric: Double,
        lhsTieBytes: Int64,
        rhsTieBytes: Int64,
        lhsName: String,
        rhsName: String
    ) -> Bool {
        let lTenths = Int((lhsMetric * 10.0).rounded())
        let rTenths = Int((rhsMetric * 10.0).rounded())
        if lTenths != rTenths { return lTenths > rTenths }
        if lhsMetric != rhsMetric { return lhsMetric > rhsMetric }
        if lhsTieBytes != rhsTieBytes { return lhsTieBytes > rhsTieBytes }
        return lhsName.localizedCaseInsensitiveCompare(rhsName) == .orderedAscending
    }
}

// MARK: - GPU Figure

/// Decides which GPU figure to show. The three latest readings vote and the middle one wins, so a
/// lone burst never reaches the screen. The figure moves faster the more fresh readings there are.
public struct GPULoadFilter: Sendable {
    private static let voters = 3
    private static let freshness: TimeInterval = 12

    private var readings: [(percent: Double, time: TimeInterval)] = []
    private var shown: Double?

    public init() {}

    public mutating func add(_ percent: Double, at time: TimeInterval) -> Double {
        readings.removeAll { time - $0.time > Self.freshness }
        readings.append((percent.isFinite ? min(max(percent, 0), 100) : 0, time))
        readings = readings.suffix(Self.voters)

        // Of two readings the lower one counts: the higher may be a burst.
        let winner = readings.map(\.percent).sorted()[(readings.count - 1) / 2]
        let speed = Double(readings.count) / Double(Self.voters + 1)
        let moved = shown.map { $0 + (winner - $0) * speed } ?? winner
        let figure = abs(winner - moved) < 0.1 ? winner : moved
        shown = figure
        return figure
    }
}

// MARK: - Hardware Telemetry Engine

public enum TelemetryMode: Equatable, Sendable {
    case off
    case system
    case disk
}

private struct RunningAppMeta: @unchecked Sendable {
    let pid: pid_t
    let name: String
    let bundlePath: String?
    let runningApp: NSRunningApplication
}

private struct RawProcessRanking: Sendable {
    let pid: pid_t
    let name: String
    let cpuPercent: Double
    let gpuPercent: Double
    let memoryBytes: Int64
}

@MainActor
public final class TelemetryEngine: ObservableObject {
    public static let shared = TelemetryEngine()

    @Published public private(set) var snapshot = SystemSnapshot()

    private var mode: TelemetryMode = .off
    private var timer: Timer?
    private var freshSampleWork: DispatchWorkItem?
    private var countersRestart: (work: DispatchWorkItem, time: TimeInterval, cpuToo: Bool)?
    private var prevCoreTicks: [(user: UInt32, sys: UInt32, idle: UInt32, nice: UInt32)] = []
    private var prevDiskCounters: (read: UInt64, write: UInt64, time: TimeInterval)?
    private var prevGPUSample: (time: TimeInterval, perPid: [pid_t: Double])?
    private var prevProcCPUSample: (time: TimeInterval, perPid: [pid_t: UInt64])?
    private var smoothedCPUTotal: Double?
    private var smoothedCoreLoads: [Double] = []
    private var gpuFilter = GPULoadFilter()
    private var smoothedSoCTemp: Double?
    private var smoothedAppCPU: [pid_t: Double] = [:]
    private var smoothedAppGPU: [pid_t: Double] = [:]
    private var lastSystemSampleTime: TimeInterval = -.infinity
    private var cachedDiskStatic: (model: String, medium: String, firmware: String, encrypted: Bool)?
    private var lastVolumesRefresh: TimeInterval = -.infinity
    private var lastSMARTRefresh: TimeInterval = -.infinity
    private var lastBluetoothRefresh: TimeInterval = -.infinity
    private var lastThermalRefresh: TimeInterval = -.infinity
    private var lastProcessRefresh: TimeInterval = -.infinity
    private var appIconCache: [pid_t: NSImage] = [:]
    private var isCollecting = false
    private nonisolated(unsafe) var mountObservers: [NSObjectProtocol] = []

    private let cpuBrand: String = {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "Apple Silicon" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        return String(cString: buf)
    }()

    private init() {
        snapshot.cpuModel = cpuBrand
        snapshot.memoryTotalBytes = Int64(ProcessInfo.processInfo.physicalMemory)
        prevCoreTicks = Self.readCPU(previous: []).ticks
        prevGPUSample = (ProcessInfo.processInfo.systemUptime, Self.readGPUWork().perPid)

        let wnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            mountObservers.append(
                wnc.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        let engine = TelemetryEngine.shared
                        engine.lastVolumesRefresh = -.infinity
                        if engine.mode == .disk {
                            engine.sampleForCurrentMode(forceSlowDisk: true)
                        }
                    }
                }
            )
        }
    }

    /// Kerno's own animations load the GPU too. Call this before one starts: the GPU is not read
    /// until it ends, and counting then starts afresh, so that work is not blamed on other apps.
    public func animationWillRun(for duration: TimeInterval) {
        restartCounters(after: duration, cpuToo: false)
    }

    /// Overlapping requests become one: it runs when the last animation ends.
    private func restartCounters(after delay: TimeInterval, cpuToo: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let time = max(now + delay, countersRestart?.time ?? 0)
        let withCPU = cpuToo || countersRestart?.cpuToo == true
        countersRestart?.work.cancel()
        let work = DispatchWorkItem {
            Task.detached(priority: .utility) {
                let ticks = withCPU ? Self.readCPU(previous: []).ticks : nil
                let gpu = (ProcessInfo.processInfo.systemUptime, Self.readGPUWork().perPid)
                await MainActor.run {
                    let engine = TelemetryEngine.shared
                    // A newer animation or a closed panel makes this start point useless.
                    guard engine.countersRestart?.time == time else { return }
                    if let ticks { engine.prevCoreTicks = ticks }
                    engine.prevGPUSample = gpu
                    engine.countersRestart = nil
                }
            }
        }
        countersRestart = (work, time, withCPU)
        DispatchQueue.main.asyncAfter(deadline: .now() + (time - now), execute: work)
    }

    public func setPanelVisible(_ visible: Bool) {
        setMode(visible ? .system : .off)
    }

    public func setMode(_ nextMode: TelemetryMode) {
        guard nextMode != mode || (nextMode != .off && timer == nil) else { return }
        mode = nextMode
        timer?.invalidate()
        timer = nil
        freshSampleWork?.cancel()
        freshSampleWork = nil
        countersRestart?.work.cancel()
        countersRestart = nil
        guard nextMode != .off else { return }

        let now = ProcessInfo.processInfo.systemUptime
        if nextMode == .system {
            if (now - lastSystemSampleTime) > 4.0 {
                // Opening must stay smooth, so nothing heavy runs with it: once the panel has
                // appeared the counters start afresh, and the first full reading follows later.
                lastProcessRefresh = now - 1.0
                restartCounters(after: 0.45, cpuToo: true)

                let firstLive = DispatchWorkItem { [weak self] in
                    guard let self, self.mode == .system else { return }
                    self.sampleForCurrentMode(forceSlowDisk: false)
                    self.startPeriodicTimer(interval: 2.5, tolerance: 0.35)
                }
                freshSampleWork = firstLive
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.95, execute: firstLive)
                return
            }
            animationWillRun(for: 0.9)
            sampleForCurrentMode(forceSlowDisk: false)
            startPeriodicTimer(interval: 2.5, tolerance: 0.35)
            return
        }

        sampleForCurrentMode(forceSlowDisk: nextMode == .disk)
        startPeriodicTimer(interval: 2.0, tolerance: 0.30)
    }

    private func startPeriodicTimer(interval: TimeInterval, tolerance: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated {
                TelemetryEngine.shared.sampleForCurrentMode(forceSlowDisk: false)
            }
        }
        t.tolerance = tolerance
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Unmounting can take several seconds, so it must not run on the main thread.
    public func ejectVolume(_ volume: VolumeInfo, completion: @escaping @MainActor (Bool) -> Void) {
        FileManager.default.unmountVolume(at: volume.url, options: [.allPartitionsAndEjectDisk, .withoutUI]) { error in
            let ejected = error == nil
            Task { @MainActor in
                let engine = TelemetryEngine.shared
                if ejected {
                    engine.lastVolumesRefresh = -.infinity
                    engine.sampleForCurrentMode(forceSlowDisk: true)
                }
                completion(ejected)
            }
        }
    }

    /// Snapshot running GUI apps strictly on MainActor so background tasks never touch AppKit.
    private func captureRunningAppsMeta() -> [RunningAppMeta] {
        let ownBundle = Bundle.main.bundleIdentifier
        let running = NSWorkspace.shared.runningApplications
        var result: [RunningAppMeta] = []
        result.reserveCapacity(running.count)
        for app in running where !app.isTerminated && app.activationPolicy == .regular && app.bundleIdentifier != ownBundle {
            result.append(RunningAppMeta(
                pid: app.processIdentifier,
                name: app.localizedName ?? "App",
                bundlePath: app.bundleURL?.standardizedFileURL.path,
                runningApp: app
            ))
        }
        return result
    }

    private func cachedIcon(for app: NSRunningApplication) -> NSImage? {
        let pid = app.processIdentifier
        if let hit = appIconCache[pid] { return hit }
        guard let src = app.icon?.copy() as? NSImage else { return nil }
        src.size = NSSize(width: 24, height: 24)
        appIconCache[pid] = src
        return src
    }

    private func hydrateSamples(_ raw: [RawProcessRanking], byPID: [pid_t: NSRunningApplication]) -> [TopProcessSample] {
        raw.map { entry in
            let app = byPID[entry.pid]
            let icon = app.flatMap { cachedIcon(for: $0) }
            return TopProcessSample(
                id: entry.pid,
                name: entry.name,
                cpuPercent: entry.cpuPercent,
                gpuPercent: entry.gpuPercent,
                memoryBytes: entry.memoryBytes,
                icon: icon,
                runningApp: app
            )
        }
    }

    private func pruneIconCache(keeping activePIDs: Set<pid_t>) {
        if appIconCache.count > activePIDs.count + 8 {
            appIconCache = appIconCache.filter { activePIDs.contains($0.key) }
        }
    }

    /// Full one-shot sample (used at initial warmup and in tests).
    public func sampleNow(includeProcesses: Bool) {
        sampleInternal(collectSystem: true, collectDisk: true, includeProcesses: includeProcesses, forceSlowDisk: true)
    }

    private func sampleForCurrentMode(forceSlowDisk: Bool) {
        switch mode {
        case .off:
            return
        case .system:
            sampleInternal(collectSystem: true, collectDisk: false, includeProcesses: true, forceSlowDisk: false)
        case .disk:
            sampleInternal(collectSystem: false, collectDisk: true, includeProcesses: false, forceSlowDisk: forceSlowDisk)
        }
    }

    private func sampleInternal(
        collectSystem: Bool,
        collectDisk: Bool,
        includeProcesses: Bool,
        forceSlowDisk: Bool
    ) {
        guard !isCollecting else { return }
        isCollecting = true

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let shouldReadVolumes = collectDisk && (forceSlowDisk || snapshot.volumes.isEmpty || (nowUptime - lastVolumesRefresh) >= 15.0)
        let shouldReadSMART = collectDisk && (forceSlowDisk || (nowUptime - lastSMARTRefresh) >= 15.0)
        let shouldReadBT = collectSystem && (forceSlowDisk || (nowUptime - lastBluetoothRefresh) >= 15.0)
        let shouldReadThermal = collectSystem && (forceSlowDisk || snapshot.socTempC == nil || (nowUptime - lastThermalRefresh) >= 10.0)
        let shouldReadGPU = collectSystem && (forceSlowDisk || countersRestart == nil)
        let shouldReadProcesses = collectSystem && includeProcesses && (forceSlowDisk || snapshot.topCPUApps.isEmpty || (nowUptime - lastProcessRefresh) >= 4.5)

        let prevTicks = prevCoreTicks
        let prevDisk = prevDiskCounters
        let prevGPU = prevGPUSample
        let prevProcCPU = prevProcCPUSample
        let existingDiskStatic = cachedDiskStatic
        let runningMeta = shouldReadProcesses ? captureRunningAppsMeta() : []
        // Quitting apps can briefly report the same (or an invalid) pid, so never assume keys are unique.
        let appByPID = Dictionary(
            runningMeta.lazy.filter { $0.pid > 0 }.map { ($0.pid, $0.runningApp) },
            uniquingKeysWith: { first, _ in first }
        )
        let brand = cpuBrand

        Task.detached(priority: .utility) {
            let cpu = collectSystem ? Self.readCPU(previous: prevTicks) : nil
            let mem = collectSystem ? Self.readMemoryDetailed() : nil
            let socTemp = shouldReadThermal ? AppleThermalProbe.readSoCTemperature() : nil
            let uptime = collectSystem ? Self.readUptime() : nil
            let bt = shouldReadBT ? Self.readBluetoothBatteries() : nil

            let ownerResolver: ProcessOwnerResolver? = shouldReadProcesses
                ? ProcessOwnerResolver(apps: runningMeta)
                : nil
            let procRank = shouldReadProcesses
                ? Self.readNativeProcessLists(previous: prevProcCPU, apps: runningMeta, resolver: ownerResolver!)
                : nil
            let gpuCombined = shouldReadGPU
                ? Self.readGPUUtilizationAndTopApps(
                    previous: prevGPU,
                    resolver: ownerResolver,
                    memByApp: procRank?.memByApp ?? [:]
                )
                : nil

            let disk = collectDisk ? Self.readDiskThroughputAndTotals(previous: prevDisk) : nil
            let volumes = shouldReadVolumes ? Self.readVolumes() : nil
            let diskStatic = (collectDisk && existingDiskStatic == nil) ? Self.readDiskHardwareStatic() : existingDiskStatic
            let hw: DiskHardwareInfo? = {
                guard let disk, let st = diskStatic else { return nil }
                return DiskHardwareInfo(
                    modelName: st.model,
                    mediumType: st.medium,
                    firmwareRevision: st.firmware,
                    isEncrypted: st.encrypted,
                    sessionReadBytes: Int64(min(disk.totals.readBytes, UInt64(Int64.max))),
                    sessionWriteBytes: Int64(min(disk.totals.writeBytes, UInt64(Int64.max))),
                    readOperations: disk.totals.readOps,
                    writeOperations: disk.totals.writeOps,
                    ioErrors: disk.totals.errors
                )
            }()
            let smart = shouldReadSMART ? Self.readNVMeSMART(fallbackModel: diskStatic?.model ?? "Apple SSD") : nil

            await MainActor.run {
                let engine = TelemetryEngine.shared
                let doneTime = ProcessInfo.processInfo.systemUptime
                var next = engine.snapshot
                next.cpuModel = brand

                if collectSystem {
                    engine.lastSystemSampleTime = doneTime
                }

                if let cpu {
                    if cpu.validDelta {
                        engine.prevCoreTicks = cpu.ticks
                        let smoothTotal = TelemetrySmoothing.ema(previous: engine.smoothedCPUTotal, current: cpu.total, alpha: 0.55)
                        engine.smoothedCPUTotal = smoothTotal
                        next.cpuTotalPercent = smoothTotal

                        if engine.smoothedCoreLoads.count == cpu.cores.count {
                            for i in cpu.cores.indices {
                                engine.smoothedCoreLoads[i] = TelemetrySmoothing.ema(
                                    previous: engine.smoothedCoreLoads[i],
                                    current: cpu.cores[i],
                                    alpha: 0.55
                                )
                            }
                        } else {
                            engine.smoothedCoreLoads = cpu.cores
                        }
                        next.coreLoads = engine.smoothedCoreLoads
                    } else if engine.prevCoreTicks.count != cpu.ticks.count {
                        engine.prevCoreTicks = cpu.ticks
                        if next.coreLoads.isEmpty {
                            next.coreLoads = Array(repeating: 0, count: cpu.ticks.count)
                        }
                    }
                }
                if let gpuCombined {
                    engine.prevGPUSample = gpuCombined.sample
                    if let rawPct = gpuCombined.totalPercent {
                        next.gpuPercent = engine.gpuFilter.add(rawPct, at: doneTime)
                    }
                    if let memBytes = gpuCombined.memBytes {
                        next.gpuMemoryBytes = memBytes
                    }
                    if let gpuApps = gpuCombined.apps, !gpuApps.isEmpty {
                        var nextSmoothedGPU: [pid_t: Double] = [:]
                        let smoothedGPURanks: [RawProcessRanking] = gpuApps.map { entry in
                            let val = TelemetrySmoothing.ema(
                                previous: engine.smoothedAppGPU[entry.pid],
                                current: entry.gpuPercent,
                                alpha: 0.50
                            )
                            nextSmoothedGPU[entry.pid] = val
                            return RawProcessRanking(
                                pid: entry.pid,
                                name: entry.name,
                                cpuPercent: entry.cpuPercent,
                                gpuPercent: val,
                                memoryBytes: entry.memoryBytes
                            )
                        }
                        engine.smoothedAppGPU = nextSmoothedGPU
                        let sortedGPU = Array(smoothedGPURanks.sorted {
                            TelemetrySmoothing.rankByMetric(
                                lhsMetric: $0.gpuPercent,
                                rhsMetric: $1.gpuPercent,
                                lhsTieBytes: $0.memoryBytes,
                                rhsTieBytes: $1.memoryBytes,
                                lhsName: $0.name,
                                rhsName: $1.name
                            )
                        }.prefix(4))
                        next.topGPUApps = engine.hydrateSamples(sortedGPU, byPID: appByPID)
                    }
                }
                if let mem {
                    next.memoryTotalBytes = mem.total
                    next.memoryUsedBytes = mem.used
                    next.memoryAppBytes = mem.app
                    next.memoryWiredBytes = mem.wired
                    next.memoryCompressedBytes = mem.compressed
                    next.memoryCachedBytes = mem.cached
                    next.memorySwapUsedBytes = mem.swapUsed
                    next.memorySwapTotalBytes = mem.swapTotal
                    next.memoryPressure = mem.pressure
                }
                if let socTemp {
                    engine.lastThermalRefresh = doneTime
                    let smoothTemp = TelemetrySmoothing.ema(previous: engine.smoothedSoCTemp, current: socTemp, alpha: 0.35)
                    engine.smoothedSoCTemp = smoothTemp
                    next.socTempC = smoothTemp
                }
                if let uptime {
                    next.uptimeSeconds = uptime
                }
                if let bt {
                    engine.lastBluetoothRefresh = doneTime
                    next.bluetoothDevices = bt
                }
                if let procRank {
                    engine.lastProcessRefresh = doneTime
                    engine.prevProcCPUSample = procRank.sample
                    var nextSmoothedCPU: [pid_t: Double] = [:]
                    let smoothedCPURanks: [RawProcessRanking] = procRank.allApps.map { entry in
                        let val = TelemetrySmoothing.ema(
                            previous: engine.smoothedAppCPU[entry.pid],
                            current: entry.cpuPercent,
                            alpha: 0.55
                        )
                        nextSmoothedCPU[entry.pid] = val
                        return RawProcessRanking(
                            pid: entry.pid,
                            name: entry.name,
                            cpuPercent: val,
                            gpuPercent: entry.gpuPercent,
                            memoryBytes: entry.memoryBytes
                        )
                    }
                    engine.smoothedAppCPU = nextSmoothedCPU
                    let sortedCPU = Array(smoothedCPURanks.sorted {
                        TelemetrySmoothing.rankByMetric(
                            lhsMetric: $0.cpuPercent,
                            rhsMetric: $1.cpuPercent,
                            lhsTieBytes: $0.memoryBytes,
                            rhsTieBytes: $1.memoryBytes,
                            lhsName: $0.name,
                            rhsName: $1.name
                        )
                    }.prefix(5))
                    next.topCPUApps = engine.hydrateSamples(sortedCPU, byPID: appByPID)
                    next.topMemoryApps = engine.hydrateSamples(procRank.byMem, byPID: appByPID)
                    engine.pruneIconCache(keeping: Set(appByPID.keys))
                }
                if let disk {
                    engine.prevDiskCounters = disk.counters
                    next.diskReadBytesPerSec = disk.readRate
                    next.diskWriteBytesPerSec = disk.writeRate
                }
                if let diskStatic {
                    engine.cachedDiskStatic = diskStatic
                }
                if let hw {
                    next.diskHardware = hw
                }
                if let volumes {
                    engine.lastVolumesRefresh = doneTime
                    next.volumes = volumes
                }
                if shouldReadSMART {
                    engine.lastSMARTRefresh = doneTime
                    if let smart { next.diskSMART = smart }
                }

                if !ScrollActivityCoordinator.shared.isScrolling && next.hasVisibleChange(comparedTo: engine.snapshot) {
                    engine.snapshot = next
                }
                engine.isCollecting = false
            }
        }
    }

    // MARK: - CPU

    /// Each `mach_host_self()` call adds a port reference, so ask for it only once.
    private nonisolated static let hostPort: mach_port_t = mach_host_self()

    private nonisolated static func readCPU(
        previous: [(user: UInt32, sys: UInt32, idle: UInt32, nice: UInt32)]
    ) -> (total: Double, user: Double, system: Double, cores: [Double], ticks: [(user: UInt32, sys: UInt32, idle: UInt32, nice: UInt32)], validDelta: Bool) {
        var cpuCount: natural_t = 0
        var infoPtr: processor_info_array_t?
        var msgCount: mach_msg_type_number_t = 0
        let kr = host_processor_info(hostPort, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &infoPtr, &msgCount)
        guard kr == KERN_SUCCESS, let info = infoPtr else {
            return (0, 0, 0, [], previous, false)
        }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(msgCount) * vm_size_t(MemoryLayout<integer_t>.size))
        }

        var current: [(user: UInt32, sys: UInt32, idle: UInt32, nice: UInt32)] = []
        current.reserveCapacity(Int(cpuCount))
        for i in 0..<Int(cpuCount) {
            let base = i * Int(CPU_STATE_MAX)
            let u = UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])
            let s = UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])
            let id = UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])
            let n = UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            current.append((u, s, id, n))
        }

        guard previous.count == current.count else {
            return (0, 0, 0, Array(repeating: 0, count: current.count), current, false)
        }

        var sumUser: Double = 0
        var sumSys: Double = 0
        var sumTotal: Double = 0
        var coreLoads: [Double] = []
        coreLoads.reserveCapacity(current.count)

        for i in 0..<current.count {
            let du = Double(current[i].user &- previous[i].user) + Double(current[i].nice &- previous[i].nice)
            let ds = Double(current[i].sys &- previous[i].sys)
            let di = Double(current[i].idle &- previous[i].idle)
            let dt = du + ds + di
            if dt > 0 {
                coreLoads.append(min(100, max(0, (du + ds) / dt * 100.0)))
                sumUser += du
                sumSys += ds
                sumTotal += dt
            } else {
                coreLoads.append(0)
            }
        }

        // Mach CPU ticks advance at 100 Hz (10 ms/tick). Require >= ~150 ms of accumulated ticks
        // across cores so a sub-20ms launch burst cannot quantize to a false 100% spike.
        let minRequiredTicks = Double(max(1, current.count)) * 15.0
        guard sumTotal >= minRequiredTicks else {
            return (0, 0, 0, coreLoads, previous, false)
        }
        let userPct = min(100, max(0, sumUser / sumTotal * 100.0))
        let sysPct = min(100, max(0, sumSys / sumTotal * 100.0))
        return (min(100, userPct + sysPct), userPct, sysPct, coreLoads, current, true)
    }

    // MARK: - GPU (Time-Averaged IOAccelerator AppUsage — Activity Monitor Parity)

    /// GPU memory in use and the working time (ns) the GPU has spent on each process so far.
    /// Working time is honest at idle, unlike the instant "Device Utilization" figure, which
    /// jumps to 20-37% on a chip running at a low clock.
    private nonisolated static func readGPUWork() -> (
        memBytes: Int64?,
        perPid: [pid_t: Double],
        windowServerPID: pid_t?
    ) {
        let chips = RegistryNode.all(ofClass: "IOAccelerator")
        let memory = chips.lazy
            .compactMap { $0.value("PerformanceStatistics", as: [String: Any].self)?["In use system memory"] as? NSNumber }
            .first?.int64Value

        var work: [pid_t: Double] = [:]
        var windowServer: pid_t?
        for client in chips.flatMap(\.children) {
            guard let owner = client.value("IOUserClientCreator", as: String.self).flatMap(gpuClientOwner),
                  let contexts = client.value("AppUsage", as: [[String: Any]].self) else { continue }
            if owner.name == "WindowServer" { windowServer = owner.pid }
            work[owner.pid, default: 0] += contexts.reduce(0) { sum, context in
                sum + ((context["accumulatedGPUTime"] as? NSNumber)?.doubleValue ?? 0)
            }
        }
        return (memory, work, windowServer)
    }

    /// The system writes the owner as "pid 437, WindowServer".
    nonisolated static func gpuClientOwner(_ text: String) -> (pid: pid_t, name: String)? {
        let scanner = Scanner(string: text)
        guard scanner.scanString("pid") != nil, let pid = scanner.scanInt32() else { return nil }
        _ = scanner.scanString(",")
        return (pid, String(text[scanner.currentIndex...]).trimmingCharacters(in: .whitespaces))
    }

    private nonisolated static func readGPUUtilizationAndTopApps(
        previous: (time: TimeInterval, perPid: [pid_t: Double])?,
        resolver: ProcessOwnerResolver?,
        memByApp: [pid_t: Int64]
    ) -> (
        totalPercent: Double?,
        memBytes: Int64?,
        apps: [RawProcessRanking]?,
        sample: (time: TimeInterval, perPid: [pid_t: Double])
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        let snap = readGPUWork()
        let nextSample = (now, snap.perPid)

        guard let prev = previous, now > prev.time, now - prev.time < 30 else {
            return (nil, snap.memBytes, nil, nextSample)
        }
        let elapsedNs = (now - prev.time) * 1_000_000_000.0
        guard elapsedNs >= 150_000_000 else {
            return (nil, snap.memBytes, nil, prev)
        }

        var totalPct: Double = 0
        var gpuByApp: [pid_t: (gpuPct: Double, name: String)] = [:]
        var windowServerEntry: (pid: pid_t, gpuPct: Double)?

        for (pid, totalNs) in snap.perPid {
            let delta: Double
            if let before = prev.perPid[pid] {
                delta = max(0, totalNs - before)
            } else {
                // Skip lifetime-accumulated GPU time on the first tick a client appears
                delta = 0
            }
            let pct = min(100.0, (delta / elapsedNs) * 100.0)
            totalPct += pct

            guard let resolver else { continue }
            if let wsPid = snap.windowServerPID, pid == wsPid {
                let prevPct = windowServerEntry?.gpuPct ?? 0
                windowServerEntry = (wsPid, min(100.0, prevPct + pct))
                continue
            }
            guard let app = resolver.ownerApp(for: pid) else { continue }
            var cur = gpuByApp[app.pid] ?? (0, app.name)
            cur.gpuPct = min(100.0, cur.gpuPct + pct)
            gpuByApp[app.pid] = cur
        }

        let clampedTotal = min(100.0, max(0.0, totalPct))
        guard resolver != nil else {
            return (clampedTotal, snap.memBytes, nil, nextSample)
        }

        if let ws = windowServerEntry, ws.gpuPct >= 0.4 {
            gpuByApp[ws.pid] = (ws.gpuPct, "WindowServer")
        }

        let results: [RawProcessRanking] = gpuByApp.map { (pid, entry) in
            RawProcessRanking(
                pid: pid,
                name: entry.name,
                cpuPercent: 0,
                gpuPercent: entry.gpuPct,
                memoryBytes: memByApp[pid] ?? 0
            )
        }
        return (clampedTotal, snap.memBytes, results, nextSample)
    }

    // MARK: - Detailed Memory (Activity Monitor Parity)

    private nonisolated static func readMemoryDetailed() -> (
        total: Int64, used: Int64, app: Int64, wired: Int64, compressed: Int64,
        cached: Int64, swapUsed: Int64, swapTotal: Int64, pressure: MemoryStrain
    ) {
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        var pageSize: vm_size_t = 0
        host_page_size(hostPort, &pageSize)
        let ps = Int64(pageSize)

        var vmStat = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vmStat) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
            }
        }

        var appMem: Int64 = 0
        var wired: Int64 = 0
        var compressed: Int64 = 0
        var cached: Int64 = 0
        var used: Int64 = 0

        if kr == KERN_SUCCESS {
            let internalPages = Int64(vmStat.internal_page_count) * ps
            let purgeable = Int64(vmStat.purgeable_count) * ps
            let external = Int64(vmStat.external_page_count) * ps
            let freeOnly = Int64(
                vmStat.free_count > vmStat.speculative_count
                    ? (vmStat.free_count - vmStat.speculative_count)
                    : 0
            ) * ps
            appMem = max(0, internalPages - purgeable)
            wired = Int64(vmStat.wire_count) * ps
            compressed = Int64(vmStat.compressor_page_count) * ps
            cached = max(0, external + purgeable)
            used = TelemetrySmoothing.computeActivityMonitorUsedBytes(
                totalBytes: total,
                appBytes: appMem,
                wiredBytes: wired,
                compressedBytes: compressed,
                cachedBytes: cached,
                freeExcludingSpeculativeBytes: freeOnly
            )
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        var swapUsed: Int64 = 0
        var swapTotal: Int64 = 0
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            swapUsed = Int64(swap.xsu_used)
            swapTotal = Int64(swap.xsu_total)
        }

        var pressureRaw: Int32 = 1
        var pressureSize = MemoryLayout<Int32>.size
        var pressure: MemoryStrain = .normal
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressureRaw, &pressureSize, nil, 0) == 0 {
            if pressureRaw >= 4 { pressure = .critical }
            else if pressureRaw >= 2 { pressure = .warning }
        }

        return (total, used, appMem, wired, compressed, cached, swapUsed, swapTotal, pressure)
    }

    // MARK: - Uptime

    private nonisolated static func readUptime() -> TimeInterval {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return 0 }
        let raw = max(0, Date().timeIntervalSince1970 - Double(tv.tv_sec))
        return floor(raw / 60.0) * 60.0
    }

    // MARK: - Disk Throughput, Session Totals, Hardware Info & NVMe SMART

    private nonisolated static func readDiskThroughputAndTotals(
        previous: (read: UInt64, write: UInt64, time: TimeInterval)?
    ) -> (
        readRate: Double,
        writeRate: Double,
        counters: (read: UInt64, write: UInt64, time: TimeInterval),
        totals: (readBytes: UInt64, writeBytes: UInt64, readOps: UInt64, writeOps: UInt64, errors: UInt64)
    ) {
        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        var readOps: UInt64 = 0
        var writeOps: UInt64 = 0
        var errors: UInt64 = 0

        for drive in RegistryNode.all(ofClass: "IOBlockStorageDriver") {
            guard let stats = drive.value("Statistics", as: [String: Any].self) else { continue }
            func count(_ key: String) -> UInt64 { (stats[key] as? NSNumber)?.uint64Value ?? 0 }
            totalRead &+= count("Bytes (Read)")
            totalWrite &+= count("Bytes (Write)")
            readOps &+= count("Operations (Read)")
            writeOps &+= count("Operations (Write)")
            errors &+= count("Errors (Read)") &+ count("Errors (Write)")
        }
        let now = ProcessInfo.processInfo.systemUptime
        let cur = (totalRead, totalWrite, now)
        let totals = (totalRead, totalWrite, readOps, writeOps, errors)
        guard let prev = previous, now > prev.time else {
            return (0, 0, cur, totals)
        }
        let dt = now - prev.time
        let dr = totalRead >= prev.read ? Double(totalRead - prev.read) / dt : 0
        let dw = totalWrite >= prev.write ? Double(totalWrite - prev.write) / dt : 0
        return (dr, dw, cur, totals)
    }

    private nonisolated static func readVolumes() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeLocalizedFormatDescriptionKey,
            .volumeIsEjectableKey,
            .volumeIsRemovableKey,
            .volumeIsInternalKey
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else {
            return []
        }
        var items: [VolumeInfo] = []
        for url in urls {
            guard let rv = try? url.resourceValues(forKeys: Set(keys)),
                  let total = rv.volumeTotalCapacity, total > 0 else { continue }
            let space = VolumeCapacity.resolve(
                important: rv.volumeAvailableCapacityForImportantUsage,
                raw: rv.volumeAvailableCapacity.map(Int64.init)
            )
            let isRoot = url.path == "/"
            let ejectable = !isRoot && ((rv.volumeIsEjectable ?? false) || (rv.volumeIsRemovable ?? false) || (rv.volumeIsInternal == false))
            let name = rv.volumeName ?? url.lastPathComponent
            let fs = rv.volumeLocalizedFormatDescription ?? "APFS"
            items.append(VolumeInfo(
                id: url.path,
                name: name,
                url: url,
                totalBytes: Int64(total),
                availableBytes: space.available,
                purgeableBytes: space.purgeable,
                fileSystem: fs,
                isEjectable: ejectable,
                isRoot: isRoot
            ))
        }
        return items.sorted { a, b in
            if a.isRoot != b.isRoot { return a.isRoot }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private nonisolated static func readDiskHardwareStatic() -> (model: String, medium: String, firmware: String, encrypted: Bool) {
        var model = "Apple SSD"
        var medium = "SSD"
        var firmware = "—"
        var encrypted = false

        var iter: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDevice"), &iter) == KERN_SUCCESS {
            defer { IOObjectRelease(iter) }
            var foundInternal = false
            var foundAny = false
            // Several drives can be attached; the page describes the Mac's own one.
            while !foundInternal {
                let obj = IOIteratorNext(iter)
                guard obj != 0 else { break }
                defer { IOObjectRelease(obj) }

                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(obj, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                guard let chars = property("Device Characteristics") as? [String: Any] else { continue }
                let location = (property("Protocol Characteristics") as? [String: Any])?["Physical Interconnect Location"] as? String
                let isInternal = location == "Internal"
                guard isInternal || !foundAny else { continue }
                foundAny = true
                foundInternal = isInternal

                encrypted = (property("Encryption") as? Bool) ?? false
                if let product = chars["Product Name"] as? String, !product.isEmpty {
                    model = product.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if let med = chars["Medium Type"] as? String, !med.isEmpty {
                    medium = med == "Solid State" ? "SSD · NVMe" : med
                }
                if let rev = chars["Product Revision Level"] as? String, !rev.isEmpty {
                    firmware = rev.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        return (model, medium, firmware, encrypted)
    }

    private nonisolated static func readNVMeSMART(fallbackModel: String) -> DiskSMARTInfo? {
        let raw = kerno_read_nvme_smart()
        guard raw.valid else { return nil }
        let health = max(0, min(100, 100 - Int(raw.percentageUsed)))
        let temp: Int? = (raw.temperatureCelsius > 0 && raw.temperatureCelsius < 120) ? Int(raw.temperatureCelsius) : nil
        return DiskSMARTInfo(
            modelName: fallbackModel,
            isHealthy: raw.criticalWarning == 0 && raw.mediaErrors == 0,
            healthPercent: health,
            availableSparePercent: Int(raw.availableSpare),
            temperatureC: temp,
            totalReadBytes: Int64(min(raw.totalReadBytes, UInt64(Int64.max))),
            totalWrittenBytes: Int64(min(raw.totalWrittenBytes, UInt64(Int64.max))),
            powerCycles: raw.powerCycles,
            powerOnHours: raw.powerOnHours,
            unsafeShutdowns: raw.unsafeShutdowns,
            mediaErrors: raw.mediaErrors
        )
    }

    // MARK: - Bluetooth Connected Peripherals

    private nonisolated static func readBluetoothBatteries() -> [BluetoothBatteryDevice] {
        var found: [String: BluetoothBatteryDevice] = [:]
        let serviceClasses = ["AppleDeviceManagementHIDEventService", "IOBluetoothHIDDriver"]

        for cls in serviceClasses {
            for device in RegistryNode.all(ofClass: cls) {
                let props = device.properties
                guard let battery = props["BatteryPercent"] as? Int, (0...100).contains(battery) else { continue }
                let name = (props["Product"] as? String) ?? "Bluetooth"
                let key = (props["SerialNumber"] as? String) ?? name
                found[key] = BluetoothBatteryDevice(
                    id: key,
                    name: name,
                    batteryPercent: battery,
                    symbolName: bluetoothSymbol(for: name)
                )
            }
        }

        return Array(found.values).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private nonisolated static func bluetoothSymbol(for name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("mouse") || lower.contains("мышь") { return "magicmouse.fill" }
        if lower.contains("keyboard") || lower.contains("клавиатур") { return "keyboard.fill" }
        if lower.contains("trackpad") || lower.contains("трекпад") { return "trackpad.fill" }
        return "headphones"
    }

    // MARK: - Top Processes (Zero-Spawn Native Darwin libproc)

    private nonisolated static let timebaseNumerDenom: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(max(1, info.numer)), UInt64(max(1, info.denom)))
    }()

    private nonisolated static func readNativeProcessLists(
        previous: (time: TimeInterval, perPid: [pid_t: UInt64])?,
        apps: [RunningAppMeta],
        resolver: ProcessOwnerResolver
    ) -> (
        allApps: [RawProcessRanking],
        byMem: [RawProcessRanking],
        memByApp: [pid_t: Int64],
        sample: (time: TimeInterval, perPid: [pid_t: UInt64])
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        let tb = timebaseNumerDenom
        let coreCount = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))

        var totals: [pid_t: (cpu: Double, memBytes: Int64, name: String)] = [:]
        for app in apps where app.pid > 0 {
            totals[app.pid] = (0, 0, app.name)
        }

        let elapsedNs: Double? = {
            guard let prev = previous, now > prev.time, now - prev.time < 30.0 else { return nil }
            let dtNs = (now - prev.time) * 1_000_000_000.0
            return dtNs > 10_000_000 ? dtNs : nil
        }()

        var currentCPUNanos: [pid_t: UInt64] = [:]
        let pids = resolver.allPIDs
        currentCPUNanos.reserveCapacity(pids.count)

        for pid in pids where pid > 0 {
            guard let app = resolver.ownerApp(for: pid), var cur = totals[app.pid] else { continue }

            var taskInfo = proc_taskinfo()
            let res = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, Int32(MemoryLayout<proc_taskinfo>.size))
            guard res == Int32(MemoryLayout<proc_taskinfo>.size) else { continue }

            let rawTicks = taskInfo.pti_total_user &+ taskInfo.pti_total_system
            let cpuNs = (rawTicks / tb.denom) &* tb.numer &+ ((rawTicks % tb.denom) &* tb.numer) / tb.denom
            currentCPUNanos[pid] = cpuNs

            if let elapsedNs, let prevNs = previous?.perPid[pid], cpuNs >= prevNs {
                let deltaNs = Double(cpuNs - prevNs)
                // Normalize to total-machine 0–100% scale to match the main CPU bar above
                cur.cpu = min(100.0, cur.cpu + (deltaNs / (elapsedNs * coreCount)) * 100.0)
            }

            // Prefer Activity Monitor's physical footprint (ri_phys_footprint) with resident size fallback
            var rusage = rusage_info_v4()
            let ruOK = withUnsafeMutablePointer(to: &rusage) { ptr -> Int32 in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            let memBytes: Int64
            if ruOK == 0 && rusage.ri_phys_footprint > 0 {
                memBytes = Int64(min(rusage.ri_phys_footprint, UInt64(Int64.max)))
            } else {
                memBytes = Int64(min(taskInfo.pti_resident_size, UInt64(Int64.max)))
            }
            cur.memBytes += memBytes
            totals[app.pid] = cur
        }

        let samples: [RawProcessRanking] = totals.map { (pid, entry) in
            RawProcessRanking(
                pid: pid,
                name: entry.name,
                cpuPercent: entry.cpu,
                gpuPercent: 0,
                memoryBytes: entry.memBytes
            )
        }

        var memByApp: [pid_t: Int64] = [:]
        memByApp.reserveCapacity(totals.count)
        for (pid, entry) in totals {
            memByApp[pid] = entry.memBytes
        }

        let topMem = Array(samples.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(5))
        return (samples, topMem, memByApp, (now, currentCPUNanos))
    }
}

enum ProcessList {
    /// All processes started by `root`, directly or through its children.
    static func descendants(of root: pid_t) -> [pid_t] {
        var children: [pid_t: [pid_t]] = [:]
        for pid in allPIDs() {
            var entry = proc_bsdshortinfo()
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &entry, Int32(MemoryLayout.size(ofValue: entry))) > 0 else { continue }
            children[pid_t(entry.pbsi_ppid), default: []].append(pid)
        }
        var found: [pid_t] = []
        var pending = children[root] ?? []
        while let pid = pending.popLast() {
            guard pid > 1, pid != root, !found.contains(pid) else { continue }
            found.append(pid)
            pending += children[pid] ?? []
        }
        return found
    }

    /// Every process id on the system. `proc_listallpids` takes a buffer size in bytes
    /// but returns the number of ids it wrote, not a byte count.
    static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        let capacity = Int(estimate) + 64
        var buffer = [pid_t](repeating: 0, count: capacity)
        let written = proc_listallpids(&buffer, Int32(capacity * MemoryLayout<pid_t>.stride))
        guard written > 0 else { return [] }
        return buffer.prefix(min(capacity, Int(written))).filter { $0 > 0 }
    }
}

/// Free-space figures for one volume.
enum VolumeCapacity {
    /// The "important usage" figure counts purgeable space, but only APFS fills it in; other
    /// file systems (ExFAT sticks, network shares) report 0, which would show the disk as full.
    static func resolve(important: Int64?, raw: Int64?) -> (available: Int64, purgeable: Int64) {
        let rawValue = max(0, raw ?? 0)
        let available = max(rawValue, important ?? 0)
        return (available, raw == nil ? 0 : available - rawValue)
    }
}

/// Resolves any child/helper/runtime PID to its owning GUI app via direct PID match,
/// canonicalized `.app/` bundle path prefix, or parent-PID (`ppid`) ancestor walk.
private final class ProcessOwnerResolver: @unchecked Sendable {
    let allPIDs: [pid_t]
    private let byPID: [pid_t: RunningAppMeta]
    private let byBundle: [String: RunningAppMeta]
    private let ppidByPID: [pid_t: pid_t]
    private var resolvedCache: [pid_t: RunningAppMeta?] = [:]
    /// One reusable buffer: several hundred processes are resolved per sample.
    private var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)

    init(apps: [RunningAppMeta]) {
        var pidMap: [pid_t: RunningAppMeta] = [:]
        var bundleMap: [String: RunningAppMeta] = [:]
        for app in apps where app.pid > 0 {
            pidMap[app.pid] = app
            if let path = app.bundlePath {
                bundleMap[path] = app
            }
        }
        self.byPID = pidMap
        self.byBundle = bundleMap

        let pids = ProcessList.allPIDs()
        self.allPIDs = pids

        var parents: [pid_t: pid_t] = [:]
        parents.reserveCapacity(pids.count)
        for pid in pids where pid > 0 {
            var bsd = proc_bsdinfo()
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) == Int32(MemoryLayout<proc_bsdinfo>.size) {
                parents[pid] = pid_t(bsd.pbi_ppid)
            }
        }
        self.ppidByPID = parents
    }

    func ownerApp(for pid: pid_t) -> RunningAppMeta? {
        if let cached = resolvedCache[pid] {
            return cached
        }
        if let direct = byPID[pid] {
            resolvedCache[pid] = direct
            return direct
        }

        // 1. Check .app/ bundle path ownership (covers Chromium/Electron/XPC helpers launched under launchd)
        let len = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        if len > 0 {
            let rawPath = String(cString: pathBuffer)
            if let rawRange = rawPath.range(of: ".app/") {
                if let match = byBundle[String(rawPath[..<rawRange.lowerBound]) + ".app"] {
                    resolvedCache[pid] = match
                    return match
                }
                let canonical = URL(fileURLWithPath: rawPath).standardizedFileURL.path
                if let range = canonical.range(of: ".app/") {
                    let bundlePath = String(canonical[..<range.lowerBound]) + ".app"
                    if let match = byBundle[bundlePath] {
                        resolvedCache[pid] = match
                        return match
                    }
                }
            }
        }

        // 2. Walk parent-PID ancestor chain (captures helpers/compilers/runtimes living outside the .app bundle)
        var cur = pid
        var depth = 0
        var visited = Set<pid_t>()
        while depth < 8, let parent = ppidByPID[cur], parent > 1, visited.insert(parent).inserted {
            if let match = byPID[parent] {
                resolvedCache[pid] = match
                return match
            }
            cur = parent
            depth += 1
        }

        // Remember "no owner" too; assigning nil would drop the key and repeat the lookup.
        resolvedCache.updateValue(nil, forKey: pid)
        return nil
    }
}
