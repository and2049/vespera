import Foundation
// swift-tools-version: 6.0
import PackageDescription

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let infoPlist = packageRoot.appendingPathComponent("Info.plist").path
let sdkInclude = packageRoot.appendingPathComponent("../../include").standardized.path

let package = Package(
  name: "VesperaUI",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "vespera", targets: ["VesperaUI"])],
  dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
  targets: [
    .systemLibrary(name: "ModuleSDK", path: "ModuleSDK"),
    .target(
      name: "NativeGallery",
      path: "NativeGallery",
      publicHeadersPath: "include",
      cxxSettings: [.unsafeFlags(["-I", sdkInclude, "-fobjc-arc"])],
      linkerSettings: [.linkedFramework("AppKit")]
    ),
    .target(
      name: "LayoutRenderer",
      path: "LayoutRenderer",
      publicHeadersPath: "include",
      cxxSettings: [.unsafeFlags(["-std=c++20", "-I", sdkInclude, "-fobjc-arc"])],
      linkerSettings: [.linkedFramework("AppKit")]
    ),
    .executableTarget(
      name: "VesperaUI",
      dependencies: [
        "ModuleSDK", "NativeGallery", "LayoutRenderer",
        .product(name: "Sparkle", package: "Sparkle"),
      ],
      path: ".",
      exclude: [
        "Tests", "ModuleSDK", "NativeGallery", "LayoutRenderer", "Info.plist", "build-app.sh",
        "run-dev.sh", "AppIcon.icon",
      ],
      sources: ["Sources"],
      resources: [.copy("Resources/Icons")],
      swiftSettings: [.unsafeFlags(["-Xcc", "-I\(sdkInclude)"])],
      linkerSettings: [
        .unsafeFlags([
          "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker",
          infoPlist, "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
        ])
      ]
    ),
    .testTarget(
      name: "VesperaUITests", dependencies: ["VesperaUI"], path: "Tests",
      exclude: ["Fixtures"], swiftSettings: [.unsafeFlags(["-Xcc", "-I\(sdkInclude)"])]),
  ]
)
