// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Assistant",
    platforms: [.macOS("14.2")],
    targets: [.executableTarget(name: "Assistant", path: "Sources/Assistant")]
)
