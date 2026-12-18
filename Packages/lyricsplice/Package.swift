// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "LyricSplice",
  platforms: [.macOS(.v15), .iOS(.v18)],
  products: [
    .library(name: "LyricSplice", targets: ["LyricSplice"]),
  ],
  targets: [
    .target(name: "LyricSplice"),
    .testTarget(name: "LyricSpliceTests", dependencies: ["LyricSplice"]),
  ])
