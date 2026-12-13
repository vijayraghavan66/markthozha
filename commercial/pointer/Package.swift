// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ThozhaPointer",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "ThozhaPreview", path: "../app")],
    targets: [
        .executableTarget(name: "ThozhaPointer", dependencies: [.product(name: "ThozhaCore", package: "ThozhaPreview")],
                          path: "Sources/ThozhaPointer")
    ]
)
