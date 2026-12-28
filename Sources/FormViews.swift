import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

extension Binding where Value == String? {
  var text: Binding<String> {
    Binding<String>(get: { wrappedValue ?? "" }, set: { wrappedValue = $0.isEmpty ? nil : $0 })
  }
}
extension ActionKind {
  var label: String {
    switch self {
    case .url: return "打开链接"
    case .copy: return "复制内容"
    case .rdp: return "远程桌面"
    case .rustdesk: return "RustDesk"
    case .cmd: return "运行命令"
    case .adb: return "电视 ADB"
    case .wol: return "唤醒"
    }
  }
}
struct Template {
  let label: String, title: String, type: ActionKind, key: String
  init(_ title: String, _ key: String, _ type: ActionKind = .url, _ label: String? = nil) {
    self.label = label ?? title
    self.title = title
    self.key = key
    self.type = type
  }
  static func power(_ host: String) -> [DeviceAction] {
    guard Validator.host(host) else { return [] }
    let prefix = "ssh -T -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=yes "
      + "-o ServerAliveInterval=3 -o ServerAliveCountMax=2 __用户名__@\(host) "
    return [
      ("Linux / Mac 远程重启", "'sudo -n /sbin/shutdown -r now'"),
      ("Linux / Mac 远程关机", "'sudo -n /sbin/shutdown -h now'"),
      ("Windows 远程重启", "\"shutdown /r /t 5\""),
      ("Windows 远程关机", "\"shutdown /s /t 5\""),
    ].map { DeviceAction(title: $0.0, type: "cmd", value: prefix + $0.1, confirm: true) }
  }
  static var remote: [DeviceAction] {
    ["screen", "home", "reboot"].map {
      DeviceAction(title: Adb.label($0), type: "adb", value: $0, confirm: $0 == "reboot" ? true : nil)
    }
  }
  static func television(_ device: Device) -> Device {
    var d = device
    if d.name.clean.isEmpty { d.name = "小米电视" }
    d.role = "小米电视 · 展示屏"
    d.port = PortSpec([5555, 21118])
    if d.note.clean.isEmpty { d.note = "需在电视上开启网络 ADB 调试，RustDesk 开启直连 IP" }
    d.actions = [DeviceAction(title: "RustDesk", type: "rustdesk", value: "")] + remote
    return d
  }
  static let all = [
    Template("打开网页", "http"), Template("管理面板", "panel"), Template("屏幕共享", "vnc", .url, "屏幕共享 VNC"),
    Template("SSH 终端", "ssh"), Template("文件共享", "smb", .url, "文件共享 SMB"),
    Template("远程桌面", "rdp", .rdp, "Windows 远程桌面"), Template("RustDesk", "rustdesk", .rustdesk),
    Template("复制 IP", "copy", .copy, "复制地址"), Template("运行命令", "cmd", .cmd, "自定义命令"),
  ]
}
extension Device {
  mutating func sync(_ old: Set<String>) -> Int {
    guard Validator.host(host) else { return 0 }
    let alternatives = old.filter { !$0.isEmpty && $0 != host }.sorted { $0.count > $1.count }.map(
      NSRegularExpression.escapedPattern
    ).joined(separator: "|")
    guard !alternatives.isEmpty,
      let regex = try? NSRegularExpression(
        pattern: "(?<![A-Za-z0-9.-])(?:\(alternatives))(?![A-Za-z0-9.-])")
    else { return 0 }
    var count = 0
    for i in actions.indices where actions[i].kind != .adb {
      let v = actions[i].value
      let r = NSRange(v.startIndex..., in: v)
      count += regex.numberOfMatches(in: v, range: r)
      actions[i].value = regex.stringByReplacingMatches(in: v, range: r, withTemplate: host)
    }
    return count
  }
}
@MainActor final class EditorModel: ObservableObject {
  @Published var d: Device
  @Published var ports: String
  @Published var old: Set<String>
  @Published var sync = true
  @Published var attempted = false
  @Published var error = ""

  init(_ item: Device) {
    d = item
    ports = item.port.ports.map(String.init).joined(separator: ",")
    old = [item.host]
  }
}

struct Editor: View {
  @ObservedObject var s: AppState
  let w: FormWindow, original: Device, adding: Bool, initial: String
  @StateObject private var model: EditorModel
  @FocusState private var focus: String?
  init(s: AppState, w: FormWindow, device: Device?, initial: String) {
    self.s = s
    self.w = w
    self.initial = initial
    adding = device == nil
    let item = device ?? Device(id: UUID().uuidString, name: "")
    original = item
    _model = StateObject(wrappedValue: EditorModel(item))
  }
  var dirty: Bool {
    model.d != original || model.ports != original.port.ports.map(String.init).joined(separator: ",")
  }
  var errors: [(String, String)] {
    var value = model.d
    value.cleanFields()
    var e = value.issues
    do { _ = try PortSpec.parse(model.ports) } catch {
      e.insert(
        ("ports", error.localizedDescription),
        at: e.prefix { ["name", "host", "lanHost"].contains($0.0) }.count)
    }
    return e
  }
  @ViewBuilder func issue(_ key: String) -> some View {
    if model.attempted, let e = errors.first(where: { $0.0 == key }) {
      Text(e.1).foregroundStyle(.red).font(.caption)
    }
  }
  var count: Int {
    var draft = model.d
    draft.cleanFields()
    return draft.sync(model.old)
  }
  var body: some View {
    VStack(spacing: 0) {
      ScrollViewReader { reader in
        Form {
          if adding && model.d.actions.isEmpty && model.d.role.isEmpty && model.ports.clean.isEmpty {
            Button("套用小米电视预设") {
              model.d = Template.television(model.d)
              model.ports = model.d.port.ports.map(String.init).joined(separator: ",")
              focus = "host"
            }
          }
          Section("基本信息") {
            TextField("名称 *", text: $model.d.name, prompt: Text("例：财务电脑")).focused($focus, equals: "name")
              .id("name")
            issue("name")
            TextField("角色", text: $model.d.role)
            TextField("备注", text: $model.d.note, axis: .vertical)
            Toggle("置顶", isOn: $model.d.isPinned)
          }
          Section("连接") {
            TextField("IP 或主机名", text: $model.d.host, prompt: Text("外网 / 默认地址")).focused(
              $focus, equals: "host"
            ).id("host")
            issue("host")
            TextField("局域网地址（可选）", text: $model.d.lanHost.text, prompt: Text("在办公室时直连用"))
              .focused($focus, equals: "lanHost").id("lanHost")
            issue("lanHost")
            TextField("探测端口", text: $model.ports, prompt: Text("多个用逗号分隔，任一连通即在线")).focused(
              $focus, equals: "ports"
            ).id("ports")
            issue("ports")
            shortcuts
            if model.d.role.contains("电视") || model.d.actions.contains(where: { $0.kind == .adb }) {
              HStack(spacing: 4) {
                portButton("ADB", 5555)
                portButton("RustDesk", 21118)
              }
            }
            if count > 0 { Toggle("同步更新动作中的旧地址（\(count) 处）", isOn: $model.sync) }
          }
          Section("远程能力") {
            TextField("MAC 地址", text: $model.d.mac.text, prompt: Text("填写后，设备离线时显示唤醒按钮")).focused(
              $focus, equals: "mac"
            ).id("mac")
            issue("mac")
            TextField("RustDesk ID", text: $model.d.rdid.text, prompt: Text("留空默认用设备 IP 直连，也可填 9 位 ID")).focused($focus, equals: "rdid").id("rdid")
            issue("rdid")
          }
          Section("快捷动作") {
            ForEach($model.d.actions) { $a in actionRow($a) }
            Menu("添加动作") {
              ForEach(Template.all, id: \.key) { t in
                let off = t.type == .url && model.d.host.clean.isEmpty
                Button(t.label + (off ? "（先填 IP）" : "")) { add(t) }.disabled(off)
              }
              Divider()
              powerMenu
              Menu("小米电视遥控") {
                Button("添加亮屏/息屏、回主页、重启电视") {
                  model.d.actions += Template.remote
                }
              }
            }.fixedSize()
          }
        }.formStyle(.grouped)
          .onChange(of: focus) { key in if let key { reader.scrollTo(key, anchor: .center) } }
          .onAppear { DispatchQueue.main.async { focus = initial } }
      }
      if !model.error.isEmpty { Text(model.error).foregroundStyle(.red).padding(6) }
      Divider()
      HStack {
        if !adding {
          Button("删除设备") { w.confirm("删除「\(model.d.name)」？", "删除") { save(true) } }
            .buttonStyle(.plain).foregroundStyle(.red)
        }
        Spacer()
        Button("取消") { w.performClose(nil) }.keyboardShortcut(.cancelAction)
        Button("保存") { save(false) }.keyboardShortcut(.defaultAction)
      }.padding(.horizontal, 16).frame(height: 52)
    }.onChange(of: dirty) { w.dirty = $0 }
  }
  var shortcuts: some View {
    let names = [
      "vnc": "屏幕共享", "ssh": "SSH", "rdp": "远程桌面", "smb": "文件共享", "dsm": "DSM", "panel": "面板",
    ]
    return HStack(spacing: 4) {
      ForEach(["vnc", "ssh", "rdp", "smb", "dsm", "panel"], id: \.self) { k in
        if let n = s.settings.quickPorts[k] {
          portButton(names[k] ?? "", n)
        }
      }
    }
  }
  var powerMenu: some View {
    let host = model.d.host.clean
    return Menu("电源") {
      ForEach(Template.power(host), id: \.title) { a in
        Button(a.title) {
          model.old.insert(host)
          model.d.actions.append(a)
          DispatchQueue.main.async { focus = a.id.uuidString }
        }
      }
      Divider()
      Text("请先配置 SSH 密钥免密，非 root 账户需免密 sudo")
      Text("Windows 需开启 OpenSSH Server")
      Text("管理员公钥放在 administrators_authorized_keys")
    }.disabled(!Validator.host(host))
  }
  func portButton(_ name: String, _ n: Int) -> some View {
    let selected = (try? PortSpec.parse(model.ports).ports.contains(n)) == true
    return Button {
      do {
        var a = try PortSpec.parse(model.ports).ports
        if selected { a.removeAll { $0 == n } } else { a.append(n) }
        model.ports = try PortSpec.validated(a).ports.map(String.init).joined(separator: ",")
        model.error = ""
      } catch { model.error = error.localizedDescription }
    } label: {
      VStack(spacing: 2) {
        Text(name)
        Text(String(n)).monospacedDigit()
      }.font(.caption).frame(maxWidth: .infinity).padding(.vertical, 4)
    }
    .buttonStyle(DeckStyle(accent: selected))
  }
  func add(_ t: Template) {
    let n = s.settings.quickPorts[t.key]
    var value = ""
    if t.type == .url {
      let host = model.d.host.clean
      model.old.insert(host)
      value =
        t.key == "panel" ? "http://\(host):\(n.map(String.init) ?? "")" : "\(t.key)://\(host)"
    }
    if model.ports.clean.isEmpty, let n { model.ports = String(n) }
    let a = DeviceAction(title: t.title, type: t.type.rawValue, value: value)
    model.d.actions.append(a)
    DispatchQueue.main.async { focus = a.id.uuidString }
  }
  func actionRow(_ item: Binding<DeviceAction>) -> some View {
    let a = item.wrappedValue
    let key = a.id.uuidString
    let index = model.d.actions.firstIndex { $0.id == a.id } ?? 0
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 4) {
        Menu {
          ForEach(ActionKind.allCases.filter { $0 != .wol || a.kind == .wol }, id: \.self) { kind in
            Button(kind.label) { item.type.wrappedValue = kind.rawValue }
          }
        } label: {
          Image(systemName: a.icon)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 32).hint(
          a.kind?.label ?? a.tip)
        TextField("标题", text: item.title).labelsHidden().frame(width: 110).focused(
          $focus, equals: key + "title"
        )
        .id(key + "title")
        TextField(
          "值", text: item.value,
          prompt: Text(a.kind == .adb ? "screen / home / reboot" : a.kind == .cmd ? "本机命令" : (a.kind == .rustdesk ? "留空默认直连设备 IP" : "地址或内容")),
          axis: .vertical
        ).labelsHidden().font(.system(size: 12, design: .monospaced)).focused($focus, equals: key)
          .id(key)
        IconButton("chevron.up", "上移") { move(a.id, -1) }.disabled(index == 0)
        IconButton("chevron.down", "下移") { move(a.id, 1) }.disabled(index + 1 >= model.d.actions.count)
        IconButton("trash", "删除动作") { model.d.actions.removeAll { $0.id == a.id } }
      }.textFieldStyle(.roundedBorder)
      HStack {
        Toggle("执行前确认", isOn: Binding(
          get: { item.wrappedValue.needsConfirm },
          set: { item.wrappedValue.confirm = $0 ? true : nil }
        )).toggleStyle(.checkbox).font(.caption)
        if a.kind == .cmd {
          Text("命令会以你的账户权限在本机执行。").font(.caption).foregroundStyle(.secondary)
        }
      }
      if a.kind == .cmd && a.isPower && !a.needsConfirm {
        Text("看起来是关机/重启命令，建议开启").font(.caption).foregroundStyle(.orange)
      }
      if a.kind == .cmd && a.value.contains("__用户名__") {
        Text("请把 __用户名__ 换成实际 SSH 用户名").font(.caption).foregroundStyle(.orange)
      }
      issue(key + "title")
      issue(key)
    }
  }
  func move(_ id: UUID, _ by: Int) {
    if let i = model.d.actions.firstIndex(where: { $0.id == id }), model.d.actions.indices.contains(i + by) {
      model.d.actions.swapAt(i, i + by)
    }
  }
  func save(_ delete: Bool) {
    do {
      var value = model.d
      if !delete {
        model.attempted = true
        if let first = errors.first {
          focus = first.0
          return
        }
        value.cleanFields()
        value.port = try PortSpec.parse(model.ports)
        if model.sync { _ = value.sync(model.old) }
        try value.validate()
      }
      if !adding && !s.devices.contains(where: { $0.id == model.d.id }) {
        throw Problem("设备已删除，请关闭后重新添加")
      }
      let result = try s.change(value, delete: delete)
      s.owner?.finish(w, result)
    } catch { model.error = error.localizedDescription }
  }
}

@MainActor final class PreferencesModel: ObservableObject {
  @Published var draft: AppSettings
  @Published var original: AppSettings
  @Published var login = LoginAgent.enabled
  @Published var page = 0
  @Published var error = ""
  @Published var checking = false
  @Published var saving = false
  @Published var pending: Package?
  @Published var confirmed: Package?
  @Published var ssh: String
  @Published var target: String

  init(_ settings: AppSettings) {
    draft = settings
    original = settings
    ssh = String(settings.wol.port)
    target = String(settings.subnetProbe.port)
  }
}

struct Preferences: View {
  @ObservedObject var s: AppState
  let w: FormWindow
  @StateObject private var updates = UpdateModel()
  @StateObject private var model: PreferencesModel
  init(s: AppState, w: FormWindow) {
    self.s = s
    self.w = w
    _model = StateObject(wrappedValue: PreferencesModel(s.settings))
  }
  var dirty: Bool {
    model.draft != model.original || model.login != LoginAgent.enabled || model.ssh != String(model.original.wol.port)
      || model.target != String(model.original.subnetProbe.port)
  }
  var body: some View {
    VStack(spacing: 0) {
      Picker("设置页", selection: $model.page) {
        Text("通用").tag(0)
        Text("网络与唤醒").tag(1)
        Text("数据").tag(2)
      }.labelsHidden().pickerStyle(.segmented).padding(16)
      Form {
        if model.page == 0 { general } else if model.page == 1 { network } else { data }
      }.formStyle(.grouped)
      if !s.notificationNotice.isEmpty { Text(s.notificationNotice).padding(6) }
      if !model.error.isEmpty { Text(model.error).foregroundStyle(.red).padding(6) }
      Divider()
      HStack {
        Spacer()
        Button("取消") { w.performClose(nil) }.keyboardShortcut(.cancelAction)
        Button("保存") { Task { await save() } }.keyboardShortcut(.defaultAction).disabled(model.checking)
      }.padding(.horizontal, 16).frame(height: 52)
    }.disabled(model.saving).onChange(of: dirty) { w.dirty = $0 }
      .onChange(of: s.settings.notifications.enabled) { enabled in
        model.draft.notifications.enabled = enabled
        model.original.notifications.enabled = enabled
      }
      .sheet(isPresented: Binding(get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }),
        onDismiss: {
          guard let value = model.confirmed else { return }
          model.confirmed = nil
          DispatchQueue.main.async { replace(value) }
        }) {
        if let p = model.pending {
          Review(package: p, old: s.devices.count, current: s.settings.wol) { value in
            model.confirmed = value
            model.pending = nil
          }
        }
      }
  }
  @ViewBuilder var general: some View {
    Section("启动") {
      Toggle("开机自启", isOn: $model.login).disabled(LoginAgent.temporary)
      if LoginAgent.temporary { Text("请先把 FigDeck 移到「应用程序」文件夹") }
      if LoginAgent.moved {
        HStack {
          Text(model.login ? "保存后将修复自启路径" : "应用位置已变化，自启仍指向旧位置")
          Button("修复") { model.login = true }.disabled(LoginAgent.temporary)
          Button("移除旧自启项") {
            model.login = false
            Task {
              guard !model.saving, LoginAgent.moved else { return }
              do {
                try await updateLogin(false)
                model.error = ""
              } catch { model.error = error.localizedDescription }
            }
          }
        }
      }
      if LoginAgent.blocked {
        HStack {
          Text("已在系统设置中被关闭")
          Button("登录项设置") { SMAppService.openSystemSettingsLoginItems() }
        }
      }
    }
    Section("状态变化") {
      Toggle("上下线通知", isOn: $model.draft.notifications.enabled)
      Stepper(
        "连续确认 \(model.draft.notifications.confirmRounds) 次", value: $model.draft.notifications.confirmRounds,
        in: 1...5)
    }
    Section("应用更新") {
      if updates.directory == nil {
        Text("未关联本地源码仓库，可在仓库目录运行 ./update.sh 更新")
      } else {
        HStack {
          Button("检查更新") { updates.run(install: false) }.disabled(updates.busy)
          if updates.available {
            Button("立即更新并重启") { updates.run(install: true) }
              .disabled(dirty || s.owner?.hasEditor == true)
          }
        }
        if !updates.message.isEmpty {
          Text(updates.message).font(.caption).textSelection(.enabled)
        }
        if updates.available && (dirty || s.owner?.hasEditor == true) {
          Text("请先保存设置并关闭设备编辑窗口。").font(.caption)
        }
      }
    }
    Section("设备列表") {
      Picker("排序方式", selection: $model.draft.sortMode) {
        Text("默认顺序（置顶优先）").tag(SortMode.standard)
        Text("最近使用优先（置顶优先）").tag(SortMode.recent)
      }
    }
  }
  @ViewBuilder var network: some View {
    Section("内外网自动切换") {
      Picker("切换模式", selection: $model.draft.networkMode) {
        Text("自动").tag("auto")
        Text("仅局域网").tag("lan")
        Text("仅外网").tag("wan")
      }
      TextField("办公室网段前缀（可留空，如 192.0.2.）", text: $model.draft.officeSubnetPrefix)
      Toggle("自动同步 RustDesk 画质", isOn: $model.draft.autoRustDeskProfile)
      Picker("外网画质", selection: $model.draft.wanRustDeskQuality) {
        Text("平衡流畅").tag("balanced")
        Text("极速流畅").tag("low")
      }
      Text("画质在下一次新建连接时生效").font(.caption).foregroundStyle(.secondary)
    }
    Section("在线探测") {
      Stepper(
        "每 \(model.draft.probe.intervalSeconds) 秒刷新", value: $model.draft.probe.intervalSeconds, in: 12...300)
      Stepper(
        "超时 \(model.draft.probe.timeoutSeconds,specifier:"%.1f") 秒", value: $model.draft.probe.timeoutSeconds,
        in: 1...4, step: 0.5)
      TextField("子网名称", text: $model.draft.subnetProbe.name)
      TextField("子网探测地址", text: $model.draft.subnetProbe.host)
      TextField("探测端口", text: $model.target)
    }
    Section("群晖远程唤醒") {
      TextField("SSH 地址", text: $model.draft.wol.host)
      TextField("SSH 端口", text: $model.ssh)
      TextField("SSH 用户名", text: $model.draft.wol.user)
      TextField("网卡名", text: $model.draft.wol.interface)
      HStack {
        TextField("密钥路径", text: $model.draft.wol.identityFile)
        Button("选择…") {
          let p = NSOpenPanel()
          p.showsHiddenFiles = true
          p.beginSheetModal(for: w) {
            if $0 == .OK, let u = p.url { model.draft.wol.identityFile = u.path }
          }
        }
      }
      Toggle("使用 sudo", isOn: $model.draft.wol.useSudo)
      Text("需要群晖开启 SSH 并配置密钥免密。FigDeck 不会修改群晖设置。").font(.caption).foregroundStyle(.secondary)
    }
  }
  var data: some View {
    Section("配置文件") {
      HStack {
        Button("导出配置") { export() }
        Button("导入配置") { choose() }.disabled(dirty || s.owner?.hasEditor == true)
      }
      if dirty { Text("请先保存设置后再导入。") }
      if s.owner?.hasEditor == true { Text("请先关闭设备编辑窗口。") }
      Text("文件包含内网地址和 SSH 用户名，请勿公开分享。").foregroundStyle(.secondary)
      Button("在访达中显示配置文件夹") { NSWorkspace.shared.open(s.store.root) }
      Text(versionText)
    }
  }
  var versionText: String {
    let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.2"
    let rev = Bundle.main.object(forInfoDictionaryKey: "FigDeckCommit") as? String
    return "FigDeck 总控台 · 版本 \(ver)" + (rev.map { "（\($0)）" } ?? "")
  }
  func updateLogin(_ enabled: Bool) async throws {
    model.saving = true
    w.locked = true
    defer {
      model.saving = false
      w.locked = false
    }
    try await LoginAgent.set(enabled)
  }
  func save() async {
    guard !model.saving, !model.checking else { return }
    var permission = Notifier.Permission.allowed
    if model.draft.notifications.enabled {
      model.checking = true
      permission = await Notifier.permission()
      model.checking = false
      guard w.isVisible, !model.saving, w.attachedSheet == nil else { return }
      if !model.draft.notifications.enabled { permission = .allowed }
    }
    do {
      guard let a = Int(model.ssh), let b = Int(model.target) else { throw Problem("请填写正确的端口号") }
      model.draft.wol.port = a
      model.draft.subnetProbe.port = b
      guard model.draft.officeSubnetPrefix.clean.isEmpty
        || Routing.normalizePrefix(model.draft.officeSubnetPrefix) != nil
      else {
        throw Problem("办公室网段前缀无效，例如 192.0.2.")
      }
      model.draft.ui = s.settings.ui
      if model.draft.sortMode == model.original.sortMode { model.draft.sortMode = s.settings.sortMode }
      try model.draft.validate()
      var messages = [String]()
      var value = model.draft
      if permission != .allowed { value.notifications.enabled = false }
      if permission == .denied { messages.append(Notifier.deniedMessage) }
      try s.preferences(value)
      model.draft = value
      model.original = value
      if model.login != LoginAgent.enabled || (!model.login && LoginAgent.moved) {
        do { try await updateLogin(model.login) } catch {
          messages.append(error.localizedDescription)
          model.login = LoginAgent.enabled
        }
      }
      if permission == .ask { s.owner?.requestNotifications() }
      if messages.isEmpty && permission != .ask {
        s.owner?.finish(w, Toast("设置已保存"))
      } else {
        model.error = messages.joined(separator: "\n")
        w.dirty = dirty
      }
    } catch { model.error = error.localizedDescription }
  }
  func export() {
    let p = NSSavePanel()
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd"
    p.allowedContentTypes = [.json]
    p.nameFieldStringValue = "FigDeck-配置-" + f.string(from: Date()) + ".json"
    p.message = "文件包含内网地址和 SSH 用户名，请勿公开分享。"
    p.beginSheetModal(for: w) { r in
      guard r == .OK, let url = p.url else { return }
      do {
        let items = s.devices.map { d in
          var v = d
          v.lastUsedAt = nil
          return v
        }
        try privateWrite(Codec.encode(Package(devices: items, settings: s.settings)), url)
        model.error = ""
      } catch { model.error = error.localizedDescription }
    }
  }
  func choose() {
    let p = NSOpenPanel()
    p.allowedContentTypes = [.json]
    p.beginSheetModal(for: w) { r in
      guard r == .OK, let u = p.url else { return }
      do {
        let f = try FileHandle(forReadingFrom: u)
        defer { try? f.close() }
        model.pending = try Codec.read(f.read(upToCount: 1_048_577) ?? Data(), defaults: s.store.defaults)
      } catch { model.error = "导入失败：" + error.localizedDescription }
    }
  }
  func replace(_ p: Package) {
    do {
      guard s.owner?.hasEditor != true else { throw Problem("请先关闭编辑窗口") }
      var value = p.settings ?? s.settings
      value.notifications.enabled = s.settings.notifications.enabled
      try s.store.replace(p.devices, value)
      s.devices = p.devices
      s.settings = value
      s.warning = nil
      s.restart()
      s.owner?.finish(w, Toast("已导入配置，旧文件已备份"))
    } catch { model.error = error.localizedDescription }
  }
}
struct Review: View {
  var risks: [String] {
    var rows = package.risks
    if package.settings == nil {
      rows.append(
        "保留本机唤醒目标 · \(current.user.isEmpty ? "未填用户名":current.user)@\(current.host):\(current.port)")
    }
    return rows
  }
  let package: Package, old: Int, current: AppSettings.Wake, done: (Package?) -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("确认替换配置？").font(.title2.bold())
      Text(
        "设备 \(old) → \(package.devices.count) 台 · \(package.settings==nil ? "保留设置":"包含设置") · 通知开关保留本机现状"
      )
      if package.commands {
        Label("以下命令可用你的账户在本机执行，请逐条核对。", systemImage: "exclamationmark.triangle.fill")
      }
      ScrollView {
        Text(verbatim: risks.joined(separator: "\n\n")).font(.system(size: 12, design: .monospaced))
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(
            maxWidth: .infinity, alignment: .leading)
      }.padding(12).background(Color(nsColor: .textBackgroundColor))
      HStack {
        Button("取消") { done(nil) }.keyboardShortcut(.defaultAction)
        Spacer()
        if package.commands {
          Button("移除命令后导入") {
            var p = package
            p.strip()
            done(p)
          }
        }
        Button(package.commands ? "我已核对，允许并导入" : "导入") { done(package) }
      }
    }.padding(20).frame(width: 520, height: 400)
  }
}
