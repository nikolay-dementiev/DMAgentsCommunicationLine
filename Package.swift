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
    .target(
      name: "CommunicationLineService",
      dependencies: [
        "CommunicationLineDomain", "CommunicationLineApplication", "CommunicationLineStore",
        "CommunicationLineWire",
      ]
    ),
    .target(
      name: "CommunicationLineInstall",
      dependencies: [
        "CommunicationLineWire", "CommunicationLineStore", "CommunicationLineApplication",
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
      ]
    ),
    .testTarget(
      name: "CommunicationLineCLITests",
      dependencies: ["CommunicationLineCLI", "CommunicationLineWire", "CommunicationLineInstall"]
    ),
    .executableTarget(
      name: "commline",
      dependencies: ["CommunicationLineCLI", "CommunicationLineInstall"]
    ),
    .executableTarget(
      name: "commline-service",
      dependencies: ["CommunicationLineService"]
    ),
    .testTarget(
      name: "CommunicationLineServiceTests",
      dependencies: [
        "CommunicationLineService", "CommunicationLineWire", "CommunicationLineDomain",
        "CommunicationLineApplication",
      ]
    ),
    .testTarget(
      name: "CommunicationLineWireTests",
      dependencies: ["CommunicationLineWire"]
    ),
    .testTarget(
      name: "CommunicationLineEndToEndTests",
      dependencies: [
        "commline", "commline-service", "CommunicationLineService", "CommunicationLineDomain",
        "CommunicationLineInstall", "CommunicationLineWire",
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
      name: "AgentMailAdapters",
      dependencies: ["AgentMailDomain", "AgentMailApplication"]
    ),
    .target(name: "AgentMailTestSupport"),
    .testTarget(
      name: "AgentMailAdaptersTests",
      dependencies: [
        "AgentMailAdapters", "AgentMailApplication", "AgentMailDomain", "AgentMailTestSupport",
        "commline", "commline-service",
      ]
    ),
    .testTarget(name: "PackageBoundaryTests"),
    .target(
      name: "AgentMailCLI",
      dependencies: ["AgentMailDomain", "AgentMailApplication", "AgentMailAdapters"]),
    .executableTarget(name: "agent-mail", dependencies: ["AgentMailCLI"]),
    .testTarget(
      name: "AgentMailCLITests",
      dependencies: [
        "AgentMailCLI", "AgentMailAdapters", "AgentMailApplication", "AgentMailDomain",
        "AgentMailTestSupport", "agent-mail",
      ]),
    .target(
      name: "AgentMailKit",
      dependencies: ["AgentMailDomain", "AgentMailApplication", "AgentMailAdapters"]),
    .testTarget(
      name: "AgentMailKitTests",
      dependencies: [
        "AgentMailKit", "AgentMailAdapters", "AgentMailApplication", "AgentMailDomain",
        "AgentMailTestSupport",
      ]),
  ]
)
