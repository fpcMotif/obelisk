// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only
// swift-tools-version: 6.0

import PackageDescription

var packageDependencies: [Package.Dependency] = []
var coreDependencies: [Target.Dependency] = []
var appDependencies: [Target.Dependency] = ["ObeliskLoomCore"]
var targets: [Target] = []

#if os(macOS)
packageDependencies.append(
    .package(
        url: "https://github.com/TelegramMessenger/Loom.git",
        revision: "4c2e4378dc6f73f08a64c0dfeab6c203bed37271"
    )
)
appDependencies.append(contentsOf: [
    .product(name: "LoomCore", package: "Loom"),
    .product(name: "LoomCompiler", package: "Loom"),
    .product(name: "LoomUI", package: "Loom"),
])
#else
targets.append(
    .systemLibrary(
        name: "CSQLite",
        pkgConfig: "sqlite3",
        providers: [.apt(["libsqlite3-dev"])]
    )
)
coreDependencies.append("CSQLite")
#endif

targets.append(contentsOf: [
    .target(
        name: "ObeliskLoomCore",
        dependencies: coreDependencies,
        swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .executableTarget(
        name: "ObeliskLoomApp",
        dependencies: appDependencies,
        resources: [.copy("Loom")],
        swiftSettings: [.swiftLanguageMode(.v5)],
        linkerSettings: [
            .linkedFramework("AppKit", .when(platforms: [.macOS])),
            .linkedFramework("CoreServices", .when(platforms: [.macOS])),
            .linkedFramework("QuartzCore", .when(platforms: [.macOS])),
            .linkedLibrary("sqlite3", .when(platforms: [.macOS])),
        ]
    ),
    .testTarget(
        name: "ObeliskLoomCoreTests",
        dependencies: ["ObeliskLoomCore"],
        swiftSettings: [.swiftLanguageMode(.v6)]
    ),
])

let package = Package(
    name: "ObeliskLoom",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ObeliskLoomCore", targets: ["ObeliskLoomCore"]),
        .executable(name: "obelisk-loom", targets: ["ObeliskLoomApp"]),
    ],
    dependencies: packageDependencies,
    targets: targets
)
