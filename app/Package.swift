// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "IELTSStudio",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "IELTSStudio", targets: ["IELTSStudio"])
    ],
    targets: [
        .executableTarget(
            name: "IELTSStudio",
            path: "Sources/IELTSStudio",
            resources: [.copy("WordBank")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(name: "TutorTests", dependencies: ["IELTSStudio"], swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
