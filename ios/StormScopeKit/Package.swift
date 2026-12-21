// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StormScopeKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "StormScopeKit", targets: ["StormScopeKit"])],
    targets: [
        .target(name: "StormScopeKit"),
        .testTarget(name: "StormScopeKitTests", dependencies: ["StormScopeKit"]),
    ]
)
