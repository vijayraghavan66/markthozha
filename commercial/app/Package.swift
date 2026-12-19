// swift-tools-version:5.9
// Thozha commercial edition. Apple frameworks only — no third-party packages.
// Provenance: see commercial/PROVENANCE.md. Must not import or embed any file
// outside commercial/ (enforced by commercial/tools/provenance_check.py).
import PackageDescription
import Foundation

// Cross-platform shared core (Rust, commercial/core-rs). Build it first:
//   cargo build --release --manifest-path ../core-rs/Cargo.toml --target aarch64-apple-darwin
let coreLib = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../core-rs/target/aarch64-apple-darwin/release").standardized.path

let package = Package(
    name: "ThozhaPreview",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ThozhaCore", targets: ["ThozhaCore"]),
        .executable(name: "ThozhaPreview", targets: ["ThozhaPreview"]),
        .executable(name: "thozha-license", targets: ["ThozhaLicenseTool"]),
        .executable(name: "thozha-backup", targets: ["ThozhaBackupTool"]),
        .executable(name: "thozha-native-host", targets: ["ThozhaNativeHost"]),
        .executable(name: "thozha-benchmarks", targets: ["ThozhaBenchmarks"]),
    ],
    targets: [
        .systemLibrary(name: "CThozhaCore", path: "Sources/CThozhaCore"),
        .target(name: "ThozhaCore", dependencies: ["CThozhaCore"], path: "Sources/ThozhaCore",
                linkerSettings: [.unsafeFlags(["-L", coreLib])]),
        .target(name: "ThozhaAX", dependencies: ["ThozhaCore"], path: "Sources/ThozhaAX"),
        .executableTarget(name: "ThozhaPreview", dependencies: ["ThozhaCore", "ThozhaAX"],
                          path: "Sources/ThozhaPreview"),
        .executableTarget(name: "ThozhaLicenseTool", dependencies: ["ThozhaCore"],
                          path: "Sources/ThozhaLicenseTool"),
        .executableTarget(name: "ThozhaBackupTool", dependencies: ["ThozhaCore"],
                          path: "Sources/ThozhaBackupTool"),
        .executableTarget(name: "ThozhaNativeHost", dependencies: [], path: "Sources/ThozhaNativeHost"),
        .executableTarget(name: "ThozhaBenchmarks", dependencies: ["ThozhaCore"], path: "Sources/ThozhaBenchmarks"),
        .executableTarget(name: "ThozhaAcceptance", dependencies: ["ThozhaCore", "ThozhaAX"],
                          path: "Sources/ThozhaAcceptance"),
        .testTarget(name: "ThozhaCoreTests", dependencies: ["ThozhaCore", "ThozhaAX", "ThozhaPreview"], path: "Tests/ThozhaCoreTests"),
    ]
)
