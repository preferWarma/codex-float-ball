// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CodexQuotaBall",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "CodexQuotaBall", targets: ["CodexQuotaBall"])
    ],
    targets: [
        .executableTarget(
            name: "CodexQuotaBall",
            path: "Sources/CodexQuotaBall"
        )
    ]
)
