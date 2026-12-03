// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacCP",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacCP", targets: ["MacCP"])
    ],
    targets: [
        .target(
            name: "MacCPCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "MacCP",
            dependencies: ["MacCPCore"]
        ),
        .testTarget(
            name: "MacCPCoreTests",
            dependencies: ["MacCPCore"]
        )
    ],
    swiftLanguageModes: [.v5]
)
