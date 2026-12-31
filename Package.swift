// swift-tools-version: 5.10
import PackageDescription
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let package = Package(
    name: "ZetahDictate",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "ZetahDictate", targets: ["ZetahDictate"])],
    targets: [
        .systemLibrary(name: "CTinyASR"),
        .executableTarget(
            name: "ZetahDictate",
            dependencies: ["CTinyASR"],
            linkerSettings: [
                .unsafeFlags(["-L", root + "/Vendor/tinyasr/target/release", "-ltinyasr"]),
                .linkedFramework("AppKit"), .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"), .linkedFramework("ApplicationServices")
            ]
        ),
        .testTarget(name: "ZetahDictateTests", dependencies: ["ZetahDictate"])
    ]
)
