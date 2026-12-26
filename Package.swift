// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FinanceTracker",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "FinanceTracker", targets: ["FinanceTracker"]),
        .library(name: "FinanceCore", targets: ["FinanceCore"]),
    ],
    targets: [
        // Everything that isn't UI: ledger model, encryption, importers, Plaid. Zero third-party dependencies.
        .target(name: "FinanceCore"),
        // The SwiftUI app (Liquid Glass, macOS 26+).
        .executableTarget(
            name: "FinanceTracker",
            dependencies: ["FinanceCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(
            name: "FinanceCoreTests",
            dependencies: ["FinanceCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
