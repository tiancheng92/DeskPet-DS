// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeskPet",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DeskPetCore", targets: ["DeskPetCore"]),
        .executable(name: "DeskPet", targets: ["DeskPet"]),
        .executable(name: "DeskPetSelfTest", targets: ["DeskPetSelfTest"])
    ],
    dependencies: [
        .package(url: "https://github.com/zaidmukaddam/swift-ai-sdk.git", exact: "0.3.0")
    ],
    targets: [
        .target(
            name: "DeskPetCore",
            dependencies: [.product(name: "AI", package: "swift-ai-sdk")],
            path: "Sources/DeskPetCore"
        ),
        .executableTarget(
            name: "DeskPet",
            dependencies: ["DeskPetCore"],
            path: "Sources/DeskPet"
        ),
        .executableTarget(
            name: "DeskPetSelfTest",
            dependencies: ["DeskPetCore"],
            path: "Sources/DeskPetSelfTest"
        ),
        .testTarget(
            name: "DeskPetTests",
            dependencies: ["DeskPetCore"],
            path: "Tests/DeskPetTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
