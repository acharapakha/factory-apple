// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "FactoryKit",
  platforms: [
    .macOS(.v26),
    .iOS(.v26),
  ],
  products: [
    .library(name: "FactoryCheckCore", targets: ["FactoryCheckCore"]),
    .library(name: "FactoryCheck", targets: ["FactoryCheck"]),
    .library(name: "FactoryCheckDriver", targets: ["FactoryCheckDriver"]),
    .library(name: "FactoryCheckDemo", targets: ["FactoryCheckDemo"]),
    .executable(name: "factory-check-demo", targets: ["FactoryCheckDemoCLI"]),
  ],
  targets: [
    .target(
      name: "FactoryCheckCore"
    ),
    .target(
      name: "FactoryCheck",
      dependencies: ["FactoryCheckCore"],
      exclude: ["CHARTER.md"]
    ),
    .target(
      name: "FactoryCheckDriver",
      dependencies: ["FactoryCheckCore"]
    ),
    .target(
      name: "FactoryCheckDemo",
      dependencies: ["FactoryCheckCore"]
    ),
    .executableTarget(
      name: "FactoryCheckDemoCLI",
      dependencies: ["FactoryCheckCore", "FactoryCheck", "FactoryCheckDemo"]
    ),
    .testTarget(
      name: "FactoryCheckTests",
      dependencies: ["FactoryCheckCore", "FactoryCheck", "FactoryCheckDemo"]
    ),
  ],
  swiftLanguageModes: [.v6]
)
