// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PostgresKit",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "PostgresKit",
            targets: ["PostgresKit"]
        ),
    ],
    dependencies: [
        .package(
            url: "https://github.com/vapor/postgres-nio.git",
            from: "1.21.0"
        ),
        .package(
            url: "https://github.com/apple/swift-log.git",
            from: "1.0.0"
        ),
        .package(
            url: "https://github.com/apple/swift-nio.git",
            from: "2.0.0"
        ),
    ],
    targets: [
        .target(
            name: "PostgresKit",
            dependencies: [
                .product(name: "PostgresNIO", package: "postgres-nio"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]
        ),
        .testTarget(
            name: "PostgresKitTests",
            dependencies: ["PostgresKit"]
        ),
    ]
)
