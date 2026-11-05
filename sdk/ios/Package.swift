// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "FacetSDK",
    platforms: [
        .iOS(.v13),
        .macOS(.v12)
    ],
    products: [
        .library(name: "FacetSDK", targets: ["FacetSDK"]),
        .library(name: "FacetSDKPayload", type: .dynamic, targets: ["FacetSDK"])
    ],
    targets: [
        .target(name: "FacetSDKObjC", publicHeadersPath: "include"),
        .target(name: "FacetSDK", dependencies: ["FacetSDKObjC"]),
        .testTarget(name: "FacetSDKTests", dependencies: ["FacetSDK"])
    ]
)
