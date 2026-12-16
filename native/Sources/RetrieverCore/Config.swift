// プロジェクトの設定（.dev-status/config.json）を読む。決め方・はじめの値は Node 版の server.mjs と同じ。
// 設定ファイルが無いときは、Node 版の detect.mjs と同じやり方で中身を見て下書きを作る。
import Foundation

struct SiteConf: Sendable { var key: String; var name: String; var url: String; var health: Bool; var expectAccess: Bool }
struct RepoConf: Sendable { var key: String; var name: String; var repo: String; var path: String; var branch: String }
struct PinConf: Sendable { var i: Int; var file: String; var dir: String; var name: String; var title: String }

struct EngineConfig: Sendable {
  var title: String
  var sites: [SiteConf]
  var repos: [RepoConf]
  var docsDir: String
  var categories: [String: String]
  var pins: [PinConf]
  var iv: (sites: Double, github: Double, local: Double)
  var actFiles: Bool
  var actAgents: Bool

  var ghRepos: [RepoConf] { repos.filter { !$0.repo.isEmpty } }
  var localRepos: [RepoConf] { repos.filter { !$0.path.isEmpty } }

  static func validUrl(_ u: String) -> Bool {
    guard let c = URLComponents(string: u), let s = c.scheme?.lowercased(), s == "http" || s == "https", let h = c.host, !h.isEmpty else { return false }
    return true
  }

  /// new URL(u).host と同じ（ポートがあれば付ける）
  static func host(_ u: String) -> String {
    guard let c = URLComponents(string: u), let h = c.host else { return u }
    return c.port.map { "\(h):\($0)" } ?? h
  }

  static func pins(_ list: Any?, root: String) -> [PinConf] {
    guard let arr = list as? [Any] else { return [] }
    return arr.enumerated().compactMap { i, x -> PinConf? in
      let raw: String, title: String
      if let s = x as? String { raw = s; title = "" }
      else if let o = x as? [String: Any] { raw = jsTruthy(o["file"]) ? jsString(o["file"]) : ""; title = jsTruthy(o["title"]) ? jsString(o["title"]) : "" }
      else { raw = ""; title = "" }
      let file = P.resolve(root, raw)
      let name = P.basename(file)
      guard !name.isEmpty, file != "/" else { return nil }
      return PinConf(i: i, file: file, dir: P.dirname(file), name: name, title: title)
    }
  }

  /// 設定の JSON から作る（server.mjs の SITES・REPOS・DOCS_DIR・TITLE・IV・ACT と同じ決め方）
  static func from(_ cfg: [String: Any], root: String) -> EngineConfig {
    let sitesIn = (cfg["sites"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.filter { jsTruthy($0["url"]) && validUrl(jsString($0["url"])) }
    let sites = sitesIn.enumerated().map { i, s in
      SiteConf(key: jsTruthy(s["key"]) ? jsString(s["key"]) : "s\(i)", name: jsTruthy(s["name"]) ? jsString(s["name"]) : host(jsString(s["url"])),
               url: jsString(s["url"]), health: jsString(s["kind"]) == "health", expectAccess: jsTruthy(s["expectAccess"]))
    }
    let reposIn = (cfg["repos"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.filter { jsTruthy($0["repo"]) || jsTruthy($0["path"]) }
    let repos = reposIn.enumerated().map { i, r -> RepoConf in
      let name = [r["name"], r["repo"], r["path"]].first(where: jsTruthy).map { jsString($0) } ?? "repo"
      return RepoConf(key: jsTruthy(r["key"]) ? jsString(r["key"]) : "r\(i)", name: name, repo: jsTruthy(r["repo"]) ? jsString(r["repo"]) : "",
                      path: jsTruthy(r["path"]) ? P.resolve(root, jsString(r["path"])) : "", branch: jsTruthy(r["branch"]) ? jsString(r["branch"]) : "main")
    }
    let docs = cfg["docs"] as? [String: Any] ?? [:]
    let docsDir = P.resolve(root, jsTruthy(docs["dir"]) ? jsString(docs["dir"]) : ".")
    var cats: [String: String] = [:]
    for (k, v) in docs["categories"] as? [String: Any] ?? [:] where jsTruthy(v) { cats[k] = jsString(v) }
    let ivIn = cfg["intervals"] as? [String: Any] ?? [:]
    func iv(_ k: String, _ d: Double) -> Double { if let n = ivIn[k] as? NSNumber, n.doubleValue > 0 { return n.doubleValue }; return d }
    let act = cfg["activity"] as? [String: Any] ?? [:]
    func flag(_ k: String) -> Bool { act[k] == nil ? true : jsTruthy(act[k]) }
    return EngineConfig(title: jsTruthy(cfg["title"]) ? jsString(cfg["title"]) : P.basename(root), sites: sites, repos: repos, docsDir: docsDir, categories: cats,
                        pins: pins(docs["pinned"], root: root), iv: (iv("sites", 30), iv("github", 60), iv("local", 10)), actFiles: flag("files"), actAgents: flag("agents"))
  }
}

// MARK: - 設定の下書き（detect.mjs と同じ）

enum Detect {
  static let skip: Set<String> = ["node_modules", ".git", "dist", "build", "out", ".next", ".turbo", ".wrangler", ".vercel", "coverage", ".dev-status", "vendor", ".venv", "venv", "__pycache__", "旧版"]

  static func git(_ cwd: String, _ args: [String]) async -> String {
    guard let r = try? await Exec.run("git", ["-C", cwd] + args, timeout: 5), r.status == 0 else { return "" }
    return String(decoding: r.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// プロジェクトの一番上のフォルダ。git のリポジトリならその一番上、そうでなければ指定したフォルダそのもの（ホームと / は使わない）
  static func projectRoot(_ dir: String) async -> String {
    var abs = P.resolve(FileManager.default.currentDirectoryPath, dir)
    if let r = P.realpath(abs) { abs = r }
    let top = await git(abs, ["rev-parse", "--show-toplevel"])
    let home = P.realpath(P.home) ?? P.home
    return !top.isEmpty && top != home && top != "/" ? top : abs
  }

  static func githubSlug(_ url: String) -> String {
    guard let m = Re.match(url, "github\\.com[:/]([^/\\s]+)/([^/\\s]+?)(?:\\.git)?/?$"), let a = m[1], let b = m[2] else { return "" }
    return "\(a)/\(b)"
  }

  static func findRepos(_ root: String) async -> [[String: Any]] {
    var out: [String] = [], seen = 0
    func visit(_ dir: String, _ depth: Int) {
      seen += 1
      if seen > 2000 || out.count >= 12 { return }
      if FS.exists(dir + "/.git") { out.append(dir) }
      if depth >= 2 { return }
      for e in FS.readdir(dir) ?? [] where e.isDir && !e.name.hasPrefix(".") && !skip.contains(e.name) { visit(dir + "/" + e.name, depth + 1) }
    }
    visit(root, 0)
    var list: [[String: Any]] = []
    for dir in out {
      let slug = githubSlug(await git(dir, ["remote", "get-url", "origin"]))
      var head = await git(dir, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"])
      if head.hasPrefix("origin/") { head.removeFirst(7) }
      let rel = P.relative(root, dir).isEmpty ? "." : P.relative(root, dir)
      var branch = head
      if branch.isEmpty { branch = await git(dir, ["branch", "--show-current"]) }
      var r: [String: Any] = ["name": rel == "." ? (slug.split(separator: "/").dropFirst().first.map(String.init) ?? P.basename(dir)) : rel, "path": rel, "branch": branch.isEmpty ? "main" : branch]
      if !slug.isEmpty { r["repo"] = slug }
      list.append(r)
    }
    return list
  }

  static func findSites(_ root: String) -> [[String: Any]] {
    var files: [String] = [], seen = 0
    func visit(_ dir: String, _ depth: Int) {
      seen += 1
      if seen > 2000 || files.count >= 400 { return }
      for e in FS.readdir(dir) ?? [] {
        let p = dir + "/" + e.name
        if e.isDir { if depth < 3 && !e.name.hasPrefix(".") && !skip.contains(e.name) { visit(p, depth + 1) } }
        else if Re.test(e.name, "^(README.*\\.md|.*\\.md|package\\.json|wrangler\\.(toml|jsonc?))$", .caseInsensitive) && !Re.test(e.name, "^\\.env", .caseInsensitive) { files.append(p) }
      }
    }
    visit(root, 0)
    var order: [String] = [], byHost: [String: [String: Any]] = [:]
    let urlRe = "https://[a-z0-9][a-z0-9.-]*\\.(?:workers\\.dev|pages\\.dev|vercel\\.app|netlify\\.app|fly\\.dev|onrender\\.com|herokuapp\\.com|web\\.app|firebaseapp\\.com|railway\\.app|azurewebsites\\.net|run\\.app)(?:/[^\\s)\"'`<>\\]]*)?"
    for f in files.prefix(400) {
      guard let st = FS.stat(f), st.size <= 512 * 1024, let d = FileManager.default.contents(atPath: f) else { continue }
      let s = String(decoding: d, as: UTF8.self)
      for m in Re.matches(s, urlRe, .caseInsensitive) {
        guard let raw = m[0] else { continue }
        let u = Re.replace(raw, "[.,;:]+$", "")
        guard EngineConfig.validUrl(u) else { continue }
        let host = EngineConfig.host(u)
        if Re.test(u, "<|>|\\$\\{|\\*|example|xxx|your-|アカウント", .caseInsensitive) { continue }
        let health = Re.test(u, "/health\\b")
        let prev = byHost[host]
        if prev == nil || (health && (prev?["kind"] as? String) != "health") {
          if prev == nil { order.append(host) }
          byHost[host] = ["name": String(host.split(separator: ".").first ?? ""), "url": health ? u : "https://\(host)/", "kind": health ? "health" : "page"]
        }
      }
    }
    return order.prefix(6).compactMap { byHost[$0] }
  }

  static func findDocs(_ root: String) -> String {
    for d in ["docs", "doc", "資料", "原稿", "documentation"] {
      let p = root + "/" + d
      if FS.isDir(p), (FS.readdir(p) ?? []).contains(where: { Re.test($0.name, "\\.(md|html)$", .caseInsensitive) }) { return d }
    }
    return "."
  }

  static func detect(_ root: String) async -> [String: Any] {
    var title = P.basename(root)
    if let d = FileManager.default.contents(atPath: root + "/package.json"), let pj = try? JSONSerialization.jsonObject(with: d) as? [String: Any], jsTruthy(pj["name"]) { title = jsString(pj["name"]) }
    return ["title": title, "port": 8160, "repos": await findRepos(root), "sites": findSites(root), "docs": ["dir": findDocs(root)], "intervals": ["sites": 30, "github": 60, "local": 10]]
  }
}
