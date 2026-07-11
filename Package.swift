// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "snapname",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "snapname", path: "Sources/snapname")
    ]
)
