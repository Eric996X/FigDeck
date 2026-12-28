import CryptoKit
import SwiftUI

struct PanelView: View {
  @ObservedObject var s: AppState
  let limit: CGFloat, resize: (CGFloat) -> Void
  @Environment(\.colorScheme) var scheme
  @Environment(\.accessibilityReduceTransparency) var opaque
  @Environment(\.accessibilityReduceMotion) var reduce
  var expanded: Bool { s.settings.ui.diagnosticsExpanded }
  var denied: Bool { s.status.values.contains(.denied) || s.subnet == .denied }
  var proxied: Bool { !s.net.others.isEmpty }
  // 5 行指标 110 + 分隔线 9 + 脚注 18 + 底边距 10，另加设备行、代理提醒与权限提示
  var detail: CGFloat {
    expanded
      ? 147 + CGFloat(min(6, s.devices.count)) * 20 + (proxied ? 18 : 0) + (denied ? 36 : 0) : 0
  }
  var manual: String { s.settings.networkMode == "auto" ? "" : "（手动）" }
  var status: String {
    let place = (s.location == .lan ? "办公室直连" : "外网") + manual
    if !s.usable { return place + " · Tailscale 未连接" }
    if s.first { return "正在检测设备…" }
    if s.unzoned { return "\(s.count) 在线" }
    return place + (s.location == .lan || !s.connected ? "" : " · Tailscale 已连接") + " · \(s.count) 在线"
  }
  var rule: some View { Color(nsColor: .separatorColor).frame(height: 1) }
  var body: some View {
    VStack(spacing: 0) {
      top
      if let warning = s.warning {
        HStack {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          Text(warning).lineLimit(1).help(warning)
          Spacer()
          Button("查看文件") { NSWorkspace.shared.open(s.store.root) }.fixedSize()
        }.fillRow(32).background(Color.yellow.opacity(0.1))
      }
      rule
      list
      rule
      Button {
        s.quick { $0.ui.diagnosticsExpanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0)).animation(
            reduce ? nil : .easeOut(duration: 0.15), value: expanded)
          Text("网络诊断")
          Spacer()
          Text(subnetText).foregroundStyle(.secondary)
        }.fillRow(32)
      }.buttonStyle(DeckStyle(flat: true))
      if expanded { diagnostics.frame(height: detail) }
      rule
      footer
    }.font(small).frame(width: 420).fixedSize(horizontal: false, vertical: true)
      .background(opaque ? Color(nsColor: .windowBackgroundColor) : .clear)
      .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(
          Color.primary.opacity(scheme == .dark ? 0.14 : 0.1), lineWidth: 0.5)
      )
      .background(
        GeometryReader { g in Color.clear.preference(key: PanelHeight.self, value: g.size.height) }
      )
      .onPreferenceChange(PanelHeight.self, perform: resize)
      .overlay(alignment: .bottom) {
        if let t = s.toast {
          Feedback(s: s, t: t).id(t.id).padding(.horizontal, 12).padding(.bottom, 44).transition(
            .opacity.combined(with: .offset(y: 4)))
        }
      }.animation(reduce ? nil : .easeOut(duration: 0.18), value: s.toast?.id)
  }
  var subnetText: String {
    if !s.usable { return "Tailscale 未连接" }
    guard let r = s.subnet else { return "检测中" }
    let name = s.unzoned ? "探测目标" : s.location == .lan ? "办公室网段" : "子网路由"
    return name + (r.online ? "正常" : "不通")
  }
  var top: some View {
    HStack(spacing: 4) {
      VStack(alignment: .leading, spacing: 2) {
        Text("FigDeck").font(heading)
        HStack(spacing: 4) {
          if !s.usable {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          } else {
            Circle().fill(.green).frame(width: 6, height: 6)
          }
          Text(status).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      Spacer()
      Menu {
        Picker(
          "排序",
          selection: Binding(
            get: { s.settings.sortMode }, set: { value in s.quick { $0.sortMode = value } })
        ) {
          Text("默认顺序（置顶优先）").tag(SortMode.standard)
          Text("最近使用优先（置顶优先）").tag(SortMode.recent)
        }.pickerStyle(.inline)
      } label: {
        Image(systemName: "arrow.up.arrow.down").frame(width: 28, height: 28)
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 28).hint("设备排序")
      if s.probing {
        ProgressView().controlSize(.small).frame(width: 28, height: 28)
      } else {
        IconButton("arrow.clockwise", "刷新", 28) { s.refresh() }
      }
      Button {
        s.owner?.edit()
      } label: {
        Label("添加", systemImage: "plus").padding(.horizontal, 10).frame(height: 26)
      }.buttonStyle(DeckStyle(accent: true)).hint("添加设备")
    }.fillRow(52)
  }
  var cards: some View {
    VStack(spacing: 6) {
      if s.devices.isEmpty {
        Image(systemName: "rectangle.stack.badge.plus").font(.system(size: 24))
        Text("还没有设备")
        Button("添加设备") { s.owner?.edit() }
      }
      ForEach(s.order, id: \.self) { id in
        if let d = s.devices.first(where: { $0.id == id }) { Card(s: s, d: d) }
      }
    }.padding(.vertical, 8).frame(width: 420)
  }
  @ViewBuilder var list: some View {
    let height = min(466, limit - 123 - detail - (s.warning == nil ? 0 : 32))
    if CGFloat(s.devices.count * 76 + 10) > height {
      ScrollView { cards }.frame(height: max(72, height))
    } else {
      cards
    }
  }
  func metric(_ name: String, _ value: String, _ time: String = "", _ h: CGFloat = 22) -> some View
  {
    HStack(spacing: 6) {
      Text(name).frame(width: 92, alignment: .leading)
      Text(value).font(mono).textSelection(.enabled).help(value)
      Spacer()
      Text(time).font(mono).textSelection(.enabled).fixedSize()
    }.lineLimit(1).frame(height: h)
  }
  var rows: some View {
    VStack(spacing: 0) {
      ForEach(s.devices) { d in
        let route = s.route(d)
        if case .hit(let p, let ms) = s.status[d.id] {
          metric(
            d.name, "\(route.label) · :\(p)",
            LatencyStat.text(
              samples: s.samples[d.id] ?? [], latest: ms, route: route, hasOtherTunnel: proxied), 20)
        } else {
          metric(d.name, d.configured ? route.label : "—", s.label(d), 20)
        }
      }
    }
  }
  var diagnostics: some View {
    let target = s.settings.subnetProbe
    let others = s.net.others.map { $0.name + " · " + $0.ip }.joined(separator: "，")
    let local = s.net.physical.map { $0.name + " · " + $0.ip }.joined(separator: "，")
    let place = s.unzoned ? "未设置办公室网段" : (s.location == .lan ? "办公室局域网" : "外网")
      + (s.settings.networkMode == "auto" ? "（自动）" : "（手动）")
    return VStack(spacing: 0) {
      if denied { Text("本地网络权限未开启，请到系统设置 › 隐私与安全性 › 本地网络中允许 FigDeck。").frame(height: 36) }
      metric("当前位置", place)
      metric("本机内网 IP", local.isEmpty ? "无" : local)
      metric("Tailscale", s.net.tailscale.map { $0.name + " · " + $0.ip } ?? "未连接")
      if others.isEmpty {
        metric("其他隧道", "无").foregroundStyle(.secondary)
      } else {
        metric("其他隧道", others).foregroundStyle(.secondary)
          .help("另有网络隧道 \(others)，若设备连不上可先检查它。")
        Text("检测到代理类虚拟网卡，延时读数和远程流畅度可能受影响").foregroundStyle(.orange).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading).frame(height: 18)
      }
      metric(target.name, "\(target.host):\(target.port)", s.subnet?.timing ?? "检测中")
      rule.padding(.vertical, 4)
      if s.devices.count > 6 { ScrollView { rows }.frame(height: 120) } else { rows }
      Text("延时为连接握手耗时，远程画面体感会叠加视频编解码耗时").foregroundStyle(.secondary).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 18)
    }.padding(.horizontal, 12).padding(.bottom, 10)
  }
  var footer: some View {
    HStack(spacing: 8) {
      Button {
        s.owner?.settings()
      } label: {
        Label("设置", systemImage: "gearshape").frame(height: 24)
      }
      Button {
        s.reload()
      } label: {
        Label("重载配置", systemImage: "arrow.triangle.2.circlepath").frame(height: 24)
      }
      Spacer()
      if let date = s.last {
        Text(date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second()) + " 更新")
          .monospacedDigit().foregroundStyle(.secondary)
      }
      Spacer()
      Button {
        NSApp.terminate(nil)
      } label: {
        Label("退出", systemImage: "power").frame(height: 24)
      }
    }.buttonStyle(DeckStyle(flat: true)).fillRow(36)
  }
}

@MainActor private final class CardModel: ObservableObject {
  @Published var hover = false
  @Published var confirm = false
}

struct Card: View {
  @ObservedObject var s: AppState
  let d: Device
  @StateObject private var model = CardModel()
  @Environment(\.colorScheme) var scheme
  @Environment(\.accessibilityReduceMotion) var reduce
  var result: ProbeResult? { s.status[d.id] }
  var address: String { s.host(d) }
  var pin: String { d.isPinned ? "取消置顶" : "置顶" }
  static func wakeAction(_ id: String) -> DeviceAction {
    let bytes = SHA256.hash(data: Data(("wol:" + id).utf8))
    return DeviceAction(id: NSUUID(uuidBytes: Array(bytes.prefix(16))) as UUID,
      title: "唤醒", type: "wol", value: "")
  }
  static func split(_ items: [DeviceAction]) -> (outer: [DeviceAction], danger: [DeviceAction]) {
    (items.filter { !$0.needsConfirm }, items.filter(\.needsConfirm))
  }
  var actions: [DeviceAction] {
    var items = d.actions.filter { $0.kind != .wol }
    if result == .miss, d.mac.flatMap(Validator.mac) != nil {
      items.insert(
        d.actions.first { $0.kind == .wol } ?? Self.wakeAction(d.id),
        at: 0)
    }
    return items
  }
  @ViewBuilder var menu: some View {
    Button("编辑") { s.owner?.edit(d) }
    Button(pin) { s.modify(d) }
    Button("复制地址") { s.perform(DeviceAction(title: "复制地址", type: "copy", value: ""), d) }
    let danger = Self.split(actions).danger
    if !danger.isEmpty {
      Section("需确认的操作") {
        ForEach(danger) { a in
          Button(role: .destructive) { s.perform(a, d) } label: {
            Label(a.title + "…", systemImage: a.icon)
          }.disabled(a.kind == nil || s.busy.contains(s.key(a, d)))
        }
      }
    }
    Divider()
    Button("删除设备", role: .destructive) { model.confirm = true }
  }
  var body: some View {
    let dark = scheme == .dark
    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    ZStack {
      shape.fill(
        Color.primary.opacity(
          d.configured ? (model.hover ? (dark ? 0.1 : 0.07) : (dark ? 0.06 : 0.04)) : 0)
      )
      .contentShape(shape).onTapGesture { if !d.configured && !model.confirm { s.owner?.edit(d) } }
      shape.strokeBorder(
        Color.primary.opacity(d.configured ? (dark ? 0.08 : 0.06) : 0.17),
        style: StrokeStyle(lineWidth: d.configured ? 0.5 : 1, dash: d.configured ? [] : [4, 3])
      ).allowsHitTesting(false)
      if model.confirm {
        HStack {
          Text("删除「\(d.name)」？").lineLimit(1)
          Spacer()
          Button("取消") { model.confirm = false }
          Button("删除", role: .destructive) {
            model.confirm = false
            s.modify(d, delete: true)
          }.foregroundStyle(.red)
        }.padding(.horizontal, 12).task {
          try? await Task.sleep(for: .seconds(5))
          if !Task.isCancelled { model.confirm = false }
        }
      } else {
        VStack(spacing: 6) {
          title
          bottom
        }.padding(.horizontal, 12)
      }
    }.frame(width: 396, height: 70).contextMenu { menu }.help(d.note)
      .onHover { model.hover = $0 }.animation(reduce ? nil : .easeOut(duration: 0.12), value: model.hover)
      .accessibilityElement(children: .contain).accessibilityLabel(
        "\(d.name)，\(s.label(d))，\(address)")
  }
  @ViewBuilder var light: some View {
    if !d.configured {
      Image(systemName: "circle.dashed").foregroundColor(tertiary)
    } else if result == nil {
      Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
    } else if result?.online == true {
      Circle().fill(.green).frame(width: 8, height: 8)
    } else if result == .denied {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
    } else {
      Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
    }
  }
  var title: some View {
    HStack(spacing: 6) {
      light.font(.system(size: 12)).frame(width: 16, height: 16).padding(.trailing, 2)
      Text(d.name).font(heading).foregroundColor(d.configured ? .primary : .secondary)
        .layoutPriority(1)
      if d.isPinned {
        Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.secondary)
      }
      Text(d.role).foregroundStyle(.secondary)
      Spacer(minLength: 0)
      ZStack(alignment: .trailing) {
        Text(s.label(d)).font(mono.weight(.medium)).foregroundStyle(.secondary).opacity(
          model.hover ? 0 : 1)
        HStack(spacing: 2) {
            IconButton(d.isPinned ? "pin.slash" : "pin", pin) { s.modify(d) }
            IconButton("pencil", "编辑") { s.owner?.edit(d) }
            Menu {
              menu
            } label: {
              Image(systemName: "ellipsis").frame(width: 20, height: 20)
            }.menuIndicator(.hidden).menuStyle(.borderlessButton).frame(width: 20).hint("设备选项")
        }.opacity(model.hover ? 1 : 0).allowsHitTesting(model.hover)
      }.frame(minWidth: 64, alignment: .trailing).fixedSize().layoutPriority(2)
    }.lineLimit(1).frame(height: 20)
  }
  func action(_ a: DeviceAction) -> some View {
    let running = s.busy.contains(s.key(a, d))
    let dim =
      (a.kind == .adb && address.isEmpty) || address.isEmpty && a.value.isEmpty
      && (a.kind == .rdp || a.kind == .copy || (a.kind == .rustdesk && (d.rdid ?? "").isEmpty))
    return Button {
      s.perform(a, d)
    } label: {
      HStack(spacing: 4) {
        if running {
          ProgressView().controlSize(.mini).frame(width: 10)
        } else {
          Image(systemName: a.icon).font(.system(size: 10)).frame(width: 10)
        }
        Text(a.title).lineLimit(1).frame(maxWidth: 54)
      }.padding(.horizontal, 8).frame(height: 24)
    }.buttonStyle(DeckStyle(accent: a.kind == .wol)).disabled(running || a.kind == nil).opacity(
      dim || a.kind == nil ? 0.45 : 1
    ).hint(a.tip)
  }
  var bottom: some View {
    let items = Self.split(actions).outer
    let chip = !d.lan.isEmpty
    let overflow = items.count > (chip ? 2 : 3)
    return HStack(spacing: 4) {
      Text(address.isEmpty ? "IP 待补" : address).font(mono).foregroundColor(
        address.isEmpty ? tertiary : .secondary
      ).truncationMode(.middle).lineLimit(1).frame(minWidth: 60, alignment: .leading).help(address)
      if chip {
        Text(s.route(d).label).font(.system(size: 9)).foregroundStyle(.secondary)
          .padding(.horizontal, 5).padding(.vertical, 1)
          .background(Color.primary.opacity(0.07), in: Capsule()).fixedSize()
      }
      Spacer(minLength: 0)
      ForEach(items.prefix(overflow ? 2 : 3)) { a in action(a).fixedSize().layoutPriority(1)
      }
      if overflow {
        Menu {
          ForEach(items.dropFirst(2)) { a in
            Button(a.title) { s.perform(a, d) }.disabled(
              a.kind == nil || s.busy.contains(s.key(a, d))
            ).help(a.tip)
          }
        } label: {
          Image(systemName: "ellipsis.circle").frame(width: 24, height: 24)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24).hint("更多动作")
      }
    }.padding(.leading, 24).frame(height: 24)
  }
}
struct Feedback: View {
  @ObservedObject var s: AppState
  let t: Toast
  var body: some View {
    HStack(spacing: 6) {
      Image(
        systemName: t.level == .success
          ? "checkmark.circle.fill"
          : t.level == .warning ? "exclamationmark.triangle.fill" : "xmark.octagon.fill"
      ).foregroundColor(t.level == .success ? .green : t.level == .warning ? .orange : .red)
      Text(t.text).lineLimit(2).help(t.text)
      Spacer(minLength: 0)
      switch t.follow {
      case .settings:
        Button("去设置") {
          s.toast = nil
          s.owner?.settings()
        }
      case .edit(let id, let field):
        Button("去填写") {
          s.toast = nil
          s.owner?.edit(s.devices.first { $0.id == id }, field: field)
        }
      case .copy(let str): Button("复制命令") { s.show(ActionRunner.copy(str)) }
      case nil: EmptyView()
      }
      IconButton("xmark", "关闭提示") { s.toast = nil }
    }.font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 6)
      .frame(minHeight: 34)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9)).overlay(
        RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.15), lineWidth: 0.5)
      ).shadow(color: .black.opacity(0.12), radius: 4, y: 2).onHover { s.timer($0) }
  }
}
