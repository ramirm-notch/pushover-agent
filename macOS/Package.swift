// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PushoverAgent",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "PushoverAgent", targets: ["PushoverAgent"])],
    targets: [
        .target(name: "PushoverCore"),
        .executableTarget(name: "PushoverAgent", dependencies: ["PushoverCore"]),
        .testTarget(name: "PushoverCoreTests", dependencies: ["PushoverCore"])
    ]
)
