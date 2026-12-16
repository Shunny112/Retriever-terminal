// 外のコマンド（git・gh）を動かす。シェルは通さず、引数をそのまま渡す。
// Finder から開いたアプリは PATH が短いので、いつもの場所（/usr/bin・/opt/homebrew/bin・/usr/local/bin）も探す。
import Foundation

public struct CommandError: Error, CustomStringConvertible, Sendable {
  public let message: String
  public var description: String { message }
}

enum Exec {
  /// 探す場所：その人の PATH、そのあとにいつもの場所
  static let searchDirs: [String] = {
    var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    for d in ["/usr/bin", "/opt/homebrew/bin", "/usr/local/bin", "/bin"] where !dirs.contains(d) { dirs.append(d) }
    return dirs
  }()

  nonisolated(unsafe) private static var found: [String: String] = [:]
  private static let lock = NSLock()

  /// コマンドの場所（見つからなければ nil）。一度見つけたら覚えておく
  static func which(_ name: String) -> String? {
    lock.lock(); defer { lock.unlock() }
    if let p = found[name] { return p }
    for d in searchDirs where !d.isEmpty {
      let p = d + "/" + name
      if FileManager.default.isExecutableFile(atPath: p) { found[name] = p; return p }
    }
    return nil
  }

  /// 子プロセスに渡す環境。PATH にいつもの場所を足す。git には索引を書き換えさせない（読むだけにする）
  static let env: [String: String] = {
    var e = ProcessInfo.processInfo.environment
    e["PATH"] = searchDirs.joined(separator: ":")
    e["GIT_OPTIONAL_LOCKS"] = "0"
    e["GIT_TERMINAL_PROMPT"] = "0"
    e["GH_PROMPT_DISABLED"] = "1"
    e["NO_COLOR"] = "1"
    return e
  }()

  struct Result { var out: Data; var err: Data; var status: Int32; var timedOut: Bool }

  private final class Box: @unchecked Sendable { var out = Data(); var err = Data(); var timedOut = false }

  /// コマンドを動かして、終わるまで待つ（待つあいだ呼び出し側のスレッドは止めない）。
  /// 出力が maxBytes を超えたら、そこまでで切る（Node の maxBuffer の代わり）。
  static func run(_ name: String, _ args: [String], cwd: String? = nil, stdin: Data? = nil, timeout: TimeInterval = 30, maxBytes: Int = 8 << 20) async throws -> Result {
    guard let exe = which(name) else { throw CommandError(message: "spawn \(name) ENOENT") }
    return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Result, Error>) in
      DispatchQueue.global(qos: .utility).async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = env
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let outPipe = Pipe(), errPipe = Pipe(), inPipe = stdin != nil ? Pipe() : nil
        p.standardOutput = outPipe; p.standardError = errPipe
        p.standardInput = inPipe ?? FileHandle.nullDevice
        let box = Box(), g = DispatchGroup()
        do { try p.run() } catch { cont.resume(throwing: CommandError(message: "spawn \(name) \(error.localizedDescription)")); return }
        g.enter()
        DispatchQueue.global(qos: .utility).async {
          let h = outPipe.fileHandleForReading
          while true {
            let d = h.availableData
            if d.isEmpty { break }
            if box.out.count < maxBytes { box.out.append(d.prefix(maxBytes - box.out.count)) }
          }
          g.leave()
        }
        g.enter()
        DispatchQueue.global(qos: .utility).async {
          let d = errPipe.fileHandleForReading.readDataToEndOfFile()
          box.err = d.prefix(64 << 10)
          g.leave()
        }
        if let inPipe, let stdin {
          DispatchQueue.global(qos: .utility).async {
            try? inPipe.fileHandleForWriting.write(contentsOf: stdin)
            try? inPipe.fileHandleForWriting.close()
          }
        }
        let killer = DispatchWorkItem { if p.isRunning { box.timedOut = true; p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        p.waitUntilExit()
        killer.cancel()
        g.wait()
        cont.resume(returning: Result(out: box.out, err: box.err, status: p.terminationStatus, timedOut: box.timedOut))
      }
    }
  }

  /// 成功したら標準出力を文字で返す。失敗したら、エラー出力の1行目を理由にする（Node の run() と同じ）
  static func text(_ name: String, _ args: [String], timeout: TimeInterval = 30, stdin: Data? = nil) async throws -> String {
    let r = try await run(name, args, stdin: stdin, timeout: timeout)
    if r.status != 0 || r.timedOut {
      let e = String(decoding: r.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      let first = e.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
      throw CommandError(message: first.isEmpty ? "Command failed: \(([name] + args).joined(separator: " "))" : first)
    }
    return String(decoding: r.out, as: UTF8.self)
  }
}
