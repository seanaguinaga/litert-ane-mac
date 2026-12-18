// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LiteRTANE",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "LiteRTANE", targets: ["LiteRTANE"])
    ],
    targets: [
        .executableTarget(
            name: "LiteRTANE",
            path: "Sources/LiteRTANE"
        )
    ]
)
