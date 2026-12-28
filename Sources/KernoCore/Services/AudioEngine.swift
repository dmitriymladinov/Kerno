import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import QuartzCore
import os

// MARK: - Audio Gain & Soft Limiter Math (Pure, Tested)

public enum AudioGainMath {
    public static let maxVolume: Double = 2.0

    public static func displayPercent(for volume: Double) -> Int {
        Int(round(min(maxVolume, max(0, volume)) * 100.0))
    }

    /// Maps slider value [0...2.0] to linear amplitude gain.
    /// 0...1 uses perceptual taper (v^1.35) for smooth low-volume control;
    /// 1...2 boosts linearly up to +12 dB (4x amplitude, safely soft-limited).
    public static func linearGain(for volume: Double) -> Float {
        let clamped = min(maxVolume, max(0.0, volume))
        if clamped <= 0.001 { return 0.0 }
        if clamped <= 1.0 {
            return Float(pow(clamped, 1.35))
        }
        let extra = clamped - 1.0 // 0...1
        return Float(1.0 + extra * 2.2)
    }

    /// Smooth cubic/tanh soft limiter preventing harsh digital clipping during boost.
    @inline(__always)
    public static func softLimit(_ sample: Float) -> Float {
        let threshold: Float = 0.90
        let absVal = fabsf(sample)
        if absVal <= threshold { return sample }
        let excess = absVal - threshold
        let compressed = threshold + (1.0 - threshold) * tanhf(excess / (1.0 - threshold))
        return sample < 0 ? -compressed : compressed
    }

    /// Copies a stereo source into one interleaved output buffer with a smooth gain glide and returns
    /// the gain it ended on. Left and right go to the first two device channels, other channels
    /// (surround TVs, audio interfaces) stay silent, and a mono device gets both sides mixed.
    /// Runs on the audio thread: no allocation, no locks.
    @inline(__always)
    public static func render(
        left: UnsafePointer<Float>, right: UnsafePointer<Float>, sourceStride: Int, frames: Int,
        into destination: UnsafeMutablePointer<Float>,
        channels: Int, channelOffset: Int, totalChannels: Int,
        gain: Float, target: Float
    ) -> Float {
        var g = gain
        for frame in 0..<max(0, frames) {
            g += (target - g) * 0.008
            let l = left[frame * sourceStride] * g
            let r = right[frame * sourceStride] * g
            let base = frame * channels
            for channel in 0..<channels {
                let value: Float
                if totalChannels == 1 {
                    value = (l + r) * 0.5
                } else {
                    switch channelOffset + channel {
                    case 0: value = l
                    case 1: value = r
                    default: value = 0
                    }
                }
                destination[base + channel] = g > 1.001 ? softLimit(value) : value
            }
        }
        return g
    }
}

// MARK: - Audio Device & App Models

public struct AudioDeviceItem: Identifiable, Equatable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let transportType: UInt32
    public let isOutput: Bool
    public let isInput: Bool

    public var symbolName: String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("earpods") || lower.contains("headphone") || lower.contains("наушник") || lower.contains("buds") {
            return "headphones"
        }
        if transportType == kAudioDeviceTransportTypeAirPlay { return "airplayaudio" }
        if transportType == kAudioDeviceTransportTypeBluetooth || transportType == kAudioDeviceTransportTypeBluetoothLE {
            return isInput && !isOutput ? "mic.fill" : "headphones"
        }
        if transportType == kAudioDeviceTransportTypeHDMI || transportType == kAudioDeviceTransportTypeDisplayPort {
            return "display"
        }
        if transportType == kAudioDeviceTransportTypeUSB || transportType == kAudioDeviceTransportTypeThunderbolt {
            return isInput && !isOutput ? "mic.fill" : "hifispeaker.fill"
        }
        if transportType == kAudioDeviceTransportTypeBuiltIn {
            return isInput && !isOutput ? "mic.fill" : "laptopcomputer"
        }
        return isInput && !isOutput ? "mic.fill" : "speaker.wave.2.fill"
    }

    // How macOS names built-in devices around the model, in each interface language.
    private static let nameFrames: [(before: String, after: String)] = [
        ("", " Speakers"), ("", " Microphone"), ("Динамики ", ""), ("Микрофон ", ""),
        ("", "-Lautsprecher"), ("", "-Mikrofon"), ("Altavoces del ", ""), ("Micrófono del ", ""),
        ("Haut-parleurs ", ""), ("Micro ", ""), ("", " स्पीकर"), ("", " माइक्रोफ़ोन"),
        ("", "のスピーカー"), ("", "のマイク"), ("", " 스피커"), ("", " 마이크"),
        ("Alto-falantes (", ")"), ("Microfone (", ")"), ("", "扬声器"), ("", "麦克风")
    ]

    public var shortLabel: String {
        for frame in Self.nameFrames where name.hasPrefix(frame.before) && name.hasSuffix(frame.after)
            && name.count > frame.before.count + frame.after.count {
            return String(name.dropFirst(frame.before.count).dropLast(frame.after.count))
        }
        return name
    }
}

public struct AudioAppItem: Identifiable {
    public let id: String          // bundleID or "pid:<pid>"
    public let name: String
    public let bundleID: String?
    public let icon: NSImage?
    public let processObjectIDs: [AudioObjectID]
    public let isPlaying: Bool
    public var volume: Double      // 0.0 ... 2.0
    public var isMuted: Bool
    public var savedUnmutedVolume: Double
}

// MARK: - Per-App CoreAudio Process Tap (macOS 14.2+)

@available(macOS 14.2, *)
private final class ProcessTapSession {
    let appID: String
    let outputDeviceUID: String
    private(set) var processObjectIDs: [AudioObjectID]

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateID: AudioDeviceID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private let gainBox: GainRampBox

    private final class GainRampBox: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<Float>(initialState: 1.0)
        private var currentGain: Float = 1.0
        private var lastTarget: Float = 1.0

        init(initial: Float) {
            self.currentGain = initial
            self.lastTarget = initial
            self.lock.withLock { $0 = initial }
        }

        func setTarget(_ value: Float) {
            lock.withLock { $0 = value }
        }

        /// Non-blocking read on the CoreAudio real-time thread so UI lock contention can never stall coreaudiod.
        @inline(__always)
        func readTarget() -> Float {
            if let value = lock.withLockIfAvailable({ $0 }) {
                lastTarget = value
            }
            return lastTarget
        }

        @inline(__always)
        func readCurrentGain() -> Float {
            currentGain
        }

        @inline(__always)
        func commitCurrentGain(_ value: Float) {
            currentGain = value
        }
    }

    init?(appID: String, processObjectIDs: [AudioObjectID], outputDeviceUID: String, initialGain: Float) {
        guard !processObjectIDs.isEmpty else { return nil }
        self.appID = appID
        self.processObjectIDs = processObjectIDs
        self.outputDeviceUID = outputDeviceUID
        self.gainBox = GainRampBox(initial: initialGain)

        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        description.name = "KernoTap-\(appID)"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var createdTap: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(description, &createdTap)
        guard tapStatus == noErr, createdTap != kAudioObjectUnknown else {
            return nil
        }
        self.tapID = createdTap

        guard let tapUID = CoreAudioHelper.readStringProperty(
            objectID: createdTap,
            selector: kAudioTapPropertyUID
        ) else {
            AudioHardwareDestroyProcessTap(createdTap)
            self.tapID = kAudioObjectUnknown
            return nil
        }

        let aggUID = "com.kerno.tap.\(UUID().uuidString)"
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "Kerno Audio Tap",
            kAudioAggregateDeviceUIDKey as String: aggUID,
            kAudioAggregateDeviceMainSubDeviceKey as String: outputDeviceUID,
            kAudioAggregateDeviceClockDeviceKey as String: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceSubDeviceListKey as String: [
                [
                    kAudioSubDeviceUIDKey as String: outputDeviceUID,
                    kAudioSubDeviceDriftCompensationKey as String: false
                ]
            ],
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapUIDKey as String: tapUID,
                    kAudioSubTapDriftCompensationKey as String: true
                ]
            ]
        ]

        var createdAgg: AudioDeviceID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &createdAgg)
        guard aggStatus == noErr, createdAgg != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(createdTap)
            self.tapID = kAudioObjectUnknown
            return nil
        }
        self.aggregateID = createdAgg

        let tapBufferCount = Self.tapBufferCount(tapID: createdTap)
        let box = self.gainBox
        var createdProc: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&createdProc, createdAgg, nil) { _, inInputData, _, outOutputData, _ in
            let target = box.readTarget()
            let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            let outList = UnsafeMutableAudioBufferListPointer(outOutputData)

            guard !outList.isEmpty else { return }

            // On a headset that is both microphone and speakers its microphone buffers come first and
            // the tapped app audio last. Reading from the start would play the microphone back.
            let firstTapBuffer = max(0, inList.count - tapBufferCount)

            if inList.isEmpty {
                for buf in outList {
                    if let data = buf.mData {
                        memset(data, 0, Int(buf.mDataByteSize))
                    }
                }
                return
            }

            // The tap is always a stereo mix: either one interleaved buffer or two mono ones.
            let leftBuffer = inList[firstTapBuffer]
            let sourceStride = max(1, Int(leftBuffer.mNumberChannels))
            let isPlanar = sourceStride == 1 && inList.count > firstTapBuffer + 1
            var sourceFrames = Int(leftBuffer.mDataByteSize) / (MemoryLayout<Float>.size * sourceStride)
            let left = leftBuffer.mData?.assumingMemoryBound(to: Float.self)
            var right = left.map { sourceStride > 1 ? $0 + 1 : $0 }
            if isPlanar {
                let rightBuffer = inList[firstTapBuffer + 1]
                right = rightBuffer.mData?.assumingMemoryBound(to: Float.self) ?? left
                sourceFrames = min(sourceFrames, Int(rightBuffer.mDataByteSize) / MemoryLayout<Float>.size)
            }

            var totalChannels = 0
            for buf in outList { totalChannels += Int(buf.mNumberChannels) }

            // Every output buffer starts from the same gain so left and right share one envelope.
            let startGain = box.readCurrentGain()
            var endGain = startGain
            var channelOffset = 0
            for buf in outList {
                let channels = max(1, Int(buf.mNumberChannels))
                defer { channelOffset += channels }
                guard let raw = buf.mData else { continue }
                let capacity = Int(buf.mDataByteSize) / (MemoryLayout<Float>.size * channels)
                guard let left, let right else {
                    memset(raw, 0, Int(buf.mDataByteSize))
                    continue
                }
                let frames = min(sourceFrames, capacity)
                endGain = AudioGainMath.render(
                    left: left, right: right, sourceStride: sourceStride, frames: frames,
                    into: raw.assumingMemoryBound(to: Float.self),
                    channels: channels, channelOffset: channelOffset, totalChannels: totalChannels,
                    gain: startGain, target: target
                )
                let written = frames * channels * MemoryLayout<Float>.size
                if written < Int(buf.mDataByteSize) {
                    memset(raw + written, 0, Int(buf.mDataByteSize) - written)
                }
            }
            box.commitCurrentGain(endGain)
        }

        guard procStatus == noErr, let ioProc = createdProc else {
            AudioHardwareDestroyAggregateDevice(createdAgg)
            AudioHardwareDestroyProcessTap(createdTap)
            self.aggregateID = kAudioObjectUnknown
            self.tapID = kAudioObjectUnknown
            return nil
        }
        self.ioProcID = ioProc

        let startStatus = AudioDeviceStart(createdAgg, ioProc)
        if startStatus != noErr {
            AudioDeviceDestroyIOProcID(createdAgg, ioProc)
            AudioHardwareDestroyAggregateDevice(createdAgg)
            AudioHardwareDestroyProcessTap(createdTap)
            self.ioProcID = nil
            self.aggregateID = kAudioObjectUnknown
            self.tapID = kAudioObjectUnknown
            return nil
        }
    }

    /// How many buffers the tap itself delivers: one when interleaved, else one per channel.
    private static func tapBufferCount(tapID: AudioObjectID) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &format) == noErr else { return 1 }
        let isPlanar = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        return isPlanar ? max(1, Int(format.mChannelsPerFrame)) : 1
    }

    func updateGain(_ gain: Float) {
        gainBox.setTarget(gain)
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let proc = ioProcID {
                AudioDeviceStop(aggregateID, proc)
                AudioDeviceDestroyIOProcID(aggregateID, proc)
                ioProcID = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }

    deinit {
        stop()
    }
}

// MARK: - Low-Level CoreAudio Property Accessors

/// One property of a CoreAudio object. Every answer arrives as plain bytes in `bytes(of:)`;
/// the other methods only say how to read them.
private struct AudioProperty {
    private let address: AudioObjectPropertyAddress

    init(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        channel: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) {
        address = .init(mSelector: selector, mScope: scope, mElement: channel)
    }

    private func bytes(of object: AudioObjectID) -> [UInt8] {
        var address = address
        var length: UInt32 = 0
        guard AudioObjectHasProperty(object, &address),
              AudioObjectGetPropertyDataSize(object, &address, 0, nil, &length) == noErr, length > 0 else { return [] }
        return [UInt8](unsafeUninitializedCapacity: Int(length)) { buffer, filled in
            let status = AudioObjectGetPropertyData(object, &address, 0, nil, &length, buffer.baseAddress!)
            filled = status == noErr ? min(Int(length), buffer.count) : 0
        }
    }

    func records<Record: BitwiseCopyable>(of object: AudioObjectID, after header: Int = 0) -> [Record] {
        bytes(of: object).withUnsafeBytes { raw in
            let stride = MemoryLayout<Record>.stride
            return Swift.stride(from: header, through: raw.count - stride, by: stride).map {
                raw.loadUnaligned(fromByteOffset: $0, as: Record.self)
            }
        }
    }

    func number<Number: FixedWidthInteger & BitwiseCopyable>(of object: AudioObjectID) -> Number? {
        records(of: object).first
    }

    func text(of object: AudioObjectID) -> String? {
        // The bytes are a reference to a string that is now ours to release.
        let reference: UInt? = number(of: object)
        return reference.flatMap(UnsafeRawPointer.init(bitPattern:))
            .map { Unmanaged<CFString>.fromOpaque($0).takeRetainedValue() as String }
    }

    func store<Value: BitwiseCopyable>(_ value: Value, in object: AudioObjectID) -> Bool {
        var address = address
        return withUnsafeBytes(of: value) {
            AudioObjectSetPropertyData(object, &address, 0, nil, UInt32($0.count), $0.baseAddress!) == noErr
        }
    }
}

private enum CoreAudioHelper {
    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    static func readDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        AudioProperty(selector).number(of: systemObject).flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    @discardableResult
    static func writeDeviceID(selector: AudioObjectPropertySelector, deviceID: AudioDeviceID) -> Bool {
        AudioProperty(selector).store(deviceID, in: systemObject)
    }

    static func readObjectIDList(objectID: AudioObjectID = systemObject, selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        AudioProperty(selector).records(of: objectID)
    }

    static func readStringProperty(objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        AudioProperty(selector).text(of: objectID)
    }

    static func readUInt32Property(objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> UInt32? {
        AudioProperty(selector).number(of: objectID)
    }

    static func readPIDProperty(objectID: AudioObjectID) -> pid_t? {
        AudioProperty(kAudioProcessPropertyPID).number(of: objectID)
    }

    static func channelCount(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        // The answer is a header followed by one record per audio stream.
        let header = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers) ?? 8
        let streams: [AudioBuffer] = AudioProperty(kAudioDevicePropertyStreamConfiguration, scope: scope)
            .records(of: deviceID, after: header)
        return streams.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func readVolume(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Double? {
        var virtualAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &virtualAddress) {
            var v: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &virtualAddress, 0, nil, &size, &v) == noErr {
                return Double(min(1, max(0, v)))
            }
        }
        for channel: UInt32 in [0, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: channel
            )
            if AudioObjectHasProperty(deviceID, &addr) {
                var v: Float32 = 0
                var size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &v) == noErr {
                    return Double(min(1, max(0, v)))
                }
            }
        }
        return nil
    }

    static func writeVolume(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope, value: Double) {
        var scalar = Float32(min(1.0, max(0.0, value)))
        let size = UInt32(MemoryLayout<Float32>.size)
        var virtualAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &virtualAddress) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &virtualAddress, &settable) == noErr, settable.boolValue {
                AudioObjectSetPropertyData(deviceID, &virtualAddress, 0, nil, size, &scalar)
                return
            }
        }
        for channel: UInt32 in [0, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: channel
            )
            if AudioObjectHasProperty(deviceID, &addr) {
                var settable: DarwinBoolean = false
                if AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr, settable.boolValue {
                    AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &scalar)
                }
            }
        }
    }

    static func readMute(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        for channel: UInt32 in [0, 1] {
            let flag: UInt32? = AudioProperty(kAudioDevicePropertyMute, scope: scope, channel: channel).number(of: deviceID)
            if let flag { return flag != 0 }
        }
        return false
    }

    static func writeMute(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope, muted: Bool) {
        var val: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        for channel: UInt32 in [0, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: channel
            )
            if AudioObjectHasProperty(deviceID, &addr) {
                var settable: DarwinBoolean = false
                if AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr, settable.boolValue {
                    AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &val)
                    if channel == 0 { return }
                }
            }
        }
    }
}

// MARK: - Observable Audio Mixer Engine

@MainActor
public final class AudioEngine: ObservableObject {
    public static let shared = AudioEngine()

    @Published public private(set) var outputDevices: [AudioDeviceItem] = []
    @Published public private(set) var inputDevices: [AudioDeviceItem] = []
    @Published public private(set) var currentOutputID: AudioDeviceID = kAudioObjectUnknown
    @Published public private(set) var currentInputID: AudioDeviceID = kAudioObjectUnknown

    @Published public var outputVolume: Double = 0.5
    @Published public var outputMuted: Bool = false
    @Published public var outputSupportsVolume: Bool = true

    @Published public var inputVolume: Double = 0.75
    @Published public var inputMuted: Bool = false
    @Published public var inputSupportsVolume: Bool = true

    @Published public private(set) var apps: [AudioAppItem] = []
    @Published public private(set) var tapErrorMessage: String?
    @Published public private(set) var animatingTargetOutputVolume: Double?

    private struct VolumeRamp {
        let start: Double
        let target: Double
        let startTime: CFTimeInterval
        let duration: CFTimeInterval
        var lastHardwareWrite: Double
        let apply: (Double, Bool) -> Void
        let onComplete: () -> Void
    }

    private let savedVolumesKey = "appVolumes"
    private var savedVolumes: [String: Double] = [:]
    private var mutedAppIDs: Set<String> = []
    private var savedUnmutedBeforeMute: [String: Double] = [:]
    private var activeTaps: [String: AnyObject] = [:]
    /// Earliest time a failed per-app tap may be tried again.
    private var tapRetryAfter: [String: CFTimeInterval] = [:]
    private var observedOutputDevice: AudioDeviceID = kAudioObjectUnknown
    private var observedInputDevice: AudioDeviceID = kAudioObjectUnknown
    private var refreshTimer: Timer?
    private var listenersInstalled = false
    private var isPanelVisible = false
    private var hardwareRefreshWork: DispatchWorkItem?
    private var levelRefreshWork: DispatchWorkItem?
    private var appIconCache: [String: NSImage] = [:]

    private var activeRamps: [String: VolumeRamp] = [:]
    private var rampTimer: Timer?
    private var masterOutputIgnoreCallbacksUntil: CFTimeInterval = 0
    private var masterInputIgnoreCallbacksUntil: CFTimeInterval = 0
    private var savedMasterOutputBeforeMute: Double = 0.5
    private var isMutingMasterOutput = false
    private var savedMasterInputBeforeMute: Double = 0.75
    private var isMutingMasterInput = false

    // Live slider drag state: prevents CoreAudio echo fight-back, coalesces XPC writes off the main thread,
    // and debounces UserDefaults disk persistence so dragging runs at a locked 120Hz.
    private var isDraggingMasterOutput = false
    private var isDraggingMasterInput = false
    private var draggingAppIDs: Set<String> = []
    private var persistWorkItem: DispatchWorkItem?

    private final class CoalescedHardwareWriter: @unchecked Sendable {
        private let queue = DispatchQueue(label: "com.kerno.coreaudio-writer", qos: .userInteractive)
        private struct Pending: Sendable {
            var outputVolume: (deviceID: AudioDeviceID, volume: Double)?
            var inputVolume: (deviceID: AudioDeviceID, volume: Double)?
            var orderedCommands: [@Sendable () -> Void] = []
            var scheduled = false
        }
        private let state = OSAllocatedUnfairLock<Pending>(initialState: Pending())

        func enqueueOutput(deviceID: AudioDeviceID, volume: Double) {
            let shouldSchedule = state.withLock { pending -> Bool in
                pending.outputVolume = (deviceID, volume)
                if pending.scheduled { return false }
                pending.scheduled = true
                return true
            }
            if shouldSchedule { flushAsync() }
        }

        func enqueueInput(deviceID: AudioDeviceID, volume: Double) {
            let shouldSchedule = state.withLock { pending -> Bool in
                pending.inputVolume = (deviceID, volume)
                if pending.scheduled { return false }
                pending.scheduled = true
                return true
            }
            if shouldSchedule { flushAsync() }
        }

        /// Enqueues an ordered mute/unmute transition on the exact same serial queue so no
        /// in-flight volume write can ever race ahead of or overwrite a mute/restore sequence.
        func enqueueOrdered(clearOutputVolume: Bool = false, clearInputVolume: Bool = false, _ block: @escaping @Sendable () -> Void) {
            let shouldSchedule = state.withLock { pending -> Bool in
                if clearOutputVolume { pending.outputVolume = nil }
                if clearInputVolume { pending.inputVolume = nil }
                pending.orderedCommands.append(block)
                if pending.scheduled { return false }
                pending.scheduled = true
                return true
            }
            if shouldSchedule { flushAsync() }
        }

        private func flushAsync() {
            queue.async { [weak self] in
                while let self {
                    let batch = self.state.withLock { pending -> ([@Sendable () -> Void], (AudioDeviceID, Double)?, (AudioDeviceID, Double)?) in
                        let cmds = pending.orderedCommands
                        let out = pending.outputVolume
                        let inp = pending.inputVolume
                        pending.orderedCommands.removeAll(keepingCapacity: true)
                        pending.outputVolume = nil
                        pending.inputVolume = nil
                        if cmds.isEmpty && out == nil && inp == nil {
                            pending.scheduled = false
                        }
                        return (cmds, out, inp)
                    }
                    if batch.0.isEmpty && batch.1 == nil && batch.2 == nil { break }
                    for cmd in batch.0 {
                        cmd()
                    }
                    if let (dev, vol) = batch.1 {
                        CoreAudioHelper.writeVolume(deviceID: dev, scope: kAudioDevicePropertyScopeOutput, value: vol)
                    }
                    if let (dev, vol) = batch.2 {
                        CoreAudioHelper.writeVolume(deviceID: dev, scope: kAudioDevicePropertyScopeInput, value: vol)
                    }
                }
            }
        }
    }

    private let hardwareWriter = CoalescedHardwareWriter()

    // CoreAudio listeners are plain C callbacks on purpose: Swift wraps a closure in a new block on
    // every call, so `AudioObjectRemovePropertyListenerBlock` never matches the block that was added
    // and each device switch would leave one more live listener behind.
    private static let hardwareListener: AudioObjectPropertyListenerProc = { _, _, _, _ in
        DispatchQueue.main.async {
            MainActor.assumeIsolated { AudioEngine.shared.scheduleHardwareRefresh() }
        }
        return noErr
    }
    private static let levelListener: AudioObjectPropertyListenerProc = { _, _, _, _ in
        DispatchQueue.main.async {
            MainActor.assumeIsolated { AudioEngine.shared.scheduleLevelRefresh() }
        }
        return noErr
    }

    private init() {
        if let raw = UserDefaults.standard.dictionary(forKey: savedVolumesKey) as? [String: Double] {
            savedVolumes = raw
        } else if let rawAny = UserDefaults.standard.dictionary(forKey: savedVolumesKey) {
            for (k, v) in rawAny {
                if let d = v as? Double { savedVolumes[k] = d }
                else if let s = v as? String, let d = Double(s) { savedVolumes[k] = d }
            }
        }
        // Process ids are reused after a restart, so a level stored under one could land on another app.
        savedVolumes = savedVolumes.filter { !Self.isTransientAppID($0.key) }
    }

    static func isTransientAppID(_ id: String) -> Bool {
        id.hasPrefix("pid:")
    }

    public func start() {
        installHardwareListeners()
        refreshAll()
    }

    private func scheduleHardwareRefresh() {
        hardwareRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.hardwareRefreshWork = nil
            self?.refreshAll()
        }
        hardwareRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func scheduleLevelRefresh() {
        guard isPanelVisible else { return }
        levelRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.levelRefreshWork = nil
            self?.refreshMasterLevels()
        }
        levelRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    public func setPanelVisible(_ visible: Bool) {
        isPanelVisible = visible
        refreshTimer?.invalidate()
        refreshTimer = nil
        if visible {
            tapRetryAfter.removeAll()
            refreshAll()
            let t = Timer(timeInterval: 1.5, repeats: true) { _ in
                MainActor.assumeIsolated {
                    guard !ScrollActivityCoordinator.shared.isScrolling else { return }
                    AudioEngine.shared.refreshAudioApps()
                    AudioEngine.shared.refreshMasterLevels()
                }
            }
            t.tolerance = 0.4
            RunLoop.main.add(t, forMode: .common)
            refreshTimer = t
        } else {
            // Always clear transient drag flags when leaving the Mixer so polling can never stay paused
            isDraggingMasterOutput = false
            isDraggingMasterInput = false
            if !draggingAppIDs.isEmpty {
                draggingAppIDs.removeAll()
                persistSavedVolumes()
            }
        }
    }

    public func shutdown() {
        isPanelVisible = false
        hardwareRefreshWork?.cancel()
        hardwareRefreshWork = nil
        levelRefreshWork?.cancel()
        levelRefreshWork = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        isDraggingMasterOutput = false
        isDraggingMasterInput = false
        draggingAppIDs.removeAll()
        persistSavedVolumes()
        cancelAllRamps()
        stopAllTaps()
        removeAllListeners()
    }

    // MARK: - Smooth 120Hz Slider Ramp Engine

    private func startRamp(
        key: String,
        from start: Double,
        to target: Double,
        duration: CFTimeInterval? = nil,
        apply: @escaping (Double, Bool) -> Void,
        onComplete: @escaping () -> Void
    ) {
        let distance = abs(target - start)
        if distance < 0.002 {
            activeRamps.removeValue(forKey: key)
            stopRampTimerIfIdle()
            apply(target, true)
            onComplete()
            return
        }

        let resolvedDuration = duration ?? max(0.24, min(0.38, 0.22 + distance * 0.20))
        activeRamps[key] = VolumeRamp(
            start: start,
            target: target,
            startTime: CACurrentMediaTime(),
            duration: resolvedDuration,
            lastHardwareWrite: start,
            apply: apply,
            onComplete: onComplete
        )
        ensureRampTimerRunning()
    }

    private func cancelRamp(key: String) {
        guard activeRamps.removeValue(forKey: key) != nil else { return }
        if key == "master.output" {
            animatingTargetOutputVolume = nil
            isMutingMasterOutput = false
        } else if key == "master.input" {
            isMutingMasterInput = false
        }
        stopRampTimerIfIdle()
    }

    private func cancelAllRamps() {
        activeRamps.removeAll()
        animatingTargetOutputVolume = nil
        isMutingMasterOutput = false
        isMutingMasterInput = false
        rampTimer?.invalidate()
        rampTimer = nil
    }

    private func ensureRampTimerRunning() {
        guard rampTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.stepActiveRamps()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        rampTimer = timer
    }

    private func stopRampTimerIfIdle() {
        if activeRamps.isEmpty {
            rampTimer?.invalidate()
            rampTimer = nil
        }
    }

    private func stepActiveRamps() {
        guard !activeRamps.isEmpty else {
            stopRampTimerIfIdle()
            return
        }
        let now = CACurrentMediaTime()
        let keys = Array(activeRamps.keys)
        var finished: [(String, () -> Void)] = []

        for key in keys {
            guard var ramp = activeRamps[key] else { continue }
            let elapsed = max(0.0, now - ramp.startTime)
            let progress = min(1.0, elapsed / ramp.duration)
            // Smooth cubic ease-out: responsive takeoff, soft landing on the target value.
            let eased = 1.0 - pow(1.0 - progress, 3.0)
            let current = progress >= 1.0 ? ramp.target : (ramp.start + (ramp.target - ramp.start) * eased)
            let shouldWriteHW = progress >= 1.0 || abs(current - ramp.lastHardwareWrite) >= 0.004
            if shouldWriteHW {
                ramp.lastHardwareWrite = current
                activeRamps[key] = ramp
            }
            ramp.apply(current, shouldWriteHW)
            if progress >= 1.0 {
                activeRamps.removeValue(forKey: key)
                finished.append((key, ramp.onComplete))
            }
        }

        for (_, completion) in finished {
            completion()
        }
        stopRampTimerIfIdle()
    }

    // MARK: - Device Switching & Master Controls

    public var currentOutputDevice: AudioDeviceItem? {
        outputDevices.first(where: { $0.id == currentOutputID })
    }

    public var currentInputDevice: AudioDeviceItem? {
        inputDevices.first(where: { $0.id == currentInputID })
    }

    public func selectOutputDevice(_ deviceID: AudioDeviceID) {
        guard deviceID != currentOutputID else { return }
        cancelRamp(key: "master.output")
        masterOutputIgnoreCallbacksUntil = 0
        CoreAudioHelper.writeDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice, deviceID: deviceID)
        CoreAudioHelper.writeDeviceID(selector: kAudioHardwarePropertyDefaultSystemOutputDevice, deviceID: deviceID)
        currentOutputID = deviceID
        rebindDeviceListeners()
        refreshMasterLevels()
        rebuildActiveTapsForCurrentOutput()
    }

    public func selectInputDevice(_ deviceID: AudioDeviceID) {
        guard deviceID != currentInputID else { return }
        cancelRamp(key: "master.input")
        masterInputIgnoreCallbacksUntil = 0
        CoreAudioHelper.writeDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice, deviceID: deviceID)
        currentInputID = deviceID
        rebindDeviceListeners()
        refreshMasterLevels()
    }

    public func setDraggingMasterOutput(_ dragging: Bool) {
        isDraggingMasterOutput = dragging
        if dragging {
            cancelRamp(key: "master.output")
        } else {
            masterOutputIgnoreCallbacksUntil = CACurrentMediaTime() + 0.16
        }
    }

    /// Zero-stutter live volume update during slider dragging: coalesces CoreAudio writes off the main thread
    /// without mutating `@Published outputVolume` on every drag pixel.
    public func applyLiveMasterOutputVolume(_ value: Double) {
        let clamped = min(1.0, max(0.0, value))
        cancelRamp(key: "master.output")
        masterOutputIgnoreCallbacksUntil = CACurrentMediaTime() + 0.16
        guard currentOutputID != kAudioObjectUnknown else { return }
        let devID = currentOutputID
        if clamped > 0.005 && outputMuted {
            outputMuted = false
            hardwareWriter.enqueueOrdered(clearOutputVolume: true) {
                CoreAudioHelper.writeMute(deviceID: devID, scope: kAudioDevicePropertyScopeOutput, muted: false)
            }
        }
        hardwareWriter.enqueueOutput(deviceID: devID, volume: clamped)
    }

    public func setMasterOutputVolume(_ value: Double) {
        let clamped = min(1.0, max(0.0, value))
        if activeRamps["master.output"] != nil && abs(clamped - outputVolume) < 0.0005 {
            return
        }
        cancelRamp(key: "master.output")
        outputVolume = clamped
        masterOutputIgnoreCallbacksUntil = CACurrentMediaTime() + 0.14
        guard currentOutputID != kAudioObjectUnknown else { return }
        let devID = currentOutputID
        if clamped > 0.005 && outputMuted {
            outputMuted = false
            hardwareWriter.enqueueOrdered(clearOutputVolume: true) {
                CoreAudioHelper.writeMute(deviceID: devID, scope: kAudioDevicePropertyScopeOutput, muted: false)
            }
        }
        hardwareWriter.enqueueOutput(deviceID: devID, volume: clamped)
    }

    public func animateMasterOutputVolume(to value: Double) {
        let target = min(1.0, max(0.0, value))
        let start = outputMuted ? 0.0 : outputVolume
        isMutingMasterOutput = false
        animatingTargetOutputVolume = target

        let devID = currentOutputID
        if target > 0.005 && outputMuted {
            if devID != kAudioObjectUnknown {
                hardwareWriter.enqueueOrdered(clearOutputVolume: true) {
                    CoreAudioHelper.writeVolume(deviceID: devID, scope: kAudioDevicePropertyScopeOutput, value: start)
                    CoreAudioHelper.writeMute(deviceID: devID, scope: kAudioDevicePropertyScopeOutput, muted: false)
                }
            }
            outputMuted = false
            outputVolume = start
        }

        startRamp(
            key: "master.output",
            from: start,
            to: target,
            apply: { [weak self] current, writeHW in
                guard let self else { return }
                self.outputVolume = current
                if writeHW && devID != kAudioObjectUnknown && self.currentOutputID == devID {
                    self.hardwareWriter.enqueueOutput(deviceID: devID, volume: current)
                }
            },
            onComplete: { [weak self] in
                guard let self else { return }
                self.outputVolume = target
                if devID != kAudioObjectUnknown && self.currentOutputID == devID {
                    self.hardwareWriter.enqueueOutput(deviceID: devID, volume: target)
                }
                self.masterOutputIgnoreCallbacksUntil = CACurrentMediaTime() + 0.12
                self.animatingTargetOutputVolume = nil
            }
        )
    }

    public func toggleMasterOutputMute() {
        guard currentOutputID != kAudioObjectUnknown else { return }
        let devID = currentOutputID

        if outputMuted || isMutingMasterOutput {
            // Unmute and smoothly glide up to saved level on the serialized hardware queue
            let target = max(0.10, isMutingMasterOutput ? savedMasterOutputBeforeMute : (outputVolume > 0.01 ? outputVolume : savedMasterOutputBeforeMute))
            let start = outputMuted ? 0.0 : outputVolume
            isMutingMasterOutput = false
            animatingTargetOutputVolume = target

            if outputMuted {
                hardwareWriter.enqueueOrdered(clearOutputVolume: true) {
                    CoreAudioHelper.writeVolume(deviceID: devID, scope: kAudioDevicePropertyScopeOutput, value: start)
                    CoreAudioHelper.writeMute(deviceID: devID, scope: kAudioDevicePropertyScopeOutput, muted: false)
                }
                outputMuted = false
                outputVolume = start
            }

            startRamp(
                key: "master.output",
                from: start,
                to: target,
                duration: 0.26,
                apply: { [weak self] current, writeHW in
                    guard let self else { return }
                    self.outputVolume = current
                    if writeHW && self.currentOutputID == devID {
                        self.hardwareWriter.enqueueOutput(deviceID: devID, volume: current)
                    }
                },
                onComplete: { [weak self] in
                    guard let self else { return }
                    self.outputVolume = target
                    if self.currentOutputID == devID {
                        self.hardwareWriter.enqueueOutput(deviceID: devID, volume: target)
                    }
                    self.masterOutputIgnoreCallbacksUntil = CACurrentMediaTime() + 0.12
                    self.animatingTargetOutputVolume = nil
                }
            )
        } else {
            // Smoothly glide down to 0, then engage hardware mute and restore saved volume atomically on serial queue
            let start = outputVolume
            // Mid-glide the current level is only a passing value; restore where it was heading.
            let level = activeRamps["master.output"]?.target ?? start
            if level > 0.01 { savedMasterOutputBeforeMute = level }
            let restoreVol = savedMasterOutputBeforeMute
            isMutingMasterOutput = true
            animatingTargetOutputVolume = 0.0

            startRamp(
                key: "master.output",
                from: start,
                to: 0.0,
                duration: 0.24,
                apply: { [weak self] current, writeHW in
                    guard let self else { return }
                    self.outputVolume = current
                    if writeHW && self.currentOutputID == devID {
                        self.hardwareWriter.enqueueOutput(deviceID: devID, volume: current)
                    }
                },
                onComplete: { [weak self] in
                    guard let self else { return }
                    self.isMutingMasterOutput = false
                    self.outputMuted = true
                    self.outputVolume = restoreVol
                    if self.currentOutputID == devID {
                        self.hardwareWriter.enqueueOrdered(clearOutputVolume: true) {
                            CoreAudioHelper.writeMute(deviceID: devID, scope: kAudioDevicePropertyScopeOutput, muted: true)
                            CoreAudioHelper.writeVolume(deviceID: devID, scope: kAudioDevicePropertyScopeOutput, value: restoreVol)
                        }
                    }
                    self.masterOutputIgnoreCallbacksUntil = CACurrentMediaTime() + 0.14
                    self.animatingTargetOutputVolume = nil
                }
            )
        }
    }

    public func setDraggingMasterInput(_ dragging: Bool) {
        isDraggingMasterInput = dragging
        if dragging {
            cancelRamp(key: "master.input")
        } else {
            masterInputIgnoreCallbacksUntil = CACurrentMediaTime() + 0.16
        }
    }

    public func applyLiveMasterInputVolume(_ value: Double) {
        let clamped = min(1.0, max(0.0, value))
        cancelRamp(key: "master.input")
        masterInputIgnoreCallbacksUntil = CACurrentMediaTime() + 0.16
        guard currentInputID != kAudioObjectUnknown else { return }
        let devID = currentInputID
        if clamped > 0.005 && inputMuted {
            inputMuted = false
            hardwareWriter.enqueueOrdered(clearInputVolume: true) {
                CoreAudioHelper.writeMute(deviceID: devID, scope: kAudioDevicePropertyScopeInput, muted: false)
            }
        }
        hardwareWriter.enqueueInput(deviceID: devID, volume: clamped)
    }

    public func setMasterInputVolume(_ value: Double) {
        let clamped = min(1.0, max(0.0, value))
        if activeRamps["master.input"] != nil && abs(clamped - inputVolume) < 0.0005 {
            return
        }
        cancelRamp(key: "master.input")
        inputVolume = clamped
        masterInputIgnoreCallbacksUntil = CACurrentMediaTime() + 0.14
        guard currentInputID != kAudioObjectUnknown else { return }
        let devID = currentInputID
        if clamped > 0.005 && inputMuted {
            inputMuted = false
            hardwareWriter.enqueueOrdered(clearInputVolume: true) {
                CoreAudioHelper.writeMute(deviceID: devID, scope: kAudioDevicePropertyScopeInput, muted: false)
            }
        }
        hardwareWriter.enqueueInput(deviceID: devID, volume: clamped)
    }

    public func toggleMasterInputMute() {
        guard currentInputID != kAudioObjectUnknown else { return }
        let devID = currentInputID

        if inputMuted || isMutingMasterInput {
            let target = max(0.15, isMutingMasterInput ? savedMasterInputBeforeMute : (inputVolume > 0.01 ? inputVolume : savedMasterInputBeforeMute))
            let start = inputMuted ? 0.0 : inputVolume
            isMutingMasterInput = false

            if inputMuted {
                hardwareWriter.enqueueOrdered(clearInputVolume: true) {
                    CoreAudioHelper.writeVolume(deviceID: devID, scope: kAudioDevicePropertyScopeInput, value: start)
                    CoreAudioHelper.writeMute(deviceID: devID, scope: kAudioDevicePropertyScopeInput, muted: false)
                }
                inputMuted = false
                inputVolume = start
            }

            startRamp(
                key: "master.input",
                from: start,
                to: target,
                duration: 0.24,
                apply: { [weak self] current, writeHW in
                    guard let self else { return }
                    self.inputVolume = current
                    if writeHW && self.currentInputID == devID {
                        self.hardwareWriter.enqueueInput(deviceID: devID, volume: current)
                    }
                },
                onComplete: { [weak self] in
                    guard let self else { return }
                    self.inputVolume = target
                    if self.currentInputID == devID {
                        self.hardwareWriter.enqueueInput(deviceID: devID, volume: target)
                    }
                    self.masterInputIgnoreCallbacksUntil = CACurrentMediaTime() + 0.12
                }
            )
        } else {
            let start = inputVolume
            let level = activeRamps["master.input"]?.target ?? start
            if level > 0.01 { savedMasterInputBeforeMute = level }
            let restoreVol = savedMasterInputBeforeMute
            isMutingMasterInput = true

            startRamp(
                key: "master.input",
                from: start,
                to: 0.0,
                duration: 0.22,
                apply: { [weak self] current, writeHW in
                    guard let self else { return }
                    self.inputVolume = current
                    if writeHW && self.currentInputID == devID {
                        self.hardwareWriter.enqueueInput(deviceID: devID, volume: current)
                    }
                },
                onComplete: { [weak self] in
                    guard let self else { return }
                    self.isMutingMasterInput = false
                    self.inputMuted = true
                    self.inputVolume = restoreVol
                    if self.currentInputID == devID {
                        self.hardwareWriter.enqueueOrdered(clearInputVolume: true) {
                            CoreAudioHelper.writeMute(deviceID: devID, scope: kAudioDevicePropertyScopeInput, muted: true)
                            CoreAudioHelper.writeVolume(deviceID: devID, scope: kAudioDevicePropertyScopeInput, value: restoreVol)
                        }
                    }
                    self.masterInputIgnoreCallbacksUntil = CACurrentMediaTime() + 0.14
                }
            )
        }
    }

    // MARK: - Per-App Volume Controls

    public func setDraggingApp(_ appID: String, dragging: Bool) {
        if dragging {
            draggingAppIDs.insert(appID)
            cancelRamp(key: "app:\(appID)")
        } else {
            draggingAppIDs.remove(appID)
        }
    }

    /// Ultra-fast live gain update while dragging an app slider: writes directly to the lock-free
    /// audio tap ramp box without publishing `@Published apps` or hitting UserDefaults on every pixel.
    public func applyLiveAppVolume(_ value: Double, for appID: String) {
        let clamped = min(AudioGainMath.maxVolume, max(0.0, value))
        cancelRamp(key: "app:\(appID)")
        if clamped > 0.005 {
            mutedAppIDs.remove(appID)
            savedUnmutedBeforeMute[appID] = clamped
        }
        if abs(clamped - 1.0) <= 0.005 {
            savedVolumes.removeValue(forKey: appID)
        } else {
            savedVolumes[appID] = clamped
        }
        guard let idx = apps.firstIndex(where: { $0.id == appID }) else { return }
        let isMuted = clamped <= 0.001
        let needsTap = isMuted || abs(clamped - 1.0) > 0.005
        if needsTap, #available(macOS 14.2, *),
           let existing = activeTaps[appID] as? ProcessTapSession,
           let outUID = currentOutputDevice?.uid,
           existing.outputDeviceUID == outUID,
           existing.processObjectIDs == apps[idx].processObjectIDs {
            let gain: Float = isMuted ? 0.0 : AudioGainMath.linearGain(for: clamped)
            existing.updateGain(gain)
        } else {
            var copy = apps[idx]
            copy.volume = clamped
            copy.isMuted = isMuted
            syncTap(for: copy)
        }
    }

    public func setAppVolume(_ value: Double, for appID: String) {
        let clamped = min(AudioGainMath.maxVolume, max(0.0, value))
        let rampKey = "app:\(appID)"
        if activeRamps[rampKey] != nil,
           let idx = apps.firstIndex(where: { $0.id == appID }),
           abs(clamped - apps[idx].volume) < 0.0005 {
            return
        }
        cancelRamp(key: rampKey)

        if clamped > 0.005 {
            mutedAppIDs.remove(appID)
            savedUnmutedBeforeMute[appID] = clamped
        }
        if abs(clamped - 1.0) <= 0.005 {
            savedVolumes.removeValue(forKey: appID)
        } else {
            savedVolumes[appID] = clamped
        }
        schedulePersistSavedVolumes()

        if let idx = apps.firstIndex(where: { $0.id == appID }) {
            apps[idx].volume = clamped
            apps[idx].isMuted = clamped <= 0.001
            if clamped > 0.005 { apps[idx].savedUnmutedVolume = clamped }
            syncTap(for: apps[idx])
        }
    }

    public func toggleAppMute(for appID: String) {
        guard let idx = apps.firstIndex(where: { $0.id == appID }) else { return }
        let rampKey = "app:\(appID)"
        let currentlyMuted = apps[idx].isMuted || apps[idx].volume <= 0.001 || mutedAppIDs.contains(appID)

        if currentlyMuted {
            mutedAppIDs.remove(appID)
            let target = max(0.15, savedUnmutedBeforeMute[appID] ?? apps[idx].savedUnmutedVolume)
            let start = apps[idx].isMuted ? 0.0 : apps[idx].volume
            if abs(target - 1.0) <= 0.005 {
                savedVolumes.removeValue(forKey: appID)
            } else {
                savedVolumes[appID] = target
            }
            persistSavedVolumes()

            apps[idx].isMuted = false
            apps[idx].volume = start
            apps[idx].savedUnmutedVolume = target

            startRamp(
                key: rampKey,
                from: start,
                to: target,
                duration: 0.26,
                apply: { [weak self] current, _ in
                    guard let self, let i = self.apps.firstIndex(where: { $0.id == appID }) else { return }
                    self.apps[i].isMuted = false
                    self.apps[i].volume = current
                    self.syncTap(for: self.apps[i])
                },
                onComplete: { [weak self] in
                    guard let self, let i = self.apps.firstIndex(where: { $0.id == appID }) else { return }
                    self.apps[i].isMuted = false
                    self.apps[i].volume = target
                    self.apps[i].savedUnmutedVolume = target
                    self.syncTap(for: self.apps[i])
                }
            )
        } else {
            let start = apps[idx].volume
            let level = activeRamps[rampKey]?.target ?? start
            savedUnmutedBeforeMute[appID] = level
            apps[idx].savedUnmutedVolume = level
            mutedAppIDs.insert(appID)
            savedVolumes[appID] = 0.0
            persistSavedVolumes()

            startRamp(
                key: rampKey,
                from: start,
                to: 0.0,
                duration: 0.22,
                apply: { [weak self] current, _ in
                    guard let self, let i = self.apps.firstIndex(where: { $0.id == appID }) else { return }
                    self.apps[i].isMuted = false
                    self.apps[i].volume = current
                    self.syncTap(for: self.apps[i])
                },
                onComplete: { [weak self] in
                    guard let self, let i = self.apps.firstIndex(where: { $0.id == appID }) else { return }
                    self.apps[i].isMuted = true
                    self.apps[i].volume = 0.0
                    self.syncTap(for: self.apps[i])
                }
            )
        }
    }

    public func resetAppVolume(for appID: String) {
        mutedAppIDs.remove(appID)
        savedVolumes.removeValue(forKey: appID)
        savedUnmutedBeforeMute.removeValue(forKey: appID)
        persistSavedVolumes()

        guard let idx = apps.firstIndex(where: { $0.id == appID }) else { return }
        let start = apps[idx].isMuted ? 0.0 : apps[idx].volume
        apps[idx].isMuted = false
        apps[idx].volume = start
        apps[idx].savedUnmutedVolume = 1.0

        startRamp(
            key: "app:\(appID)",
            from: start,
            to: 1.0,
            apply: { [weak self] current, _ in
                guard let self, let i = self.apps.firstIndex(where: { $0.id == appID }) else { return }
                self.apps[i].isMuted = false
                self.apps[i].volume = current
                self.syncTap(for: self.apps[i])
            },
            onComplete: { [weak self] in
                guard let self, let i = self.apps.firstIndex(where: { $0.id == appID }) else { return }
                self.apps[i].isMuted = false
                self.apps[i].volume = 1.0
                self.apps[i].savedUnmutedVolume = 1.0
                self.syncTap(for: self.apps[i])
            }
        )
    }

    public func resetAllAppVolumes() {
        mutedAppIDs.removeAll()
        savedVolumes.removeAll()
        savedUnmutedBeforeMute.removeAll()
        persistSavedVolumes()

        var startedAny = false
        for idx in apps.indices {
            let appID = apps[idx].id
            let start = apps[idx].isMuted ? 0.0 : apps[idx].volume
            if abs(start - 1.0) > 0.002 || apps[idx].isMuted {
                startedAny = true
                apps[idx].isMuted = false
                apps[idx].volume = start
                apps[idx].savedUnmutedVolume = 1.0
                startRamp(
                    key: "app:\(appID)",
                    from: start,
                    to: 1.0,
                    apply: { [weak self] current, _ in
                        guard let self, let i = self.apps.firstIndex(where: { $0.id == appID }) else { return }
                        self.apps[i].isMuted = false
                        self.apps[i].volume = current
                        self.syncTap(for: self.apps[i])
                    },
                    onComplete: { [weak self] in
                        guard let self, let i = self.apps.firstIndex(where: { $0.id == appID }) else { return }
                        self.apps[i].isMuted = false
                        self.apps[i].volume = 1.0
                        self.apps[i].savedUnmutedVolume = 1.0
                        self.syncTap(for: self.apps[i])
                    }
                )
            } else {
                apps[idx].volume = 1.0
                apps[idx].isMuted = false
                apps[idx].savedUnmutedVolume = 1.0
            }
        }
        if !startedAny {
            stopAllTaps()
        }
    }

    // MARK: - Refresh Pipeline

    public func refreshAll() {
        let allIDs = CoreAudioHelper.readObjectIDList(selector: kAudioHardwarePropertyDevices)
        var outputs: [AudioDeviceItem] = []
        var inputs: [AudioDeviceItem] = []

        for devID in allIDs {
            guard let uid = CoreAudioHelper.readStringProperty(objectID: devID, selector: kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix("com.kerno.tap."),
                  !uid.contains("CADefaultDeviceAggregate") else { continue }
            let name = CoreAudioHelper.readStringProperty(objectID: devID, selector: kAudioObjectPropertyName) ?? uid
            let transport = CoreAudioHelper.readUInt32Property(objectID: devID, selector: kAudioDevicePropertyTransportType) ?? 0
            let outCh = CoreAudioHelper.channelCount(deviceID: devID, scope: kAudioDevicePropertyScopeOutput)
            let inCh = CoreAudioHelper.channelCount(deviceID: devID, scope: kAudioDevicePropertyScopeInput)

            if outCh > 0 {
                outputs.append(AudioDeviceItem(id: devID, uid: uid, name: name, transportType: transport, isOutput: true, isInput: inCh > 0))
            }
            if inCh > 0 {
                inputs.append(AudioDeviceItem(id: devID, uid: uid, name: name, transportType: transport, isOutput: outCh > 0, isInput: true))
            }
        }

        let prevOutput = currentOutputID
        let nextOutputID = CoreAudioHelper.readDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice) ?? outputs.first?.id ?? kAudioObjectUnknown
        let nextInputID = CoreAudioHelper.readDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice) ?? inputs.first?.id ?? kAudioObjectUnknown
        if outputDevices != outputs { outputDevices = outputs }
        if inputDevices != inputs { inputDevices = inputs }
        if currentOutputID != nextOutputID { currentOutputID = nextOutputID }
        if currentInputID != nextInputID { currentInputID = nextInputID }

        rebindDeviceListeners()
        if isPanelVisible {
            refreshMasterLevels()
        }
        // When hidden and no per-app overrides/taps exist, skip enumerating processes & icons completely
        let needsBackgroundAppSync = isPanelVisible || !savedVolumes.isEmpty || !mutedAppIDs.isEmpty || !activeTaps.isEmpty
        let outputChanged = prevOutput != kAudioObjectUnknown && prevOutput != currentOutputID
        if outputChanged {
            tapRetryAfter.removeAll()
            if !draggingAppIDs.isEmpty {
                // The app list is frozen during a drag, so move the existing taps over from it.
                rebuildActiveTapsForCurrentOutput()
            } else {
                // `refreshAudioApps` recreates every tap from a fresh app list. `apps` can't be used
                // here: it isn't updated while the panel is hidden, and per-app levels would be lost.
                stopAllTaps()
            }
        }
        if needsBackgroundAppSync {
            refreshAudioApps()
        }
    }

    private func refreshMasterLevels() {
        let now = CACurrentMediaTime()
        if currentOutputID != kAudioObjectUnknown && !isDraggingMasterOutput && activeRamps["master.output"] == nil && now >= masterOutputIgnoreCallbacksUntil {
            if let vol = CoreAudioHelper.readVolume(deviceID: currentOutputID, scope: kAudioDevicePropertyScopeOutput) {
                if !outputSupportsVolume { outputSupportsVolume = true }
                if abs(outputVolume - vol) > 0.001 { outputVolume = vol }
            } else if outputSupportsVolume {
                outputSupportsVolume = false
            }
            let muted = CoreAudioHelper.readMute(deviceID: currentOutputID, scope: kAudioDevicePropertyScopeOutput)
            if outputMuted != muted { outputMuted = muted }
        }
        if currentInputID != kAudioObjectUnknown && !isDraggingMasterInput && activeRamps["master.input"] == nil && now >= masterInputIgnoreCallbacksUntil {
            if let vol = CoreAudioHelper.readVolume(deviceID: currentInputID, scope: kAudioDevicePropertyScopeInput) {
                if !inputSupportsVolume { inputSupportsVolume = true }
                if abs(inputVolume - vol) > 0.001 { inputVolume = vol }
            } else if inputSupportsVolume {
                inputSupportsVolume = false
            }
            let muted = CoreAudioHelper.readMute(deviceID: currentInputID, scope: kAudioDevicePropertyScopeInput)
            if inputMuted != muted { inputMuted = muted }
        }
    }

    private func refreshAudioApps() {
        guard draggingAppIDs.isEmpty else { return }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let runningApps = NSWorkspace.shared.runningApplications
        var appByPID: [pid_t: NSRunningApplication] = [:]
        var appByBundlePath: [String: NSRunningApplication] = [:]
        for ra in runningApps where !ra.isTerminated {
            appByPID[ra.processIdentifier] = ra
            if let path = ra.bundleURL?.standardizedFileURL.path {
                appByBundlePath[path] = ra
            }
        }

        let procObjects = CoreAudioHelper.readObjectIDList(selector: kAudioHardwarePropertyProcessObjectList)
        struct Bucket {
            var name: String
            var bundleID: String?
            var icon: NSImage?
            var objectIDs: [AudioObjectID]
            var isPlaying: Bool
        }
        var grouped: [String: Bucket] = [:]

        for objID in procObjects {
            guard let pid = CoreAudioHelper.readPIDProperty(objectID: objID), pid > 0, pid != myPID else { continue }
            let isRunningOut = (CoreAudioHelper.readUInt32Property(objectID: objID, selector: kAudioProcessPropertyIsRunningOutput) ?? 0) != 0
            let rawBundle = CoreAudioHelper.readStringProperty(objectID: objID, selector: kAudioProcessPropertyBundleID)

            // Resolve helper processes (Chromium / WebKit / Electron) to their owning .app
            var ownerApp = appByPID[pid]
            if ownerApp == nil || ownerApp?.activationPolicy != .regular {
                if let execPath = executablePath(for: pid), let range = execPath.range(of: ".app/") {
                    let appPath = String(execPath[..<range.lowerBound]) + ".app"
                    if let parent = appByBundlePath[appPath] {
                        ownerApp = parent
                    }
                }
            }

            let resolvedBundle = ownerApp?.bundleIdentifier ?? rawBundle
            if let bid = resolvedBundle, bid.hasPrefix("com.apple.audio.") || bid == Bundle.main.bundleIdentifier {
                continue
            }

            // Show apps that are currently outputting audio OR are known regular GUI apps with an audio client
            let isRegularApp = ownerApp?.activationPolicy == .regular
            guard isRunningOut || isRegularApp else { continue }

            let key = resolvedBundle ?? "pid:\(pid)"
            let displayName = ownerApp?.localizedName ?? resolvedBundle?.components(separatedBy: ".").last ?? "App \(pid)"

            if var existing = grouped[key] {
                existing.objectIDs.append(objID)
                existing.isPlaying = existing.isPlaying || isRunningOut
                grouped[key] = existing
            } else {
                var iconCopy: NSImage?
                if isPanelVisible {
                    if let cached = appIconCache[key] {
                        iconCopy = cached
                    } else if let src = ownerApp?.icon?.copy() as? NSImage {
                        src.size = NSSize(width: 24, height: 24)
                        appIconCache[key] = src
                        iconCopy = src
                    }
                }
                grouped[key] = Bucket(
                    name: displayName,
                    bundleID: resolvedBundle,
                    icon: iconCopy,
                    objectIDs: [objID],
                    isPlaying: isRunningOut
                )
            }
        }

        var nextItems: [AudioAppItem] = []
        let existingByID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        for (key, bucket) in grouped {
            let isAnimating = activeRamps["app:\(key)"] != nil
            if isAnimating, let currentApp = existingByID[key] {
                let item = AudioAppItem(
                    id: key,
                    name: bucket.name,
                    bundleID: bucket.bundleID,
                    icon: bucket.icon,
                    processObjectIDs: bucket.objectIDs.sorted(),
                    isPlaying: bucket.isPlaying,
                    volume: currentApp.volume,
                    isMuted: currentApp.isMuted,
                    savedUnmutedVolume: currentApp.savedUnmutedVolume
                )
                nextItems.append(item)
                continue
            }
            let isMuted = mutedAppIDs.contains(key)
            let vol = isMuted ? 0.0 : (savedVolumes[key] ?? 1.0)
            let unmutedFallback = savedUnmutedBeforeMute[key] ?? (vol > 0.01 ? vol : 1.0)
            let item = AudioAppItem(
                id: key,
                name: bucket.name,
                bundleID: bucket.bundleID,
                icon: bucket.icon,
                processObjectIDs: bucket.objectIDs.sorted(),
                isPlaying: bucket.isPlaying,
                volume: vol,
                isMuted: isMuted || vol <= 0.001,
                savedUnmutedVolume: unmutedFallback
            )
            nextItems.append(item)
        }

        nextItems.sort { lhs, rhs in
            if lhs.isPlaying != rhs.isPlaying { return lhs.isPlaying }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let activeIDs = Set(nextItems.map(\.id))
        if appIconCache.count > activeIDs.count + 8 {
            appIconCache = appIconCache.filter { activeIDs.contains($0.key) }
        }

        // Only publish `@Published apps` when the panel is visible and the list actually changed,
        // preventing hidden SwiftUI re-renders & CoreUI icon rasterization on background CoreAudio events.
        if isPanelVisible && !Self.appsMatch(apps, nextItems) {
            apps = nextItems
        }

        // Clean up taps for exited apps and sync active ones
        for staleID in Array(activeTaps.keys) where !activeIDs.contains(staleID) {
            stopTap(for: staleID)
        }
        for staleID in Array(tapRetryAfter.keys) where !activeIDs.contains(staleID) {
            forgetTapFailure(for: staleID)
        }
        for item in nextItems {
            syncTap(for: item)
        }
    }

    private static func appsMatch(_ a: [AudioAppItem], _ b: [AudioAppItem]) -> Bool {
        guard a.count == b.count else { return false }
        for i in a.indices {
            if a[i].id != b[i].id
                || a[i].name != b[i].name
                || a[i].isPlaying != b[i].isPlaying
                || a[i].isMuted != b[i].isMuted
                || abs(a[i].volume - b[i].volume) > 0.0005
                || a[i].processObjectIDs != b[i].processObjectIDs
                || (a[i].icon == nil) != (b[i].icon == nil) {
                return false
            }
        }
        return true
    }

    private func syncTap(for app: AudioAppItem) {
        let needsTap = app.isMuted || abs(app.volume - 1.0) > 0.005
        guard needsTap else {
            stopTap(for: app.id)
            forgetTapFailure(for: app.id)
            return
        }
        guard #available(macOS 14.2, *), let outUID = currentOutputDevice?.uid else { return }

        let targetGain: Float = app.isMuted ? 0.0 : AudioGainMath.linearGain(for: app.volume)
        if let existing = activeTaps[app.id] as? ProcessTapSession,
           existing.outputDeviceUID == outUID,
           existing.processObjectIDs == app.processObjectIDs {
            existing.updateGain(targetGain)
            return
        }

        stopTap(for: app.id)
        // Creating a tap briefly adds an audio device, which triggers another refresh. Without a pause
        // a tap that keeps failing would retry in a loop and keep the audio system busy.
        let now = CACurrentMediaTime()
        if let retryAt = tapRetryAfter[app.id], now < retryAt { return }
        if let created = ProcessTapSession(
            appID: app.id,
            processObjectIDs: app.processObjectIDs,
            outputDeviceUID: outUID,
            initialGain: targetGain
        ) {
            activeTaps[app.id] = created
            tapRetryAfter.removeAll()
            if tapErrorMessage != nil { tapErrorMessage = nil }
        } else {
            tapRetryAfter[app.id] = now + 2.0
            let message = AppStrings.t(
                "Разрешите «Запись аудио системы» для Kerno в Системных настройках.",
                "Allow System Audio Recording for Kerno in System Settings."
            )
            if tapErrorMessage != message { tapErrorMessage = message }
        }
    }

    private func forgetTapFailure(for appID: String) {
        guard tapRetryAfter.removeValue(forKey: appID) != nil else { return }
        if tapRetryAfter.isEmpty && tapErrorMessage != nil { tapErrorMessage = nil }
    }

    private func rebuildActiveTapsForCurrentOutput() {
        stopAllTaps()
        for app in apps {
            syncTap(for: app)
        }
    }

    private func stopTap(for appID: String) {
        if #available(macOS 14.2, *), let session = activeTaps.removeValue(forKey: appID) as? ProcessTapSession {
            session.stop()
        }
    }

    private func stopAllTaps() {
        if #available(macOS 14.2, *) {
            for session in activeTaps.values {
                (session as? ProcessTapSession)?.stop()
            }
        }
        activeTaps.removeAll()
    }

    private func schedulePersistSavedVolumes() {
        persistWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.persistSavedVolumes()
        }
        persistWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
    }

    private func persistSavedVolumes() {
        persistWorkItem?.cancel()
        persistWorkItem = nil
        UserDefaults.standard.set(savedVolumes.filter { !Self.isTransientAppID($0.key) }, forKey: savedVolumesKey)
    }

    private func executablePath(for pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return nil }
        return String(cString: buf)
    }

    // MARK: - CoreAudio Listeners

    private func removeAllListeners() {
        if listenersInstalled {
            listenersInstalled = false
            let selectors: [AudioObjectPropertySelector] = [
                kAudioHardwarePropertyDevices,
                kAudioHardwarePropertyDefaultOutputDevice,
                kAudioHardwarePropertyDefaultInputDevice,
                kAudioHardwarePropertyProcessObjectList
            ]
            for sel in selectors {
                var addr = AudioObjectPropertyAddress(
                    mSelector: sel,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListener(CoreAudioHelper.systemObject, &addr, Self.hardwareListener, nil)
            }
        }
        if observedOutputDevice != kAudioObjectUnknown {
            removeDeviceLevelListeners(deviceID: observedOutputDevice, scope: kAudioDevicePropertyScopeOutput)
            observedOutputDevice = kAudioObjectUnknown
        }
        if observedInputDevice != kAudioObjectUnknown {
            removeDeviceLevelListeners(deviceID: observedInputDevice, scope: kAudioDevicePropertyScopeInput)
            observedInputDevice = kAudioObjectUnknown
        }
    }

    private func installHardwareListeners() {
        guard !listenersInstalled else { return }
        listenersInstalled = true
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyProcessObjectList
        ]
        for sel in selectors {
            var addr = AudioObjectPropertyAddress(
                mSelector: sel,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListener(CoreAudioHelper.systemObject, &addr, Self.hardwareListener, nil)
        }
    }

    private func rebindDeviceListeners() {
        if observedOutputDevice != currentOutputID {
            if observedOutputDevice != kAudioObjectUnknown {
                removeDeviceLevelListeners(deviceID: observedOutputDevice, scope: kAudioDevicePropertyScopeOutput)
            }
            observedOutputDevice = currentOutputID
            if currentOutputID != kAudioObjectUnknown {
                addDeviceLevelListeners(deviceID: currentOutputID, scope: kAudioDevicePropertyScopeOutput)
            }
        }

        if observedInputDevice != currentInputID {
            if observedInputDevice != kAudioObjectUnknown {
                removeDeviceLevelListeners(deviceID: observedInputDevice, scope: kAudioDevicePropertyScopeInput)
            }
            observedInputDevice = currentInputID
            if currentInputID != kAudioObjectUnknown {
                addDeviceLevelListeners(deviceID: currentInputID, scope: kAudioDevicePropertyScopeInput)
            }
        }
    }

    private func addDeviceLevelListeners(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) {
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            kAudioDevicePropertyVolumeScalar,
            kAudioDevicePropertyMute
        ]
        for sel in selectors {
            var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementWildcard)
            AudioObjectAddPropertyListener(deviceID, &addr, Self.levelListener, nil)
        }
    }

    private func removeDeviceLevelListeners(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) {
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            kAudioDevicePropertyVolumeScalar,
            kAudioDevicePropertyMute
        ]
        for sel in selectors {
            var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementWildcard)
            AudioObjectRemovePropertyListener(deviceID, &addr, Self.levelListener, nil)
        }
    }
}
