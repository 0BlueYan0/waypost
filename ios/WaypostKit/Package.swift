// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WaypostKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "WaypostKit", targets: ["WaypostKit"])],
    targets: [
        .target(name: "WaypostKit"),
        .testTarget(name: "WaypostKitTests", dependencies: ["WaypostKit"]),
    ],
    swiftLanguageModes: [.v6]
)
