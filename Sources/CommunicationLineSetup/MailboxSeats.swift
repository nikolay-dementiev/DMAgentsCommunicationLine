import Foundation

/// Who will read which mailbox file: the agents of the answers that go on a file, next to those
/// already on it.
struct MailboxSeats {
  struct Seat {
    let agent: SetupAnswers.Agent
    let group: String
    let role: String
  }

  struct Box {
    let path: String
    let group: String
    let creates: Bool
    /// The field of the answers that puts agents here.
    let source: String
    let seats: [Seat]
  }

  let boxes: [Box]
  /// Groups that need a mailbox file and have neither one named nor a folder for it.
  let homeless: [String]

  init(_ answers: SetupAnswers) {
    var boxes: [Box] = []
    var seated: Set<String> = []
    for (index, mailbox) in answers.mailboxes.enumerated() where mailbox.use == .register {
      let members = answers.groups.first { $0.name == mailbox.group }?.agents ?? []
      // With commline only the agents the file is said to have stay on it.
      let joining = members.filter {
        answers.channel == .file || mailbox.roles.isEmpty || mailbox.roles[$0.name] != nil
      }.filter { !seated.contains($0.name) }
      seated.formUnion(joining.map(\.name))
      boxes.append(
        Box(
          path: URL(fileURLWithPath: mailbox.path).path, group: mailbox.group, creates: false,
          source: "mailboxes[\(index)]",
          seats: joining.map {
            Seat(
              agent: $0, group: mailbox.group, role: mailbox.roles[$0.name] ?? $0.label ?? $0.name)
          }))
    }
    var homeless: [String] = []
    for group in answers.groups where answers.channel == .file {
      let rest = group.agents.filter { !seated.contains($0.name) }
      guard !rest.isEmpty else { continue }
      guard let folder = answers.mailboxFolder else {
        homeless.append(group.name)
        continue
      }
      boxes.append(
        Box(
          path: URL(fileURLWithPath: folder).appendingPathComponent(group.name + ".md").path,
          group: group.name, creates: true, source: "mailbox_folder",
          seats: rest.map { Seat(agent: $0, group: group.name, role: $0.label ?? $0.name) }))
    }
    self.boxes = boxes
    self.homeless = homeless
  }
}
