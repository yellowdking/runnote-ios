// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "RunNoteCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "RunNoteCore",
            targets: ["RunNoteCore"]
        ),
    ],
    dependencies: [
        .package(path: "../SyncToolSDK"),
    ],
    targets: [
        .target(
            name: "CArgon2",
            path: "Sources/CArgon2",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("."),
                .headerSearchPath("blake2"),
                .headerSearchPath("include"),
            ]
        ),
        .target(
            name: "RunNoteCore",
            dependencies: [
                "CArgon2",
                .product(name: "SyncToolSDK", package: "SyncToolSDK"),
            ],
            path: "Sources/RunNoteCore",
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("sqlite3"),
            ]
        ),
        .testTarget(
            name: "RunNoteCoreTests",
            dependencies: [
                "RunNoteCore",
                .product(name: "SyncToolSDK", package: "SyncToolSDK"),
            ],
            path: "Tests/RunNoteCoreTests"
        ),
    ]
)
