// swift-tools-version: 5.9

import PackageDescription

let package = Package(
	name: "SnowMagic",
	platforms: [
		.iOS(.v16),
	],
	products: [
		.library(name: "SnowMagic", targets: ["SnowMagic"]),
	],
	targets: [
		.target(name: "SnowMagic"),
	]
)
