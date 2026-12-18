// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Crumbs",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Crumbs",
            path: "Sources/Crumbs"
        )
    ]
)
