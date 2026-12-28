import AppKit
import CryptoKit

final class ProcessRunner: @unchecked Sendable {
  struct Output: Sendable {
    let code: Int32
    let out: String
    let err: String
    let timedOut: Bool
  }
  private let q = DispatchQueue(label: "cn.figdeck.process")
  private let p = Process()
  private var out = Data(), err = Data()
  private var timedOut = false, done = false
  private var cont: CheckedContinuation<Output, Never>?

  static func run(_ exe: String, _ args: [String], timeout: TimeInterval) async -> Output {
    let r = ProcessRunner()
    return await withCheckedContinuation { c in r.q.async { r.start(exe, args, timeout, c) } }
  }

  private func start(
    _ exe: String, _ args: [String], _ timeout: TimeInterval,
    _ c: CheckedContinuation<Output, Never>
  ) {
    cont = c
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    p.standardInput = FileHandle.nullDevice
    let o = Pipe()
    let e = Pipe()
    p.standardOutput = o
    p.standardError = e
    // 持续读走输出，避免管道写满卡死；超过 64KB 丢弃
    o.fileHandleForReading.readabilityHandler = { h in
      let d = h.availableData
      if d.isEmpty {
        h.readabilityHandler = nil
        return
      }
      self.q.async {
        if self.out.count < 65_536 { self.out.append(d.prefix(65536 - self.out.count)) }
      }
    }
    e.fileHandleForReading.readabilityHandler = { h in
      let d = h.availableData
      if d.isEmpty {
        h.readabilityHandler = nil
        return
      }
      self.q.async {
        if self.err.count < 65_536 { self.err.append(d.prefix(65536 - self.err.count)) }
      }
    }
    // 不等 EOF：后台子进程可能一直占着管道
    p.terminationHandler = { proc in
      let code = proc.terminationStatus
      self.q.asyncAfter(deadline: .now() + 0.1) { self.finish(code, o, e) }
    }
    do { try p.run() } catch {
      err = Data(error.localizedDescription.utf8)
      finish(-1, o, e)
      return
    }
    q.asyncAfter(deadline: .now() + timeout) { [weak self] in
      guard let self, self.p.isRunning else { return }
      guard !self.done else { return }
      self.timedOut = true
      self.p.terminate()
      self.q.asyncAfter(deadline: .now() + 2) {
        if self.p.isRunning { kill(self.p.processIdentifier, SIGKILL) }
      }
    }
  }

  private func finish(_ code: Int32, _ o: Pipe, _ e: Pipe) {
    guard !done else { return }
    done = true
    o.fileHandleForReading.readabilityHandler = nil
    e.fileHandleForReading.readabilityHandler = nil
    p.terminationHandler = nil
    let c = cont
    cont = nil
    c?.resume(
      returning: Output(
        code: code, out: String(decoding: out, as: UTF8.self),
        err: String(decoding: err, as: UTF8.self), timedOut: timedOut))
  }
}

enum Follow {
  case settings
  case edit(String, String)
  case copy(String)
}
enum Level { case success, warning, error }
struct Toast: Identifiable {
  let id = UUID()
  let text: String, level: Level, follow: Follow?
  init(_ text: String, _ level: Level = .success, _ follow: Follow? = nil) {
    self.text = text
    self.level = level
    self.follow = follow
  }
}
@MainActor enum ActionRunner {
  static let ws = NSWorkspace.shared
  static func copy(_ text: String) -> Toast {
    guard !text.isEmpty else { return Toast("没有可复制的内容", .warning) }
    NSPasteboard.general.clearContents()
    return NSPasteboard.general.setString(text, forType: .string)
      ? Toast("已复制到剪贴板") : Toast("复制失败", .error)
  }
  static func open(_ u: URL, app: URL? = nil) async throws {
    do {
      if let app {
        _ = try await ws.open([u], withApplicationAt: app, configuration: .init())
      } else {
        _ = try await ws.open(u, configuration: .init())
      }
    } catch { throw Problem(u.isFileURL ? "远程桌面启动失败" : "没有能打开 \(u.scheme ?? ""):// 的应用") }
  }
  static func run(_ a: DeviceAction, _ d: Device, _ settings: AppSettings, route: Route) async
    -> Toast?
  {
    let w = settings.wol
    let missing = Toast("还没填 IP", .warning, .edit(d.id, "host"))
    let value = a.value
    do {
      if let e = a.issue { throw Problem(e) }
      switch a.kind {
      case .copy:
        return value.isEmpty && d.host.isEmpty ? missing : copy(value.isEmpty ? d.host : value)
      case .adb:
        guard !d.host.isEmpty else { return missing }
        guard let exe = Adb.find(path: ProcessInfo.processInfo.environment["PATH"],
          exists: FileManager.default.isExecutableFile(atPath:)) else {
          let install = "brew install android-platform-tools"
          return Toast("本机未安装 adb，可在终端运行 " + install + " 安装", .warning, .copy(install))
        }
        return await Adb.send(value, host: d.host) { args, timeout in
          await ProcessRunner.run(exe, args, timeout: timeout)
        }
      case .cmd:
        let result = await ProcessRunner.run("/bin/zsh", ["-lc", value], timeout: 30)
        if let advice = sshAdvice(value, result) { return advice }
        if result.timedOut { return Toast("命令执行超时，已终止", .error) }
        return result.code == 0 ? Toast("命令执行成功") : failure("命令", result)
      case .url:
        guard let u = Validator.link(value) else { throw Problem("链接无效") }
        try await open(u)
      case .rdp:
        guard let addr = Validator.rdp(value.isEmpty ? d.host : value) else { return missing }
        if let app = ws.urlForApplication(withBundleIdentifier: "com.microsoft.rdc.macos")
          ?? ws.urlForApplication(withBundleIdentifier: "com.microsoft.rdc.mac")
        {
          let folder = URL.cachesDirectory.appendingPathComponent("cn.figdeck.console/rdp")
          try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
          let hash = SHA256.hash(data: Data(d.id.utf8)).map { String(format: "%02x", $0) }.joined()
          let file = folder.appendingPathComponent(hash + ".rdp")
          try privateWrite(
            Data(
              "full address:s:\(addr)\r\nprompt for credentials:i:1\r\nscreen mode id:i:2\r\n".utf8),
            file)
          try await open(file, app: app)
        } else if let u = URL(string: "rdp://connect?full%20address=s:\(addr)"),
          ws.urlForApplication(toOpen: u) != nil
        {
          try await open(u)
        } else {
          throw Problem("请先安装 Windows App（Microsoft Remote Desktop）")
        }
      case .rustdesk:
        let path = "/Applications/RustDesk.app"
        let app =
          ws.urlForApplication(withBundleIdentifier: "com.carriez.rustdesk")
          ?? (FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil)
        let target = value.isEmpty ? d.rdid ?? "" : value
        guard app != nil || ws.urlForApplication(toOpen: URL(string: "rustdesk://connect")!) != nil
        else { throw Problem("本机未安装 RustDesk") }
        guard let u = Validator.rustdeskURL(target, fallbackHost: d.host) else {
          return Toast("还没填 IP 或 RustDesk ID", .warning, .edit(d.id, d.host.isEmpty ? "host" : "rdid"))
        }
        var failed = false
        let direct = String(u.absoluteString.dropFirst("rustdesk://".count))
        if settings.autoRustDeskProfile, Validator.rustdeskDirect(direct) != nil {
          do {
            try RustDeskProfile.apply(
              target: direct, route: route, quality: settings.wanRustDeskQuality,
              directory: RustDeskProfile.directory)
          } catch { failed = true }
        }
        try await open(u, app: app)
        if failed { return Toast("画质未能自动设置，已照常连接", .warning) }
      case .wol:
        if w.user.isEmpty { return Toast("还没填群晖 SSH 用户名", .warning, .settings) }
        let args = try wakeArgs(w, value.isEmpty ? d.mac ?? "" : value)
        let r = await ProcessRunner.run("/usr/bin/ssh", args, timeout: 15)
        let e = (r.err + r.out).lowercased()
        if r.timedOut
          || ["timed out", "no route", "refused", "unreachable"].contains(where: e.contains)
        {
          throw Problem("连不上群晖 SSH，请检查 Tailscale 和 SSH 是否开启")
        }
        if r.code == 0 { return Toast("唤醒指令已发送，设备开机后会自动变为在线") }
        if e.contains("host key verification failed") {
          return Toast(
            "首次连接需确认群晖指纹，请先在终端连一次", .warning, .copy("ssh -p \(w.port) \(w.user)@\(w.host)"))
        }
        if e.contains("permission denied (") { throw Problem("群晖拒绝登录，请检查 SSH 密钥免密配置") }
        if e.contains("password is required") { throw Problem("群晖 sudo 需要密码，无法自动执行") }
        if r.code == 127 || e.contains("not found") { throw Problem("群晖上找不到 synonet 命令") }
        if e.contains("root") || e.contains("permission") {
          throw Problem("权限不足，请检查群晖权限或在设置中开启使用 sudo")
        }
        return failure("唤醒", r)
      case nil: throw Problem("不支持的动作类型：" + a.type)
      }
      return nil
    } catch { return Toast(error.localizedDescription, .error) }
  }
  static func failure(_ title: String, _ r: ProcessRunner.Output) -> Toast {
    let line = r.err.prefix(while: { !$0.isNewline }).prefix(80)
    return Toast("\(title)失败（退出码 \(r.code)）" + (line.isEmpty ? "" : "：\(line)"), .error)
  }
  static func wakeArgs(_ w: AppSettings.Wake, _ raw: String) throws -> [String] {
    try w.check()
    guard Validator.user(w.user), let mac = Validator.mac(raw) else {
      throw Problem("用户名或 MAC 地址无效")
    }
    var args = [
      "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=5",
      "-o", "ServerAliveInterval=3", "-o", "ServerAliveCountMax=2", "-p", String(w.port), "-l",
      w.user,
    ]
    if !w.identityFile.isEmpty {
      let path = (w.identityFile as NSString).expandingTildeInPath
      guard
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile)
          == true
      else { throw Problem("找不到密钥文件，请重新选择") }
      args += ["-i", path, "-o", "IdentitiesOnly=yes"]
    }
    return args + [
      w.host, (w.useSudo ? "sudo -n " : "") + "/usr/syno/sbin/synonet --wake \(mac) \(w.interface)",
    ]
  }
}

@MainActor enum Confirm {
  static func isRelay(_ d: Device, _ settings: AppSettings) -> Bool {
    let name = (d.name + " " + d.role).lowercased()
    return ["群晖", "nas", "synology", "子网路由"].contains(where: name.contains)
      || d.port.ports.contains(5001)
      || [d.host, d.lan].contains { $0 == settings.wol.host || $0 == settings.subnetProbe.host }
  }

  static func make(
    _ a: DeviceAction, _ d: Device, _ settings: AppSettings, route: Route = .wan
  ) -> NSAlert {
    let (action, device) = d.resolved(a, route: route)
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "确认对「\(d.name.visible)」执行「\(a.title.visible)」？"
    var lines = [String]()
    if a.kind == .cmd {
      lines.append(
        String(action.value.prefix(200)).visible + (action.value.count > 200 ? "…" : ""))
    }
    if a.kind == .adb { lines.append(Adb.label(a.value)) }
    if !device.host.isEmpty { lines.append("目标地址：" + device.host.visible) }
    if a.isPower { lines.append("未保存的内容可能丢失") }
    if isRelay(d, settings) {
      lines.append("⚠️ 群晖是子网路由与唤醒中转设备，关机或重启期间外网将无法连入内网")
    }
    alert.informativeText = lines.joined(separator: "\n\n")
    let cancel = alert.addButton(withTitle: "取消")
    let yes = alert.addButton(withTitle: "确认执行")
    cancel.keyEquivalent = "\r"
    yes.keyEquivalent = ""
    yes.hasDestructiveAction = true
    return alert
  }

  static func run(_ a: DeviceAction, _ d: Device, _ settings: AppSettings, route: Route) -> Bool {
    NSApp.activate(ignoringOtherApps: true)
    let alert = make(a, d, settings, route: route)
    alert.layout()
    alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.keyCode == 53 else { return event }
      MainActor.assumeIsolated { NSApp.stopModal(withCode: .alertFirstButtonReturn) }
      return nil
    }
    defer { if let monitor { NSEvent.removeMonitor(monitor) } }
    return alert.runModal() == .alertSecondButtonReturn
  }
}

enum Adb {
  static let ops = [
    "screen": ["shell", "input", "keyevent", "26"],
    "home": ["shell", "input", "keyevent", "3"],
    "reboot": ["reboot"],
  ]
  static func label(_ value: String) -> String {
    ["screen": "亮屏/息屏", "home": "回主页", "reboot": "重启电视"][value] ?? "未知电视指令"
  }
  static func find(path: String?, exists: (String) -> Bool) -> String? {
    let dirs = (path ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    return (["/opt/homebrew/bin", "/usr/local/bin"] + dirs).map { $0 + "/adb" }.first(where: exists)
  }
  static func translate(_ text: String) -> String? {
    let s = text.lowercased()
    if s.contains("unauthorized") || s.contains("failed to authenticate") {
      return "请在电视上点“允许调试”（建议勾选始终允许），再点一次"
    }
    if s.contains("refused") { return "电视未开启网络 ADB，请在开发者选项中打开调试" }
    if ["timed out", "no route", "unreachable"].contains(where: s.contains) {
      return "连不上电视，请检查是否开机、网络及本地网络权限"
    }
    if ["failed", "cannot", "error:"].contains(where: s.contains) {
      return "ADB 执行失败：" + text.clean.prefix(while: { !$0.isNewline }).prefix(80)
    }
    return nil
  }

  static func send(_ value: String, host: String,
    invoke: ([String], TimeInterval) async -> ProcessRunner.Output
  ) async -> Toast {
    guard let op = ops[value], Validator.host(host) else { return Toast("电视地址或指令无效", .error) }
    let target = host + ":5555"
    let select = ["-s", target]
    func error(_ r: ProcessRunner.Output) -> Toast? {
      let text = r.out + "\n" + r.err
      if let reason = translate(r.timedOut ? "timed out" : text) { return Toast(reason, .error) }
      return r.code == 0 ? nil : Toast("ADB 执行失败：" + text.clean.prefix(80), .error)
    }
    for attempt in 0...1 {
      let connection = await invoke(["connect", target], 8)
      if let failure = error(connection) { return failure }
      let state = await invoke(select + ["get-state"], 5)
      if !state.timedOut && (state.out + "\n" + state.err).lowercased().contains("offline") {
        if attempt == 1 { return Toast("电视仍离线，请检查电视和网络 ADB 调试", .warning) }
        _ = await invoke(["disconnect", target], 5)
        continue
      }
      if let failure = error(state) { return failure }
      guard state.out.clean == "device" else { return Toast("电视 ADB 尚未就绪", .warning) }
      let result = await invoke(select + op, 10)
      return error(result) ?? Toast("电视指令已发送")
    }
    return Toast("电视连接失败", .error)
  }
}

func sshAdvice(_ value: String, _ result: ProcessRunner.Output) -> Toast? {
  guard value.hasPrefix("ssh "), result.code != 0 || result.timedOut else { return nil }
  let s = (result.err + "\n" + result.out).lowercased()
  if s.contains("host key verification failed") {
    let target = value.split(whereSeparator: \.isWhitespace).first { word in
      let parts = word.components(separatedBy: "@")
      return parts.count == 2 && Validator.user(parts[0]) && Validator.host(parts[1])
    }
    // 改走内网时指纹按原地址记录，复制的命令要带同一别名
    let alias = value.split(whereSeparator: \.isWhitespace).first { $0.hasPrefix("HostKeyAlias=") }
    return Toast("首次连接需确认指纹，请先在终端核对", .warning,
      .copy("ssh " + (alias.map { "-o \($0) " } ?? "") + (target.map(String.init) ?? "用户@主机")))
  }
  if s.contains("permission denied (") { return Toast("SSH 未免密或用户名不对，请先配置密钥登录", .error) }
  if s.contains("password is required") { return Toast("远端 sudo 需要密码，FigDeck 不会代填", .error) }
  if result.timedOut || ["timed out", "refused", "no route", "could not resolve"].contains(where: s.contains) {
    return Toast("连不上 SSH，请确认设备开机且 SSH 已开启", .error)
  }
  if s.contains("closed by remote host") && DeviceAction.powerCommand(value) {
    return Toast("指令可能已发出，请看在线状态确认", .warning)
  }
  return nil
}
