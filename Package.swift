// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Nexus",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0")
    ],
    targets: [
        .executableTarget(
            name: "Nexus",
            dependencies: [
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            path: "Sources/Nexus",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Thin stdio<->unix-socket relay the CLIs spawn as their MCP server.
        .executableTarget(
            name: "nexus-mcp",
            path: "Sources/NexusMCP",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "NexusTests",
            dependencies: ["Nexus"],
            path: "Tests/NexusTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
