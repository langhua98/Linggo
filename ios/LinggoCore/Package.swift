// swift-tools-version:5.9
// LinggoCore：不依赖 UIKit/SwiftUI 的纯逻辑（FSRS、分句、章节识别、音节、词对齐、组卡……），
// 单独成包是为了能在 CI 上直接 `swift test`，不必启动模拟器。
import PackageDescription

let package = Package(
    name: "LinggoCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "LinggoCore", targets: ["LinggoCore"]),
    ],
    targets: [
        .target(name: "LinggoCore"),
        .testTarget(
            name: "LinggoCoreTests",
            dependencies: ["LinggoCore"],
            resources: [.copy("Resources")]
        ),
    ]
)
