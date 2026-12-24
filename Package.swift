// swift-tools-version: 5.10
import PackageDescription

let modules = ["Proxy", "Compression", "Installer", "Telemetry", "UI"]

let package = Package(
    name: "TokenDiet",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "TokenDiet", targets: ["TokenDietApp"])],
    targets: [
        .target(name: "TokenDietCore"),
        .executableTarget(
            name: "TokenDietApp",
            dependencies: ["TokenDietCore"] + modules.map { .init(stringLiteral: "TokenDiet\($0)") }
        ),
        .testTarget(name: "TokenDietCoreTests", dependencies: ["TokenDietCore"]),
    ] + modules.flatMap { name -> [Target] in
        [
            .target(
                name: "TokenDiet\(name)",
                dependencies: ["TokenDietCore"],
                linkerSettings: name == "Telemetry" ? [.linkedLibrary("sqlite3")] : []
            ),
            .testTarget(name: "TokenDiet\(name)Tests", dependencies: ["TokenDietCore", .init(stringLiteral: "TokenDiet\(name)")]),
        ]
    }
)
