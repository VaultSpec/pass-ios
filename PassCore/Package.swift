// swift-tools-version: 6.2
import PackageDescription

/// pass-core, the protocol shared with the other apps. PASS_CORE_PATH builds against a local checkout instead (with
/// its own PASS_CORE_XCFRAMEWORK for a local build of the library), to try a change to the core before its release.
let passCore: Package.Dependency = Context.environment["PASS_CORE_PATH"].map { .package(path: $0) }
    ?? .package(url: "https://github.com/VaultSpec/pass-core", exact: "0.4.1")

/// What the iPhone app, the Mac app, its SSH agent and the `vsp` CLI share: the protocol (pass-core), items,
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
        passCore,
    ],
    targets: [
        .target(
            name: "PassCore",
            dependencies: [
                .product(name: "VaultSpecAccount", package: "vaultspec-account"),
                .product(name: "VaultSpecPassCore", package: "pass-core"),
            ],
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
