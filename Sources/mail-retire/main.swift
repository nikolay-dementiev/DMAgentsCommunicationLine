import AgentMailKit
import Foundation

exit(await KitMain.run(tool: .retire, arguments: Array(CommandLine.arguments.dropFirst())))
