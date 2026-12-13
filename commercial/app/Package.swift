// swift-tools-version:5.9
// Thozha commercial edition. Apple frameworks only — no third-party packages.
// Provenance: see commercial/PROVENANCE.md. Must not import or embed any file
// outside commercial/ (enforced by commercial/tools/provenance_check.py).
import PackageDescription

let package = Package(
    name: "ThozhaPreview",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ThozhaCore", targets: ["ThozhaCore"]),
        .executable(name: "ThozhaPreview", targets: ["ThozhaPreview"]),
        .executable(name: "thozha-license", targets: ["ThozhaLicenseTool"]),
        .executable(name: "thozha-backup", targets: ["ThozhaBackupTool"]),
        .executable(name: "thozha-native-host", targets: ["ThozhaNativeHost"]),
    ],
    targets: [
        .target(name: "ThozhaCore", path: "Sources/ThozhaCore"),
        .target(name: "ThozhaAX", dependencies: ["ThozhaCore"], path: "Sources/ThozhaAX"),
        .executableTarget(name: "ThozhaPreview", dependencies: ["ThozhaCore", "ThozhaAX"],
                          path: "Sources/ThozhaPreview"),
        .executableTarget(name: "ThozhaLicenseTool", dependencies: ["ThozhaCore"],
                          path: "Sources/ThozhaLicenseTool"),
        .executableTarget(name: "ThozhaBackupTool", dependencies: ["ThozhaCore"],
                          path: "Sources/ThozhaBackupTool"),
        .executableTarget(name: "ThozhaNativeHost", dependencies: [], path: "Sources/ThozhaNativeHost"),
        .executableTarget(name: "ThozhaAcceptance", dependencies: ["ThozhaCore", "ThozhaAX"],
                          path: "Sources/ThozhaAcceptance"),
        .testTarget(name: "ThozhaCoreTests", dependencies: ["ThozhaCore", "ThozhaAX"], path: "Tests/ThozhaCoreTests"),
    ]
)
