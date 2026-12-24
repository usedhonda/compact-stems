// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "compact-stems",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "CompactStems", targets: ["CompactStems"]),
        .executable(name: "compact-stems", targets: ["compact-stems"]),
        .executable(name: "compact-stemsd", targets: ["compact-stemsd"]),
    ],
    targets: [
        .target(name: "CSpectral", linkerSettings: [.linkedFramework("Accelerate")]),
        .target(name: "CompactStems", dependencies: ["CSpectral"]),
        .executableTarget(name: "compact-stems", dependencies: ["CompactStems"]),
        .executableTarget(name: "compact-stemsd", dependencies: ["CompactStems"]),
    ],
    swiftLanguageModes: [.v5]
)
