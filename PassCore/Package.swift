// swift-tools-version: 6.2
import PackageDescription

/// What the iPhone app, the Mac app, its SSH agent and the `vsp` CLI share: the protocol, items,
/// the API client, storage and the store. No UI.
let package = Package(
    name: "PassCore",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "PassCore", targets: ["PassCore"]),
        .library(name: "VSPCLI", targets: ["VSPCLI"]),
        .executable(name: "vsp", targets: ["vsp"]),
    ],
    dependencies: [
        // VaultSpec accounts (version 2): the Rust core and its Swift client
        .package(url: "https://github.com/VaultSpec/vaultspec-account", exact: "0.1.2"),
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
            dependencies: ["CArgon2", .product(name: "VaultSpecAccount", package: "vaultspec-account")],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
        // The `vsp` command line: commands in VSPCLI (testable), a tiny executable around it.
        .target(name: "VSPCLI", dependencies: ["PassCore"]),
        .executableTarget(name: "vsp", dependencies: ["VSPCLI"]),
        .testTarget(name: "VSPCLITests", dependencies: ["VSPCLI", "PassCore"]),
        .testTarget(
            name: "PassCoreTests",
            dependencies: ["PassCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
