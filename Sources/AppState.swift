import AppKit
import Combine
import Network

extension NetInspector {
  static func restricted(_ host: String) -> Bool {
    var ip = in_addr()
    return inet_pton(AF_INET, host, &ip) == 1 && isCGNAT(UInt32(bigEndian: ip.s_addr))
  }
}
extension ProbeResult {
  var online: Bool {
    if case .hit = self { return true }
    return false
  }
  var timing: String {
    if case .hit(_, let ms) = self { return "\(ms) ms" }
    return self == .denied ? "权限未开" : "不通"
  }
}
@MainActor final class AppState: ObservableObject {
  let store: ConfigStore
  private let selfCheck = CommandLine.arguments.contains("--self-check")
  private var confirming = false
  weak var owner: AppDelegate?
  @Published var devices: [Device]
  @Published var settings: AppSettings
  @Published var status = [String: ProbeResult]()
  @Published var net = NetInspector.Snapshot()
  @Published var subnet: ProbeResult?
  @Published var last: Date?
  @Published var warning: String?
  @Published var notificationNotice = ""
  @Published var toast: Toast?
  @Published var busy = Set<String>()
  @Published var probing = false
  @Published var order = [String]()
  @Published var location: Route = .wan
  @Published var routes = [String: Route]()  // 每台设备实际通道
  @Published var samples = [String: [Int]]()  // 最近 5 次 ms
  private let paths = NWPathMonitor()
  private var pathSeen = false
  private var debounce: Task<Void, Never>?
  private var transitions = [String: Transition]()
  private var next: Task<Void, Never>?, work: Task<Void, Never>?, expiry: Task<Void, Never>?
  private var started = Date.distantPast
  var visible = false
  init(_ store: ConfigStore) throws {
    self.store = store
    (devices, settings) = try store.load(start: true)
    warning = store.warning
    sort()
    if !selfCheck {
      paths.pathUpdateHandler = { [weak self] _ in
        MainActor.assumeIsolated { self?.pathChanged() }
      }
      paths.start(queue: .main)
    }
  }
  private func pathChanged() {
    guard pathSeen else {  // 首次回调只是当前状态
      pathSeen = true
      return
    }
    debounce?.cancel()
    debounce = Task {
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      stop()
      samples.removeAll()
      transitions.removeAll()
      refresh(automatic: true)
    }
  }
  var configured: [Device] { devices.filter(\.configured) }
  var count: String {
    "\(configured.filter{status[$0.id]?.online==true}.count)/\(configured.count)"
  }
  var connected: Bool { net.tailscale != nil }
  /// 未设办公室网段时无法区分内外网：只要有设备不依赖 Tailscale，就不算断开。
  var unzoned: Bool { settings.networkMode == "auto" && settings.officeSubnetPrefix.isEmpty }
  var usable: Bool {
    location == .lan || connected
      || unzoned && configured.contains { !NetInspector.restricted($0.effectiveHost(mode: location)) }
  }
  func route(_ d: Device) -> Route { routes[d.id] ?? location }
  func host(_ d: Device) -> String { d.effectiveHost(mode: route(d)) }
  var first: Bool { configured.contains { status[$0.id] == nil } }
  var symbol: (String, String, String) {
    if !usable { return ("network.slash", "断开", "Tailscale 未连接") }
    if configured.isEmpty { return ("circle.dashed", "待配", "尚未配置设备") }
    if first { return ("arrow.triangle.2.circlepath", "…", "正在检测设备") }
    let offline = configured.filter { status[$0.id]?.online != true }.map(\.name)
    return offline.isEmpty
      ? ("checkmark.circle.fill", count, "\(configured.count) 台设备全部在线")
      : (
        "exclamationmark.triangle.fill", count, "\(count) 台在线，离线：" + offline.joined(separator: "、")
      )
  }
  func label(_ d: Device) -> String {
    if !d.configured { return host(d).isEmpty ? "未配置" : "未设端口" }
    guard let r = status[d.id] else { return "检测中" }
    if case .hit(let p, let ms) = r {
      if LatencyStat.isProxy(ms, route: route(d), hasOtherTunnel: !net.others.isEmpty) {
        return ":\(p) · 代理秒回"
      }
      return ":\(p) · \(LatencyStat.median(samples[d.id] ?? [], latest: ms)) ms"
    }
    if r == .denied { return "权限未开" }
    return !connected && NetInspector.restricted(host(d)) ? "需要 Tailscale" : "离线"
  }
  func sort() {
    order = devices.sorted { a, b in
      if a.isPinned != b.isPinned { return a.isPinned }
      return settings.sortMode == .recent
        && (a.lastUsedAt ?? .distantPast) > (b.lastUsedAt ?? .distantPast)
    }.map(\.id)
  }
  func shown(_ on: Bool) {
    visible = on
    if on {
      sort()
      if Date().timeIntervalSince(started) > 3 { refresh() }
    } else if toast?.level == .success {
      toast = nil
    }
    timer()
  }
  func show(_ t: Toast) {
    toast = visible || t.level != .success ? t : nil
    timer()
  }
  func timer(_ paused: Bool = false) {
    expiry?.cancel()
    guard visible, !paused, let toast else { return }
    let delay: Double = toast.level == .success ? 2.5 : toast.level == .warning ? 5 : 8
    expiry = Task {
      try? await Task.sleep(for: .seconds(delay))
      if !Task.isCancelled { self.toast = nil }
    }
  }
  func stop() {
    next?.cancel()
    work?.cancel()
    probing = false
  }
  func schedule(_ seconds: Double) {
    next?.cancel()
    next = Task {
      try? await Task.sleep(for: .seconds(seconds))
      if !Task.isCancelled { refresh(automatic: true) }
    }
  }
  func restart() {
    stop()
    transitions.removeAll()
    status.removeAll()
    routes.removeAll()
    samples.removeAll()
    subnet = nil
    sort()
    refresh(automatic: true)
  }
  func refresh(automatic: Bool = false) {
    guard !selfCheck, !probing else { return }
    next?.cancel()
    started = Date()
    probing = true
    net = NetInspector.snapshot()
    let mode = settings.networkMode
    let here = Routing.location(
      mode: mode, prefix: settings.officeSubnetPrefix, physical: net.physical)
    if here != location {  // 切网时重建基线，避免通知轰炸
      transitions.removeAll()
      routes.removeAll()
      samples.removeAll()
      location = here
    }
    if !usable { transitions.removeAll() }
    if !connected {
      for d in configured where NetInspector.restricted(d.effectiveHost(mode: here)) {
        status[d.id] = .miss
        samples[d.id] = nil
      }
    }
    owner?.icon()
    let online = connected
    let timeout = settings.probe.timeoutSeconds
    let target = settings.subnetProbe
    work = Task {
      var results = [String: (ProbeResult, Route)]()
      await withTaskGroup(of: (Device?, ProbeResult, Route).self) { group in
        for d in configured {
          let both = mode == "auto" && here == .lan && d.dualHomed
          group.addTask {
            @Sendable func reach(_ host: String) async -> ProbeResult {
              await Prober.reach(
                host: host, ports: d.port.ports, timeout: timeout, tailscale: online)
            }
            guard both else { return (d, await reach(d.effectiveHost(mode: here)), here) }
            async let inside = reach(d.lan)
            async let outside = reach(d.host)
            let picked = Routing.pick(lan: await inside, wan: await outside)
            return (d, picked.0, picked.1)
          }
        }
        group.addTask {
          let r = await Prober.reach(
            host: target.host, ports: [target.port], timeout: timeout, tailscale: online)
          return (nil, r, here)
        }
        for await (d, r, route) in group {
          guard !Task.isCancelled else { return }
          if let d {
            if devices.contains(where: { $0.id == d.id && $0.fingerprint == d.fingerprint }) {
              results[d.id] = (r, route)
            }
          } else {
            subnet = r
          }
        }
      }
      guard !Task.isCancelled else { return }
      record(results)
      last = Date()
      probing = false
      owner?.icon()
      if automatic && usable && settings.notifications.enabled {
        let n = settings.notifications.confirmRounds
        for d in configured {
          // 局域网内未开 Tailscale 时，仅靠 Tailscale 可达的设备不算离线
          guard let r = status[d.id], r != .denied,
            online || !NetInspector.restricted(host(d))
          else {
            transitions[d.id] = nil
            continue
          }
          if transitions[d.id, default: Transition()].update(r.online, rounds: n) {
            Task {
              do { try await Notifier.send(d, r, n) } catch {
                show(Toast("通知发送失败，请检查系统授权", .warning))
              }
            }
          }
        }
      }
      schedule(max(1, Double(settings.probe.intervalSeconds) - Date().timeIntervalSince(started)))
    }
  }
  private func record(_ results: [String: (ProbeResult, Route)]) {
    let tunnel = !net.others.isEmpty
    for (id, (r, route)) in results {
      if let before = routes[id], before != route { samples[id] = nil }
      guard case .hit(_, let ms) = r else {
        samples[id] = nil
        continue
      }
      if !LatencyStat.isProxy(ms, route: route, hasOtherTunnel: tunnel) {
        samples[id] = Array(((samples[id] ?? []) + [ms]).suffix(5))
      }
    }
    routes = results.mapValues(\.1)
    status = results.mapValues(\.0)
  }
  func reload() {
    do {
      (devices, settings) = try store.load(start: false)
      warning = nil
      restart()
      show(Toast("配置已重载"))
    } catch { show(Toast(error.localizedDescription, .error)) }
  }
  func change(_ d: Device, delete: Bool = false) throws -> Toast {
    var list = devices
    if let i = list.firstIndex(where: { $0.id == d.id }) {
      if delete {
        list.remove(at: i)
      } else {
        list[i] = d
        list[i].lastUsedAt = devices[i].lastUsedAt
      }
    } else if !delete {
      list.append(d)
    }
    let external = try store.save(list, delete: delete)
    devices = list
    warning = nil
    restart()
    return external ? Toast("文件被手工改过，旧版已备份", .warning) : Toast(delete ? "已删除，旧配置已备份" : "设备已保存")
  }
  func modify(_ d: Device, delete: Bool = false) {
    do {
      if !delete, let i = devices.firstIndex(where: { $0.id == d.id }) {
        var list = devices
        list[i].isPinned.toggle()
        let changed = try store.save(list)
        devices = list
        sort()
        if changed { show(Toast("文件被手工改过，旧版已备份", .warning)) }
      } else if delete {
        show(try change(d, delete: true))
      }
    } catch { show(Toast(error.localizedDescription, .error)) }
  }
  func preferences(_ s: AppSettings) throws {
    var value = s
    try value.validate()
    try store.write(value)
    let reset =
      value.probe != settings.probe || value.subnetProbe != settings.subnetProbe
      || value.notifications != settings.notifications
      || value.networkMode != settings.networkMode
      || value.officeSubnetPrefix != settings.officeSubnetPrefix
    let reorder = value.sortMode != settings.sortMode
    settings = value
    if reset { restart() } else if reorder { sort() }
  }
  func quick(_ update: (inout AppSettings) -> Void) {
    var s = settings
    update(&s)
    do { try preferences(s) } catch { show(Toast(error.localizedDescription, .error)) }
  }
  func key(_ a: DeviceAction, _ d: Device) -> String {
    a.kind == .wol ? "唤醒-" + d.id : a.id.uuidString
  }
  func perform(_ a: DeviceAction, _ d: Device) {
    guard !selfCheck else { return }
    guard a.needsConfirm else { execute(a, d, clickRoute(d)); return }
    guard !confirming, !busy.contains(key(a, d)) else { return }
    confirming = true
    RunLoop.main.perform { MainActor.assumeIsolated { self.ask(a, d) } }
  }
  /// 点击时重新判断位置；位置已变则不用缓存的通道。
  private func clickRoute(_ d: Device) -> Route {
    let now = Routing.location(
      mode: settings.networkMode, prefix: settings.officeSubnetPrefix,
      physical: NetInspector.snapshot().physical)
    return now == location ? route(d) : now
  }
  private func ask(_ a: DeviceAction, _ d: Device) {
    let path = clickRoute(d)
    owner?.hide()
    let ok = Confirm.run(a, d, settings, route: path)
    confirming = false
    owner?.show()
    guard ok else { return }
    guard let now = devices.first(where: { $0.id == d.id }), now.fingerprint == d.fingerprint,
      a.kind == .wol || now.actions.contains(a)
    else {
      show(Toast("设备配置已变化，未执行", .warning))
      return
    }
    execute(a, now, path)  // 执行内容与确认框一致
  }
  private func execute(_ a: DeviceAction, _ d: Device, _ path: Route) {
    let k = key(a, d)
    guard busy.insert(k).inserted else { return }
    let when = Date()
    Task {
      defer { busy.remove(k) }
      let (action, device) = d.resolved(a, route: path)
      let feedback = await ActionRunner.run(action, device, settings, route: path)
      if let feedback { show(feedback) } else { owner?.hide() }
      if let i = devices.firstIndex(where: { $0.id == d.id && $0.fingerprint == d.fingerprint }),
        (devices[i].lastUsedAt ?? .distantPast) < when
      {
        devices[i].lastUsedAt = when
        do { try store.save(devices, recent: true) } catch { show(Toast("最近使用时间未能保存", .warning)) }
      }
    }
  }
}

extension AppState {
  func resetAfterWake() {
    stop()
    transitions.removeAll()
    samples.removeAll()
    schedule(3)
  }
}
