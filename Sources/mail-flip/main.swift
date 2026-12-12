import AgentMailKit
import Foundation

exit(await KitMain.run(tool: .flip, arguments: Array(CommandLine.arguments.dropFirst())))
