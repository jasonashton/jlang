// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "JlangReader",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "JlangReader", targets: ["JlangReader"])],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21"),
        .package(url: "https://github.com/open-spaced-repetition/swift-fsrs.git", exact: "6.0.0")
    ],
    targets: [
        .target(
            name: "JlangReader",
            dependencies: [
                "ZIPFoundation",
                .product(name: "FSRS", package: "swift-fsrs")
            ],
            resources: [.copy("Dictionary"), .copy("Licenses")],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "JlangReaderTests",
            dependencies: ["JlangReader", "ZIPFoundation"],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        )
    ]
)
