// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ManageMyApps",
    platforms: [.iOS(.v14), .macOS(.v12), .tvOS(.v14), .watchOS(.v7)],
    products: [
        .library(name: "ManageMyApps", targets: ["ManageMyApps"]),
    ],
    targets: [
        .target(name: "ManageMyApps", path: "ios/Sources/ManageMyApps"),
        .testTarget(name: "ManageMyAppsTests", dependencies: ["ManageMyApps"], path: "ios/Tests/ManageMyAppsTests"),
    ]
)
