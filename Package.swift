// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "FinderAI",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "FinderAICore", targets: ["FinderAICore"]),
        .library(name: "FinderAIApp", targets: ["FinderAIApp"]),
        .executable(name: "FinderAI", targets: ["FinderAI"]),
        .executable(name: "finderai-mcp", targets: ["finderai-mcp"])
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.14.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.9.4"),
        .package(
            url: "https://github.com/swiftlang/swift-testing.git",
            revision: "48a471ab313e858258ab0b9b0bf2cea55a50cefb"
        )
    ],
    targets: [
        .target(
            name: "FinderAICore"
        ),
        .target(
            name: "FinderAIApp",
            dependencies: [
                "FinderAICore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/FinderAI"
        ),
        // The target name is the binary name, and the binary name is the
        // process name users see in ps, pgrep and Accessibility — it must
        // match the app's visible name. The bundle identifier keeps its
        // historical "workspace" segment: changing it would orphan TCC folder
        // grants and the Sparkle update chain.
        .executableTarget(
            name: "FinderAI",
            dependencies: ["FinderAIApp"],
            path: "Sources/FinderAIMain"
        ),
        // AIが開いている窓を知り、紐づくtmuxへ指示を送るためのMCPサーバー。
        // アプリに同梱し、ClaudeやCodexが子プロセスとして起こす。AppKitには
        // 依存しない——起こされるたびに画面まわりを読み込ませないため。
        .target(
            name: "FinderAIBridge",
            dependencies: ["FinderAICore"]
        ),
        .executableTarget(
            name: "finderai-mcp",
            dependencies: ["FinderAIBridge"],
            path: "Sources/FinderAIMCPMain"
        ),
        .testTarget(
            name: "FinderAIBridgeTests",
            dependencies: [
                "FinderAIBridge",
                "FinderAICore",
                .product(name: "Testing", package: "swift-testing")
            ]
        ),
        .testTarget(
            name: "FinderAICoreTests",
            dependencies: [
                "FinderAICore",
                .product(name: "Testing", package: "swift-testing"),
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ]
        ),
        .testTarget(
            name: "FinderAIAppTests",
            dependencies: [
                "FinderAIApp",
                "FinderAICore",
                .product(name: "Testing", package: "swift-testing"),
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
