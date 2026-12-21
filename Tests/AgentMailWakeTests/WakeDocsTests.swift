import AgentMailCommlineChannel
import AgentMailWakeState
import Foundation
import Testing

struct WakeDocsTests {
  private func document() throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    return try String(
      contentsOf: root.appendingPathComponent("docs/agent-mail/wake.md"), encoding: .utf8)
  }

  @Test func test_theLimitsTable_matchesTheCode() throws {
    let text = try document()
    let rows = [
      "| list of principals read | every \(Int(WakeLimits.listInterval)) s |",
      "| mailboxes looked at | every \(Int(WakeLimits.fileInterval)) s |",
      "| grace before a notice | \(Int(WakeLimits.grace)) s |",
      "| wait after a waiter ended | \(Int(WakeLimits.wokenWait / 60)) minutes |",
      "| reminders | \(WakeLimits.reminders), every \(Int(WakeLimits.reminderInterval / 60)) minutes |",
      "| notifications | \(WakeLimits.notificationsPerHour) an hour |",
      "| a hooked turn taken as ended | \(Int(WakeLimits.staleTurn / 3600)) hours |",
      "| a gap taken as a sleep | \(Int(WakeLimits.sleepGap / 60)) minutes |",
      "| failure notice after | \(Int(WakeLimits.failureNotice / 3600)) hour |",
      "| notice of a week of pause | \(Int(WakeLimits.pauseNotice / 86_400)) days |",
      "| heartbeat stale after | \(WakeLimits.heartbeatIntervals) list intervals |",
      "| the notifier | \(WakeLimits.notifierTimeout.components.seconds) s |",
      "| one child program | \(WakeLimits.childTimeout.components.seconds) s |",
      "| output of one child | \(CommlineChannel.outputLimit / 1_048_576) MiB (the shared limit of the mail programs) |",
      "| agents per source | \(WakeLimits.rows) |",
      "| mailboxes read in one tick | \(WakeLimits.peeksPerTick) |",
      "| entries of a pause | \(WakeLimits.pauseEntries) |",
      "| state file | \(WakeLimits.stateBytes / 1_048_576) MiB |",
      "| log | \(WakeLimits.logBytes / 1_048_576) MiB |",
    ]
    for row in rows {
      #expect(text.contains(row), "the table of wake.md has the row \(row)")
    }
  }

  @Test func test_everyLimitOfTheCode_hasARowInTheTable() throws {
    let text = try document()
    let table = try #require(text.components(separatedBy: "## Limits\n").last, "a Limits section")
    let rows = table.split(separator: "\n").prefix { !$0.hasPrefix("There are no settings") }
      .filter { $0.hasPrefix("| ") && !$0.hasPrefix("| What") && !$0.hasPrefix("|---") }

    #expect(rows.count == 19, "the 19 limits of WakeLimits that have a row: \(rows.count)")
  }

  @Test func test_theDocumentNamesTheCommandsOfTheProgram() throws {
    let text = try document()
    for command in [
      "mail-wake run", "mail-wake status", "mail-wake pause", "mail-wake resume",
      "mail-wake detail",
      "mail-wake notify-test", "commline mail-wake enable", "commline mail-wake disable",
    ] {
      #expect(text.contains(command), "wake.md names \(command)")
    }
  }
}
