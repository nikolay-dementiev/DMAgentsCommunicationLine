import AgentMailFileChannel
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation

let utc = TimeZone(identifier: "UTC") ?? .gmt
let fixedNow = Date(timeIntervalSince1970: 1_796_203_500)  // 2026-12-02 09:25 UTC

let alice = Peer(name: "alice", role: "ALPHA", principalID: "pid-alice", mode: .file)
let bob = Peer(name: "bob", role: "BETA", principalID: "pid-bob", mode: .file)

func fileConfig(_ folder: TemporaryFolder, role: String = "ALPHA", arrow: String = "->")
  -> AgentSettings.FileChannel
{
  AgentSettings.FileChannel(
    format: "markdown-headers", arrow: arrow, mailbox: folder.file("box/MAILBOX.md"), role: role,
    seen: folder.file("box/\(role).seen"), lock: folder.file("box/append.lock"))
}

func makeChannel(
  _ folder: TemporaryFolder, role: String = "ALPHA",
  writer: any EntryWriter = SingleWriteEntryWriter(),
  now: @escaping @Sendable () -> Date = { fixedNow }, lockTimeout: TimeInterval = 5,
  complain: @escaping @Sendable (String) -> Void = { _ in }
) -> FileMailboxChannel {
  FileMailboxChannel(
    config: fileConfig(folder, role: role), peers: [alice, bob], timeZone: utc, now: now,
    writer: writer, lockTimeout: lockTimeout, complain: complain)
}

func mail(_ id: String, subject: String = "Subject", body: String = "Body") -> OutgoingMail {
  OutgoingMail(mailID: id, tag: "INFO", subject: subject, body: body, route: .dual)
}

let idA = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
let idB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
