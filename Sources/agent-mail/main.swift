import AgentMailCLI
import Foundation

exit(await AgentMailMain.run(arguments: Array(CommandLine.arguments.dropFirst())))
