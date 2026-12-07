// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacDemo",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "MacDemo")]
)
