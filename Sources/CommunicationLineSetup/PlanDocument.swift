import CommunicationLineWire

/// Plan v1. It holds no time and no random value: the same answers on the same machine give the
/// same bytes, and the hash is what the person approves. It leaves out `commands_for_you`, which
/// only names the plan file.
extension SetupPlan {
  public var sha256: String {
    // Encoding strings, numbers, lists and objects cannot fail.
    let approved = body.filter { $0.key != "commands_for_you" }
    guard let data = try? WireCoding.encode(WireValue.object(approved)) else { return "" }
    return PlanSteps.hex(data)
  }

  public var jsonValue: WireValue {
    .object(body.merging(["plan_sha256": .string(sha256)]) { _, new in new })
  }

  private var body: [String: WireValue] {
    [
      "version": .integer(1),
      "answers": .string(answers),
      "answers_sha256": .string(answersSHA256),
      "discover": .object([
        "platform": .object([
          "os": .string(platform.os), "supported": .bool(platform.supported),
        ]),
        "commline": .string(commline.rawValue),
        "master_sha256": .string(masterSHA256 ?? "absent"),
      ]),
      "steps": .array(steps.enumerated().map { Self.json($0.element, number: $0.offset + 1) }),
      "links": .array(links.map(Self.json)),
      "access": .array(
        access.map {
          .object([
            "kind": .string($0.kind.rawValue), "who": .string($0.who), "whose": .string($0.whose),
            "source": .string($0.source),
          ])
        }),
      "notes": .array(notes.map { .string($0) }),
      "commands_for_you": .array(commandsForYou.map { .string($0) }),
    ]
  }

  private static func json(_ link: Link) -> WireValue {
    .object([
      "agent": .string(link.agent), "kind": .string(link.kind.rawValue),
      "path": .string(link.path), "before": .string(link.before ?? "absent"),
    ])
  }

  private static func json(_ step: Step, number: Int) -> WireValue {
    .object([
      "id": .string("step-\(number)"), "program": .string(step.program),
      "arguments": .array(step.arguments.map { .string($0) }),
      "creates_in": .array(step.createsIn.map { .string($0) }),
      "writes": .array(
        step.writes.map {
          .object(["path": .string($0.path), "before": .string($0.before ?? "absent")])
        }),
    ])
  }
}
