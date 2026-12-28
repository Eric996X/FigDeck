import Foundation

/// 连接前把画质偏好合并进 RustDesk 的 peer 配置，其余内容（含已存密码）逐字保留。
enum RustDeskProfile {
  typealias Pair = (String, String)

  static var directory: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Preferences/com.carriez.RustDesk/peers", isDirectory: true)
  }

  static func fileName(_ id: String) throws -> String {
    guard id.contains(where: "<>:/\\|?*".contains) else { return id + ".toml" }
    let encoded = Data(id.utf8).base64EncodedString()
    guard !encoded.contains("/") else { throw Problem("无法生成 RustDesk 配置文件名") }
    return "base64_" + encoded + ".toml"
  }

  static func apply(target: String, route: Route, quality: String, directory: URL) throws {
    let file = directory.appendingPathComponent(try fileName(target))
    var text: String?
    var info = stat()
    if lstat(file.path, &info) == 0 {
      guard info.st_mode & S_IFMT == S_IFREG else { throw Problem("RustDesk 配置不是普通文件") }
      guard info.st_size <= 1_048_576 else { throw Problem("RustDesk 配置过大") }
      guard let value = String(data: try Data(contentsOf: file), encoding: .utf8) else {
        throw Problem("RustDesk 配置不是 UTF-8 文本")
      }
      text = value
    } else if errno != ENOENT {
      throw Problem("无法读取 RustDesk 配置")
    }
    let lan = route == .lan
    let output = try merge(
      text,
      top: [("image_quality", lan ? "best" : (quality == "low" ? "low" : "balanced"))],
      options: [("codec-preference", "h265"), ("custom-fps", lan ? "60" : "30")])
    if let text, Data(text.utf8) == Data(output.utf8) { return }
    try replace(file, with: Data(output.utf8))
  }

  /// 同目录以 0600 建临时文件，再 rename(2) 覆盖。
  private static func replace(_ file: URL, with data: Data) throws {
    let folder = file.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let temp = folder.appendingPathComponent(".figdeck-" + UUID().uuidString)
    let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw Problem("无法写入 RustDesk 配置") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    do {
      guard fchmod(fd, 0o600) == 0 else { throw Problem("无法设置 RustDesk 配置权限") }
      try handle.write(contentsOf: data)
      try handle.close()
      guard rename(temp.path, file.path) == 0 else { throw Problem("无法替换 RustDesk 配置") }
    } catch {
      unlink(temp.path)
      throw error
    }
  }

  private struct Line {
    var body: String
    var end: String  // "\r\n"、"\n" 或 ""（末行无换行）
    var header = false
    var key: String?
  }

  /// 跨行状态：多行字符串与多行数组。
  private struct Scanner {
    var quote: Character?
    var depth = 0
    var open: Bool { quote != nil || depth > 0 }

    mutating func scan(_ line: String) throws {
      let c = Array(line)
      var i = 0
      func triple(_ q: Character) -> Bool {
        i + 2 < c.count && c[i] == q && c[i + 1] == q && c[i + 2] == q
      }
      while i < c.count {
        if let q = quote {
          if q == "\"" && c[i] == "\\" {
            i += 2
          } else if triple(q) {
            i += 3
            while i < c.count && c[i] == q { i += 1 }  // 结束符前允许紧邻引号
            quote = nil
          } else {
            i += 1
          }
          continue
        }
        switch c[i] {
        case "#": return
        case "\"", "'":
          let q = c[i]
          if triple(q) {
            quote = q
            i += 3
            continue
          }
          i += 1
          while i < c.count && c[i] != q { i += q == "\"" && c[i] == "\\" ? 2 : 1 }
          guard i < c.count else { throw Problem("RustDesk 配置引号未闭合") }
        case "[": depth += 1
        case "]":
          depth -= 1
          guard depth >= 0 else { throw Problem("RustDesk 配置括号不匹配") }
        default: break
        }
        i += 1
      }
    }
  }

  private static let optionsHeader = "\\s*\\[\\s*(?:options|\"options\"|'options')\\s*\\]\\s*(?:#.*)?"

  /// 行首键名：返回归一化的名字，以及后面是否为点号写法。
  private static func key(_ body: String) -> (name: String, dotted: Bool)? {
    var rest = Substring(body).drop(while: \.isWhitespace)
    let name: Substring
    if let q = rest.first, q == "\"" || q == "'" {
      rest = rest.dropFirst()
      guard let end = rest.firstIndex(of: q) else { return nil }
      name = rest[..<end]
      rest = rest[rest.index(after: end)...]
    } else {
      name = rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
      guard !name.isEmpty else { return nil }
      rest = rest.dropFirst(name.count)
    }
    rest = rest.drop(while: \.isWhitespace)
    guard rest.first == "=" || rest.first == "." else { return nil }
    return (String(name), rest.first == ".")
  }

  private static func parse(_ text: String, targets: (top: Set<String>, options: Set<String>)) throws
    -> [Line]
  {
    // 按标量切分："\r\n" 在 Character 层面是一个整体
    let raw = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
    var lines = [Line]()
    var scanner = Scanner()
    var seenHeader = false
    var inOptions = false
    for (i, part) in raw.enumerated() {
      let last = i == raw.count - 1
      if last && part.isEmpty { break }
      var scalars = part
      var end = last ? "" : "\n"
      if !last && scalars.last == "\r" {
        scalars = scalars.dropLast()
        end = "\r\n"
      }
      var line = Line(body: String(String.UnicodeScalarView(scalars)), end: end)
      if !scanner.open && line.body.drop(while: \.isWhitespace).first == "[" {
        line.header = true
        seenHeader = true
        inOptions = line.body.matches(optionsHeader)
        if line.body.matches("\\s*\\[\\[\\s*[\"']?options[\"']?\\s*\\]\\].*") {
          throw Problem("RustDesk 配置的 options 写法不支持")
        }
      } else {
        let found = scanner.open ? nil : key(line.body)
        try scanner.scan(line.body)
        if let found {
          if !seenHeader && found.name == "options" {
            throw Problem("RustDesk 配置的 options 写法不支持")
          }
          let wanted = !seenHeader ? targets.top : inOptions ? targets.options : []
          if !found.dotted && wanted.contains(found.name) {
            guard !scanner.open else { throw Problem("RustDesk 配置的目标项跨多行") }
            line.key = found.name
          }
        }
      }
      lines.append(line)
    }
    guard !scanner.open else { throw Problem("RustDesk 配置内容未闭合") }
    return lines
  }

  static func merge(_ text: String?, top: [Pair], options: [Pair]) throws -> String {
    let topLine = { (p: Pair) in "\(p.0) = '\(p.1)'" }
    let optionLine = { (p: Pair) in "'\(p.0)' = '\(p.1)'" }
    guard let text else {
      var out = top.map(topLine) + ["view_style = 'shrink'", "", "[options]"]
      out += options.map(optionLine)
      return out.joined(separator: "\n") + "\n"
    }
    var values = [String: String]()
    for p in top { values[p.0] = topLine(p) }
    for p in options { values[p.0] = optionLine(p) }

    var lines = [Line]()
    var found = Set<String>()
    for var line in try parse(text, targets: (Set(top.map(\.0)), Set(options.map(\.0)))) {
      if let k = line.key {
        if found.insert(k).inserted {
          line.body = values[k]!
        } else {
          if line.end.isEmpty, !lines.isEmpty { lines[lines.count - 1].end = "" }
          continue
        }
      }
      lines.append(line)
    }
    let eol = text.unicodeScalars.contains("\r") ? "\r\n" : "\n"

    func insert(_ bodies: [String], at index: Int) {
      var added = bodies.map { Line(body: $0, end: eol) }
      if index > 0 && lines[index - 1].end.isEmpty {
        lines[index - 1].end = eol
        added[added.count - 1].end = ""
      }
      lines.insert(contentsOf: added, at: index)
    }
    /// 区段内最后一个非空行之后。
    func tail(_ start: Int, _ limit: Int) -> Int {
      var i = limit
      while i > start && lines[i - 1].body.clean.isEmpty { i -= 1 }
      return i
    }

    let missingTop = top.filter { !found.contains($0.0) }.map(topLine)
    if !missingTop.isEmpty {
      let first = lines.firstIndex(where: \.header) ?? lines.count
      insert(missingTop, at: tail(0, first))
    }
    let missing = options.filter { !found.contains($0.0) }.map(optionLine)
    if !missing.isEmpty {
      if let header = lines.firstIndex(where: { $0.header && $0.body.matches(optionsHeader) }) {
        let next = lines[(header + 1)...].firstIndex(where: \.header) ?? lines.count
        insert(missing, at: tail(header + 1, next))
      } else {
        let gap = lines.last.map { !$0.body.clean.isEmpty } == true
        insert((gap ? [""] : []) + ["[options]"] + missing, at: lines.count)
      }
    }
    return lines.map { $0.body + $0.end }.joined()
  }
}
