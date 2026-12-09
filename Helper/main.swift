import OSLog

// GuardDog Helper will show GuardDog's menu-bar icon, its panel and connection alerts, started at login. GuardDog
// doesn't start it yet: for now it says so and quits, with success, so launchd doesn't start it again.
Logger(subsystem: "com.pugglesoft.GuardDog.Helper", category: "Helper").notice("GuardDog Helper has nothing to do yet")
