import AppKit
import Foundation
import KernoCore

let supportDir = (try? FileManager.default.url(
    for: .applicationSupportDirectory,
    in: .userDomainMask,
    appropriateFor: nil,
    create: true
))?.appendingPathComponent("com.kerno.app", isDirectory: true)

let instanceGuard = SingleInstanceGuard()
if let supportDir, !instanceGuard.acquire(in: supportDir) {
    DistributedNotificationCenter.default().postNotificationName(
        AppCoordinator.reopenNotification,
        object: nil,
        userInfo: nil,
        deliverImmediately: true
    )
    exit(EXIT_SUCCESS)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let coordinator = AppCoordinator()
    app.delegate = coordinator
    // NSApplication does not retain its delegate.
    withExtendedLifetime(coordinator) { app.run() }
}
