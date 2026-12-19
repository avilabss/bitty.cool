// swift-tools-version:6.0
import PackageDescription

// What the Apple Watch app knows of Bitty's server, apart from the screens:
// pairing, the run contract, settings, Agents, commands, pushes and the face's
// export. Plain Foundation and CryptoKit, so `swift test` runs it on a Mac
// without Xcode's watchOS SDK.
let package = Package(
    name: "BittyKit",
    platforms: [.watchOS(.v10), .macOS(.v14)],
    products: [.library(name: "BittyKit", targets: ["BittyKit"])],
    targets: [
        .target(name: "BittyKit"),
        .testTarget(name: "BittyKitTests", dependencies: ["BittyKit"]),
    ]
)
