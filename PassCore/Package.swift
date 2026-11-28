// swift-tools-version: 6.2
import PackageDescription

/// What the iPhone app, the Mac app, its SSH agent and the `vsp` CLI share: the protocol, items,
/// the API client, storage and the store. No UI.
let package = Package(
    name: "PassCore",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "PassCore", targets: ["PassCore"]),
    ],
    targets: [
        // Reference Argon2 C implementation (CC0), unmodified.
        .target(
            name: "CArgon2",
            exclude: ["src/LICENSE.txt", "src/README.txt"],
            cSettings: [.headerSearchPath("src"), .unsafeFlags(["-Os"])]
        ),
        .target(
            name: "PassCore",
            dependencies: ["CArgon2"],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
        .testTarget(
            name: "PassCoreTests",
            dependencies: ["PassCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
