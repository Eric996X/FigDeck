import AppKit
import SwiftUI

@main
enum FigDeckMain {
  @MainActor private static let delegate = AppDelegate()  // NSApp.delegate 是弱引用，必须强持有
  @MainActor static func main() {
    let app = NSApplication.shared
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
  }
}
@MainActor func installMainMenu() {
  let main = NSMenu()
  let appItem = NSMenuItem()
  let editItem = NSMenuItem()
  let winItem = NSMenuItem()
  [appItem, editItem, winItem].forEach(main.addItem)

  let appMenu = NSMenu()
  appMenu.addItem(
    withTitle: "退出 FigDeck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
  appItem.submenu = appMenu

  let edit = NSMenu(title: "编辑")
  edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
  edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
  edit.addItem(.separator())
  edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
  edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
  edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
  edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
  editItem.submenu = edit

  let win = NSMenu(title: "窗口")
  win.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
  winItem.submenu = win
  NSApp.mainMenu = main
}

final class DeckPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  var escape: (() -> Void)?
  override func cancelOperation(_ sender: Any?) { escape?() }
}
final class FirstHost: NSHostingView<PanelView> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
@MainActor final class FormWindow: NSWindow, NSWindowDelegate {
  var dirty = false, locked = false
  var closed: (() -> Void)?
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if locked || attachedSheet != nil { return false }
    if !dirty { return true }
    confirm("放弃修改？", "放弃", "继续编辑") { [weak self] in self?.close() }
    return false
  }
  func confirm(_ title: String, _ yes: String, _ no: String = "取消", action: @escaping () -> Void) {
    let alert = NSAlert()
    alert.messageText = title
    alert.addButton(withTitle: no)
    alert.addButton(withTitle: yes).hasDestructiveAction = true
    alert.beginSheetModal(for: self) { if $0 == .alertSecondButtonReturn { action() } }
  }
  func windowWillClose(_ notification: Notification) {
    contentViewController = nil
    contentView = nil
    closed?()
    closed = nil
  }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  var state: AppState!
  private var item: NSStatusItem!
  private var panel: DeckPanel?, monitor: Any?, lastClosed = Date.distantPast
  private var editor: FormWindow?, prefs: FormWindow?, editing: String?
  private var previous: NSRunningApplication?
  private var checkRoot: URL?
  func applicationDidFinishLaunching(_ notification: Notification) {
    installMainMenu()
    do {
      if CommandLine.arguments.contains("--self-check") {
        checkRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      }
      let root = checkRoot ?? URL.applicationSupportDirectory.appendingPathComponent("FigDeck")
      guard let folder = Bundle.main.resourceURL else { throw Problem("找不到应用资源") }
      state = try AppState(ConfigStore(root: root, resources: folder))
      state.owner = self
    } catch {
      let a = NSAlert()
      a.messageText = "无法读取配置"
      a.informativeText = error.localizedDescription
      a.runModal()
      NSApp.terminate(nil)
      return
    }
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.autosaveName = "FigDeckStatusItem"
    item.button?.target = self
    item.button?.action = #selector(toggle)
    let center = NSWorkspace.shared.notificationCenter
    for event in [
      NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
      NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
    ] {
      center.addObserver(self, selector: #selector(environment(_:)), name: event, object: nil)
    }
    if checkRoot != nil { check() } else { state.refresh(automatic: true) }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    guard item != nil else { return true }
    if let panel { panel.makeKeyAndOrderFront(nil) } else { show() }
    return false
  }
  func requestNotifications() {
    guard state.notificationNotice.isEmpty else { return }
    state.notificationNotice = "其他设置已保存，请在系统通知中点允许"
    Task {
      let allowed = await Notifier.authorize()
      state.notificationNotice = ""
      finishAuthorization(allowed)
    }
  }
  func finishAuthorization(_ allowed: Bool) {
    let result: Toast
    do {
      guard allowed else { throw Problem(Notifier.deniedMessage) }
      var latest = state.settings
      latest.notifications.enabled = true
      try state.preferences(latest)
      result = Toast("上下线通知已开启")
    } catch { result = Toast(error.localizedDescription, .error) }
    show()
    state.show(result)
  }
  func applicationWillTerminate(_ notification: Notification) {
    state?.stop()
    hide()
    if let checkRoot { try? FileManager.default.removeItem(at: checkRoot) }
  }
  @objc func environment(_ n: Notification) {
    switch n.name {
    case NSWorkspace.willSleepNotification:
      state.stop()
      hide()
    case NSWorkspace.didWakeNotification: state.resetAfterWake()
    case NSWorkspace.didActivateApplicationNotification:
      if (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
        .processIdentifier != getpid()
      {
        hide()
      }
    default: hide()
    }
  }
  func icon() {
    guard let b = item.button else { return }
    let (symbol, text, tip) = state.symbol
    let image =
      (NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
      ?? NSImage(systemSymbolName: "wifi.slash", accessibilityDescription: tip))?
      .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
    image?.isTemplate = true
    b.image = image
    b.imagePosition = .imageLeading
    b.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    b.title = " " + text
    b.toolTip = tip
    b.setAccessibilityLabel(tip)
  }
  @objc func toggle() {
    if panel != nil {
      hide()
      restore()
    } else if Date().timeIntervalSince(lastClosed) > 0.2 {
      show()
    }
  }
  var anchor: NSRect? {
    guard let b = item.button else { return nil }
    return b.window?.convertToScreen(b.convert(b.bounds, to: nil))
  }
  var screen: NSScreen? {
    item.button?.window?.screen ?? NSScreen.screens.first {
      $0.frame.contains(NSEvent.mouseLocation)
    } ?? NSScreen.main
  }
  func resize(_ height: CGFloat) {
    guard height > 0, let p = panel, let v = screen?.visibleFrame else { return }
    let x = min(max(v.minX + 8, (anchor?.midX ?? v.maxX) - 210), v.maxX - 428)
    let top = min(v.maxY, anchor?.minY ?? v.maxY) - 4
    let rect = NSRect(x: x.rounded(), y: top - height, width: 420, height: height)
    if abs(p.frame.height - height) >= 0.5 || p.frame.origin != rect.origin {
      p.setFrame(rect, display: true)
      p.invalidateShadow()
    }
  }
  func show() {
    if panel != nil { return }
    state.shown(true)
    let p = DeckPanel(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 513),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel = p
    p.isReleasedWhenClosed = false
    p.hidesOnDeactivate = false
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.level = .statusBar
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    p.escape = { [weak self] in
      self?.hide()
      self?.restore()
    }
    let effect = NSVisualEffectView(frame: p.contentRect(forFrameRect: p.frame))
    effect.material = .popover
    effect.blendingMode = .behindWindow
    effect.state = .active
    effect.wantsLayer = true
    effect.layer?.cornerRadius = 14
    effect.layer?.cornerCurve = .continuous
    effect.layer?.masksToBounds = true
    let view = FirstHost(
      rootView: PanelView(s: state, limit: (screen?.visibleFrame.height ?? 800) - 16) {
        [weak self, weak p] h in
        DispatchQueue.main.async { if self?.panel === p { self?.resize(h) } }
      })
    view.sizingOptions = []
    view.frame = effect.bounds
    view.autoresizingMask = [.width, .height]
    effect.addSubview(view)
    p.contentView = effect
    resize(513)
    p.makeKeyAndOrderFront(nil)
    monitor = NSEvent.addGlobalMonitorForEvents(matching: [
      .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ]) { [weak self] _ in
      if self?.anchor?.contains(NSEvent.mouseLocation) != true { self?.hide() }
    }
  }
  func hide() {
    guard let panel else { return }
    if let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
    panel.orderOut(nil)
    panel.contentView = nil
    panel.close()
    self.panel = nil
    lastClosed = Date()
    state.shown(false)
  }
  func restore() {
    if editor == nil && prefs == nil {
      previous?.activate(options: [])
      previous = nil
    }
  }
  func present(_ w: FormWindow) {
    if previous == nil, checkRoot == nil { previous = NSWorkspace.shared.frontmostApplication }
    hide()
    NSApp.activate(ignoringOtherApps: true)
    if !w.isVisible { w.center() }
    w.makeKeyAndOrderFront(nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak w] in
      if let w, w.isVisible, !NSApp.isActive {
        w.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKey()
      }
    }
  }
  func window(_ title: String, _ edit: Bool) -> FormWindow {
    let w = FormWindow(
      contentRect: NSRect(x: 0, y: 0, width: edit ? 540 : 520, height: edit ? 660 : 560),
      styleMask: edit ? [.titled, .closable, .resizable] : [.titled, .closable], backing: .buffered,
      defer: false)
    w.title = title
    w.isReleasedWhenClosed = false
    w.delegate = w
    w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    if edit { w.contentMinSize = NSSize(width: 540, height: 520) }
    w.closed = { [weak self] in
      if edit {
        self?.editor = nil
        self?.editing = nil
      } else {
        self?.prefs = nil
      }
      self?.restore()
    }
    return w
  }
  func finish(_ w: FormWindow, _ t: Toast) {
    previous = nil
    w.close()
    show()
    state.show(t)
  }
  func edit(_ device: Device? = nil, field: String = "name") {
    if let editor {
      if editing == device?.id || editor.dirty {
        present(editor)
        if editing != device?.id && editor.attachedSheet == nil {
          let a = NSAlert()
          a.messageText = "请先保存或取消当前编辑"
          a.beginSheetModal(for: editor)
        }
        return
      }
      editor.close()
    }
    let w = window(device == nil ? "添加设备" : "编辑设备", true)
    editor = w
    editing = device?.id
    w.contentView = NSHostingView(rootView: Editor(s: state, w: w, device: device, initial: field))
    present(w)
  }
  func settings() {
    if let prefs {
      present(prefs)
      return
    }
    let w = window("FigDeck 设置", false)
    prefs = w
    w.contentView = NSHostingView(rootView: Preferences(s: state, w: w))
    present(w)
  }
  var hasEditor: Bool { editor != nil }
  // 自测只使用临时目录，不调用动作、不提交表单、不申请真实通知权限。
  private func checkRegressions() async throws {
    let input = #"""
      {"format":"figdeck-export","version":1,"settings":null,"devices":[
        {"name":"test","host":" nas\n","port":0,"mac":" 01:23:45:67:89:ab\t","rdid":" 123456\n",
         "actions":[{"title":"ssh","type":"url","value":" ssh://user@nas\n"},
                    {"title":"copy","type":"copy","value":" keep "}]},
        {"name":"legacy-zero-str","host":"","port":"0","actions":[]},
        {"name":"legacy-zero-arr","host":"","port":[0],"actions":[]}
      ]}
      """#
    let package = try Codec.read(Data(input.utf8), defaults: state.store.defaults)
    precondition(package.settings == nil && package.devices.count == 3)
    precondition(package.devices.allSatisfy { $0.port.ports.isEmpty })
    let d = package.devices[0]
    precondition(d.host == "nas" && d.mac == "01:23:45:67:89:AB" && d.rdid == "123456")
    precondition(
      Validator.rustdeskURL("", fallbackHost: "100.64.0.23")?.absoluteString
        == "rustdesk://100.64.0.23:21118")
    precondition(
      Validator.rustdeskURL("123456789", fallbackHost: "100.64.0.23")?.absoluteString
        == "rustdesk://123456789")
    precondition(
      Validator.rustdeskURL("100.64.0.23:21119", fallbackHost: "")?.absoluteString
        == "rustdesk://100.64.0.23:21119")
    precondition(d.actions.map(\.value) == ["ssh://user@nas", " keep "])
    for scheme in ["ssh", "vnc", "smb", "http", "https", "rdp", "afp", "sftp"] {
      precondition(Validator.link("\(scheme)://-bad") == nil)
      precondition(Validator.link("\(scheme)://nas") != nil)
    }
    precondition(Card.wakeAction(d.id).id == Card.wakeAction(d.id).id)
    precondition(Card.wakeAction(d.id).id != Card.wakeAction("other").id)
    let failure = ActionRunner.failure("测试", .init(code: 2, out: "", err: "原因\n其他", timedOut: false))
    precondition(failure.text == "测试失败（退出码 2）：原因")
    precondition(Notifier.permission(.authorized) == .allowed && Notifier.permission(.provisional) == .allowed)
    precondition(Notifier.permission(.denied) == .denied && Notifier.permission(.notDetermined) == .ask)

    let legacy = try Codec.encode(d.actions[0])
    precondition(d.actions[0].confirm == nil && !String(decoding: legacy, as: UTF8.self).contains("\"confirm\""))
    let templates = Template.power("old.test")
    precondition(templates.count == 4 && Template.power("x; echo").isEmpty)
    precondition(templates.allSatisfy {
      $0.needsConfirm && $0.value.contains("BatchMode=yes") && $0.value.contains("ConnectTimeout=8")
        && $0.issue != nil
    })
    precondition(templates.prefix(2).allSatisfy { $0.value.contains("sudo -n") })
    var command = templates[0]
    command.value = command.value.replacingOccurrences(of: "__用户名__", with: "tester")
    precondition(command.issue == nil)
    let decoded = try Codec.decode(DeviceAction.self, Codec.encode(command))
    precondition(decoded.needsConfirm)
    var pc = Device(id: "pc", name: "电脑", host: "new.test", actions: [command])
    let count = pc.sync(["old.test"])
    precondition(count == 1 && pc.actions[0].value.contains("@new.test ") && pc.actions[0].needsConfirm)
    var wake = Card.wakeAction(pc.id)
    wake.confirm = true
    let group = Card.split([command, d.actions[1], wake])
    precondition(group.outer == [d.actions[1]] && group.danger == [command, wake])

    let settings = state.settings
    precondition(!Confirm.isRelay(pc, settings))
    for relay in [
      Device(id: "1", name: "Nas"), Device(id: "2", name: "设备", role: "SYNology"),
      Device(id: "3", name: "设备", port: PortSpec([5001])),
      Device(id: "4", name: "设备", host: settings.wol.host),
      Device(id: "5", name: "设备", host: settings.subnetProbe.host),
    ] {
      precondition(Confirm.isRelay(relay, settings))
    }
    let alert = Confirm.make(command, Device(id: "nas", name: "群晖"), settings)
    alert.layout()
    precondition(alert.buttons[0].title == "取消" && alert.buttons[0].keyEquivalent == "\r")
    precondition(alert.buttons[1].title == "确认执行" && alert.buttons[1].keyEquivalent.isEmpty
      && alert.buttons[1].hasDestructiveAction)
    precondition(alert.informativeText.contains("外网将无法连入内网") && alert.informativeText.contains("未保存"))
    for path in ["/opt/homebrew/bin/adb", "/usr/local/bin/adb", "/test/adb"] {
      precondition(Adb.find(path: ".:/test", exists: { $0 == path }) == path)
    }
    precondition(Adb.find(path: nil, exists: { _ in false }) == nil)
    precondition(DeviceAction(title: "测试", type: "adb", value: "shell").issue != nil)
    precondition(Adb.translate("unauthorized")?.contains("允许调试") == true)
    precondition(Adb.translate("failed: refused")?.contains("未开启") == true)
    precondition(Adb.translate("timed out")?.contains("连不上") == true)
    precondition(Adb.translate("already connected") == nil)
    var calls = [[String]]()
    let mock = await Adb.send("home", host: "tv.test") { args, _ in
      calls.append(args)
      if calls.count == 2 { return .init(code: 1, out: "", err: "error: device offline", timedOut: false) }
      return .init(code: 0, out: args.last == "get-state" ? "device\n" : "", err: "", timedOut: false)
    }
    precondition(mock.level == .success && calls.count == 6 && calls[2] == ["disconnect", "tv.test:5555"]
      && calls.last == ["-s", "tv.test:5555", "shell", "input", "keyevent", "3"])
    let refused = await Adb.send("reboot", host: "tv.test") { args, _ in
      precondition(args.first == "connect")
      return .init(code: 0, out: "", err: "failed to connect: refused", timedOut: false)
    }
    precondition(refused.level == .error)
    func advice(_ error: String, _ value: String) -> Toast? {
      sshAdvice(value, .init(code: 1, out: "", err: error, timedOut: false))
    }
    precondition(advice("Host key verification failed", command.value)?.text.contains("指纹") == true)
    precondition(advice("permission denied (publickey)", command.value)?.text.contains("免密") == true)
    precondition(advice("a password is required", command.value)?.text.contains("sudo") == true)
    precondition(advice("refused", "echo") == nil)
    var tv = Template.television(Device(id: "tv", name: ""))
    try tv.validate()
    let groups = Card.split(tv.actions)
    precondition(tv.port.ports == [5555, 21118] && groups.outer.count == 3
      && groups.danger.map(\.value) == ["reboot"])
    let export = Package(devices: [pc, tv], settings: settings)
    var imported = try Codec.read(Codec.encode(export), defaults: state.store.defaults)
    precondition(imported.devices[0].actions[0].needsConfirm && imported.devices[1].actions[3].needsConfirm)
    imported.strip()
    precondition(!imported.commands && imported.risks.filter { $0.contains("电视 ADB") }.count == 3)
    let oldSettings = try Codec.settings(state.store.defaults, defaults: state.store.defaults)
    precondition(oldSettings.quickPorts == ["vnc":5900, "ssh":22, "rdp":3389, "smb":445,
      "dsm":5001, "panel":8080, "http":80])
    print("2.1 回归检查通过：确认、模板、导入导出、模拟 ADB 与 SSH、快捷端口")

    let original = state.settings
    var latest = original
    latest.notifications.enabled = false
    latest.ui.diagnosticsExpanded.toggle()
    try state.preferences(latest)
    finishAuthorization(true)
    latest.notifications.enabled = true
    let disk = try Codec.settings(Data(contentsOf: state.store.settings), defaults: state.store.defaults)
    precondition(state.settings == latest && disk == latest && state.toast?.level == .success)
    try state.preferences(original)
    hide()
    print("回归检查通过：配置、链接、唤醒、错误提示、授权分支及延迟回写")
  }
  /// precondition 的参数是不可抛错的自动闭包，含 try 的断言走这里。
  private func verify(_ ok: Bool, line: UInt = #line) {
    precondition(ok, line: line)
  }
  private func checkRouting() throws {
    func nic(_ ip: String) -> [NetInspector.Tunnel] { [.init(name: "en0", ip: ip)] }
    let prefix = "192.0.2."
    precondition(Routing.defaultPrefix.isEmpty)
    precondition(Routing.location(mode: "auto", prefix: "", physical: nic("192.0.2.5")) == .wan)
    precondition(Routing.location(mode: "auto", prefix: prefix, physical: nic("192.0.2.5")) == .lan)
    for ip in ["198.51.100.5", "203.0.113.5"] {
      precondition(Routing.location(mode: "auto", prefix: prefix, physical: nic(ip)) == .wan)
    }
    precondition(Routing.location(mode: "auto", prefix: prefix, physical: []) == .wan)
    precondition(Routing.location(mode: "lan", prefix: prefix, physical: []) == .lan)
    precondition(Routing.location(mode: "wan", prefix: prefix, physical: nic("192.0.2.5")) == .wan)
    precondition(Routing.normalizePrefix("10.0") == "10.0." && Routing.normalizePrefix(" 10. ") == "10.")
    for bad in ["", ".", "256.", "1.2.3.4", "a.b.", "10..", "1.2.3.4."] {
      precondition(Routing.normalizePrefix(bad) == nil)
    }
    var prefs = state.settings
    prefs.officeSubnetPrefix = "bad"
    prefs.networkMode = "x"
    prefs.wanRustDeskQuality = "x"
    try prefs.validate()
    precondition(prefs.officeSubnetPrefix.isEmpty && prefs.networkMode == "auto"
      && prefs.wanRustDeskQuality == "balanced")

    for (host, lan, inside, outside) in [
      ("w", "l", "l", "w"), ("w", nil, "w", "w"), ("", "l", "l", "l"), ("", nil, "", ""),
    ] as [(String, String?, String, String)] {
      let d = Device(id: "e", name: "e", host: host, lanHost: lan)
      precondition(d.effectiveHost(mode: .lan) == inside && d.effectiveHost(mode: .wan) == outside)
    }
    precondition(Device(id: "e", name: "e", port: PortSpec([22]), lanHost: "l").configured)

    let old = "100.64.0.11", new = "192.0.2.11"
    let device = Device(id: "m", name: "m", host: old, rdid: old + ":21119", lanHost: new)
    let untouched = device
    func rewrite(_ type: String, _ value: String, _ route: Route = .lan) -> String {
      let a = DeviceAction(title: "t", type: type, value: value)
      let (result, copy) = device.resolved(a, route: route)
      precondition(result.id == a.id && copy.host == (route == .lan ? new : old))
      return result.value
    }
    precondition(rewrite("url", "vnc://\(old)") == "vnc://\(new)")
    precondition(rewrite("url", "https://user@\(old):5001/p?q") == "https://user@\(new):5001/p?q")
    for value in ["https://other.test/?ip=\(old)", "https://\(old).example/"] {
      precondition(rewrite("url", value) == value)
    }
    precondition(rewrite("copy", old) == new && rewrite("copy", "x " + old) == "x " + old)
    precondition(rewrite("rdp", old + ":3390") == new + ":3390")
    precondition(rewrite("rustdesk", old) == new && rewrite("rustdesk", "123456789") == "123456789")
    precondition(device.resolved(.init(title: "t", type: "rustdesk", value: ""), route: .lan).1.rdid
      == new + ":21119")
    let ssh = rewrite("cmd", "ssh -T u@\(old) uptime")
    precondition(ssh == "ssh -o HostKeyAlias=\(old) -T u@\(new) uptime")
    precondition(ssh.components(separatedBy: "HostKeyAlias").count == 2)
    precondition(rewrite("cmd", ssh) == ssh)
    for value in ["echo \(old)", "ssh u@\(old).example", "ssh u@\(old)0"] {
      precondition(rewrite("cmd", value) == value)
    }
    precondition(rewrite("url", "vnc://\(old)", .wan) == "vnc://\(old)")
    precondition(device == untouched)
    let advice = sshAdvice(ssh, .init(code: 255, out: "", err: "Host key verification failed", timedOut: false))
    if case .copy(let text) = advice?.follow {
      precondition(text == "ssh -o HostKeyAlias=\(old) u@\(new)")
    } else {
      preconditionFailure()
    }
    let alert = Confirm.make(
      .init(title: "t", type: "cmd", value: "ssh u@\(old) uptime"), device, state.settings, route: .lan)
    precondition(alert.informativeText.contains("u@\(new)") && alert.informativeText.contains("目标地址：" + new))
    precondition(Confirm.isRelay(
      Device(id: "r", name: "设备", host: old, lanHost: state.settings.wol.host), state.settings))

    let hit = ProbeResult.hit(port: 1, ms: 5)
    precondition(Routing.pick(lan: hit, wan: hit).1 == .lan && Routing.pick(lan: .miss, wan: hit).1 == .wan)
    precondition(Routing.pick(lan: .miss, wan: .miss).1 == .lan)

    func latency(_ values: [Int], _ route: Route = .lan, _ tunnel: Bool = false) -> String {
      LatencyStat.text(samples: values, latest: values.last!, route: route, hasOtherTunnel: tunnel)
    }
    precondition(latency([18, 19, 18]) == "18 ms" && latency([16, 20, 34]) == "16–34 ms")
    precondition(latency([10, 12, 18]) == "12 ms" && latency([10, 12, 18], .wan) == "10–18 ms")
    precondition(latency([1], .wan, true) == "代理秒回")
    precondition(latency([1], .lan, true) == "1 ms" && latency([1], .wan, false) == "1 ms")
  }

  private func checkRustDesk() throws {
    let fm = FileManager.default
    let root = checkRoot!.appendingPathComponent("rustdesk")
    let peers = root.appendingPathComponent("peers")
    verify(try RustDeskProfile.fileName("100.64.0.11:21118")
      == "base64_MTAwLjY0LjAuMTE6MjExMTg=.toml")
    verify(try RustDeskProfile.fileName("192.0.2.11:21118")
      == "base64_MTkyLjAuMi4xMToyMTExOA==.toml")
    verify(try RustDeskProfile.fileName("123456789") == "123456789.toml")

    let top = [("image_quality", "best")]
    let options = [("codec-preference", "h265"), ("custom-fps", "60")]
    func merge(_ text: String?) throws -> String {
      let once = try RustDeskProfile.merge(text, top: top, options: options)
      verify(try RustDeskProfile.merge(once, top: top, options: options) == once)
      return once
    }
    let kept = [
      "# 注释 [x]", "password = [1, 2]", "size = [", "  0, # ]", "  800,", "]", "note = \"\"\"",
      "[options]", "image_quality = 'keep'", "\"\"\"", "", "[options]", "other = 'a#[b'", "",
      "[info]", "username = 'u'", "custom-fps = 'keep'", "", "[trusted]", "trusted_device_v2 = 'k'",
    ]
    var input = kept
    input.insert("image_quality = 'low'", at: 1)
    input.insert("\"image_quality\" = 'low'", at: 2)
    let header = input.lastIndex(of: "[options]")!
    input.insert(contentsOf: ["codec-preference = 'vp9'", "\"codec-preference\" = 'vp8'",
      "'codec-preference' = 'av1' # x"], at: header + 1)
    let output = try merge(input.joined(separator: "\n") + "\n")
    var expected = kept
    expected.insert("image_quality = 'best'", at: 1)
    let section = expected.lastIndex(of: "[options]")!
    expected.insert("'codec-preference' = 'h265'", at: section + 1)
    expected.insert("'custom-fps' = '60'", at: section + 3)
    precondition(output == expected.joined(separator: "\n") + "\n")

    let added = "'codec-preference' = 'h265'\n'custom-fps' = '60'\n"
    verify(try merge("password = 'p'\n") == "password = 'p'\nimage_quality = 'best'\n\n[options]\n" + added)
    verify(try merge("[options]\na = '1'\n\n[info]\nb = '2'")
      == "image_quality = 'best'\n[options]\na = '1'\n" + added + "\n[info]\nb = '2'")
    verify(try merge("a = 1") == "a = 1\nimage_quality = 'best'\n\n[options]\n" + added.dropLast())
    let crlf = try merge("a = 1\r\n\r\n[options]\r\ncustom-fps = '30'\r\n")
    precondition(crlf == "a = 1\r\nimage_quality = 'best'\r\n\r\n[options]\r\n"
      + "'custom-fps' = '60'\r\n'codec-preference' = 'h265'\r\n")
    verify(try merge(nil).contains("view_style = 'shrink'") && !output.contains("view_style"))
    for bad in ["a = [\n", "a = \"\"\"\n", "options = {}\n", "options.x = '1'\n",
      "image_quality = [\n'a']\n", "[[options]]\n"]
    {
      precondition((try? RustDeskProfile.merge(bad, top: top, options: options)) == nil)
    }

    let target = "192.0.2.11:21118"
    let file = peers.appendingPathComponent(try RustDeskProfile.fileName(target))
    func apply(_ route: Route, _ quality: String = "balanced") throws {
      try RustDeskProfile.apply(target: target, route: route, quality: quality, directory: peers)
    }
    try apply(.wan, "low")
    var text = try String(contentsOf: file, encoding: .utf8)
    precondition(text.contains("image_quality = 'low'") && text.contains("'custom-fps' = '30'"))
    try apply(.lan)
    text = try String(contentsOf: file, encoding: .utf8)
    precondition(text.contains("image_quality = 'best'") && text.contains("'custom-fps' = '60'"))
    let mode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
    precondition(mode == 0o600)
    verify(try fm.contentsOfDirectory(atPath: peers.path) == [file.lastPathComponent])

    let binary = Data([0xff, 0xfe, 0x00])
    try binary.write(to: file)
    precondition((try? apply(.lan)) == nil)
    verify(try Data(contentsOf: file) == binary)
    let real = root.appendingPathComponent("real.toml")
    try Data("a = 1\n".utf8).write(to: real)
    try fm.removeItem(at: file)
    try fm.createSymbolicLink(at: file, withDestinationURL: real)
    precondition((try? apply(.lan)) == nil)
    verify(try String(contentsOf: real, encoding: .utf8) == "a = 1\n")
    verify(try fm.destinationOfSymbolicLink(atPath: file.path) == real.path)
  }

  private func checkCompatibility() throws {
    let keys = ["officeSubnetPrefix", "networkMode", "autoRustDeskProfile", "wanRustDeskQuality"]
    var object = try Codec.json(state.store.defaults) as! [String: Any]
    keys.forEach { object[$0] = nil }
    let legacy = try JSONSerialization.data(withJSONObject: object)
    let parsed = try Codec.settings(legacy, defaults: state.store.defaults)
    precondition(parsed.officeSubnetPrefix.isEmpty && parsed.networkMode == "auto"
      && !parsed.autoRustDeskProfile && parsed.wanRustDeskQuality == "balanced")

    let plain = Device(id: "a", name: "a", host: "100.64.0.11", note: "n", port: PortSpec([5900]))
    let dual = Device(id: "b", name: "b", host: "100.64.0.11", lanHost: "192.0.2.2")
    let encoded = try Codec.encode(plain)
    precondition(!String(decoding: encoded, as: UTF8.self).contains("lanHost"))
    verify(try Codec.decode(Device.self, encoded).lanHost == nil)
    verify(try Codec.decode(Device.self, Codec.encode(dual)) == dual)

    var bad = Device(id: "x", name: "x", lanHost: "bad host")
    precondition(bad.issues.contains { $0.0 == "lanHost" })
    precondition((try? bad.validate()) == nil)
    precondition(Package(devices: [dual], settings: nil).risks.contains { $0.contains("192.0.2.2") })
  }

  func check() {
    Task {
      do {
        try await checkRegressions()
        try checkRouting()
        try checkRustDesk()
        try checkCompatibility()
        print("2.2 检查通过：内外网切换、RustDesk 画质、延时与兼容")
      } catch { fatalError(error.localizedDescription) }
      for i in 0..<5 {
        _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        precondition(panel?.isVisible == true)
        try? await Task.sleep(for: .milliseconds(250))
        print("面板", panel?.frame.size ?? .zero)
        if i == 0 {
          state.quick { $0.ui.diagnosticsExpanded = true }
          try? await Task.sleep(for: .milliseconds(350))
          print("展开", panel?.frame.size ?? .zero)
          state.quick { $0.ui.diagnosticsExpanded = false }
        }
        edit(state.devices.first)
        try? await Task.sleep(for: .milliseconds(250))
        print(
          "编辑", editor?.contentView?.frame.size ?? .zero, "文本焦点",
          editor?.firstResponder is NSTextView)
        editor?.close()
        try? await Task.sleep(for: .milliseconds(300))
      }
      settings()
      try? await Task.sleep(for: .milliseconds(300))
      print("设置", prefs?.contentView?.frame.size ?? .zero)
      prefs?.close()
      precondition(state.last == nil && !state.probing)
      print("本地自检通过，未启动网络探测")
      NSApp.terminate(nil)
    }
  }
}
