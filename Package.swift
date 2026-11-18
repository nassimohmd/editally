// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Editally",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Editally",
            path: "Sources/Editally",
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ]
)
