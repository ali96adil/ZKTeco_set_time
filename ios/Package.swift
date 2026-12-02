// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ZKClockProtocol",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "ZKClockCore", targets: ["ZKClockCore"])],
    targets: [
        .systemLibrary(name: "CSQLite", path: "CSQLite"),
        .target(name: "ZKClockCore", dependencies: ["CSQLite"], path: "ZKClock", exclude: ["AppModel.swift", "AppIntents.swift", "ContentView.swift", "ArchiveViews.swift", "ZKClockApp.swift", "Resources", "Assets.xcassets"], sources: ["ZKProtocol.swift", "ZKClient.swift", "ArchiveStore.swift"]),
        .testTarget(name: "ZKClockCoreTests", dependencies: ["ZKClockCore", "CSQLite"], path: "Tests")
    ]
)
