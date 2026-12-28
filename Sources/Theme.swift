import SwiftUI

let mono = Font.system(size: 10.5, design: .monospaced)
let heading = Font.system(size: 13, weight: .semibold)
let small = Font.system(size: 11)
let tertiary = Color(nsColor: .tertiaryLabelColor)
extension View {
  func hint(_ text: String) -> some View { help(text).accessibilityLabel(text) }
  func fillRow(_ height: CGFloat) -> some View {
    frame(maxWidth: .infinity).frame(height: height).padding(.horizontal, 12).contentShape(
      Rectangle())
  }
}
struct DeckStyle: ButtonStyle {
  var accent = false, flat = false
  func makeBody(configuration: Configuration) -> some View {
    StyledLabel(c: configuration, accent: accent, flat: flat)
  }

  @MainActor private final class HoverModel: ObservableObject {
    @Published var hover = false
  }

  private struct StyledLabel: View {
    let c: ButtonStyleConfiguration
    let accent: Bool, flat: Bool
    @StateObject private var model = HoverModel()
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
      let dark = scheme == .dark
      let opacity =
        c.isPressed
        ? (dark ? 0.18 : 0.14)
        : model.hover ? (dark ? 0.14 : 0.1) : flat ? 0 : accent ? 0.14 : (dark ? 0.09 : 0.06)
      c.label.font(small.weight(.medium)).foregroundColor(
        accent ? .accentColor : flat && !model.hover ? .secondary : .primary
      )
      .background(
        (accent ? Color.accentColor : Color.primary).opacity(opacity),
        in: RoundedRectangle(cornerRadius: 7)
      )
      .contentShape(Rectangle()).onHover { model.hover = $0 }.animation(
        reduce ? nil : .easeOut(duration: 0.12), value: model.hover)
    }
  }
}
struct IconButton: View {
  let icon: String, title: String, size: CGFloat, action: () -> Void
  init(_ icon: String, _ title: String, _ size: CGFloat = 20, _ action: @escaping () -> Void) {
    self.icon = icon
    self.title = title
    self.size = size
    self.action = action
  }
  var body: some View {
    Button(action: action) { Image(systemName: icon).frame(width: size, height: size) }.buttonStyle(
      DeckStyle(flat: true)
    ).hint(title)
  }
}
extension DeviceAction {
  var icon: String {
    switch kind {
    case .adb:
      return ["screen": "tv", "home": "house", "reboot": "arrow.clockwise.circle"][value] ?? "tv"
    case .cmd: return "terminal"
    case .rdp: return "desktopcomputer"
    case .rustdesk: return "rectangle.connected.to.line.below"
    case .copy: return "doc.on.doc"
    case .wol: return "power"
    case nil: return "questionmark.circle"
    case .url:
      return ["ssh": "terminal", "vnc": "display", "smb": "folder"][
        URL(string: value)?.scheme ?? ""] ?? "globe"
    }
  }
  var tip: String {
    if kind == .adb { return Adb.label(value) }
    return kind == nil ? "不支持的动作类型：" + type : title + (value.isEmpty ? "" : " · " + value)
  }
}
struct PanelHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = max(value, nextValue())
  }
}
