// swift-tools-version: 6.2
import PackageDescription

/// pass-core, the protocol shared with the other apps. PASS_CORE_PATH builds against a local checkout instead (with
/// its own PASS_CORE_XCFRAMEWORK for a local build of the library), to try a change to the core before its release.
let passCore: Package.Dependency = Context.environment["PASS_CORE_PATH"].map { .package(path: $0) }
    ?? .package(url: "https://github.com/VaultSpec/pass-core", exact: "0.8.3")

/// What the iPhone app and the Mac app share around pass-core (which does the protocol, vsp and the agents): items,
/// the API client, storage and the store. No UI.
let package = Package(
    name: "PassCore",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "PassCore", targets: ["PassCore"]),
    ],
    dependencies: [
        // VaultSpec accounts (version 2): the Rust core and its Swift client
        .package(url: "https://github.com/VaultSpec/vaultspec-account", exact: "0.1.4"),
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
        .testTarget(
            name: "PassCoreTests",
            dependencies: ["PassCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
