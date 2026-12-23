// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Trimtime",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Trimtime",
            path: "Sources/Trimtime",
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ]
)
