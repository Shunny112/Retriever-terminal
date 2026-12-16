// 手元の git と GitHub を読む部分。いまは git・gh のコマンドを動かして読む。
// Mac App Store 版のように外のコマンドを動かせないときは、同じ約束（GitBackend・GitHubBackend）を満たす別の読み方に差し替える。
// どちらも読むだけで、リポジトリには何も書かない。
import Foundation

// MARK: - 約束

/// git status の結果。Node 版が `git status --porcelain=v1 -b` から取り出すものと同じ
public struct GitStatus: Sendable {
  public var branch: String        // 分からなければ "（不明）"
  public var upstream: String      // 無ければ ""
  public var ahead: Int
  public var behind: Int
  public var entries: [(xy: String, path: String)]  // xy は "M " "??" などの2文字、path はリポジトリからの相対
  public init(branch: String, upstream: String, ahead: Int, behind: Int, entries: [(xy: String, path: String)]) {
    self.branch = branch; self.upstream = upstream; self.ahead = ahead; self.behind = behind; self.entries = entries
  }
}

public protocol GitBackend: Sendable {
  func status(repo: String) async throws -> GitStatus
  /// HEAD との差の行数（ファイル → [追加, 削除]。バイナリは nil）。読めなければ空
  func numstat(repo: String) async -> [String: (Int?, Int?)]
  /// 最近のコミット（新しい順）。読めなければ空
  func log(repo: String, count: Int) async -> [Commit]
  /// git が無視するファイル（.gitignore に書かれたもの）だけを返す。paths は root からの相対
  func ignored(root: String, paths: [String]) async -> Set<String>
}

/// gh pr list --state merged の1件
public struct MergedPR: Sendable { public var n: Int; public var title: String; public var at: String; public var url: String }

public protocol GitHubBackend: Sendable {
  /// 開いている PR（最大30件）・マージ済みの PR（新しい順、最大300件）・既定ブランチの先頭のコミット
  func fetch(repo: String, branch: String) async throws -> (open: [PullRequest], merged: [MergedPR], head: HeadCommit)
}

// MARK: - git コマンドで読む

public struct ProcessGitBackend: GitBackend {
  public init() {}

  /// 名前が "..." で囲まれていたら外す（Node の unq と同じ）
  static func unq(_ p: String) -> String {
    guard p.count >= 2, p.hasPrefix("\""), p.hasSuffix("\"") else { return p }
    return Re.replace(String(p.dropFirst().dropLast()), "\\\\(.)", "$1")
  }

  /// porcelain v1 の出力を読む（ほかの読み方でも使えるよう、文字の解釈だけを分けておく）
  public static func parseStatus(_ text: String) -> GitStatus {
    var lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    let head = lines.isEmpty ? "" : lines.removeFirst()
    let m = Re.match(head, "^## (?:No commits yet on )?([^.\\s]+)(?:\\.\\.\\.(\\S+))?(?: \\[(.+)\\])?")
    let br = m?[3] ?? nil
    let ahead = br.flatMap { Re.match($0, "ahead (\\d+)")?[1] ?? nil }.flatMap { Int($0) } ?? 0
    let behind = br.flatMap { Re.match($0, "behind (\\d+)")?[1] ?? nil }.flatMap { Int($0) } ?? 0
    let entries = lines.map { l -> (xy: String, path: String) in
      let u = Array(l.utf16)
      let xy = String(decoding: u.prefix(2), as: UTF16.self)
      let rest = u.count > 3 ? String(decoding: u[3...], as: UTF16.self) : ""
      let last = rest.components(separatedBy: " -> ").last ?? rest
      return (xy, unq(last))
    }
    return GitStatus(branch: (m?[1] ?? nil) ?? "（不明）", upstream: (m?[2] ?? nil) ?? "", ahead: ahead, behind: behind, entries: entries)
  }

  public func status(repo: String) async throws -> GitStatus {
    let out = try await Exec.text("git", ["-C", repo, "-c", "core.quotePath=false", "status", "--porcelain=v1", "-b"], timeout: 10)
    return Self.parseStatus(out)
  }

  public func numstat(repo: String) async -> [String: (Int?, Int?)] {
    // diff.autoRefreshIndex=false: git diff が索引（.git/index）を書き直さないようにする（読むだけにする。数は同じ）
    guard let ns = try? await Exec.text("git", ["-C", repo, "-c", "core.quotePath=false", "-c", "diff.autoRefreshIndex=false", "diff", "--numstat", "--no-renames", "HEAD"], timeout: 10) else { return [:] }
    var num: [String: (Int?, Int?)] = [:]
    for l in ns.split(separator: "\n") {
      let parts = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard parts.count >= 1 else { continue }
      let a = parts[0], d = parts.count > 1 ? parts[1] : ""
      let p = parts.count > 2 ? parts[2...].joined(separator: "\t") : ""
      num[p] = (a == "-" ? nil : (Int(a) ?? 0), d == "-" ? nil : (Int(d) ?? 0))
    }
    return num
  }

  public func log(repo: String, count: Int) async -> [Commit] {
    guard let lg = try? await Exec.text("git", ["-C", repo, "log", "-\(count)", "--format=%h%x09%cI%x09%s"], timeout: 10) else { return [] }
    return lg.split(separator: "\n").map { l in
      let p = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      return Commit(sha: p[0], at: p.count > 1 ? p[1] : "", msg: p.count > 2 ? p[2...].joined(separator: "\t") : "")
    }
  }

  public func ignored(root: String, paths: [String]) async -> Set<String> {
    guard !paths.isEmpty else { return [] }
    let input = Data((paths.joined(separator: "\0") + "\0").utf8)
    guard let r = try? await Exec.run("git", ["-C", root, "check-ignore", "--stdin", "-z"], stdin: input, timeout: 10) else { return [] }
    return Set(String(decoding: r.out, as: UTF8.self).split(separator: "\0").map(String.init))
  }
}

// MARK: - gh コマンドで読む

public struct ProcessGitHubBackend: GitHubBackend {
  public init() {}

  /// CI の結果をひとことにする（Node の ciOf と同じ）
  public static func ciOf(_ rollup: [[String: Any]]) -> String {
    if rollup.isEmpty { return "なし" }
    let v = rollup.map { c -> String in
      for k in ["conclusion", "state", "status"] where jsTruthy(c[k]) { return jsString(c[k]).uppercased() }
      return ""
    }
    if v.contains(where: { ["FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED"].contains($0) }) { return "失敗あり" }
    if v.contains(where: { ["", "PENDING", "QUEUED", "IN_PROGRESS", "EXPECTED"].contains($0) }) { return "実行中" }
    return "成功"
  }

  private func gh(_ args: [String]) async throws -> Any {
    let out = try await Exec.text("gh", args, timeout: 30)
    do { return try JSONSerialization.jsonObject(with: Data(out.utf8), options: [.fragmentsAllowed]) }
    catch { throw CommandError(message: "gh の出力を読めませんでした") }
  }

  public func fetch(repo: String, branch: String) async throws -> (open: [PullRequest], merged: [MergedPR], head: HeadCommit) {
    let b = branch.addingPercentEncoding(withAllowedCharacters: .jsURIComponent) ?? branch
    async let o = gh(["pr", "list", "-R", repo, "--state", "open", "--limit", "30", "--json", "number,title,isDraft,headRefName,updatedAt,statusCheckRollup,url"])
    async let m = gh(["pr", "list", "-R", repo, "--state", "merged", "--limit", "300", "--json", "number,title,mergedAt,url"])
    async let h = gh(["api", "repos/\(repo)/commits/\(b)", "--jq", "{sha: .sha[0:7], msg: (.commit.message|split(\"\\n\")[0]), at: .commit.committer.date}"])
    let (open, merged, head) = try await (o, m, h)
    let openList = (open as? [[String: Any]] ?? []).map { p in
      PullRequest(n: (p["number"] as? Int) ?? 0, title: jsString(p["title"]), draft: (p["isDraft"] as? Bool) ?? false, branch: jsString(p["headRefName"]),
                  at: jsString(p["updatedAt"]), ci: Self.ciOf(p["statusCheckRollup"] as? [[String: Any]] ?? []), url: jsString(p["url"]))
    }
    let mergedList = (merged as? [[String: Any]] ?? []).map { p in
      MergedPR(n: (p["number"] as? Int) ?? 0, title: jsString(p["title"]), at: jsString(p["mergedAt"]), url: jsString(p["url"]))
    }
    let hd = head as? [String: Any] ?? [:]
    return (openList, mergedList, HeadCommit(at: jsString(hd["at"]), msg: jsString(hd["msg"]), sha: jsString(hd["sha"])))
  }
}

extension CharacterSet {
  /// encodeURIComponent が残す文字
  static let jsURIComponent: CharacterSet = {
    var s = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"))
    s.insert(charactersIn: "-_.!~*'()")
    return s
  }()
}
