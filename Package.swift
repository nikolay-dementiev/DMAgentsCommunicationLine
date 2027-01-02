// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "CommunicationLine",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "CommunicationLineDomain", targets: ["CommunicationLineDomain"]),
    .library(name: "CommunicationLineApplication", targets: ["CommunicationLineApplication"]),
    .library(name: "CommunicationLineStore", targets: ["CommunicationLineStore"]),
    .library(name: "CommunicationLineWire", targets: ["CommunicationLineWire"]),
    .library(name: "CommunicationLineService", targets: ["CommunicationLineService"]),
    .library(name: "CommunicationLineInstall", targets: ["CommunicationLineInstall"]),
    .library(name: "CommunicationLineCLI", targets: ["CommunicationLineCLI"]),
    .executable(name: "agent-mail", targets: ["agent-mail"]),
    .executable(name: "mail-settings", targets: ["mail-settings"]),
    .executable(name: "mail-flip", targets: ["mail-flip"]),
    .executable(name: "mail-status", targets: ["mail-status"]),
    .executable(name: "mail-retire", targets: ["mail-retire"]),
    .executable(name: "mail-hook", targets: ["mail-hook"]),
    .executable(name: "mail-wake", targets: ["mail-wake"]),
    .executable(name: "commline-notifier", targets: ["commline-notifier"]),
  ],
  targets: [
    .target(name: "CommunicationLineDomain"),
    .target(
      name: "CommunicationLineApplication",
      dependencies: ["CommunicationLineDomain"]
    ),
    .target(
      name: "CommunicationLineStore",
      dependencies: ["CommunicationLineDomain", "CommunicationLineApplication"],
      resources: [.copy("Resources/settings-defaults.json")]
    ),
    .target(name: "CommunicationLineWire"),
    .target(name: "CommunicationLineSystem", dependencies: ["CommunicationLineApplication"]),
    .target(
      name: "CommunicationLineService",
      dependencies: [
        "CommunicationLineDomain", "CommunicationLineApplication", "CommunicationLineStore",
        "CommunicationLineWire", "CommunicationLineSystem",
      ]
    ),
    .target(
      name: "CommunicationLineInstall",
      dependencies: [
        "CommunicationLineDomain", "CommunicationLineWire", "CommunicationLineStore",
        "CommunicationLineApplication",
      ]
    ),
    .target(
      name: "CommunicationLineSetup",
      dependencies: ["CommunicationLineInstall", "CommunicationLineWire"]
    ),
    .testTarget(
      name: "CommunicationLineSetupTests",
      dependencies: [
        "CommunicationLineSetup", "CommunicationLineInstall", "CommunicationLineWire",
      ]
    ),
    .testTarget(
      name: "CommunicationLineInstallTests",
      dependencies: [
        "CommunicationLineInstall", "CommunicationLineWire", "CommunicationLineStore",
        "CommunicationLineApplication", "CommunicationLineDomain",
      ]
    ),
    .target(
      name: "CommunicationLineCLI",
      dependencies: [
        "CommunicationLineWire", "CommunicationLineInstall", "CommunicationLineDomain",
        "CommunicationLineSetup", "CommunicationLineApplication", "CommunicationLineStart",
        "CommunicationLineSystem",
      ]
    ),
    .testTarget(
      name: "CommunicationLineCLITests",
      dependencies: [
        "CommunicationLineCLI", "CommunicationLineWire", "CommunicationLineInstall",
        "CommunicationLineApplication", "CommunicationLineStart", "CommunicationLineDomain",
      ]
    ),
    .executableTarget(
      name: "commline",
      dependencies: ["CommunicationLineCLI", "CommunicationLineInstall"]
    ),
    .executableTarget(
      name: "commline-agent",
      dependencies: ["CommunicationLineCLI", "CommunicationLineInstall", "CommunicationLineWire"],
      // A sandbox rule runs this program outside the sandbox, with an environment the agent
      // chooses. The restricted segment makes the loader ignore the variables that would bring
      // the agent's own code in, in every build.
      linkerSettings: [
        .unsafeFlags([
          "-Xlinker", "-sectcreate", "-Xlinker", "__RESTRICT", "-Xlinker", "__restrict", "-Xlinker",
          "/dev/null",
        ])
      ]
    ),
    .executableTarget(
      name: "commline-service",
      dependencies: ["CommunicationLineService"]
    ),
    .executableTarget(
      name: "commline-starter",
      dependencies: ["CommunicationLineStart", "CommunicationLineSystem"]
    ),
    .testTarget(
      name: "CommunicationLineServiceTests",
      dependencies: [
        "CommunicationLineService", "CommunicationLineWire", "CommunicationLineDomain",
        "CommunicationLineApplication", "CommunicationLineSystem",
      ]
    ),
    .testTarget(
      name: "CommunicationLineWireTests",
      dependencies: ["CommunicationLineWire"]
    ),
    .testTarget(
      name: "CommunicationLineEndToEndTests",
      dependencies: [
        "commline", "commline-agent", "commline-service", "commline-starter",
        "CommunicationLineService", "CommunicationLineDomain",
        "CommunicationLineStart", "CommunicationLineSystem",
        "CommunicationLineInstall", "CommunicationLineWire", "CommunicationLineCLI", "agent-mail",
        "mail-settings",
        "mail-flip", "mail-status", "mail-retire", "mail-hook", "mail-wake", "commline-notifier",
        "AgentMailKit",
      ]
    ),
    .target(
      name: "CommunicationLineStart",
      dependencies: [
        "CommunicationLineDomain", "CommunicationLineWire", "CommunicationLineApplication",
      ]
    ),
    .testTarget(
      name: "CommunicationLineStartTests",
      dependencies: [
        "CommunicationLineStart", "CommunicationLineDomain", "CommunicationLineWire",
        "CommunicationLineStore", "CommunicationLineService", "CommunicationLineApplication",
        "CommunicationLineSystem",
      ]
    ),
    .testTarget(
      name: "CommunicationLineDomainTests",
      dependencies: ["CommunicationLineDomain"]
    ),
    .testTarget(
      name: "CommunicationLineApplicationTests",
      dependencies: ["CommunicationLineApplication", "CommunicationLineDomain"]
    ),
    .testTarget(
      name: "CommunicationLineStoreTests",
      dependencies: [
        "CommunicationLineStore", "CommunicationLineApplication", "CommunicationLineDomain",
      ]
    ),
    .target(name: "AgentMailDomain"),
    .testTarget(
      name: "AgentMailDomainTests",
      dependencies: ["AgentMailDomain"]
    ),
    .target(
      name: "AgentMailApplication",
      dependencies: ["AgentMailDomain"]
    ),
    .testTarget(
      name: "AgentMailApplicationTests",
      dependencies: ["AgentMailApplication", "AgentMailDomain"]
    ),
    .target(
      name: "AgentMailShared",
      dependencies: ["AgentMailDomain", "AgentMailApplication"]
    ),
    .target(
      name: "AgentMailFileChannel",
      dependencies: ["AgentMailDomain", "AgentMailApplication", "AgentMailShared"]
    ),
    .target(
      name: "AgentMailCommlineChannel",
      dependencies: ["AgentMailDomain", "AgentMailApplication", "AgentMailShared"]
    ),
    .target(
      name: "AgentMailStack",
      dependencies: [
        "AgentMailDomain", "AgentMailApplication", "AgentMailShared", "AgentMailFileChannel",
        "AgentMailCommlineChannel",
      ]
    ),
    .target(name: "AgentMailTestSupport"),
    .target(name: "AgentMailWakeState"),
    .target(name: "AgentMailNotifierExchange"),
    .target(
      name: "AgentMailNotifier", dependencies: ["AgentMailNotifierExchange", "AgentMailWakeState"]),
    .executableTarget(
      name: "commline-notifier",
      dependencies: ["AgentMailNotifier", "AgentMailNotifierExchange"]),
    .testTarget(
      name: "AgentMailNotifierTests",
      dependencies: ["AgentMailNotifier", "AgentMailNotifierExchange"]),
    .testTarget(
      name: "AgentMailNotifierExchangeTests", dependencies: ["AgentMailNotifierExchange"]),
    .testTarget(name: "AgentMailWakeStateTests", dependencies: ["AgentMailWakeState"]),
    .target(
      name: "AgentMailHook",
      dependencies: [
        "AgentMailDomain", "AgentMailApplication", "AgentMailWakeState", "AgentMailShared",
        "AgentMailCommlineChannel", "AgentMailStack",
      ]),
    .executableTarget(name: "mail-hook", dependencies: ["AgentMailHook", "AgentMailShared"]),
    .testTarget(
      name: "AgentMailHookTests",
      dependencies: [
        "AgentMailHook", "AgentMailApplication", "AgentMailDomain", "AgentMailTestSupport",
        "AgentMailWakeState", "commline", "commline-service", "commline-starter", "mail-hook",
        "AgentMailShared",
      ]),
    .testTarget(
      name: "AgentMailAdaptersTests",
      dependencies: [
        "AgentMailApplication", "AgentMailDomain", "AgentMailTestSupport", "commline",
        "commline-service", "commline-starter", "AgentMailShared", "AgentMailFileChannel",
        "AgentMailCommlineChannel",
        "AgentMailStack",
      ]
    ),
    .testTarget(name: "PackageBoundaryTests"),
    .target(
      name: "AgentMailCLI",
      dependencies: [
        "AgentMailDomain", "AgentMailApplication", "AgentMailShared", "AgentMailFileChannel",
        "AgentMailCommlineChannel", "AgentMailStack",
      ]),
    .executableTarget(name: "agent-mail", dependencies: ["AgentMailCLI"]),
    .testTarget(
      name: "AgentMailCLITests",
      dependencies: [
        "AgentMailCLI", "AgentMailApplication", "AgentMailDomain", "AgentMailTestSupport",
        "agent-mail",
      ]),
    .target(
      name: "AgentMailKit",
      dependencies: [
        "AgentMailDomain", "AgentMailApplication", "AgentMailHook", "AgentMailWakeState",
        "AgentMailShared", "AgentMailFileChannel", "AgentMailCommlineChannel", "AgentMailStack",
      ]),
    .executableTarget(name: "mail-settings", dependencies: ["AgentMailKit"]),
    .executableTarget(name: "mail-flip", dependencies: ["AgentMailKit"]),
    .executableTarget(name: "mail-status", dependencies: ["AgentMailKit"]),
    .executableTarget(name: "mail-retire", dependencies: ["AgentMailKit"]),
    .target(
      name: "AgentMailWake",
      dependencies: [
        "AgentMailNotifierExchange", "AgentMailDomain", "AgentMailApplication", "AgentMailKit",
        "AgentMailHook", "AgentMailWakeState", "AgentMailShared", "AgentMailStack",
      ]),
    .executableTarget(
      name: "mail-wake",
      dependencies: [
        "AgentMailNotifierExchange", "AgentMailWake", "AgentMailWakeState", "AgentMailKit",
        "AgentMailHook", "AgentMailShared", "AgentMailCommlineChannel",
      ]),
    .testTarget(
      name: "AgentMailWakeTests",
      dependencies: [
        "AgentMailNotifierExchange", "AgentMailWake", "AgentMailWakeState", "AgentMailKit",
        "AgentMailApplication", "AgentMailDomain", "AgentMailTestSupport", "AgentMailShared",
        "AgentMailCommlineChannel",
      ]),
    .testTarget(
      name: "DocumentsTests",
      dependencies: [
        "AgentMailNotifierExchange",
        "CommunicationLineCLI", "CommunicationLineService", "AgentMailDomain", "AgentMailKit",
        "AgentMailCLI", "AgentMailHook", "AgentMailWake", "AgentMailWakeState",
        "AgentMailTestSupport",
      ]),
    .testTarget(
      name: "AgentMailKitTests",
      dependencies: [
        "AgentMailNotifierExchange", "AgentMailKit", "AgentMailApplication", "AgentMailDomain",
        "AgentMailTestSupport", "AgentMailHook", "AgentMailWake", "AgentMailWakeState",
        "agent-mail", "mail-settings", "mail-flip", "mail-status", "mail-retire", "AgentMailShared",
        "AgentMailFileChannel", "AgentMailCommlineChannel",
      ]),
  ]
)
