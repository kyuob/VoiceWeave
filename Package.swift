// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "kyuobMusicStudio", platforms: [.macOS(.v15)],
  dependencies: [.package(path: "Packages/lyricsplice")],
  targets: [
    .executableTarget(
      name: "MusicStudio", dependencies: [.product(name: "LyricSplice", package: "lyricsplice")]),
    .testTarget(name: "StudioTests", dependencies: ["MusicStudio"]),
  ])
