// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Rond",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Rond",
            path: "Sources/Rond"
        )
    ]
)
