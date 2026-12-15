// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "JlangReader",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "JlangReader", targets: ["JlangReader"])],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21")
    ],
    targets: [
        .target(name: "JlangReader", dependencies: ["ZIPFoundation"], resources: [.copy("Dictionary")]),
        .testTarget(name: "JlangReaderTests", dependencies: ["JlangReader", "ZIPFoundation"])
    ]
)
