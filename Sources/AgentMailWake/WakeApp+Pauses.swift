import AgentMailHook
import AgentMailKit
import AgentMailWakeState
import Foundation

extension WakeApp {
  func pause(_ target: PauseTarget, _ length: PauseLength) -> KitResult {
    change(target) { settings, key in
      let until: NotificationSettings.Until
      switch length {
      case .forever: until = .forever
      case .seconds(let seconds): until = .until(dependencies.now().addingTimeInterval(seconds))
      }
      switch key {
      case .all: settings.pausedAll = until
      case .family(let name): settings.pausedFamilies[name] = until
      case .agent(let id): settings.pausedAgents[id] = until
      }
    } done: {
      "Paused: \($0).\n"
    }
  }

  func resume(_ target: PauseTarget) -> KitResult {
    change(target) { settings, key in
      switch key {
      case .all: settings.pausedAll = nil
      case .family(let name): settings.pausedFamilies[name] = nil
      case .agent(let id): settings.pausedAgents[id] = nil
      }
    } done: {
      "Resumed: \($0).\n"
    }
  }

  func setDetail(_ detail: NotificationDetail) -> KitResult {
    update {
      $0.detail = detail
    } done: {
      "Notifications say \(detail.rawValue).\n"
    }
  }

  enum ResolvedKey {
    case all
    case family(String)
    case agent(String)
  }

  private func change(
    _ target: PauseTarget, _ edit: @escaping (inout NotificationSettings, ResolvedKey) -> Void,
    done: (String) -> String
  ) -> KitResult {
    let key: ResolvedKey
    let label: String
    do {
      (key, label) = try resolve(target)
    } catch let refusal as WakeRefusal {
      return Self.say(refusal.message + "\n", .refused)
    } catch {
      return Self.say("The master file cannot be read: \(error)\n", .failed)
    }
    return update {
      edit(&$0, key)
    } done: {
      done(label)
    }
  }

  private func update(
    _ edit: @escaping (inout NotificationSettings) -> Void, done: () -> String
  ) -> KitResult {
    let store = WakeConfigStore(path: dependencies.paths.wakeConfig)
    let now = dependencies.now()
    do {
      try store.update { config in
        try config.requireReadableNotifications()
        edit(&config.notifications)
        config.notifications = config.notifications.pruned(now: now)
        let entries =
          config.notifications.pausedFamilies.count
          + config.notifications.pausedAgents.count
        guard entries <= WakeLimits.pauseEntries else {
          throw WakeRefusal("more than \(WakeLimits.pauseEntries) pauses")
        }
      }
    } catch let refusal as WakeRefusal {
      return Self.say(refusal.message + "\n", .refused)
    } catch let fault as WakeConfig.Fault {
      return Self.say("wake.json is left as it is: \(fault)\n", .refused)
    } catch {
      return Self.say("wake.json cannot be changed: \(error)\n", .failed)
    }
    return Self.say(done(), .done)
  }

  /// An agent is stored by its principal id, or by family and name; never by a bare name, because
  /// two families may have an agent of the same name.
  private func resolve(_ target: PauseTarget) throws -> (ResolvedKey, String) {
    switch target {
    case .all: return (.all, "all notifications")
    case .family(let name):
      let master = try dependencies.loadMaster()
      guard
        master.families[name] != nil || master.agents.values.contains(where: { $0.family == name })
      else { throw WakeRefusal("no family named \(name)") }
      return (.family(name), "family \(name)")
    case .agent(let name, let family):
      let master = try dependencies.loadMaster()
      let found = master.agents.values.filter {
        ($0.name == name || $0.commline?.principalID == name)
          && (family == nil || $0.family == family)
      }
      guard let agent = found.first else {
        throw WakeRefusal("no agent named \(name)" + (family.map { " in family \($0)" } ?? ""))
      }
      guard found.count == 1 else {
        let families = Set(found.map(\.family)).sorted().joined(separator: ", ")
        throw WakeRefusal("\(name) is in more than one family (\(families)): add --family")
      }
      let key = agent.commline?.principalID ?? "\(agent.family)/\(agent.name)"
      return (.agent(key), "agent \(agent.name) of family \(agent.family)")
    }
  }
}

struct WakeRefusal: Error {
  let message: String
  init(_ message: String) { self.message = message }
}
