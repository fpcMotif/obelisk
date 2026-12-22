// swift-tools-version: 6.0
// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import PackageDescription

#if os(macOS)
let platformDependencies: [Package.Dependency] = [
    .package(
        url: "https://github.com/tanvesh01/effect-swiftui.git",
        revision: "4514335b9ed819a30346ad6c6d38a8a409de3d58"
    )
]
let platformProducts: [Product] = [
    .executable(name: "ObeliskMac", targets: ["ObeliskMac"])
]
let sqliteCoreDependencies: [Target.Dependency] = []
let platformTargets: [Target] = [
    .executableTarget(
        name: "ObeliskMac",
        dependencies: [
            "ObeliskSQLiteCore",
            .product(name: "EffectSwiftUI", package: "effect-swiftui")
        ],
        resources: [
            .copy("Resources/App.jsbundle"),
            .copy("Resources/App.window.json")
        ]
    ),
    .testTarget(
        name: "ObeliskMacTests",
        dependencies: [
            "ObeliskMac",
            "ObeliskSQLiteCore"
        ]
    )
]
#else
let platformDependencies: [Package.Dependency] = []
let platformProducts: [Product] = []
let sqliteCoreDependencies: [Target.Dependency] = ["CSQLite3"]
let platformTargets: [Target] = [
    .systemLibrary(
        name: "CSQLite3",
        pkgConfig: "sqlite3",
        providers: [.apt(["libsqlite3-dev"])]
    )
]
#endif

let package = Package(
    name: "ObeliskEffectUIMac",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ObeliskSQLiteCore", targets: ["ObeliskSQLiteCore"])
    ] + platformProducts,
    dependencies: platformDependencies,
    targets: platformTargets + [
        .target(
            name: "ObeliskSQLiteCore",
            dependencies: sqliteCoreDependencies
        ),
        .testTarget(
            name: "ObeliskSQLiteCoreTests",
            dependencies: ["ObeliskSQLiteCore"]
        )
    ],
    swiftLanguageModes: [.v6]
)
