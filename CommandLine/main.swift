import Foundation
import GuardDogKit

// guarddog: GuardDog's network filter, from the command line. What it's asked and what it says are worked out in the
// kit (CommandLineTool); this reads the arguments, reaches the filter (FilterClient) and prints (Commands).

let command: GuardDogCommand
do {
    command = try CommandLineTool.parse(Array(CommandLine.arguments.dropFirst()))
} catch {
    exit(Console.report(error))
}
exit(await Commands.run(command))
