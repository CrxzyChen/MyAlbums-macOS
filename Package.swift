// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MyAlbums",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "MyAlbums"),
        .testTarget(name: "MyAlbumsTests", dependencies: ["MyAlbums"])
    ]
)
