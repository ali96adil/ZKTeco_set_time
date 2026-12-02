// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ZKClockProtocol",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "ZKClockCore", targets: ["ZKClockCore"])],
    targets: [
        .target(name: "ZKClockCore", path: "ZKClock", exclude: ["AppModel.swift", "ContentView.swift", "ZKClockApp.swift", "Resources"], sources: ["ZKProtocol.swift", "ZKClient.swift"]),
        .testTarget(name: "ZKClockCoreTests", dependencies: ["ZKClockCore"], path: "Tests")
    ]
)
