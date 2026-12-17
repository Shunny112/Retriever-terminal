// 1つのプロジェクトを読む本体。Node 版の server.mjs と同じものを読み、同じ形（ProjectState など）にする。
// - 手元の git を10秒ごと、本番のサイトを30秒ごと、GitHub を60秒ごとに確かめる（設定の intervals で変えられる）。
// - ファイルの保存・資料の変更・AI の作業記録は、FSEvents で知らせてもらったときだけ読む。
// - 設定・メモ・好み・projects.json は Node 版と同じファイルを使う。
//   Node 版だけが書くファイル（state.json・history.json・activity.json）には書かず、.dev-status/native/ に同じ形で書く
//   （同じプロジェクトで Node 版のサーバーが動いていても、互いに上書きしない）。はじめて動かしたときだけ Node 版のものを読んで引き継ぐ。
import Foundation

@MainActor
public final class ProjectEngine: ProjectSource {
  // MARK: 外から見えるもの

  public let root: String
  public private(set) var title: String
  public private(set) var state: ProjectState?
  public private(set) var docs: [Doc] = []
  public private(set) var pins: [PinnedDoc] = []
  public var catOrder: [String] { Docs.catOrder }
  public private(set) var memo = Memo(text: "", rev: 0, savedAt: nil)
  public private(set) var running = false
  public var onChange: (() -> Void)?
  public var onNotice: ((Notice) -> Void)?
  /// 設定ファイルを読めなかったときの理由（読めていれば nil）
  public private(set) var configError: String?
  /// はじめの読み込み（git・GitHub・本番・AI の記録・資料）が全部終わったか
  public private(set) var loaded = false

  // MARK: 中で使うもの

  private let readOnly: Bool
  private let git: GitBackend
  private let github: GitHubBackend
  private var cfg: EngineConfig
  private var pinnedJSON = "[]"
  private let data: String
  private var native: String { data + "/native" }
  private var configFile: String { data + "/config.json" }
  private let memoStore: MemoStore

  private var sites: [String: SiteState] = [:]
  private var repos: [String: RepoState] = [:]
  private var local: [String: LocalState] = [:]
  private var events: [LogEvent] = []
  private var firstSeen: [String: String] = [:]
  private var knownPRs: [String: String] = [:]
  private var checked = Checked()

  private struct Sample { var t: Double; var ms: Int32; var ok: Bool }
  private var history: [String: [Sample]] = [:]
  private var histDirty = false
  static let keepMs: Double = 7 * 24 * 3600 * 1000

  static let binMs: Double = 10 * 60e3
  private var touches: [Touch] = []
  private var bins: [Int64: (Int, Int)] = [:]
  private var lastAi = ""
  private var lastSave: String?
  private var actDirty = false
  private var mtimes: [String: Double] = [:]
  private var pending: [String] = []
  private var pendingSet = Set<String>()
  private var rootIsRepo = false

  private var agents: AgentWatcher?
  private var agentView: (sessions: [AgentSession], actions: [AgentAction]) = ([], [])
  private var aiPrev: [String: (state: String, text: String)] = [:]
  private var aiFirst = true

  private var bootMs = Time.nowMs()
  private var noteSeen: [String: Double] = [:]

  private var tasks: [Task<Void, Never>] = []
  private var projectWatch: FileWatcher?
  private var agentWatch: FileWatcher?
  private var agentRoots: [String] = []
  private var claudeBases: [String] = []
  private var codexDir = ""
  private let flushT = Debounce(), kickT = Debounce(), pushT = Debounce(), docT = Debounce(), pinT = Debounce(), agentT = Debounce(), memoT = Debounce(), persistT = Debounce()
  private var lastDocFile = "", lastPinFile = ""
  private var busy = Set<String>(), again = Set<String>()
  private static let ioQueue = DispatchQueue(label: "retriever.persist", qos: .utility)

  /// root: プロジェクトのフォルダ。readOnly にすると、プロジェクトの中にもホームの .dev-status にも何も書かない（比べるとき用）
  public init(root: String, readOnly: Bool = false, git: GitBackend = ProcessGitBackend(), github: GitHubBackend = ProcessGitHubBackend()) {
    let abs = P.resolve(FileManager.default.currentDirectoryPath, root)
    self.root = P.realpath(abs) ?? abs
    self.readOnly = readOnly
    self.git = git
    self.github = github
    self.data = self.root + "/.dev-status"
    self.memoStore = MemoStore(data: self.root + "/.dev-status")
    self.cfg = EngineConfig.from([:], root: self.root)
    self.title = P.basename(self.root)
    loadConfig()
    memo = memoStore.load().memo
    loadPersisted()
  }

  /// git のリポジトリならその一番上のフォルダ（Node 版の projectRoot と同じ決め方）。画面がプロジェクトを足すときに使う
  public nonisolated static func projectRoot(_ dir: String) async -> String { await Detect.projectRoot(dir) }

  // MARK: 設定

  private func loadConfig() {
    guard let d = FileManager.default.contents(atPath: configFile) else { return }
    do {
      guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw CommandError(message: "設定ファイルの中身がオブジェクトではありません") }
      apply(j)
      configError = nil
    } catch {
      configError = "設定ファイルを読めませんでした: \(configFile)\n\(error.localizedDescription)\nJSON の書き方（カンマ・引用符）を確かめてください。"
    }
  }

  private func apply(_ j: [String: Any]) {
    cfg = EngineConfig.from(j, root: root)
    title = cfg.title
    pinnedJSON = Self.jsonKey((j["docs"] as? [String: Any])?["pinned"] ?? [Any]())
  }

  /// 必須の資料の一覧が変わったかを比べるための文字
  private static func jsonKey(_ v: Any) -> String {
    guard JSONSerialization.isValidJSONObject([v]), let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .fragmentsAllowed]) else { return "" }
    return String(decoding: d, as: UTF8.self)
  }

  /// 設定ファイルが無ければ、中身を見て下書きを作る（readOnly のときは書かずに使うだけ）。.dev-status/ を git の対象から外す
  private func prepare() async {
    if !FS.exists(configFile) {
      let j = await Detect.detect(root)
      apply(j)
      if !readOnly {
        FS.mkdirp(data)
        if let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
          try? FS.writeAtomic(configFile, d + Data("\n".utf8))
        }
      }
    }
    rootIsRepo = FS.exists(root + "/.git")
    guard !readOnly else { return }
    FS.mkdirp(native)
    let ex = root + "/.git/info/exclude"
    if FS.isDir(root + "/.git") {
      let cur = (try? String(contentsOfFile: ex, encoding: .utf8)) ?? ""
      if !Re.test(cur, "^/?\\.dev-status/?$", .anchorsMatchLines) {
        FS.mkdirp(root + "/.git/info")
        let add = (!cur.isEmpty && !cur.hasSuffix("\n") ? "\n" : "") + ".dev-status/\n"
        if let h = FileHandle(forWritingAtPath: ex) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(add.utf8)); try? h.close() }
        else { try? Data(add.utf8).write(to: URL(fileURLWithPath: ex)) }
      }
    }
    Home.touchProject(root, title: title)
  }

  // MARK: 残しておくもの（.dev-status/native/。無ければ Node 版のものを読む）

  private func readJSON(_ name: String) -> [String: Any]? {
    for p in [native + "/" + name, data + "/" + name] {
      if let d = FileManager.default.contents(atPath: p), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { return j }
    }
    return nil
  }

  private func loadPersisted() {
    if let s = readJSON("state.json") {
      events = (s["events"] as? [[String: Any]] ?? []).map { LogEvent(at: jsString($0["at"]), text: jsString($0["text"])) }
      firstSeen = (s["firstSeen"] as? [String: Any] ?? [:]).mapValues { jsString($0) }
      knownPRs = (s["knownPRs"] as? [String: Any] ?? [:]).mapValues { jsString($0) }
    }
    if let h = readJSON("history.json") {
      for (k, v) in h {
        history[k] = (v as? [[Any]] ?? []).compactMap { a in
          guard a.count >= 3, let t = (a[0] as? NSNumber)?.doubleValue else { return nil }
          return Sample(t: t, ms: Int32(clamping: (a[1] as? NSNumber)?.intValue ?? 0), ok: jsTruthy(a[2]))
        }
      }
    }
    if let a = readJSON("activity.json") {
      touches = (a["touches"] as? [[String: Any]] ?? []).map { Touch(path: jsString($0["path"]), at: jsString($0["at"]), kind: jsString($0["kind"])) }
      for (k, v) in a["bins"] as? [String: Any] ?? [:] {
        guard let key = Int64(k), let arr = v as? [Any] else { continue }
        bins[key] = ((arr.first as? NSNumber)?.intValue ?? 0, (arr.count > 1 ? (arr[1] as? NSNumber)?.intValue : 0) ?? 0)
      }
      lastAi = jsString(a["lastAi"])
    }
  }

  private func write(_ name: String, _ obj: Any) {
    guard !readOnly, let d = try? JSONSerialization.data(withJSONObject: obj) else { return }
    let path = native + "/" + name
    Self.ioQueue.async { try? FS.writeAtomic(path, d) }
  }

  private func persist() {
    persistT.run(after: 1) { [weak self] in self?.persistNow() }
  }
  private func persistNow() {
    write("state.json", ["events": events.prefix(200).map { ["at": $0.at, "text": $0.text] }, "firstSeen": firstSeen, "knownPRs": knownPRs])
  }
  private func saveHistory() {
    guard histDirty else { return }
    histDirty = false
    write("history.json", history.mapValues { $0.map { [$0.t, Int($0.ms), $0.ok ? 1 : 0] } })
  }
  private func saveActivity() {
    guard actDirty else { return }
    actDirty = false
    let cut = Time.nowMs() - Self.keepMs
    bins = bins.filter { Double($0.key) >= cut }
    var b: [String: [Int]] = [:]
    for (k, v) in bins { b[String(k)] = [v.0, v.1] }
    write("activity.json", ["touches": touches.prefix(100).map { ["path": $0.path, "at": $0.at, "kind": $0.kind] }, "bins": b, "lastAi": lastAi])
  }

  // MARK: 動かす・止める

  public func start() {
    guard !running else { return }
    running = true
    bootMs = Time.nowMs()
    tasks.append(Task { [weak self] in await self?.boot() })
  }

  public func stop() {
    guard running else { return }
    running = false
    for t in tasks { t.cancel() }
    tasks.removeAll()
    projectWatch?.stop(); projectWatch = nil
    agentWatch?.stop(); agentWatch = nil
    for d in [flushT, kickT, pushT, docT, pinT, agentT, memoT, persistT] { d.cancel() }
    persistNow(); saveHistory(); saveActivity()
    Self.ioQueue.sync {}  // 書きかけのものを書き終えてから戻る（アプリを閉じるときに一時ファイルが残らないように）
  }

  public func refresh() {
    Task { [weak self] in
      guard let self else { return }
      async let a: Void = self.loopSites()
      async let b: Void = self.loopRepos()
      async let c: Void = self.loopLocal()
      async let d: Void = self.pollAgents()
      async let e: Void = self.reloadDocs(file: "", notice: false)
      _ = await (a, b, c, d, e)
    }
  }

  /// はじめの読み込みが終わるまで待つ（最大 timeout 秒）。終わっていれば true
  public func waitUntilLoaded(timeout: TimeInterval) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !loaded && Date() < end { try? await Task.sleep(nanoseconds: 100_000_000) }
    return loaded
  }

  private func boot() async {
    await prepare()
    if cfg.actAgents { agents = AgentWatcher(root: root) }
    startProjectWatch()
    await startAgentWatch()
    let iv = cfg.iv
    tasks.append(every(iv.sites) { [weak self] in await self?.loopSites() })
    tasks.append(every(iv.github) { [weak self] in await self?.loopRepos() })
    tasks.append(every(iv.local) { [weak self] in await self?.loopLocal(); await self?.refreshAgentView() })
    tasks.append(every(60) { [weak self] in self?.saveHistory() })
    tasks.append(every(30) { [weak self] in self?.saveActivity(); await self?.agentFallback() })
    async let a: Void = loopSites()
    async let b: Void = loopRepos()
    async let c: Void = loopLocal()
    async let d: Void = pollAgents()
    async let e: Void = reloadDocs(file: "", notice: false)
    _ = await (a, b, c, d, e)
    loaded = true
    publish()
  }

  private func every(_ sec: Double, _ f: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    Task { @MainActor in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: UInt64(sec * 1_000_000_000))
        if Task.isCancelled { break }
        await f()
      }
    }
  }

  /// 同じ確かめが重ならないようにする（動いている途中に呼ばれたら、終わってからもう一度だけ動かす）
  private func exclusive(_ name: String, _ f: () async -> Void) async {
    if busy.contains(name) { again.insert(name); return }
    busy.insert(name)
    repeat { again.remove(name); await f() } while again.contains(name)
    busy.remove(name)
  }

  // MARK: 変化の記録とお知らせ

  nonisolated static func eventKind(_ t: String) -> String {
    if Re.test(t, "応答|Access|の版が変わりました") { return "sites" }
    if Re.test(t, "PR #|が進みました|をリリースしました|Actions が失敗") { return "github" }
    if Re.test(t, "コミット|作業ブランチ") { return "local" }
    return ""
  }

  private func log(_ text: String) {
    events.insert(LogEvent(at: Time.nowIso(), text: text), at: 0)
    if events.count > 200 { events.removeLast(events.count - 200) }
    persist()
    notify(Self.eventKind(text), title, text)
  }

  /// お知らせの好み（~/.dev-status/prefs.json の notify）。書いていない項目ははじめの値
  private func notifyPrefs() -> [String: Bool] {
    let def = NotifyPrefs()
    var n: [String: Bool] = ["on": def.on, "ai": def.ai, "sites": def.sites, "github": def.github, "local": def.local, "docs": def.docs]
    if let d = FileManager.default.contents(atPath: Home.dir.appendingPathComponent("prefs.json").path),
       let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let o = j["notify"] as? [String: Any] {
      for k in n.keys { if let v = o[k] as? Bool { n[k] = v } }
    }
    return n
  }

  /// お知らせを出す。起動して20秒は出さない・好みで切ってあれば出さない・同じ知らせは1分に1回（Node 版の macNotify と同じ）。
  /// 画面を見ているときに出さないのは、画面の側で決める
  @discardableResult
  private func notify(_ kind: String, _ title: String, _ body: String, key: String? = nil) -> Bool {
    guard !kind.isEmpty else { return false }
    if kind != "test" {
      let t = Time.nowMs()
      if t - bootMs < 20000 { return false }
      let n = notifyPrefs()
      if n["on"] != true || (kind != "update" && n[kind] != true) { return false }
      let k = key ?? (kind + body)
      if let prev = noteSeen[k], prev > t - 60000 { return false }
      noteSeen[k] = t
      if noteSeen.count > 500 { noteSeen.removeAll() }
    }
    onNotice?(Notice(kind: kind, title: Str.jsPrefix(title, 120), body: Str.jsPrefix(body.isEmpty ? " " : body, 300)))
    return true
  }

  /// お知らせの試し（Node 版の /notify-test と同じ文）
  public func testNotice() {
    notify("test", "\(title)：お知らせの試し", "このように Mac の通知センターに出ます。")
  }

  // MARK: 画面に渡す形

  private func publish() {
    let s = buildState()
    if s != state { state = s; onChange?() }
  }

  /// 細かい変化（保存や AI の操作）は1秒にまとめて知らせる
  private func pushSoon() { pushT.run(after: 1) { [weak self] in self?.publish() } }

  private func buildState() -> ProjectState {
    let end = Time.nowMs(), n = 72
    let start = (end / Self.binMs).rounded(.down) * Self.binMs - Double(n - 1) * Self.binMs
    let b: [[Double]] = (0..<n).map { i in
      let k = start + Double(i) * Self.binMs
      let v = bins[Int64(k)] ?? (0, 0)
      return [k, Double(v.0), Double(v.1)]
    }
    let lastSave = (self.lastSave?.isEmpty == false ? self.lastSave : nil) ?? touches.first?.at ?? ""
    let activity = Activity(on: ActivityOn(files: cfg.actFiles, agents: cfg.actAgents), touches: Array(touches.prefix(20)), lastSave: lastSave, bins: b,
                            binMs: Int(Self.binMs), sessions: agents == nil ? [] : agentView.sessions, actions: agents == nil ? [] : agentView.actions)
    return ProjectState(sites: sites, repos: repos, local: local, events: Array(events.prefix(30)), checked: checked, activity: activity,
                        siteDefs: cfg.sites.map { SiteDef(key: $0.key, name: $0.name, url: $0.url, expectAccess: $0.expectAccess) },
                        repoDefs: cfg.repos.map { RepoDef(key: $0.key, name: $0.name, repo: $0.repo, branch: $0.branch, local: !$0.path.isEmpty) })
  }

  // MARK: 本番のサイト

  private func record(_ key: String, _ ms: Int, _ ok: Bool) {
    let t = Time.nowMs()
    var a = history[key] ?? []
    a.append(Sample(t: t, ms: Int32(clamping: ms), ok: ok))
    if let i = a.firstIndex(where: { $0.t >= t - Self.keepMs }), i > 0 { a.removeFirst(i) }
    history[key] = a
    histDirty = true
  }

  public func series(_ range: SeriesRange) async -> Series? {
    let rangeMs: Double = ["1h": 3600e3, "6h": 6 * 3600e3, "24h": 24 * 3600e3, "7d": 7 * 24 * 3600e3][range.rawValue] ?? 3600e3
    let end = Time.nowMs(), start = end - rangeMs, n = 120, w = rangeMs / Double(n)
    var out: [String: SiteSeries] = [:]
    for s in cfg.sites {
      var b = Array(repeating: (sum: 0.0, ok: 0, all: 0), count: n)
      for x in history[s.key] ?? [] where x.t >= start {
        let i = min(n - 1, Int(((x.t - start) / w).rounded(.down)))
        b[i].all += 1
        if x.ok { b[i].sum += Double(x.ms); b[i].ok += 1 }
      }
      out[s.key] = SiteSeries(points: b.enumerated().map { i, x in
        SeriesPoint(t: start + (Double(i) + 0.5) * w, ms: x.ok > 0 ? (x.sum / Double(x.ok)).rounded(.toNearestOrAwayFromZero) : nil, n: x.all, ok: x.ok)
      })
    }
    return Series(start: start, end: end, sites: out)
  }

  private func loopSites() async {
    guard !cfg.sites.isEmpty else { return }
    await exclusive("sites") {
      await withTaskGroup(of: (SiteConf, SiteResult).self) { g in
        for s in cfg.sites { g.addTask { (s, await SiteChecker.check(s)) } }
        for await (s, r) in g { siteDone(s, r) }
      }
      checked.sites = Time.nowIso()
      publish()
    }
  }

  private func siteDone(_ s: SiteConf, _ r: SiteResult) {
    record(s.key, r.ms, r.ok)
    let prev = sites[s.key]
    var st = SiteState(ok: r.ok, code: r.code, version: r.version, access: r.access, error: r.error, ms: r.ms, since: nil)
    if !r.version.isEmpty {
      let fk = s.key + ":" + r.version
      if firstSeen[fk] == nil {
        firstSeen[fk] = Time.nowIso()
        if let pv = prev?.version, !pv.isEmpty { log("\(s.name)の版が変わりました（\(pv) → \(r.version)）。") }
        persist()
      }
      st.since = firstSeen[fk]
    }
    if let prev, prev.ok != r.ok { log(r.ok ? "\(s.name)が応答するようになりました。" : "\(s.name)が応答しません（\(r.error.isEmpty ? String(r.code) : r.error)）。") }
    if s.expectAccess, let prev, prev.access != r.access, let a = r.access { log(a ? "\(s.name)の前に Cloudflare Access が入りました。" : "\(s.name)が Access なしで開ける状態になりました。") }
    sites[s.key] = st
  }

  // MARK: GitHub

  private func loopRepos() async {
    let list = cfg.ghRepos
    guard !list.isEmpty else { return }
    await exclusive("repos") {
      let gh = github
      await withTaskGroup(of: (RepoConf, Result<(open: [PullRequest], merged: [MergedPR], head: HeadCommit), Error>).self) { g in
        for R in list {
          g.addTask { do { return (R, .success(try await gh.fetch(repo: R.repo, branch: R.branch))) } catch { return (R, .failure(error)) } }
        }
        for await (R, res) in g { repoDone(R, res) }
      }
      checked.repos = Time.nowIso()
      publish()
    }
  }

  private func repoDone(_ R: RepoConf, _ res: Result<(open: [PullRequest], merged: [MergedPR], head: HeadCommit), Error>) {
    switch res {
    case .success(let v):
      let prev = repos[R.key]
      let r = RepoState(error: "", open: v.open, merged: v.merged.prefix(6).map { PullRequest(n: $0.n, title: $0.title, at: $0.at, url: $0.url) },
                        mergedAll: v.merged.map(\.at), head: v.head)
      if let ph = prev?.head, ph.sha != v.head.sha { log("\(R.name)の \(R.branch) が進みました（\(v.head.sha): \(v.head.msg)）。") }
      for p in r.open {
        let k = R.key + "#\(p.n)"
        if knownPRs[k] == nil { knownPRs[k] = "open"; if prev != nil { log("\(R.name)に PR #\(p.n) が出ました（\(p.title)）。") } }
      }
      for p in v.merged.prefix(30) {
        let k = R.key + "#\(p.n)"
        if knownPRs[k] == "open" { log("\(R.name)の PR #\(p.n) がマージされました（\(p.title)）。") }
        knownPRs[k] = "merged"
      }
      persist()
      repos[R.key] = r
    case .failure(let e):
      let o = repos[R.key]
      repos[R.key] = RepoState(error: (e as? CommandError)?.message ?? e.localizedDescription, open: o?.open ?? [], merged: o?.merged ?? [], mergedAll: o?.mergedAll ?? [], head: o?.head)
    }
  }

  // MARK: 手元の git

  nonisolated static func stLabel(_ xy: String) -> String {
    if xy == "??" { return "新しいファイル" }
    if xy.contains("D") { return "削除" }
    if xy.contains("R") { return "名前を変更" }
    if xy.contains("A") { return "追加" }
    if xy.contains("U") { return "衝突" }
    return "変更"
  }

  /// 1つのリポジトリを読む（メインスレッドの外で）
  nonisolated static func readLocal(_ R: RepoConf, git: GitBackend) async -> LocalState {
    do {
      let st = try await git.status(repo: R.path)
      let num = await git.numstat(repo: R.path)
      var files = st.entries.map { e -> ChangedFile in
        let n = num[e.path]
        return ChangedFile(path: e.path, st: stLabel(e.xy), add: n.flatMap { $0.0 }, del: n.flatMap { $0.1 }, at: FS.stat(P.join(R.path, e.path)).map { Time.iso($0.mtimeMs) } ?? "")
      }.nodeSortedDesc(by: \.at)
      let added = files.reduce(0) { $0 + ($1.add ?? 0) }, deleted = files.reduce(0) { $0 + ($1.del ?? 0) }
      if files.count > 25 { files.removeSubrange(25...) }
      let commits = await git.log(repo: R.path, count: 8)
      return LocalState(error: "", branch: st.branch, upstream: st.upstream, ahead: st.ahead, behind: st.behind, changed: st.entries.count,
                        untracked: st.entries.filter { $0.xy.hasPrefix("??") }.count, files: files, added: added, deleted: deleted, commits: commits)
    } catch {
      return LocalState(error: (error as? CommandError)?.message ?? error.localizedDescription)
    }
  }

  private func loopLocal() async {
    let list = cfg.localRepos
    guard !list.isEmpty else { return }
    await exclusive("local") {
      let g = git
      await withTaskGroup(of: (RepoConf, LocalState).self) { group in
        for R in list { group.addTask { (R, await Self.readLocal(R, git: g)) } }
        for await (R, r) in group { localDone(R, r) }
      }
      checked.local = Time.nowIso()
      publish()
    }
  }

  private func localDone(_ R: RepoConf, _ r: LocalState) {
    if (r.error ?? "").isEmpty, let prev = local[R.key], (prev.error ?? "").isEmpty {
      if prev.branch != r.branch { log("\(R.name)の作業ブランチが \(prev.branch ?? "") から \(r.branch ?? "") に変わりました。") }
      else if let c = r.commits?.first, prev.commits?.first?.sha != c.sha { log("\(R.name)で新しいコミットができました（\(c.sha): \(c.msg)）。") }
    }
    local[R.key] = r
  }

  // MARK: ファイルの保存

  nonisolated static let ignoreDirs: Set<String> = ["node_modules", "dist", "build", "out", "coverage", "target", "vendor", "__pycache__", "venv", "Pods", "DerivedData", "bower_components"]
  nonisolated static func skipPath(_ rel: String) -> Bool {
    rel.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0.hasPrefix(".") || ignoreDirs.contains(String($0)) }
  }

  private func bump(_ i: Int, at: Double = Time.nowMs()) {
    let k = Int64((at / Self.binMs).rounded(.down) * Self.binMs)
    var v = bins[k] ?? (0, 0)
    if i == 0 { v.0 += 1 } else { v.1 += 1 }
    bins[k] = v
  }

  private func onFile(_ rel: String) {
    guard !rel.isEmpty, !Self.skipPath(rel) else { return }
    if pendingSet.insert(rel).inserted { pending.append(rel) }
    flushT.run(after: 0.4) { [weak self] in await self?.flushTouches() }
  }

  /// 手元の git が「変更中」と言っているファイル（プロジェクトからの相対パス）
  private func knownChanged() -> Set<String> {
    Set(cfg.localRepos.flatMap { R in (local[R.key]?.files ?? []).map { P.relative(root, P.join(R.path, $0.path)) } })
  }

  private func flushTouches() async {
    let list = pending
    pending.removeAll(); pendingSet.removeAll()
    let ign = rootIsRepo ? await git.ignored(root: root, paths: list) : []
    let at = Time.nowIso()
    var n = 0
    var known: Set<String>?
    for rel in list {
      if ign.contains(rel) { continue }
      let st = FS.stat(root + "/" + rel)
      if let st, !st.isFile { continue }
      let prev = mtimes[rel]
      if let st, prev == st.mtimeMs { continue }   // 中身が変わっていない（属性だけの変化など）
      if st == nil && prev == nil && !touches.contains(where: { $0.path == rel }) {
        if known == nil { known = knownChanged() }
        if !known!.contains(rel) { continue }        // 知らないファイルが消えた（一時ファイルなど）
      }
      if let st { mtimes[rel] = st.mtimeMs } else { mtimes[rel] = nil }
      touches.removeAll { $0.path == rel }
      touches.insert(Touch(path: rel, at: at, kind: st != nil ? "保存" : "削除"), at: 0)
      n += 1
    }
    if mtimes.count > 20000 { mtimes.removeAll() }
    guard n > 0 else { return }
    if touches.count > 100 { touches.removeSubrange(100...) }
    bump(0); actDirty = true
    lastSave = at
    kickT.run(after: 1.5) { [weak self] in await self?.loopLocal() }
    pushSoon()
  }

  // MARK: 見張り

  private func startProjectWatch() {
    var paths = [root]
    let docsReal = P.realpath(cfg.docsDir) ?? cfg.docsDir
    if !P.inside(docsReal, root) { paths.append(docsReal) }
    for p in cfg.pins {
      let d = P.realpath(p.dir) ?? p.dir
      if !paths.contains(where: { P.inside(d, $0) }) { paths.append(d) }
    }
    let exclude = [".git", "node_modules", "DerivedData", "Pods", ".build", ".next", "dist", "build"].map { root + "/" + $0 }.filter { FS.exists($0) }
    projectWatch = FileWatcher(paths: paths.filter { FS.isDir($0) }, exclude: exclude, latency: 0.3) { [weak self] list in
      MainActor.assumeIsolated { self?.onProjectEvents(list) }
    }
  }

  private func onProjectEvents(_ list: [String]) {
    let docsReal = P.realpath(cfg.docsDir) ?? cfg.docsDir
    let memoDir = P.realpath(memoStore.dir) ?? memoStore.dir
    for p in list {
      if p == configFile || p == (P.realpath(configFile) ?? configFile) { configChanged(); continue }
      if P.inside(p, memoDir) { if p.hasSuffix("/memo.md") || p.hasSuffix("/meta.json") { memoT.run(after: 0.3) { [weak self] in self?.reloadMemo() } }; continue }
      // 資料のフォルダ
      if p.hasPrefix(docsReal + "/") {
        let rel = String(p.dropFirst(docsReal.count + 1))
        if Re.test(rel, "\\.(md|markdown|html?|css|js)$", .caseInsensitive), !rel.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0 == "node_modules" }) {
          lastDocFile = rel
          docT.run(after: 0.3) { [weak self] in guard let self else { return }; await self.reloadDocs(file: self.lastDocFile, notice: true) }
        }
      }
      // 必須の資料のフォルダ（そのフォルダの直下だけ）
      let dir = P.dirname(p), name = P.basename(p)
      if !name.hasPrefix("."), let pin = cfg.pins.first(where: { (P.realpath($0.dir) ?? $0.dir) == dir && $0.name == name }) {
        lastPinFile = "pin:\(pin.i)"
        pinT.run(after: 0.3) { [weak self] in guard let self else { return }; await self.reloadPins(file: self.lastPinFile) }
      }
      // ファイルの保存
      if cfg.actFiles, p.hasPrefix(root + "/") { onFile(String(p.dropFirst(root.count + 1))) }
    }
  }

  /// 設定ファイルが直接書き換えられたら、必須の資料だけ読み直す（Node 版と同じ。ほかの設定は開き直したときに効く）
  private func configChanged() {
    guard let d = FileManager.default.contents(atPath: configFile), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
    let docs = j["docs"] as? [String: Any] ?? [:]
    let pj = Self.jsonKey(docs["pinned"] ?? [Any]())
    guard pj != pinnedJSON else { return }
    pinnedJSON = pj
    cfg.pins = EngineConfig.pins(docs["pinned"], root: root)
    projectWatch?.stop(); startProjectWatch()
    Task { await reloadPins(file: "") }
  }

  // MARK: 資料

  private func reloadDocs(file: String, notice: Bool) async {
    let dir = cfg.docsDir, cats = cfg.categories, pc = cfg.pins, root = root
    let (d, p) = await Task.detached(priority: .utility) { (Docs.list(dir: dir, categories: cats), Docs.pins(pc, root: root)) }.value
    let changed = d != docs || p != pins
    docs = d; pins = p
    if changed { onChange?() }
    guard notice, !file.isEmpty else { return }
    let isPin = cfg.pins.contains { $0.file == P.join(dir, file) }  // 必須の資料は、そちらの見張りが知らせる
    if !isPin, let doc = d.first(where: { $0.f == file }) { notify("docs", "\(title)：資料が直されました", doc.title, key: "doc|" + file) }
  }

  private func reloadPins(file: String) async {
    let pc = cfg.pins, root = root, dir = cfg.docsDir, cats = cfg.categories
    let (d, p) = await Task.detached(priority: .utility) { (Docs.list(dir: dir, categories: cats), Docs.pins(pc, root: root)) }.value
    let changed = d != docs || p != pins
    docs = d; pins = p
    if changed { onChange?() }
    if let x = p.first(where: { $0.f == file }) { notify("docs", "\(title)：必須の資料が直されました", x.title, key: "doc|" + file) }
  }

  public func docContent(_ f: String) async -> DocContent {
    let dir = cfg.docsDir, pc = cfg.pins
    return await Task.detached(priority: .userInitiated) { () -> DocContent in
      guard let path = Docs.resolve(f, docsDir: dir, pins: pc) else { return .missing }
      switch P.ext(path) {
      case ".md", ".markdown":
        guard let d = FileManager.default.contents(atPath: path) else { return .missing }
        return .markdown(String(decoding: d, as: UTF8.self))
      case ".html", ".htm": return .html(URL(fileURLWithPath: path))
      default: return .missing
      }
    }.value
  }

  // MARK: メモ

  private func reloadMemo() {
    let m = memoStore.load().memo
    if m != memo { memo = m; onChange?() }
  }

  public func saveMemo(_ text: String) async throws -> Memo { try await saveMemo(text, restore: false) }

  /// restore: 前の版に戻すとき（そのときは5分たっていなくても今の版を残す。Node 版と同じ）
  public func saveMemo(_ text: String, restore: Bool) async throws -> Memo {
    if readOnly { throw CommandError(message: "読むだけの設定なので保存しません") }
    let store = memoStore
    let m = try await Task.detached(priority: .userInitiated) { try store.save(text, forceSnap: restore) }.value
    memo = m
    onChange?()
    return m
  }

  public func memoHistory() async -> [MemoVersion] {
    let store = memoStore
    return await Task.detached(priority: .utility) { store.history() }.value
  }

  public func memoVersion(_ name: String) async -> String? {
    let store = memoStore
    return await Task.detached(priority: .utility) { store.version(name) }.value
  }

  // MARK: AI の作業記録

  private func startAgentWatch() async {
    guard let agents else { return }
    let roots = await agents.watchRoots()
    guard roots != agentRoots || agentWatch == nil else { return }
    agentWatch?.stop()
    agentRoots = roots
    claudeBases = AgentWatcher.claudeDirs(home: P.home).map { P.realpath($0) ?? $0 }
    codexDir = P.realpath(AgentWatcher.codexSessions(home: P.home)) ?? AgentWatcher.codexSessions(home: P.home)
    let bases = claudeBases, codex = codexDir
    agentWatch = FileWatcher(paths: roots.map { P.realpath($0) ?? $0 }, latency: 1.0) { [weak self] list in
      guard let self else { return }
      MainActor.assumeIsolated {
        guard let a = self.agents else { return }
        if list.contains(where: { a.relevant($0, claudeBases: bases, codex: codex) }) {
          self.agentT.run(after: 0.5) { [weak self] in await self?.pollAgents() }
        }
      }
    }
  }

  /// 見張りが届かないとき（日付が変わった・設定フォルダが増えた）のための、30秒ごとの見直し
  private func agentFallback() async {
    await startAgentWatch()
    await pollAgents()
  }

  private func pollAgents() async {
    guard let agents else { return }
    await exclusive("agents") {
      guard await agents.poll() else { return }
      let fresh = await agents.actions(after: lastAi)
      if let f = fresh.first {
        lastAi = f.at
        for a in fresh { bump(1, at: Time.parse(a.at) ?? Time.nowMs()) }
        actDirty = true
      }
      agentView = await agents.view()
      noteAgents()
      pushSoon()
    }
  }

  /// 「作業中」が「待っている」に変わったかは時刻で決まるので、ときどき見直す
  private func refreshAgentView() async {
    guard let agents else { return }
    let v = await agents.view()
    if v.sessions != agentView.sessions || v.actions != agentView.actions { agentView = v; publish() }
  }

  /// セッションが「作業中」から「指示待ち」に変わったら知らせる（サブエージェントは数が多いので知らせない）
  private func noteAgents() {
    for s in agentView.sessions where !s.sub {
      let k = s.agent + "|" + s.id
      let prev = aiPrev[k]
      if !aiFirst, let prev, prev.state != "idle", s.state == "idle" {
        notify("ai", "\(title)：\(s.agent == "codex" ? "Codex" : "Claude Code") の作業が終わりました", prev.text.isEmpty ? "返答して、次の指示を待っています" : "最後にしていたこと：" + prev.text, key: "ai|" + k + "|" + s.lastAt)
      }
      aiPrev[k] = (s.state, s.state == "idle" ? (prev?.text ?? "") : s.lastText)
    }
    aiFirst = false
  }
}

// MARK: - まとめて1回だけ動かす

@MainActor
final class Debounce {
  private var task: Task<Void, Never>?
  /// 前に頼んだものがまだ待っていれば取り消して、after 秒後に f を動かす
  func run(after: Double, _ f: @escaping @MainActor () async -> Void) {
    task?.cancel()
    task = Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(after * 1_000_000_000))
      if Task.isCancelled { return }
      // 動き始めたものは取り消さない（取り消しが本番の確かめなどに伝わらないよう、別の Task で動かす）
      Task { @MainActor in await f() }
    }
  }
  func cancel() { task?.cancel(); task = nil }
}
