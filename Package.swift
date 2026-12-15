// swift-tools-version: 6.2
// Only for `make test`: the app and its controller are built by scripts/build.sh. BluezoneCore is their pure logic
// and hardware access (Sources/Core), compiled into each executable directly and tested here on its own, with the
// window's parts that don't draw: its lines, the issue link and its colours.
import PackageDescription

let package = Package(
    name: "Bluezone",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "BluezoneCore", path: "Sources",
                sources: ["Core", "App/Series.swift", "App/ReportLink.swift", "App/Palette.swift"]),
        .testTarget(name: "BluezoneTests", dependencies: ["BluezoneCore"], path: "Tests/BluezoneTests"),
    ]
)
