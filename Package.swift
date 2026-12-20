// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "macdock",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "macdock", targets: ["macdock"])],
    targets: [
        .target(name: "MacDockCore", linkerSettings: [.linkedFramework("Virtualization")]),
        .executableTarget(name: "macdock", dependencies: ["MacDockCore"]),
        .testTarget(name: "MacDockCoreTests", dependencies: ["MacDockCore"])
    ]
)
