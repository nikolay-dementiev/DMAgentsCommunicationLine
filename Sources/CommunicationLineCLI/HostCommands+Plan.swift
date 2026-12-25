import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation

extension SystemHostCommands {
  private static let answersLimit = 1 << 20

  public func plan(
    home: String?, answersFile: String, planFile: String, ownerToken: (String) throws -> String,
    asJSON: Bool
  ) throws -> [String] {
    let data: Data
    do {
      data = try DiskFileProbe().contents(of: answersFile, limit: Self.answersLimit)
    } catch {
      throw AnswersRefusal(code: .invalid, field: "(answers)", reason: "\(error)")
    }
    let answers = try SetupAnswers.parse(data)
    let layout = layout(for: home)
    let report = discovery(
      home: home, projects: [], mailboxes: answers.mailboxes.map(\.path))
    let existing =
      report.commline.state == .running
      ? try held(by: layout, token: ownerToken(layout.ownerTokenURL.path)) : ExistingAccess()
    let plan = try SetupPlanner(home: layout.home, discovery: report, moved: moved(home))
      .plan(answers, data: data, existing: existing, planPath: planFile, namedHome: home)
    let document = Self.terminalSafe(try Self.line(plan.jsonValue))
    guard try PlanFile.create(Data((document + "\n").utf8), at: planFile) else {
      throw PlanRefused(failures: [
        CheckFailure(
          code: .planFileExists, field: "--out", reason: "\(planFile) is there; name a new file")
      ])
    }
    return asJSON ? [document] : Self.lines(plan, file: planFile)
  }

  /// The rights the store holds, with the name of each principal in place of its id.
  func held(by layout: HostLayout, token: String) throws -> ExistingAccess {
    let service = connect(layout.socketURL.path)
    func list(_ operation: String, _ key: String) throws -> [[String: WireValue]] {
      let response = try service.exchange(WireRequest(token: token, operation: operation))
      if let failure = response.failure { throw CommandFailure(failure) }
      guard case .object(let fields)? = response.result, case .array(let items)? = fields[key]
      else { throw CommandFailure(.invalidResponse, "\(operation) answered without \(key)") }
      return items.compactMap { if case .object(let item) = $0 { item } else { nil } }
    }
    func text(_ value: WireValue?) -> String? {
      if case .string(let text)? = value { text } else { nil }
    }
    let grants = try list("grant.list", "grants")
    let rules = try list("rule.list", "rules")
    var names: [String: String] = [:]
    var members: [ExistingAccess.Member] = []
    var families: [String: String] = [:]
    for principal in try list("principal.list", "principals") {
      if let id = text(principal["id"]), let family = text(principal["family"]),
        let name = text(principal["name"])
      {
        names[id] = family + "/" + name
        families[id] = family
        if principal["enabled"] != .bool(false) {
          members.append(.init(family: family, name: name))
        }
      }
    }
    func named(_ kind: String, _ value: String?) -> String? {
      kind == "principal" ? value.map { names[$0] ?? $0 } : value
    }
    return ExistingAccess(
      grants: grants.filter { $0["revoked"] != .bool(true) }.map {
        let reader = text($0["reader_kind"]) ?? ""
        let target = text($0["target_kind"]) ?? ""
        return .init(
          readerKind: reader, reader: named(reader, text($0["reader"])) ?? "",
          targetKind: target, target: named(target, text($0["target"])),
          targetFamily: target == "principal" ? text($0["target"]).flatMap { families[$0] } : nil)
      },
      rules: rules.map { .init(from: text($0["from"]) ?? "", to: text($0["to"]) ?? "") },
      members: members)
  }

  private static func lines(_ plan: SetupPlan, file: String) -> [String] {
    var lines = plan.steps.enumerated().map {
      "step \($0.offset + 1): "
        + Renderer.escaped(([$0.element.program] + $0.element.arguments).joined(separator: " "))
    }
    if plan.access.isEmpty {
      lines.append("rights: nobody gets to read or to write to anyone")
    }
    lines += plan.access.map {
      Renderer.escaped("right: \($0.kind.rawValue): \($0.who) -> \($0.whose) (\($0.source))")
    }
    lines += plan.notes.map { Renderer.escaped("note: " + $0) }
    lines.append(Renderer.escaped("plan written to \(file), sha256 \(plan.sha256)"))
    lines.append("for you to run in your terminal:")
    return lines + plan.commandsForYou.map { Renderer.escaped("  " + $0) }
  }
}
