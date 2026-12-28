import Foundation

struct Device: Codable, Identifiable, Equatable, Sendable {
  var id: String
  var name: String
  var role = "", host = "", note = ""
  var port = PortSpec()
  var actions: [DeviceAction] = []
  var mac: String?
  var rdid: String?
  var isPinned = false
  var lastUsedAt: Date?
  var lanHost: String?  // 放在最后，避免打乱成员初始化器
}

struct DeviceAction: Codable, Identifiable, Equatable, Sendable {
  var id = UUID()  // 仅运行时使用，不进 CodingKeys
  var title: String
  var type: String  // 保留原文，未知类型不丢数据
  var value: String
  var confirm: Bool? = nil
  var needsConfirm: Bool { confirm == true }
  var isPower: Bool {
    (kind == .adb && value == "reboot") || (kind == .cmd && Self.powerCommand(value))
  }
  static func powerCommand(_ value: String) -> Bool {
    ["shutdown", "reboot", "poweroff", "halt"].contains(where: value.lowercased().contains)
  }
  var kind: ActionKind? { ActionKind(rawValue: type) }
  enum CodingKeys: String, CodingKey { case title, type, value, confirm }
}

enum ActionKind: String, CaseIterable, Sendable { case url, cmd, copy, rdp, rustdesk, wol, adb }
struct PortSpec: Codable, Equatable, Sendable {
  var ports: [Int] = []
  struct Invalid: LocalizedError {
    let text: String
    var errorDescription: String? { "端口「\(text)」无效，应为 1–65535，多个用逗号分隔" }
  }

  init(_ ports: [Int] = []) { self.ports = ports }

  static func parse(_ text: String) throws -> PortSpec {
    let parts = text.components(separatedBy: CharacterSet(charactersIn: ",，、; ")).filter {
      !$0.isEmpty
    }
    return try validated(
      parts.map { p in
        guard let n = Int(p) else { throw Invalid(text: p) }
        return n
      })
  }

  static func validated(_ raw: [Int]) throws -> PortSpec {
    var seen = Set<Int>()
    var out: [Int] = []
    for n in raw {
      guard (1...65535).contains(n) else { throw Invalid(text: "\(n)") }
      if seen.insert(n).inserted { out.append(n) }
    }
    guard out.count <= 8 else { throw Invalid(text: "超过 8 个") }
    return PortSpec(out)
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() {
      self.init()
      return
    }
    do {
      if let n = try? c.decode(Int.self) {
        self = n == 0 ? PortSpec() : try Self.validated([n])
        return
      }
      if let s = try? c.decode(String.self) {
        let filtered = s.components(separatedBy: CharacterSet(charactersIn: ",，、; "))
          .filter { !$0.isEmpty && $0 != "0" }.joined(separator: ",")
        self = try Self.parse(filtered)
        return
      }
      if let a = try? c.decode([Int].self) {
        self = try Self.validated(a.filter { $0 != 0 })
        return
      }
      if let a = try? c.decode([String].self) {
        self = try Self.parse(a.joined(separator: ","))
        return
      }
    } catch {
      throw DecodingError.dataCorruptedError(in: c, debugDescription: error.localizedDescription)
    }
    throw DecodingError.dataCorruptedError(in: c, debugDescription: "端口应为数字、逗号分隔文本或数字数组")
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch ports.count {
    case 0: try c.encodeNil()
    case 1: try c.encode(ports[0])
    default: try c.encode(ports)
    }
  }
}

struct Problem: LocalizedError {
  var errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
extension String {
  var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) }
  func matches(_ pattern: String) -> Bool {
    range(of: "\\A(?:\(pattern))\\z", options: .regularExpression) != nil
  }
  var visible: String {
    unicodeScalars.map {
      CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        ? String(format: "\\u{%04X}", $0.value) : String($0)
    }.joined()
  }
}
extension Device {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = try c.decode(String.self, forKey: .name).clean
    id =
      try c.decodeIfPresent(String.self, forKey: .id)
      ?? "legacy-\(decoder.codingPath.last?.intValue ?? 0)-\(name)"
    role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
    host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
    note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    port = try c.decodeIfPresent(PortSpec.self, forKey: .port) ?? PortSpec()
    actions = try c.decodeIfPresent([DeviceAction].self, forKey: .actions) ?? []
    mac = try c.decodeIfPresent(String.self, forKey: .mac)
    rdid = try c.decodeIfPresent(String.self, forKey: .rdid)
    isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    lanHost = try c.decodeIfPresent(String.self, forKey: .lanHost)
    cleanFields()
  }
  mutating func cleanFields() {
    host = host.clean
    lanHost = lanHost?.clean
    if lanHost?.isEmpty == true { lanHost = nil }
    mac = mac?.clean
    rdid = rdid?.clean
    for i in actions.indices where actions[i].kind == .url {
      actions[i].value = actions[i].value.clean
    }
  }
  var configured: Bool { !(host.isEmpty && lan.isEmpty) && !port.ports.isEmpty }
  var fingerprint: String { "\(host)|\(lan):\(port.ports)" }
  mutating func validate() throws {
    name = name.clean
    cleanFields()
    if let e = issues.first { throw Problem(e.1) }
    mac = mac.flatMap(Validator.mac)
    rdid = rdid?.replacingOccurrences(of: " ", with: "")
  }
  var issues: [(String, String)] {
    var errors = [(String, String)]()
    if name.clean.isEmpty || name.clean.count > 30 { errors.append(("name", "请填写设备名称，最多 30 字")) }
    if !host.isEmpty && !Validator.host(host) { errors.append(("host", "只填 IP 或主机名，不要带协议或端口")) }
    if let lanHost, !lanHost.isEmpty, !Validator.host(lanHost) {
      errors.append(("lanHost", "只填 IP 或主机名，不要带协议或端口"))
    }
    if let mac, !mac.isEmpty, Validator.mac(mac) == nil {
      errors.append(("mac", "格式如 AA:BB:CC:DD:EE:FF，不能全为零或 F"))
    }
    if let rdid, !rdid.isEmpty, !Validator.rdid(rdid) {
      errors.append(("rdid", "请填 6–32 位 ID，或直连 IP（可带 :21118）"))
    }
    for (i, a) in actions.enumerated() {
      let key = a.id.uuidString
      if a.title.clean.isEmpty { errors.append((key + "title", "第 \(i+1) 个动作缺少标题")) }
      if let e = a.issue { errors.append((key, "第 \(i+1) 个动作\(e)")) }
    }
    return errors
  }
}
extension DeviceAction {
  var issue: String? {
    switch kind {
    case .adb:
      if Adb.ops[value] == nil { return "的 ADB 指令只支持 screen、home、reboot" }
    case .cmd:
      if value.contains("__用户名__") { return "请把 __用户名__ 换成实际 SSH 用户名" }
      if value.clean.isEmpty || value.contains("\0") { return "请填写有效命令" }
    case .url: if Validator.link(value) == nil { return "链接无效，需带协议且不允许本地文件" }
    case .rdp: if !value.isEmpty && Validator.rdp(value) == nil { return "请填主机名或主机名加端口" }
    case .rustdesk: if !value.isEmpty && !Validator.rdid(value) { return "的远程 ID 或直连地址无效" }
    case .wol: if !value.isEmpty && Validator.mac(value) == nil { return "的唤醒地址无效" }
    default: break
    }
    return nil
  }
}
enum Validator {
  static func host(_ s: String) -> Bool {
    s.matches("[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?")
  }
  static func user(_ s: String) -> Bool { s.matches("[A-Za-z_][A-Za-z0-9._-]{0,31}") }
  static func interface(_ s: String) -> Bool { s.matches("(eth|ovs_eth|bond|ovs_bond)[0-9]{1,2}") }
  static func rdid(_ s: String) -> Bool {
    let t = s.replacingOccurrences(of: " ", with: "")
    return t.matches("[A-Za-z0-9_-]{6,32}") || rustdeskDirect(t) != nil
  }
  static func rustdeskDirect(_ s: String) -> String? {
    let p = s.components(separatedBy: ":")
    guard p.count <= 2, host(p[0]), p.count == 2 || p[0].contains("."),
      let n = Int(p.count == 2 ? p[1] : "21118"), (1...65535).contains(n)
    else { return nil }
    return "\(p[0]):\(n)"
  }
  static func rustdeskURL(_ raw: String, fallbackHost: String) -> URL? {
    let t = raw.clean.replacingOccurrences(of: " ", with: "")
    if !t.isEmpty {
      if let direct = rustdeskDirect(t) { return URL(string: "rustdesk://" + direct) }
      if t.matches("[A-Za-z0-9_-]{6,32}") { return URL(string: "rustdesk://" + t) }
      return nil
    }
    let h = fallbackHost.clean
    guard !h.isEmpty, host(h) else { return nil }
    return URL(string: "rustdesk://\(h):21118")
  }
  static func mac(_ s: String) -> String? {
    guard s.matches("[A-Fa-f0-9]{2}([:-]?)(?:[A-Fa-f0-9]{2}\\1){4}[A-Fa-f0-9]{2}") else {
      return nil
    }
    let h = s.uppercased().filter { $0.isHexDigit }
    guard !h.allSatisfy({ $0 == "0" }), !h.allSatisfy({ $0 == "F" }) else { return nil }
    return stride(from: 0, to: 12, by: 2).map { String(h.dropFirst($0).prefix(2)) }.joined(
      separator: ":")
  }
  static func link(_ s: String) -> URL? {
    guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme != "file",
      !u.isFileURL
    else { return nil }
    if ["http", "https", "ssh", "vnc", "smb", "rdp", "sftp", "afp"].contains(scheme) {
      guard let name = u.host, host(name) else { return nil }
    }
    return u
  }
  static func rdp(_ s: String) -> String? {
    let p = s.components(separatedBy: ":")
    guard p.count <= 2, host(p[0]), let n = Int(p.count == 2 ? p[1] : "3389"),
      (1...65535).contains(n)
    else { return nil }
    return "\(p[0]):\(n)"
  }
}
enum SortMode: String, Codable {
  case standard = "default"
  case recent
}
struct AppSettings: Codable, Equatable {
  struct Wake: Codable, Equatable {
    var host, user, interface, identityFile: String
    var port: Int
    var useSudo: Bool
    func check() throws {
      guard Validator.host(host), (1...65535).contains(port) else {
        throw Problem("群晖地址或 SSH 端口无效")
      }
      guard user.isEmpty || Validator.user(user) else { throw Problem("SSH 用户名无效") }
      guard Validator.interface(interface) else { throw Problem("网卡名无效，请填 eth0、bond0 等") }
      if identityFile.contains("\0") || identityFile.contains("%") || identityFile.contains("$")
        || (!identityFile.isEmpty && !identityFile.hasPrefix("/") && !identityFile.hasPrefix("~/"))
      {
        throw Problem("请使用密钥文件的完整路径")
      }
    }
  }
  struct Target: Codable, Equatable {
    var name, host: String
    var port: Int
  }
  struct Notifications: Codable, Equatable {
    var enabled: Bool
    var confirmRounds: Int
  }
  struct Probe: Codable, Equatable {
    var intervalSeconds: Int
    var timeoutSeconds: Double
  }
  struct UI: Codable, Equatable { var diagnosticsExpanded: Bool }
  var quickPorts: [String: Int]
  var version: Int, wol: Wake, subnetProbe: Target, sortMode: SortMode,
    notifications: Notifications, probe: Probe, ui: UI
  var officeSubnetPrefix: String, networkMode: String, autoRustDeskProfile: Bool,
    wanRustDeskQuality: String
  mutating func validate() throws {
    wol.host = wol.host.clean
    subnetProbe.host = subnetProbe.host.clean
    guard quickPorts.values.allSatisfy({ (1...65535).contains($0) }) else {
      throw Problem("快捷端口无效")
    }
    guard version == 1 else { throw Problem("设置版本不支持") }
    try wol.check()
    guard !subnetProbe.name.clean.isEmpty, Validator.host(subnetProbe.host),
      (1...65535).contains(subnetProbe.port)
    else { throw Problem("请检查子网名称、地址与端口") }
    probe.intervalSeconds = min(300, max(12, probe.intervalSeconds))
    probe.timeoutSeconds = min(4, max(1, probe.timeoutSeconds))
    notifications.confirmRounds = min(5, max(1, notifications.confirmRounds))
    // 内外网字段只归一化不抛错，避免整份设置被判损坏
    officeSubnetPrefix = Routing.normalizePrefix(officeSubnetPrefix) ?? Routing.defaultPrefix  // 非法或留空都视为未设置
    if !["auto", "lan", "wan"].contains(networkMode) { networkMode = "auto" }
    if wanRustDeskQuality != "low" { wanRustDeskQuality = "balanced" }
  }
}
struct Package: Codable {
  var format = "figdeck-export", version = 1, exportedAt = Date()
  var devices: [Device], settings: AppSettings?
  var commands: Bool { devices.contains { $0.actions.contains { $0.kind == .cmd } } }
  var risks: [String] {
    var lines = [String]()
    for d in devices {
      if !d.lan.isEmpty { lines.append("局域网地址 · \(d.name.visible)\n\(d.lan.visible)") }
      for a in d.actions {
        let title = "\(d.name.visible) · \(a.title.visible)"
        if a.kind == .cmd { lines.append("本机命令 · \(title)\n\(a.value.visible)") }
        if a.kind == .adb {
          lines.append("电视 ADB · \(title)\n\(d.host.visible):5555 · \(Adb.label(a.value))")
        }
        if a.kind == .url,
          !["http", "https", "vnc", "ssh", "sftp", "smb", "afp", "rdp", "rustdesk"].contains(
            URL(string: a.value)?.scheme?.lowercased() ?? "")
        {
          lines.append("特殊协议 · \(title)\n\(a.value.visible)")
        }
      }
    }
    if let w = settings?.wol {
      lines.append("唤醒将连接 · \(w.user.isEmpty ? "未填用户名":w.user)@\(w.host):\(w.port)")
    }
    return lines
  }
  mutating func strip() {
    for i in devices.indices { devices[i].actions.removeAll { $0.kind == .cmd } }
  }
}

enum Codec {
  static func encode<T: Encodable>(_ value: T) throws -> Data {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    e.dateEncodingStrategy = .iso8601
    return try e.encode(value)
  }
  static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    do { return try d.decode(type, from: data) } catch let error as DecodingError {
      let c: DecodingError.Context
      let reason: String
      switch error {
      case .keyNotFound(let k, let x):
        c = x
        reason = "缺少 \(k.stringValue)"
      case .dataCorrupted(let x):
        c = x
        reason = x.debugDescription.hasPrefix("端口") ? x.debugDescription : "格式或字段值有误"
        if let info = (x.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey]
          as? String, let r = info.range(of: "line [0-9]+", options: .regularExpression)
        {
          throw Problem("第 \(info[r].dropFirst(5)) 行附近格式有误")
        }
      case .typeMismatch(_, let x), .valueNotFound(_, let x):
        c = x
        reason = "字段类型不对或缺值"
      @unknown default: throw Problem("配置格式有误")
      }
      let path = c.codingPath.enumerated().map { i, k in
        k.intValue.map { "第 \($0+1) \(i==0 ? "台设备":"个动作")" } ?? k.stringValue
      }.joined(separator: "的")
      throw Problem((path.isEmpty ? "配置" : path) + "：" + reason)
    }
  }
  static func devices(_ data: Data) throws -> [Device] {
    var list = try decode([Device].self, data)
    var seen = Set<String>()
    for i in list.indices {
      if list[i].id.isEmpty || !seen.insert(list[i].id).inserted { list[i].id = UUID().uuidString }
      do { try list[i].validate() } catch {
        throw Problem("第 \(i+1) 台设备：\(error.localizedDescription)")
      }
    }
    return list
  }
  static func json(_ data: Data) throws -> Any {
    do { return try JSONSerialization.jsonObject(with: data) } catch {
      let info = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? ""
      if let r = info.range(of: "line [0-9]+", options: .regularExpression) {
        throw Problem("第 \(info[r].dropFirst(5)) 行附近格式有误")
      }
      throw Problem("配置格式有误，请检查括号、引号和逗号")
    }
  }
  static func settings(_ data: Data, defaults: Data) throws -> AppSettings {
    typealias Map = [String: Any]
    func merge(_ base: Map, _ custom: Map) -> Map {
      base.merging(custom) { a, b in
        if let x = a as? Map, let y = b as? Map { return merge(x, y) }
        return b
      }
    }
    guard let values = try json(data) as? Map,
      let base = try json(defaults) as? Map
    else { throw Problem("设置应为对象") }
    var s = try decode(
      AppSettings.self, JSONSerialization.data(withJSONObject: merge(base, values)))
    try s.validate()
    return s
  }
  static func read(_ data: Data, defaults: Data) throws -> Package {
    guard data.count <= 1_048_576 else { throw Problem("导入文件不能超过 1 MB") }
    var list = data
    var settings: AppSettings?
    if let m = try json(data) as? [String: Any] {
      guard m["format"] as? String == "figdeck-export", m["version"] as? Int == 1,
        let arr = m["devices"] as? [Any]
      else { throw Problem("导出格式或版本无效") }
      list = try JSONSerialization.data(withJSONObject: arr)
      if let raw = m["settings"], !(raw is NSNull) {
        guard raw is [String: Any] else { throw Problem("设置格式无效") }
        settings = try self.settings(
          JSONSerialization.data(withJSONObject: raw), defaults: defaults)
      }
    }
    let ds = try devices(list)
    guard ds.count <= 100 else { throw Problem("一次最多导入 100 台设备") }
    return Package(devices: ds, settings: settings)
  }
}
func privateWrite(_ data: Data, _ url: URL) throws {
  try data.write(to: url, options: .atomic)
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}
@MainActor final class ConfigStore {
  let root: URL, defaults: Data
  let fm = FileManager.default
  var devices: URL { root.appendingPathComponent("devices.json") }
  var settings: URL { root.appendingPathComponent("settings.json") }
  var good: URL { root.appendingPathComponent("devices.last-good.json") }
  var previous: Data?, previousSettings: Data?
  var warning: String?
  var fallback = false
  init(root: URL, resources: URL) throws {
    self.root = root
    defaults = try Data(contentsOf: resources.appendingPathComponent("default-settings.json"))
    try fm.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    for url in [devices, settings] {
      if !fm.fileExists(atPath: url.path) {
        try privateWrite(
          Data(contentsOf: resources.appendingPathComponent("default-" + url.lastPathComponent)),
          url)
      }
      let metadata = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard metadata.isRegularFile == true, metadata.isSymbolicLink != true else {
        throw Problem("请选择普通配置文件")
      }
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
  }
  func backup(_ url: URL, _ tag: String) throws {
    let dir = root.appendingPathComponent("backups")
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let name = url.deletingPathExtension().lastPathComponent
    try privateWrite(
      Data(contentsOf: url),
      dir.appendingPathComponent("\(name).\(tag)-\(Date().timeIntervalSince1970).json"))
    let files = try fm.contentsOfDirectory(
      at: dir, includingPropertiesForKeys: [.contentModificationDateKey]
    ).filter {
      $0.lastPathComponent.matches(
        #"(devices|settings)\.(external|broken|delete|import|migrate)-[0-9.]+\.json"#)
    }
    func date(_ u: URL) -> Date {
      (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        ?? .distantPast
    }
    for old in files.sorted(by: { date($0) > date($1) }).dropFirst(10) {
      try fm.removeItem(at: old)
    }
  }
  func load(start: Bool) throws -> ([Device], AppSettings) {
    let raw = try Data(contentsOf: devices)
    let prefs = try Data(contentsOf: settings)
    var list: [Device]
    var s: AppSettings
    var messages = [String]()
    var broken = false
    do { list = try Codec.devices(raw) } catch {
      guard start else { throw error }
      try backup(devices, "broken")
      broken = true
      list = (try? Codec.devices(Data(contentsOf: good))) ?? []
      messages.append("设备文件损坏，已回退：" + error.localizedDescription)
    }
    do { s = try Codec.settings(prefs, defaults: defaults) } catch {
      guard start else { throw error }
      try backup(settings, "broken")
      s = try Codec.decode(AppSettings.self, defaults)
      messages.append("设置损坏，使用默认值：" + error.localizedDescription)
    }
    if !broken { try privateWrite(raw, good) }
    fallback = broken
    previous = raw
    previousSettings = prefs
    warning = messages.isEmpty ? nil : messages.joined(separator: " · ")
    return (list, s)
  }
  @discardableResult func save(_ list: [Device], recent: Bool = false, delete: Bool = false) throws
    -> Bool
  {
    let raw = try Codec.encode(list)
    _ = try Codec.devices(raw)
    let old = try Data(contentsOf: devices)
    let changed = old != previous
    if recent && (changed || fallback) { return false }
    if changed || delete { try backup(devices, changed ? "external" : "delete") }
    do {
      try privateWrite(raw, devices)
      try privateWrite(raw, good)
    } catch {
      try privateWrite(old, devices)
      throw error
    }
    previous = raw
    fallback = false
    return changed
  }
  func write(_ s: AppSettings) throws {
    let raw = try Codec.encode(s)
    _ = try Codec.settings(raw, defaults: defaults)
    if try Data(contentsOf: settings) != previousSettings { try backup(settings, "external") }
    let old = try Data(contentsOf: settings)
    do { try privateWrite(raw, settings) } catch {
      try privateWrite(old, settings)
      throw error
    }
    previousSettings = raw
  }
  func replace(_ list: [Device], _ s: AppSettings) throws {
    let old = try Data(contentsOf: settings)
    try backup(devices, "import")
    try backup(settings, "import")
    do {
      try write(s)
      try save(list)
    } catch {
      try privateWrite(old, settings)
      previousSettings = old
      throw error
    }
    warning = nil
  }
}
