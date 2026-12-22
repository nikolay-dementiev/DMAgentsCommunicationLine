import CommunicationLineInstall
import Foundation

/// Reads the answers document. Anything it does not expect is a refusal that names the field.
struct AnswersReader {
  typealias Fields = [String: Any]

  func answers(from data: Data) throws -> SetupAnswers {
    // Another encoding would be read, and a repeated key in it would not be seen.
    guard String(data: data, encoding: .utf8) != nil, !data.contains(0) else {
      throw invalid("(answers)", "is not UTF-8")
    }
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Fields else {
      throw invalid("(answers)", "is not a JSON object")
    }
    if let key = RepeatedKey.first(in: data) { throw invalid(key, "is given twice") }
    try allow(
      root,
      [
        "version", "channel", "groups", "reads", "sends_across", "mailboxes", "mailbox_folder",
        "round_trip",
      ], at: "")
    guard integer(root["version"]) == 1 else { throw invalid("version", "must be 1") }
    guard let channel = (root["channel"] as? String).flatMap(SetupChannel.init) else {
      throw invalid("channel", "must be commline or file")
    }
    let groups = try list(root["groups"], at: "groups").enumerated().map {
      try group($0.element, at: "groups[\($0.offset)]")
    }
    guard !groups.isEmpty else { throw invalid("groups", "needs at least one group") }
    try checkNames(groups)
    let answers = SetupAnswers(
      channel: channel, groups: groups,
      reads: try list(root["reads"] ?? [], at: "reads").enumerated().map {
        try read($0.element, at: "reads[\($0.offset)]", groups: groups)
      },
      sendsAcross: try list(root["sends_across"] ?? [], at: "sends_across").enumerated().map {
        try sends($0.element, at: "sends_across[\($0.offset)]", groups: groups)
      },
      mailboxes: try list(root["mailboxes"] ?? [], at: "mailboxes").enumerated().map {
        try mailbox($0.element, at: "mailboxes[\($0.offset)]", groups: groups)
      },
      mailboxFolder: try root["mailbox_folder"].map { try path($0, at: "mailbox_folder") },
      roundTrip: try flag(root["round_trip"], at: "round_trip"))
    if channel == .file && !(answers.reads.isEmpty && answers.sendsAcross.isEmpty) {
      throw AnswersRefusal(
        code: .channelMixed, field: answers.reads.isEmpty ? "sends_across" : "reads",
        reason: "rights exist in commline only; a file mailbox is read by everyone who has it")
    }
    try checkReads(answers)
    return answers
  }

  /// An agent that stays on a file gets no principal, so nothing can be granted to it or about it.
  private func checkReads(_ answers: SetupAnswers) throws {
    let onFile = Set(
      answers.mailboxes.filter { $0.use == .register }.flatMap { answers.staying(on: $0) }
        .map(\.name))
    for (index, read) in answers.reads.enumerated() {
      let targets: [String]
      switch read.target {
      case .agent(let agent): targets = [agent]
      case .group(let group):
        targets = answers.groups.first { $0.name == group }?.agents.map(\.name) ?? []
      }
      guard !onFile.contains(read.reader), onFile.isDisjoint(with: targets) else {
        throw AnswersRefusal(
          code: .channelMixed, field: "reads[\(index)]",
          reason: "names an agent that stays on a mailbox file, where rights do not exist")
      }
    }
  }

  // MARK: - Parts

  private func group(_ value: Any, at field: String) throws -> SetupAnswers.Group {
    let fields = try object(value, at: field)
    try allow(fields, ["name", "agents"], at: field + ".")
    let agents = try list(fields["agents"], at: field + ".agents").enumerated().map {
      try agent($0.element, at: "\(field).agents[\($0.offset)]")
    }
    guard !agents.isEmpty else { throw invalid(field + ".agents", "needs at least one agent") }
    return SetupAnswers.Group(name: try name(fields["name"], at: field + ".name"), agents: agents)
  }

  private func agent(_ value: Any, at field: String) throws -> SetupAnswers.Agent {
    let fields = try object(value, at: field)
    try allow(
      fields, ["name", "client", "folder", "label", "instruction_file", "hook"], at: field + ".")
    guard let client = (fields["client"] as? String).flatMap(ClientID.init) else {
      let known = ClientID.allCases.map(\.rawValue).joined(separator: ", ")
      throw invalid(field + ".client", "must be one of \(known)")
    }
    return SetupAnswers.Agent(
      name: try name(fields["name"], at: field + ".name"), client: client,
      folder: try path(fields["folder"], at: field + ".folder"),
      label: try fields["label"].map { try label($0, at: field + ".label") },
      instructionFile: try fields["instruction_file"].map {
        try path($0, at: field + ".instruction_file")
      }, hook: try fields["hook"].map { try flag($0, at: field + ".hook") } ?? false)
  }

  private func flag(_ value: Any, at field: String) throws -> Bool {
    // A number is not taken for yes or no.
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
      throw invalid(field, "must be true or false")
    }
    return number.boolValue
  }

  private func read(
    _ value: Any, at field: String, groups: [SetupAnswers.Group]
  ) throws -> SetupAnswers.Read {
    let fields = try object(value, at: field)
    try allow(fields, ["reader", "agent", "group"], at: field + ".")
    let agents = groups.flatMap(\.agents).map(\.name)
    let reader = try known(fields["reader"], in: agents, at: field + ".reader")
    switch (fields["agent"], fields["group"]) {
    case (let agent?, nil):
      return SetupAnswers.Read(
        reader: reader, target: .agent(try known(agent, in: agents, at: field + ".agent")))
    case (nil, let group?):
      let name = try known(group, in: groups.map(\.name), at: field + ".group")
      return SetupAnswers.Read(reader: reader, target: .group(name))
    default:
      throw invalid(field, "needs exactly one of agent and group")
    }
  }

  private func sends(
    _ value: Any, at field: String, groups: [SetupAnswers.Group]
  ) throws -> SetupAnswers.SendsAcross {
    let fields = try object(value, at: field)
    try allow(fields, ["from_group", "to_group"], at: field + ".")
    let names = groups.map(\.name)
    return SetupAnswers.SendsAcross(
      fromGroup: try known(fields["from_group"], in: names, at: field + ".from_group"),
      toGroup: try known(fields["to_group"], in: names, at: field + ".to_group"))
  }

  private func mailbox(
    _ value: Any, at field: String, groups: [SetupAnswers.Group]
  ) throws -> SetupAnswers.Mailbox {
    let fields = try object(value, at: field)
    try allow(fields, ["path", "group", "use", "roles"], at: field + ".")
    let group = try known(fields["group"], in: groups.map(\.name), at: field + ".group")
    guard let use = (fields["use"] as? String).flatMap(SetupAnswers.Mailbox.Use.init) else {
      throw invalid(field + ".use", "must be register or leave")
    }
    let members = groups.first { $0.name == group }?.agents.map(\.name) ?? []
    var roles: [String: String] = [:]
    var taken: Set<String> = []
    let given = try object(fields["roles"] ?? Fields(), at: field + ".roles")
    for agent in given.keys.sorted() {
      let at = "\(field).roles.\(agent)"
      _ = try known(agent, in: members, at: at)
      let role = try label(given[agent] ?? "", at: at)
      guard taken.insert(role).inserted else {
        throw AnswersRefusal(
          code: .cursorShared, field: at, reason: "two agents would share one read position")
      }
      roles[agent] = role
    }
    return SetupAnswers.Mailbox(
      path: try path(fields["path"], at: field + ".path"), group: group, use: use, roles: roles)
  }

  /// Group and agent names become file names, on a volume that may not tell case apart.
  private func checkNames(_ groups: [SetupAnswers.Group]) throws {
    for names in [groups.map(\.name), groups.flatMap(\.agents).map(\.name)] {
      var seen: Set<String> = []
      for name in names where !seen.insert(name.lowercased()).inserted {
        throw AnswersRefusal(code: .nameRefused, field: name, reason: "is used twice")
      }
    }
  }

  // MARK: - Values

  private func invalid(_ field: String, _ reason: String) -> AnswersRefusal {
    AnswersRefusal(code: .invalid, field: field, reason: reason)
  }

  private func allow(_ fields: Fields, _ names: Set<String>, at path: String) throws {
    if let stray = Set(fields.keys).subtracting(names).sorted().first {
      throw AnswersRefusal(
        code: .unknownField, field: path + stray, reason: "is not a field of the answers")
    }
  }

  private func object(_ value: Any, at field: String) throws -> Fields {
    guard let fields = value as? Fields else { throw invalid(field, "must be an object") }
    return fields
  }

  private func list(_ value: Any?, at field: String) throws -> [Any] {
    guard let list = value as? [Any] else { throw invalid(field, "must be a list") }
    return list
  }

  /// A JSON boolean is a number to Foundation, so its type is asked first.
  private func isBoolean(_ value: Any?) -> Bool {
    (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
  }

  private func integer(_ value: Any?) -> Int? { isBoolean(value) ? nil : value as? Int }

  private func flag(_ value: Any?, at field: String) throws -> Bool {
    guard let value else { return false }
    guard isBoolean(value), let flag = value as? Bool else {
      throw invalid(field, "must be true or false")
    }
    return flag
  }

  private func path(_ value: Any?, at field: String) throws -> String {
    guard let path = value as? String, path.hasPrefix("/"),
      !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
    else { throw invalid(field, "must be an absolute path") }
    return path
  }

  private func name(_ value: Any?, at field: String) throws -> String {
    guard let name = value as? String else { throw invalid(field, "must be a string") }
    let allowed = name.allSatisfy {
      $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0))
    }
    guard !name.isEmpty, name.count <= 64, allowed, !name.hasPrefix("."), !name.hasPrefix("-")
    else {
      throw AnswersRefusal(
        code: .nameRefused, field: field,
        reason:
          "uses letters, digits, dot, dash and underscore, and does not start with a dot or a dash")
    }
    return name
  }

  /// A label or a mail address: what both commline and a mailbox header accept.
  private func label(_ value: Any, at field: String) throws -> String {
    guard let text = value as? String, !text.isEmpty, text.count <= 64,
      text == text.trimmingCharacters(in: .whitespacesAndNewlines),
      AgentRequest.refusal(of: text) == nil,
      !text.contains(where: { ":[]→/".contains($0) || $0.isNewline }), !text.contains("->"),
      !text.hasPrefix("-")
    else {
      throw AnswersRefusal(code: .labelRefused, field: field, reason: "cannot be written as a role")
    }
    return text
  }

  private func known(_ value: Any?, in names: [String], at field: String) throws -> String {
    guard let name = value as? String else { throw invalid(field, "must be a string") }
    guard names.contains(name) else {
      throw AnswersRefusal(
        code: .unknownReference, field: field, reason: "names nothing in these answers")
    }
    return name
  }
}
