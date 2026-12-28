import Foundation
import Combine

enum Updates {
  static var repository: String? {
    let source = Bundle.main.object(forInfoDictionaryKey: "FigDeckSourceDir") as? String
    let fm = FileManager.default
    let fallback = fm.homeDirectoryForCurrentUser.appendingPathComponent("FigDeck").path
    return [source, fallback].compactMap { $0 }.first {
      $0.hasPrefix("/") && fm.fileExists(atPath: $0 + "/.git")
        && fm.isExecutableFile(atPath: $0 + "/update.sh")
    }
  }

  static func check(_ directory: String) async throws -> (message: String, available: Bool) {
    func git(_ args: String..., failure: String = "无法读取版本，请检查仓库和上游分支。") async throws -> String {
      let result = await ProcessRunner.run(
        "/usr/bin/env", ["GIT_TERMINAL_PROMPT=0", "/usr/bin/git", "-C", directory] + args, timeout: 45)
      if result.timedOut { throw Problem("检查更新超时，请稍后再试。") }
      guard result.code == 0 else { throw Problem(failure) }
      return result.out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    _ = try await git("fetch", "--quiet", failure: "拉取失败，请检查网络或在终端确认 Git 访问权限。")
    let head = try await git("rev-parse", "--short", "HEAD")
    let running = Bundle.main.object(forInfoDictionaryKey: "FigDeckCommit") as? String
    let counts = try await git("rev-list", "--left-right", "--count", "HEAD...@{u}")
      .split(whereSeparator: \.isWhitespace)
    guard counts.count == 2, let ahead = Int(counts[0]), let behind = Int(counts[1]) else {
      throw Problem("无法比较版本。")
    }
    if behind == 0 {
      if let running, running == head {
        return ("当前已是最新版本（\(head)）", false)
      }
      let current = running.map { "当前运行 \($0)" } ?? "当前为旧版"
      return ("本地代码已是 \(head)（\(current)），可立即重新安装并重启", true)
    }
    let subject = try await git("log", "-1", "--format=%s", "@{u}")
    let summary = "落后 \(behind) 个提交，最新提交：\(subject)"
    if ahead > 0 { return (summary + "。分支已分叉，请在终端处理。", false) }
    return (summary, true)
  }

  // 独立标准流，避免应用退出时关闭管道中断安装。
  static func install(_ directory: String) async throws -> String {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("FigDeck-\(UUID()).log")
    try Data().write(to: log, options: .withoutOverwriting)
    let output = try FileHandle(forWritingTo: log)
    defer { try? output.close() }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
    process.arguments = ["/bin/bash", directory + "/update.sh", "--force"]
    process.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0"]) { _, new in new }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = output
    return try await withCheckedThrowingContinuation { continuation in
      process.terminationHandler = { child in
        if child.terminationStatus == 0 {
          continuation.resume(returning: "更新完成")
        } else {
          let lines = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n")
          let reason = lines?.last(where: { $0.hasPrefix("❌") }).map(String.init) ?? "更新失败"
          continuation.resume(returning: "\(reason)\n日志：\(log.path)")
        }
      }
      do { try process.run() } catch { continuation.resume(throwing: error) }
    }
  }
}

@MainActor final class UpdateModel: ObservableObject {
  let directory = Updates.repository
  @Published var message = ""
  @Published var available = false
  @Published var busy = false

  func run(install: Bool) {
    guard let directory, !busy else { return }
    busy = true
    available = false
    message = install ? "正在更新，完成后将自动重启…" : "正在检查更新…"
    Task {
      defer { busy = false }
      do {
        if install {
          message = try await Updates.install(directory)
        } else {
          (message, available) = try await Updates.check(directory)
        }
      } catch { message = error.localizedDescription }
    }
  }
}
