import AgentMailNotifier
import AgentMailNotifierExchange
import AppKit
import Darwin
import UserNotifications

// The home of the account, whatever the environment says.
guard let account = getpwuid(getuid()),
  let home = account.pointee.pw_dir.map({ String(cString: $0) })
else {
  FileHandle.standardError.write(Data("commline: the account is not known\n".utf8))
  exit(1)
}
let paths = NotifierPaths(home: home)
let folder = ExchangeFolder(path: paths.exchange)
let arguments = Array(CommandLine.arguments.dropFirst())

/// The notification centre of macOS. It works only for a program inside its bundle.
struct SystemCenter: NotificationCenterPort {
  private static let category = "commline.mail"
  private var center: UNUserNotificationCenter { .current() }

  func read() async -> NotificationPermission {
    let settings = await center.notificationSettings()
    let authorization: NotificationPermission.Authorization =
      switch settings.authorizationStatus {
      case .authorized: .authorized
      case .denied: .denied
      case .provisional: .provisional
      case .notDetermined: .notDetermined
      @unknown default: .notDetermined
      }
    let style: NotificationPermission.Style =
      switch settings.alertStyle {
      case .banner: .banner
      case .alert: .alert
      case .none: .none
      @unknown default: .none
      }
    let previews: NotificationPermission.Previews =
      switch settings.showPreviewsSetting {
      case .always: .always
      case .whenAuthenticated: .whenUnlocked
      case .never: .never
      @unknown default: .never
      }
    return NotificationPermission(
      authorization: authorization, style: style, previews: previews, readAtMs: 0)
  }

  func ask() async throws { _ = try await center.requestAuthorization(options: [.alert]) }

  func post(_ notice: PostedNotice) async throws {
    center.setNotificationCategories([
      UNNotificationCategory(
        identifier: Self.category, actions: [], intentIdentifiers: [],
        hiddenPreviewsBodyPlaceholder: "Mail is waiting: click to see who",
        options: [.hiddenPreviewsShowTitle])
    ])
    let content = UNMutableNotificationContent()
    content.title = notice.title
    content.body = notice.body
    content.threadIdentifier = notice.thread
    content.categoryIdentifier = Self.category
    content.userInfo = ["token": notice.token]
    try await center.add(
      UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
  }

  func delivered(token: String) async -> Bool {
    await center.deliveredNotifications().contains {
      $0.request.content.userInfo["token"] as? String == token
    }
  }
}

if arguments.first == "--make-icon", arguments.count == 2 {
  do { try Icon.write(to: arguments[1]) } catch {
    FileHandle.standardError.write(Data("commline: no icon: \(error)\n".utf8))
    exit(1)
  }
  exit(0)
}

if arguments == ["--handle-request"] {
  // Started by mail-wake; a click never comes this way, so it never takes a request.
  Task {
    do {
      _ = try await NotifierRun(folder: folder, center: SystemCenter()).handleRequest()
    } catch {
      FileHandle.standardError.write(Data("commline: the request failed: \(error)\n".utf8))
      exit(1)
    }
    exit(0)
  }
  dispatchMain()
}

if arguments == ["--ask"] {
  // Started by `commline mail-wake enable`, which waits for this program to end.
  Task {
    do {
      try await NotifierRun(folder: folder, center: SystemCenter()).askPermission()
    } catch {
      FileHandle.standardError.write(Data("commline: macOS could not be asked: \(error)\n".utf8))
      exit(1)
    }
    exit(0)
  }
  // Nobody answered: the command that waits must not wait for ever.
  DispatchQueue.main.asyncAfter(deadline: .now() + 120) { exit(1) }
  dispatchMain()
}

WaitingWindow.run(folder: folder)
