// swift-tools-version: 6.2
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
        // Hobu's laz-perf 3.4.0 with only its reader kept, for LiDAR. Its own files are as they came.
        .target(name: "LazPerf", exclude: ["LICENSE"], cxxSettings: [.define("LAZPERF_VENDORED"), .disableWarning("shorten-64-to-32")]),
        .target(name: "FlightCore", dependencies: ["LazPerf"]),
        .executableTarget(name: "groundline", dependencies: ["FlightCore"]),
        .executableTarget(name: "GroundlineApp", dependencies: ["FlightCore"]),
    ],
    cxxLanguageStandard: .cxx17
)
