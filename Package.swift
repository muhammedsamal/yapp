// swift-tools-version: 5.9
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .path
let rustLibDir = "\(packageDir)/core/target/release"

let package = Package(
    name: "Yapp",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Yapp", targets: ["Yapp"])
    ],
    targets: [
        .systemLibrary(
            name: "CYappCore",
            path: "core/include"
        ),
        .executableTarget(
            name: "Yapp",
            dependencies: ["CYappCore"],
            path: "app/Sources/Yapp",
            linkerSettings: [
                .unsafeFlags([
                    "-L\(rustLibDir)",
                    "-lyapp_core",
                    "-lsqlite3"
                ]),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("IOKit"),
                .linkedFramework("Vision"),
                .linkedFramework("EventKit"),
                .linkedFramework("Security")
            ]
        )
    ]
)
