// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SpeechEngine",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "CTranscribe", targets: ["CTranscribe"])
    ],
    targets: [
        .binaryTarget(name: "CTranscribe", path: "CTranscribe.xcframework")
    ]
)
