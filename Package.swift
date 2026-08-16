// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CloudMusicFocus",
    platforms: [.macOS("14.4")],
    products: [
        .executable(name: "CloudMusicFocus", targets: ["CloudMusicFocus"])
    ],
    targets: [
        .executableTarget(
            name: "CloudMusicFocus",
            path: "Sources"
        )
    ],
    swiftLanguageModes: [.v5]
)
