import CommunicationLineWire

/// The channel a new agent should get, and why.
public struct ChannelFinding: Equatable, Sendable {
  public enum Recommendation: String, Sendable {
    case commline, file, keep, unknown
  }

  public let recommended: Recommendation
  public let reason: String
}

extension DiscoveryReport {
  public var channel: ChannelFinding {
    func advise(_ recommended: ChannelFinding.Recommendation, _ reason: String) -> ChannelFinding {
      ChannelFinding(recommended: recommended, reason: reason)
    }
    guard platform.supported else {
      return advise(.file, "commline needs macOS \(PlatformFinding.minimumMajorVersion) or later")
    }
    if !mailKit.agents.isEmpty { return advise(.keep, "agents are already set up") }
    if mailKit.state == .unknown {
      return advise(.unknown, "something here could not be read; see unknown")
    }
    switch (commline.state, mailKit.master) {
    case (.unknown, _), (_, .unknown), (_, .invalid), (_, .unknownVersion):
      return advise(.unknown, "something here could not be read; see unknown")
    case (.otherHome, _):
      return advise(.file, "commline of this account runs in another home folder")
    case (.running, _), (.stopped, _):
      return advise(.commline, "commline is installed")
    case (.absent, _):
      return advise(.commline, "nothing is set up yet")
    }
  }

  /// The `discover` document, version 1. Every field is always there; what does not apply is null.
  public var jsonValue: WireValue {
    .object([
      "version": .integer(Int64(Self.version)),
      "platform": .object(["os": .string(platform.os), "supported": .bool(platform.supported)]),
      "commline": .object([
        "state": .string(commline.state.rawValue), "binary": Self.text(commline.binary),
        "store": Self.text(commline.store),
        "owner_token_present": commline.ownerTokenPresent.map(WireValue.bool) ?? .null,
      ]),
      "mail_kit": .object([
        "state": .string(mailKit.state.rawValue), "master": .string(mailKit.master.rawValue),
        "agents": .array(mailKit.agents.map(\.jsonValue)),
      ]),
      "clients": .array(clients.map(\.jsonValue)),
      "shared_files": .array(sharedFiles.map(\.jsonValue)),
      "mailboxes": .array(mailboxes.map(\.jsonValue)),
      "channel": .object([
        "recommended": .string(channel.recommended.rawValue), "reason": .string(channel.reason),
      ]),
      "unknown": .array(
        unknown.map { .object(["path": .string($0.path), "why": .string($0.why)]) }),
      "truncated": .bool(truncated),
    ])
  }

  private static func text(_ value: String?) -> WireValue { value.map(WireValue.string) ?? .null }
}

extension MailAgentFinding {
  var jsonValue: WireValue {
    .object([
      "name": .string(name), "family": .string(family), "mode": .string(mode),
      "mailbox": mailbox.map(WireValue.string) ?? .null,
    ])
  }
}

extension ClientFinding {
  var jsonValue: WireValue {
    .object([
      "id": .string(id.rawValue), "state": .string(state.rawValue),
      "files": .array(files.map(\.jsonValue)),
    ])
  }
}

extension InstructionFile {
  var jsonValue: WireValue {
    .object([
      "path": .string(path), "scope": .string(scope.rawValue), "bytes": .integer(Int64(bytes)),
      "has_mail_block": .bool(hasMailBlock), "in_git_repository": .bool(inGitRepository),
    ])
  }
}

extension MailboxFinding {
  var jsonValue: WireValue {
    .object([
      "path": .string(path), "format": .string(format.rawValue),
      "reason": reason.map(WireValue.string) ?? .null,
      "addresses": .array(addresses.map(WireValue.string)), "entries": .integer(Int64(entries)),
      "agents": .array(agents.map(WireValue.string)),
    ])
  }
}
