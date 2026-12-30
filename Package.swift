// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DiskTracker",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "DiskTrackerCore", targets: ["DiskTrackerCore"]),
        .executable(name: "DiskTracker", targets: ["DiskTracker"])
    ],
    targets: [
        .target(
            name: "CSmartBridge",
            path: "Sources/CSmartBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "DiskTrackerCore",
            dependencies: ["CSmartBridge"],
            path: "Sources/DiskTrackerCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("DiskArbitration"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .executableTarget(
            name: "DiskTracker",
            dependencies: ["DiskTrackerCore"],
            path: "Sources/DiskTracker",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts"),
                .linkedFramework("IOKit"),
                .linkedFramework("DiskArbitration")
            ]
        ),
        .testTarget(
            name: "DiskTrackerTests",
            dependencies: ["DiskTrackerCore"],
            path: "Tests/DiskTrackerTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
