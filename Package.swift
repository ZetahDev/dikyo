// swift-tools-version: 5.10
import PackageDescription
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let package = Package(
    name: "Dikyo",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "Dikyo", targets: ["Dikyo"])],
    targets: [
        .systemLibrary(name: "CTinyASR"),
        .executableTarget(
            name: "Dikyo",
            dependencies: ["CTinyASR"],
            linkerSettings: [
                .unsafeFlags(["-L", root + "/Vendor/tinyasr/target/release", "-ltinyasr"]),
                .linkedFramework("AppKit"), .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox"),
                .linkedFramework("Carbon"), .linkedFramework("ApplicationServices")
            ]
        ),
        .testTarget(name: "DikyoTests", dependencies: ["Dikyo"])
    ]
)
