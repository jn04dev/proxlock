// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ProxLock",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "ProxLockCore",
            targets: ["ProxLockCore"]
        ),
        .library(
            name: "ProxLockUI",
            targets: ["ProxLockUI"]
        ),
        .executable(
            name: "ProxLock",
            targets: ["ProxLockApp"]
        )
    ],
    targets: [
        .target(
            name: "ProxLockCore",
            dependencies: []
        ),
        .target(
            name: "ProxLockUI",
            dependencies: ["ProxLockCore"],
            linkerSettings: [
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "ProxLockApp",
            dependencies: ["ProxLockCore", "ProxLockUI"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("IOKit"),
                .linkedFramework("Security"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("LocalAuthentication")
            ]
        ),
        .testTarget(
            name: "ProxLockCoreTests",
            dependencies: ["ProxLockCore"]
        ),
        .testTarget(
            name: "ProxLockAppTests",
            dependencies: ["ProxLockApp", "ProxLockCore"]
        ),
        .testTarget(
            name: "ProxLockUITests",
            dependencies: ["ProxLockUI", "ProxLockCore"],
            linkerSettings: [
                .linkedFramework("AppKit")
            ]
        )
    ]
)
