// swift-tools-version: 5.9
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .path
let rustLibDir = "\(packageDir)/core/target/release"

let package = Package(
    name: "Mycast",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Mycast", targets: ["Mycast"])
    ],
    targets: [
        .systemLibrary(
            name: "CMycastCore",
            path: "core/include"
        ),
        .executableTarget(
            name: "Mycast",
            dependencies: ["CMycastCore"],
            path: "app/Sources/Mycast",
            linkerSettings: [
                .unsafeFlags([
                    "-L\(rustLibDir)",
                    "-lmycast_core",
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
