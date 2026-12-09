// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MatteKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "MatteKit", targets: ["MatteKit"]),
        .executable(name: "matte", targets: ["matte"]),
    ],
    targets: [
        .target(name: "MatteKit"),
        .executableTarget(
            name: "matte",
            dependencies: ["MatteKit"]
        ),
        .testTarget(
            name: "MatteKitTests",
            dependencies: ["MatteKit"]
        ),
    ]
)
