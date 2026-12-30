// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ControlLite",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "ControlLite",
            targets: ["ControlLite"]
        ),
        .executable(
            name: "AetherSwitchPowerHelper",
            targets: ["AetherSwitchPowerHelper"]
        )
    ],
    dependencies: [
        // 唯一的第三方依赖：原生在线更新组件，固定版本（见 AGENTS.md 与 THIRD_PARTY_NOTICES.md）。
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.6")
    ],
    targets: [
        .target(
            name: "AetherSwitchPowerShared",
            path: "Sources/AetherSwitchPowerShared",
            linkerSettings: [
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "AetherSwitchPowerHelper",
            dependencies: ["AetherSwitchPowerShared"],
            path: "Sources/AetherSwitchPowerHelper",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "ControlLite",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
                "AetherSwitchPowerShared"
            ],
            path: "Sources/ControlLite",
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                // App 包内的 Sparkle.framework 位于 Contents/Frameworks。
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .testTarget(
            name: "ControlLiteTests",
            dependencies: ["ControlLite", "AetherSwitchPowerShared"],
            path: "Tests/ControlLiteTests"
        )
    ]
)
