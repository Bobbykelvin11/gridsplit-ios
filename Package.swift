// swift-tools-version:5.9
// Lets CI (and any Mac or Linux box) run the grid, crop-maths and zip unit tests with `swift test`.
// The iOS app itself is built by XcodeGen + xcodebuild (Shared/Core is compiled straight into it).
import PackageDescription

let package = Package(
    name: "GridSplitCore",
    platforms: [.macOS(.v13), .iOS(.v16)],
    targets: [
        .target(name: "GridSplitCore", path: "Shared/Core"),
        .testTarget(name: "GridSplitCoreTests", dependencies: ["GridSplitCore"], path: "Tests/GridSplitCoreTests"),
    ]
)
