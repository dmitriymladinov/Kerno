// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kerno",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "KernoCore", targets: ["KernoCore"]),
        .executable(name: "Kerno", targets: ["KernoApp"])
    ],
    targets: [
        .target(
            name: "NVMeSMARTBridge",
            path: "Sources/NVMeSMARTBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "KernoCore",
            dependencies: ["NVMeSMARTBridge"],
            path: "Sources/KernoCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("IOKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("NaturalLanguage"),
                .linkedFramework("AVFoundation")
            ]
        ),
        .executableTarget(
            name: "KernoApp",
            dependencies: ["KernoCore"],
            path: "Sources/KernoApp",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "KernoTests",
            dependencies: ["KernoCore"],
            path: "Tests/KernoTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
