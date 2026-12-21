import AgentMailNotifier
import AgentMailNotifierExchange
import AppKit

/// The window of a click: plain text about who has mail. Nothing in it can be pressed.
@MainActor
enum WaitingWindow {
  private final class Ender: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  }

  static func run(folder: ExchangeFolder) {
    var snapshot: WaitingSnapshot?
    do {
      snapshot = try folder.read(WaitingSnapshot.self, from: ExchangeFolder.windowName)
    } catch {
      FileHandle.standardError.write(Data("commline: nothing to show: \(error)\n".utf8))
    }
    let model = WindowModel(snapshot: snapshot, timeZone: .current)
    let application = NSApplication.shared
    let ender = Ender()
    application.delegate = ender
    application.setActivationPolicy(.accessory)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 440, height: 200),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "commline"
    window.contentView = content(model)
    window.setContentSize(window.contentView?.fittingSize ?? NSSize(width: 440, height: 200))
    window.center()
    window.makeKeyAndOrderFront(nil)
    application.activate()
    withExtendedLifetime(ender) { application.run() }
  }

  private static func content(_ model: WindowModel) -> NSView {
    var views: [NSView] = [label(model.title, .title2)]
    if model.rows.isEmpty { views.append(label(model.empty, .body)) }
    for row in model.rows {
      let lines = NSStackView(views: [
        line(label(row.name, .headline), label(row.count, .body)),
        line(
          label(row.family, .subheadline, secondary: true),
          label(row.since, .subheadline, secondary: true)),
      ])
      lines.orientation = .vertical
      lines.alignment = .leading
      lines.setAccessibilityElement(true)
      lines.setAccessibilityRole(.staticText)
      lines.setAccessibilityLabel(row.spoken)
      views.append(lines)
    }
    views.append(
      line(
        label(model.advice, .subheadline, secondary: true),
        label(model.asOf, .subheadline, secondary: true)))
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 12
    stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
    return stack
  }

  private static func line(_ left: NSView, _ right: NSView) -> NSStackView {
    let stack = NSStackView()
    stack.addView(left, in: .leading)
    stack.addView(right, in: .trailing)
    stack.widthAnchor.constraint(equalToConstant: 392).isActive = true
    return stack
  }

  private static func label(
    _ text: String, _ style: NSFont.TextStyle, secondary: Bool = false
  ) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .preferredFont(forTextStyle: style)
    field.textColor = secondary ? .secondaryLabelColor : .labelColor
    return field
  }
}
