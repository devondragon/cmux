// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "CmuxRemoteMac",
    platforms: [.macOS(.v14)],
    products: [.library(name: "CmuxRemoteMac", targets: ["CmuxRemoteMac"])],
    dependencies: [
        .package(path: "../../Shared/CMUXMobileCore"),
        .package(path: "../../iOS/CmuxMobileTransport"),
    ],
    targets: [
        .target(name: "CmuxRemoteMac", dependencies: [
            "CMUXMobileCore", "CmuxMobileTransport",
        ], swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "CmuxRemoteMacTests", dependencies: [
            "CmuxRemoteMac", "CMUXMobileCore", "CmuxMobileTransport",
        ], swiftSettings: [.swiftLanguageMode(.v6)]),
    ]
)
