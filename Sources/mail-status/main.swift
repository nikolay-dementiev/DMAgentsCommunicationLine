import AgentMailKit
import Foundation

exit(await KitMain.run(tool: .status, arguments: Array(CommandLine.arguments.dropFirst())))
