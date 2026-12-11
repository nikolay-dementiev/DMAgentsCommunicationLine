import AgentMailKit
import Foundation

exit(await KitMain.run(tool: .settings, arguments: Array(CommandLine.arguments.dropFirst())))
