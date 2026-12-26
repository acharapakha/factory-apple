// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "FactoryKit",
  platforms: [.macOS(.v26), .iOS(.v26)],
  products: [
    .library(name: "FactoryCheckDemo", targets: ["FactoryCheckDemo"]),
    .library(name: "FactoryCheck", targets: ["FactoryCheck"]),
  ],
  targets: [
    .target(name: "FactoryCheckDemo"),
    .target(name: "FactoryCheck", dependencies: ["FactoryCheckDemo"], exclude: ["CHARTER.md"]),
    .testTarget(name: "FactoryCheckTests", dependencies: ["FactoryCheck", "FactoryCheckDemo"]),
  ],
  swiftLanguageModes: [.v6]
)
