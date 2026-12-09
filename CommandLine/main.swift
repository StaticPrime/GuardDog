import Foundation
import GuardDogKit

// guarddog: GuardDog from the command line. The commands, what they read and what they say are in the kit
// (GuardDogTool and ToolCommands); this gives them what only the real tool has (Terminal.swift): GuardDog's network
// filter over XPC (FilterClient), macOS's administrator dialog (AdminAuthorization), the preferences GuardDog's app and
// helper share, the terminal, Ctrl-C and macOS's log tool.

exit(await GuardDogTool.run(Array(CommandLine.arguments.dropFirst()), environment: Terminal.environment()))
