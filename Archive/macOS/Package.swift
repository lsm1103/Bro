// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Bro",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Bro", targets: ["Bro"]),
        .library(name: "BroACP", targets: ["BroACP"]),
        .library(name: "BroStorage", targets: ["BroStorage"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "BroStorage", dependencies: ["CSQLite"]),
        .target(name: "BroACP"),
        .executableTarget(name: "Bro", dependencies: ["BroStorage", "BroACP"]),
        .testTarget(name: "BroACPTests", dependencies: ["BroACP"]),
        .testTarget(name: "BroStorageTests", dependencies: ["BroStorage"]),
        .testTarget(name: "BroTests", dependencies: ["Bro", "BroStorage", "BroACP"])
    ]
)
