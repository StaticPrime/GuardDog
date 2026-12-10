// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GuardDogKit",
    platforms: [.macOS(.v14)],
    products: [
        // What GuardDog's app, its helper and its network filter share: connections, the apps behind them, the messages
        // between the filter and the apps, and the traffic tallies.
        .library(name: "GuardDogKit", targets: ["GuardDogKit"]),
        // Keeping the app up to date: shared by the app and its update installer service.
        .library(name: "PuggleUpdate", targets: ["PuggleUpdate"]),
    ],
    targets: [
        // GuardDog Helper's update check reads a release's update.json as the app does (`UpdateCheck`).
        .target(name: "GuardDogKit", dependencies: ["PuggleUpdate"]),
        .target(name: "PuggleUpdate"),
        // Turns the offline data Tools/fetch-data.sh downloads into the forms GuardDog reads.
        .executableTarget(name: "guarddog-data", dependencies: ["GuardDogKit"]),
        .testTarget(name: "GuardDogKitTests", dependencies: ["GuardDogKit"]),
        .testTarget(name: "PuggleUpdateTests", dependencies: ["PuggleUpdate"]),
    ]
)
