// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SillyCompress",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "SillyCompress",
            path: "Sources/SillyCompress"
        )
    ]
)
