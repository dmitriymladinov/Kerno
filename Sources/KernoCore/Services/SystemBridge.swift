import Foundation
import IOKit

/// One object of the I/O Registry, the tree where macOS describes the hardware.
/// It gives its reference back by itself, so callers can walk the tree like any list.
final class RegistryNode {
    private let object: io_object_t

    private init(owning object: io_object_t) {
        self.object = object
    }

    deinit { IOObjectRelease(object) }

    /// Lends the raw object to `body`. The node cannot be released before `body` is done with it.
    func use<Result>(_ body: (io_object_t) -> Result) -> Result {
        withExtendedLifetime(self) { body(object) }
    }

    static func first(ofClass name: String) -> RegistryNode? {
        all(ofClass: name).first
    }

    static func all(ofClass name: String) -> [RegistryNode] {
        var found: io_iterator_t = 0
        IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &found)
        return collect(found)
    }

    var children: [RegistryNode] {
        var found: io_iterator_t = 0
        use { _ = IORegistryEntryGetChildIterator($0, kIOServicePlane, &found) }
        return Self.collect(found)
    }

    var properties: [String: Any] {
        var all: Unmanaged<CFMutableDictionary>?
        use { _ = IORegistryEntryCreateCFProperties($0, &all, kCFAllocatorDefault, 0) }
        return all?.takeRetainedValue() as? [String: Any] ?? [:]
    }

    /// Reads one property; much cheaper than `properties` for objects with many of them.
    func value<Value>(_ key: String, as type: Value.Type = Value.self) -> Value? {
        use { IORegistryEntryCreateCFProperty($0, key as CFString, nil, 0) }?.takeRetainedValue() as? Value
    }

    private static func collect(_ iterator: io_iterator_t) -> [RegistryNode] {
        guard iterator != 0 else { return [] }
        defer { IOObjectRelease(iterator) }
        return Array(AnyIterator {
            let next = IOIteratorNext(iterator)
            return next == 0 ? nil : RegistryNode(owning: next)
        })
    }
}

/// Functions macOS ships without public headers, looked up by name while the app runs.
/// A function missing from some macOS version is simply nil.
struct SystemLibrary: @unchecked Sendable {
    private let image: UnsafeMutableRawPointer?

    init(path: String) {
        image = dlopen(path, RTLD_LAZY)
    }

    func function<Signature>(_ name: String, as type: Signature.Type = Signature.self) -> Signature? {
        image.flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: type) }
    }
}
