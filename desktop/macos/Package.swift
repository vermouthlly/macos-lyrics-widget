// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PrivateRadioWidget",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "PrivateRadioWidget", targets: ["PrivateRadioWidget"]),
        .library(name: "PrivateRadioWidgetCore", targets: ["PrivateRadioWidgetCore"])
    ],
    targets: [
        .target(name: "PrivateRadioWidgetCore"),
        .executableTarget(
            name: "PrivateRadioWidget",
            dependencies: ["PrivateRadioWidgetCore"],
            linkerSettings: [
                .linkedFramework("IOBluetooth")
            ]
        ),
        .testTarget(
            name: "PrivateRadioWidgetCoreTests",
            dependencies: ["PrivateRadioWidgetCore"]
        )
    ]
)
