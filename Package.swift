// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Groundline",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "FlightCore", targets: ["FlightCore"]),
        .executable(name: "groundline", targets: ["groundline"]),
        .executable(name: "GroundlineApp", targets: ["GroundlineApp"]),
    ],
    targets: [
        .target(name: "FlightCore"),
        .executableTarget(name: "groundline", dependencies: ["FlightCore"]),
        .executableTarget(name: "GroundlineApp", dependencies: ["FlightCore"]),
    ]
)
