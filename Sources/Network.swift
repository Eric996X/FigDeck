import Foundation
import Network

enum ProbeResult: Equatable, Sendable {
  case hit(port: Int, ms: Int)
  case miss
  case denied  // 本地网络权限被拒
}

final class TCPAttempt: @unchecked Sendable {
  private let queue = DispatchQueue(label: "cn.figdeck.probe", qos: .utility)
  private let conn: NWConnection
  private let port: Int
  // 以下状态只在 queue 上访问
  private var cont: CheckedContinuation<ProbeResult, Never>?
  private var finished = false
  private var startedAt = DispatchTime.now()
  private var timer: DispatchSourceTimer?

  init?(host: String, port: Int) {
    guard let raw = UInt16(exactly: port), let p = NWEndpoint.Port(rawValue: raw) else {
      return nil
    }
    let params = NWParameters.tcp
    params.preferNoProxies = true
    conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: params)
    self.port = port
  }

  func run(timeout: TimeInterval) async -> ProbeResult {
    await withTaskCancellationHandler {
      await withCheckedContinuation { c in
        queue.async { self.begin(c, timeout: timeout) }
      }
    } onCancel: {
      queue.async { self.finish(.miss) }
    }
  }

  private func begin(_ c: CheckedContinuation<ProbeResult, Never>, timeout: TimeInterval) {
    guard !finished else {
      c.resume(returning: .miss)
      return
    }  // 取消先于启动
    cont = c
    startedAt = .now()
    conn.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      switch state {
      case .ready:
        let ns = DispatchTime.now().uptimeNanoseconds - self.startedAt.uptimeNanoseconds
        self.finish(.hit(port: self.port, ms: max(1, Int(ns / 1_000_000))))
      case .waiting, .failed:  // 端口拒绝、无路由都会进入 waiting，不等超时
        let denied = self.conn.currentPath?.unsatisfiedReason == .localNetworkDenied
        self.finish(denied ? .denied : .miss)
      default: break
      }
    }
    let t = DispatchSource.makeTimerSource(queue: queue)
    t.schedule(deadline: .now() + timeout)
    t.setEventHandler { [weak self] in self?.finish(.miss) }
    timer = t
    t.resume()
    conn.start(queue: queue)
  }

  private func finish(_ r: ProbeResult) {
    guard !finished else { return }  // 唯一出口，保证只 resume 一次
    finished = true
    timer?.cancel()
    timer = nil
    conn.stateUpdateHandler = nil
    conn.cancel()
    let c = cont
    cont = nil
    c?.resume(returning: r)
  }
}

enum Prober {
  static func probe(host: String, ports: [Int], timeout: TimeInterval) async -> ProbeResult {
    await withTaskGroup(of: ProbeResult.self) { group in
      for p in ports {
        group.addTask { await TCPAttempt(host: host, port: p)?.run(timeout: timeout) ?? .miss }
      }
      var fallback = ProbeResult.miss
      for await r in group {
        if case .hit = r {
          group.cancelAll()
          return r
        }
        if r == .denied { fallback = .denied }
      }
      return fallback
    }
  }
}
extension Prober {
  /// Tailscale 未连接时跳过 100.64/10 的直接探测。
  static func reach(host: String, ports: [Int], timeout: TimeInterval, tailscale: Bool) async
    -> ProbeResult
  {
    if !tailscale && NetInspector.restricted(host) { return .miss }
    return await probe(host: host, ports: ports, timeout: timeout)
  }
}
enum NetInspector {
  struct Tunnel: Equatable, Sendable {
    let name: String
    let ip: String
  }
  struct Snapshot: Equatable, Sendable {
    var tailscale: Tunnel?
    var others: [Tunnel] = []
    var physical: [Tunnel] = []
  }

  static func isCGNAT(_ ip: UInt32) -> Bool { ip & 0xFFC0_0000 == 0x6440_0000 }

  static func snapshot() -> Snapshot {
    var snap = Snapshot()
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return snap }
    defer { freeifaddrs(head) }
    for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
      let ifa = p.pointee
      let flags = Int32(ifa.ifa_flags)
      guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0,
        let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET)
      else { continue }
      let name = String(cString: ifa.ifa_name)
      if ["lo", "awdl", "llw", "bridge"].contains(where: name.hasPrefix) { continue }
      let ip = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
        UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
      }
      let text = "\(ip >> 24).\((ip >> 16) & 255).\((ip >> 8) & 255).\(ip & 255)"
      let tunnel = Tunnel(name: name, ip: text)
      if !name.hasPrefix("utun") {
        if !text.hasPrefix("169.254.") { snap.physical.append(tunnel) }
      } else if isCGNAT(ip), snap.tailscale == nil {
        snap.tailscale = tunnel
      } else {
        snap.others.append(tunnel)
      }
    }
    return snap
  }
}
