import CommunicationLineWire

/// The JSON documents of the host commands, version 1 of the convention of `docs/json.md`. Each is
/// built from the same report the text lines come from, so the two cannot disagree. A token is
/// never in a document, only the path of its file.
extension CreatedAgent {
  /// The fields of one agent, in the migration report and in the document of `agent add`.
  var documentFields: [String: WireValue] {
    [
      "name": .string(name), "role": role.map(WireValue.string) ?? .null,
      "principal_id": .string(principalID),
      "token_file": .string(tokenFile), "instruction_file": .string(instructionFile),
      "command_file": commandFile.map { .string($0) } ?? .null,
    ]
  }
}

extension InstallReport {
  public var jsonValue: WireValue {
    .object([
      "version": .integer(HostDocument.version), "upgraded": .bool(upgraded),
      "home": .string(home), "programs": .string(binFolder), "store": .string(storeFolder),
      "socket": .string(socketPath), "owner_token_file": .string(ownerTokenPath),
      "owner_token_issued": .bool(ownerTokenIssued), "mail_only": .bool(false),
      "mail_programs": mail.map { .string($0.programsFolder) } ?? .null,
      "mail_rollback": mail?.rollbackFolder.map(WireValue.string) ?? .null,
    ])
  }
}

/// The document of `install` when only the mail programs were asked for: the same fields, with
/// null where there is no service.
extension MailInstallReport {
  public var jsonValue: WireValue {
    .object([
      "version": .integer(HostDocument.version), "upgraded": .bool(upgraded),
      "home": .string(home), "programs": .null, "store": .null, "socket": .null,
      "owner_token_file": .null, "owner_token_issued": .null, "mail_only": .bool(true),
      "mail_programs": .string(programsFolder),
      "mail_rollback": rollbackFolder.map(WireValue.string) ?? .null,
    ])
  }
}

extension UninstallReport {
  public var jsonValue: WireValue {
    .object([
      "version": .integer(HostDocument.version), "home": .string(home),
      "store": storeFolder.map(WireValue.string) ?? .null,
      "store_deleted": .bool(storeDeleted),
      "mail_rollbacks": .array(mailRollbacks.map { .string($0) }),
      "removed": .array(removed.map { .string($0) }),
    ])
  }
}

extension OwnerRecoveryReport {
  public var jsonValue: WireValue {
    .object([
      "version": .integer(HostDocument.version), "home": .string(home),
      "owner_token_file": .string(ownerTokenPath),
    ])
  }
}

extension AgentSetupReport {
  public var jsonValue: WireValue {
    var fields = CreatedAgent(
      name: name, role: role, principalID: principalID, tokenFile: tokenFile,
      instructionFile: instructionFile, commandFile: commandFile
    ).documentFields
    fields["version"] = .integer(HostDocument.version)
    fields["family"] = .string(family)
    return .object(fields)
  }
}

enum HostDocument {
  /// The version of every document of a host command.
  static let version: Int64 = 1
}
