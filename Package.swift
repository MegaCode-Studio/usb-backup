// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "USBBackup",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "USBBackup",
            path: "Sources/USBBackup"
        )
    ]
)
