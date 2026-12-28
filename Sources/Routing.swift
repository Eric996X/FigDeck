import Foundation

/// 内外网通道。以下全部是纯函数，便于自检。
enum Route: String, Sendable {
  case lan, wan
  var label: String { self == .lan ? "局域网" : "外网" }
}

enum Routing {
  /// 默认不设办公室网段，由用户在设置里填写。
  static let defaultPrefix = ""

  /// 1–3 段 IPv4 段并以 "." 结尾；缺末尾点自动补。非法返回 nil。
  static func normalizePrefix(_ raw: String) -> String? {
    var text = raw.clean
    if !text.hasSuffix(".") { text += "." }
    let parts = text.dropLast().split(separator: ".", omittingEmptySubsequences: false)
    guard (1...3).contains(parts.count),
      parts.allSatisfy({ String($0).matches("[0-9]{1,3}") && Int($0)! <= 255 })
    else { return nil }
    return text
  }

  static func location(mode: String, prefix: String, physical: [NetInspector.Tunnel]) -> Route {
    if let manual = Route(rawValue: mode) { return manual }
    return !prefix.isEmpty && physical.contains { $0.ip.hasPrefix(prefix) } ? .lan : .wan
  }

  /// 双地址并发探测的取舍：内网通走内网，仅外网通走外网，都不通记内网。
  static func pick(lan: ProbeResult, wan: ProbeResult) -> (ProbeResult, Route) {
    !lan.online && wan.online ? (wan, .wan) : (lan, .lan)
  }
}

extension Device {
  var lan: String { lanHost?.clean ?? "" }
  var dualHomed: Bool { !host.isEmpty && !lan.isEmpty && host != lan }

  func effectiveHost(mode: Route) -> String {
    switch mode {
    case .lan: return lan.isEmpty ? host : lan
    case .wan: return host.isEmpty ? lan : host
    }
  }

  /// 返回按通道改写后的动作与设备副本，只用于执行和展示，绝不落盘。
  func resolved(_ a: DeviceAction, route: Route) -> (DeviceAction, Device) {
    var action = a
    var device = self
    device.host = effectiveHost(mode: route)
    let old = host
    let new = lan
    guard route == .lan, !old.isEmpty, !new.isEmpty else { return (action, device) }

    func address(_ value: String) -> String? {
      let v = value.clean
      if v == old { return new }
      guard v.hasPrefix(old + ":"), let port = Int(v.dropFirst(old.count + 1)) else { return nil }
      return "\(new):\(port)"
    }
    if let id = rdid, let changed = address(id) { device.rdid = changed }

    switch a.kind {
    case .url:
      if let parts = URLComponents(string: a.value),
        parts.host?.caseInsensitiveCompare(old) == .orderedSame,
        let range = parts.rangeOfHost, var text = parts.string
      {
        text.replaceSubrange(range, with: new)
        action.value = text
      }
    case .copy:
      if a.value == old { action.value = new }
    case .rdp, .rustdesk:
      if let changed = address(a.value) { action.value = changed }
    case .cmd:
      let pattern = "@" + NSRegularExpression.escapedPattern(for: old) + "(?=[\\s\"']|\\z)"
      if a.value.hasPrefix("ssh "),
        let range = a.value.range(of: pattern, options: .regularExpression)
      {
        var text = a.value
        text.replaceSubrange(range, with: "@" + new)
        // 沿用原地址的主机指纹记录
        if !text.contains("HostKeyAlias") {
          text = "ssh -o HostKeyAlias=\(old) " + text.dropFirst(4)
        }
        action.value = text
      }
    case .adb, .wol, nil: break
    }
    return (action, device)
  }
}

enum LatencyStat {
  /// 代理类虚拟网卡在本机直接应答握手时，耗时近似为零。
  static func isProxy(_ ms: Int, route: Route, hasOtherTunnel: Bool) -> Bool {
    route == .wan && ms <= 2 && hasOtherTunnel
  }

  static func median(_ samples: [Int], latest: Int) -> Int {
    guard !samples.isEmpty else { return latest }
    let s = samples.sorted()
    let mid = s.count / 2
    return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
  }

  static func text(samples: [Int], latest: Int, route: Route, hasOtherTunnel: Bool) -> String {
    if isProxy(latest, route: route, hasOtherTunnel: hasOtherTunnel) { return "代理秒回" }
    if samples.count >= 3, let low = samples.min(), let high = samples.max(),
      high - low >= 15 || (route == .wan && high - low >= 8 && high * 2 >= low * 3)
    {
      return "\(low)–\(high) ms"
    }
    return "\(median(samples, latest: latest)) ms"
  }
}
