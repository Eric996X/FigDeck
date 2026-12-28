import Foundation
import ServiceManagement
import UserNotifications

enum LoginAgent {
  static let label = "cn.figdeck.console"
  static let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/LaunchAgents/" + label + ".plist")
  static var moved: Bool { exists && !enabled }
  static var exists: Bool { FileManager.default.fileExists(atPath: file.path) }
  static var enabled: Bool {
    guard let data = try? Data(contentsOf: file),
      let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else { return false }
    return (p["ProgramArguments"] as? [String]) == ["/usr/bin/open", "-g", Bundle.main.bundlePath]
  }
  static var blocked: Bool {
    exists && SMAppService.statusForLegacyPlist(at: file) == .requiresApproval
  }
  static var temporary: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }
  static func data() throws -> Data {
    try PropertyListSerialization.data(
      fromPropertyList: [
        "Label": label, "ProgramArguments": ["/usr/bin/open", "-g", Bundle.main.bundlePath],
        "RunAtLoad": true, "KeepAlive": false, "LimitLoadToSessionType": "Aqua",
      ] as [String: Any], format: .xml, options: 0)
  }
  static func set(_ on: Bool) async throws {
    let fm = FileManager.default
    let target = "gui/\(getuid())/" + label
    if on {
      guard !temporary else { throw Problem("请先把 FigDeck 移到应用程序文件夹") }
      let old = exists ? try Data(contentsOf: file) : nil
      try fm.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try privateWrite(data(), file)
      let r = await ProcessRunner.run("/bin/launchctl", ["enable", target], timeout: 5)
      if r.code != 0 || r.timedOut {
        if let old { try privateWrite(old, file) } else { try fm.removeItem(at: file) }
        throw Problem("开启自启失败，请检查登录项权限")
      }
    } else if exists {
      let r = await ProcessRunner.run("/bin/launchctl", ["bootout", target], timeout: 5)
      guard !r.timedOut,
        r.code == 0 || r.code == 3 || r.code == 113
          || r.err.lowercased().contains("no such process")
      else { throw Problem("关闭自启失败，请检查登录项权限") }
      try fm.removeItem(at: file)
    }
  }
}
struct Transition {
  var confirmed: Bool?, count = 0
  mutating func update(_ online: Bool, rounds: Int) -> Bool {
    guard let confirmed else {
      confirmed = online
      return false
    }
    if confirmed == online {
      count = 0
      return false
    }
    count += 1
    guard count >= rounds else { return false }
    self.confirmed = online
    count = 0
    return true
  }
}
@MainActor enum Notifier {
  static var valid: Bool {
    Bundle.main.bundleIdentifier == LoginAgent.label && Bundle.main.bundleURL.pathExtension == "app"
  }
  static let deniedMessage = "通知未获授权，可在系统设置 › 通知中开启"
  enum Permission { case allowed, denied, ask }
  static func permission() async -> Permission {
    guard valid else { return .denied }
    return permission(await UNUserNotificationCenter.current().notificationSettings().authorizationStatus)
  }
  static func permission(_ status: UNAuthorizationStatus) -> Permission {
    switch status {
    case .authorized, .provisional: return .allowed
    case .notDetermined: return .ask
    default: return .denied
    }
  }
  static func authorize() async -> Bool {
    guard valid else { return false }
    return
      (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]))
      == true
  }
  static func send(_ d: Device, _ result: ProbeResult, _ rounds: Int) async throws {
    guard valid else { return }
    let c = UNMutableNotificationContent()
    if case .hit(let p, _) = result {
      c.title = d.name + " 已上线"
      c.body = "端口 \(p) 已连通"
    } else {
      c.title = d.name + " 已离线"
      c.body = "连续 \(rounds) 次检测未响应"
    }
    try await UNUserNotificationCenter.current().add(
      .init(identifier: "device-" + d.id, content: c, trigger: nil))
  }
}
