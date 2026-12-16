// AI（Claude Code と Codex）がこのプロジェクトで今なにをしているかを、それぞれの作業記録（.jsonl）から読み取る。
// 読み方は Node 版の agents.mjs と同じ。
// - 読むだけで、書き込みはしない。指示の文面や AI の返答の中身は取り出さない（「指示を受けた」「◯◯を編集」のような要約だけ）。
// - コマンドは Claude Code が付けた説明文だけを出し、説明が無いときは先頭の語だけを出す（引数に秘密が入ることがあるため）。
// - Claude Code: <設定フォルダ>/projects/<作業フォルダを符号化した名前>/*.jsonl（サブエージェントは <セッション>/subagents/*.jsonl）
// - Codex: <CODEX_HOME>/sessions/年/月/日/rollout-*.jsonl
// Node 版は3秒ごとに見に行くが、こちらはフォルダの変化を知らせてもらったときだけ読む（ProjectEngine が見張りを持つ）。
import Foundation

actor AgentWatcher {
  static let day: Double = 24 * 3600e3
  static let firstRead = 1 << 20  // 初めて読むファイルは末尾 1MB だけ読む

  let root: String
  let encRoot: String
  private let home = P.home

  private struct FileRef { var f: String; var agent: String; var sub = false; var parent = "" }
  private struct FileState { var offset: Int; var rest = Data(); var skipFirst: Bool }
  private final class Sess {
    let key: String, agent: String, id: String, sub: Bool
    var cwd = "", related = false, lastAt = "", lastText = "", state = "", startedAt = "", count = 0
    init(key: String, agent: String, id: String, sub: Bool) { self.key = key; self.agent = agent; self.id = id; self.sub = sub }
  }

  private var files: [String: FileState] = [:]
  private var sessions: [String: Sess] = [:]
  private var sessionOrder: [String] = []   // Map の順（作った順）
  private var actions: [AgentAction] = []    // 新しい順
  private var seen = Set<String>()

  init(root: String) {
    self.root = root
    self.encRoot = AgentWatcher.enc(root)
  }

  /// 作業フォルダの名前の符号化（英数字以外を "-" に。JS と同じく UTF-16 の1単位ごと）
  static func enc(_ p: String) -> String {
    String(decoding: p.utf16.map { c -> UInt16 in
      (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ? c : 45
    }, as: UTF16.self)
  }

  private func inside(_ p: String) -> Bool { P.inside(p, root) }
  private func rel(_ p: String) -> String { let r = P.relative(root, p); return r.isEmpty ? "." : r }

  // MARK: 探す場所

  /// Claude Code の設定フォルダ: CLAUDE_CONFIG_DIR と、ホーム直下の .claude / .claude-* のうち projects/ を持つもの
  nonisolated static func claudeDirs(home: String) -> [String] {
    var out: [String] = []
    if let c = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !c.isEmpty { out.append(P.resolve(FileManager.default.currentDirectoryPath, c)) }
    for e in FS.readdir(home) ?? [] where e.isDir && Re.test(e.name, "^\\.claude(-|$)") {
      let p = home + "/" + e.name
      if !out.contains(p) { out.append(p) }
    }
    return out.map { $0 + "/projects" }.filter { FS.isDir($0) }
  }

  nonisolated static func codexSessions(home: String) -> String {
    if let c = ProcessInfo.processInfo.environment["CODEX_HOME"], !c.isEmpty { return P.resolve(FileManager.default.currentDirectoryPath, c) + "/sessions" }
    return home + "/.codex/sessions"
  }

  /// 見張るフォルダ（変化があったら poll する）
  func watchRoots() -> [String] {
    var out = AgentWatcher.claudeDirs(home: home)
    let cx = AgentWatcher.codexSessions(home: home)
    if FS.isDir(cx) { out.append(cx) }
    return out
  }

  /// 変化のあった場所が、このプロジェクトに関係しうるか（ほかのプロジェクトの記録の変化では読みに行かない）
  nonisolated func relevant(_ path: String, claudeBases: [String], codex: String) -> Bool {
    if path.hasPrefix(codex + "/") { return path.hasSuffix(".jsonl") }
    for b in claudeBases where path.hasPrefix(b + "/") {
      let name = path.dropFirst(b.count + 1).split(separator: "/").first.map(String.init) ?? ""
      return name.hasPrefix(encRoot) || encRoot.hasPrefix(name)
    }
    return false
  }

  private func recent(_ f: String, _ since: Double) -> Bool {
    guard let s = FS.stat(f) else { return false }
    return s.isFile && s.mtimeMs > since
  }

  private func listFiles() -> [FileRef] {
    let since = Time.nowMs() - Self.day
    var out: [FileRef] = []
    for base in AgentWatcher.claudeDirs(home: home) {
      guard let dirs = FS.readdir(base) else { continue }
      for d in dirs {
        // このプロジェクトの中か、その親のフォルダで開いたセッションだけを候補にする
        guard d.isDir, d.name.hasPrefix(encRoot) || encRoot.hasPrefix(d.name) else { continue }
        let dir = base + "/" + d.name
        guard let ents = FS.readdir(dir) else { continue }
        for e in ents {
          if e.isFile && e.name.hasSuffix(".jsonl") { if recent(dir + "/" + e.name, since) { out.append(FileRef(f: dir + "/" + e.name, agent: "claude")) } }
          else if e.isDir {
            let sd = dir + "/" + e.name + "/subagents"
            for s in FS.readdir(sd) ?? [] where s.name.hasSuffix(".jsonl") && recent(sd + "/" + s.name, since) {
              out.append(FileRef(f: sd + "/" + s.name, agent: "claude", sub: true, parent: e.name))
            }
          }
        }
      }
    }
    let codex = AgentWatcher.codexSessions(home: home)
    let now = Time.nowMs()
    for t in [now, now - Self.day] {
      var tt = time_t(t / 1000), tmv = tm()
      localtime_r(&tt, &tmv)
      let dir = codex + String(format: "/%d/%02d/%02d", Int(tmv.tm_year) + 1900, Int(tmv.tm_mon) + 1, Int(tmv.tm_mday))
      for n in FS.readdir(dir) ?? [] where n.name.hasSuffix(".jsonl") && recent(dir + "/" + n.name, since) {
        out.append(FileRef(f: dir + "/" + n.name, agent: "codex"))
      }
    }
    return out
  }

  // MARK: 操作を短い日本語にする

  private struct Info { var text: String; var file = ""; var hit: Bool; var kind: String }

  private func claudeTool(_ name: String, _ input: ClaudeToolInput, _ cwd: String) -> Info {
    let fp = input.file_path.truthy ? input.file_path!.str : input.notebook_path.orEmpty
    let base = cwd.isEmpty ? root : cwd
    let abs = fp.isEmpty ? "" : P.resolve(base, fp)
    let hit = inside(abs)
    let wher = abs.isEmpty ? "" : (hit ? rel(abs) : "プロジェクトの外のファイル")
    switch name {
    case "Edit", "MultiEdit", "Write", "NotebookEdit": return Info(text: "編集: \(wher)", file: hit ? rel(abs) : "", hit: hit, kind: "edit")
    case "Read": return Info(text: "読む: \(wher)", file: hit ? rel(abs) : "", hit: hit, kind: "read")
    case "Bash":
      let cmd = input.command.orEmpty
      var t = Str.short(input.description.orEmpty)
      if t.isEmpty { t = cmd.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? "" }
      if t.isEmpty { t = "コマンド" }
      return Info(text: "実行: \(t)", hit: cmd.contains(root), kind: "run")
    case "Grep", "Glob":
      let p = input.path.truthy ? input.path!.str : "."
      return Info(text: "ファイルを検索", hit: inside(P.resolve(base, p)) && input.path.truthy, kind: "read")
    case "WebFetch", "WebSearch": return Info(text: "Web を調べる", hit: false, kind: "web")
    case "Agent", "Task":
      let d = Str.short(input.description.orEmpty, 40)
      return Info(text: "サブエージェントに依頼: \(d.isEmpty ? "作業" : d)", hit: false, kind: "agent")
    case "Skill": return Info(text: "スキルを使う: \(Str.short(input.skill.orEmpty, 40))", hit: false, kind: "agent")
    case "TodoWrite", "TaskCreate", "TaskUpdate": return Info(text: "作業の段取りを更新", hit: false, kind: "plan")
    default:
      if name.hasPrefix("mcp__") {
        let parts = name.components(separatedBy: "__")
        return Info(text: "外部ツール: \(parts.count > 1 && !parts[1].isEmpty ? parts[1] : name)", hit: false, kind: "other")
      }
      return Info(text: "ツール: \(name)", hit: false, kind: "other")
    }
  }

  private func codexTool(_ name: String, _ raw: String, _ cwd: String) -> Info {
    let base = cwd.isEmpty ? root : cwd
    if name == "apply_patch" || Re.test(raw, "\\*\\*\\* (Update|Add|Delete) File: ") {
      let all = Re.matches(raw, "\\*\\*\\* (?:Update|Add|Delete) File: (.+)").compactMap { $0[1] }.map { P.resolve(base, $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
      let mine = all.filter(inside)
      let text = mine.isEmpty ? "プロジェクトの外のファイル" : mine.prefix(3).map(rel).joined(separator: "、") + (mine.count > 3 ? " ほか\(mine.count - 3)件" : "")
      return Info(text: "編集: \(text)", file: mine.first.map(rel) ?? "", hit: !mine.isEmpty, kind: "edit")
    }
    if Re.test(name, "^(shell|exec|exec_command|local_shell|container\\.exec)$") { return Info(text: "コマンドを実行", hit: raw.contains(root), kind: "run") }
    if name == "spawn_agent" { return Info(text: "サブエージェントに依頼", hit: false, kind: "agent") }
    if Re.test(name, "web|search", .caseInsensitive) { return Info(text: "Web を調べる", hit: false, kind: "web") }
    return Info(text: "ツール: \(name)", hit: false, kind: "other")
  }

  // MARK: セッションと操作

  private func sess(_ key: String, _ agent: String, _ id: String, _ sub: Bool) -> Sess {
    if let s = sessions[key] { return s }
    let s = Sess(key: key, agent: agent, id: id, sub: sub)
    sessions[key] = s; sessionOrder.append(key)
    return s
  }

  private func act(_ s: Sess, _ at: String, _ info: Info, _ id: String) {
    if !id.isEmpty {
      if seen.contains(id) { return }
      seen.insert(id)
      if seen.count > 5000 { seen.removeAll() }
    }
    guard inside(s.cwd) || info.hit else { return }
    s.related = true; s.count += 1
    if s.lastAt.isEmpty || at >= s.lastAt { s.lastAt = at; s.lastText = info.text; s.state = "work" }
    actions.append(AgentAction(at: at, agent: s.agent, sub: s.sub, session: s.id, text: info.text, file: info.file, kind: info.kind))
  }

  private func mark(_ s: Sess, _ at: String, _ state: String, _ text: String) {
    guard inside(s.cwd) || s.related else { return }
    if s.lastAt.isEmpty || at >= s.lastAt { s.lastAt = at; s.state = state; if !text.isEmpty { s.lastText = text } }
    if inside(s.cwd) && !text.isEmpty {
      actions.append(AgentAction(at: at, agent: s.agent, sub: s.sub, session: s.id, text: text, file: "", kind: state == "idle" ? "done" : "prompt"))
    }
  }

  private func claudeLine(_ F: FileRef, _ o: ClaudeLine) {
    let id = o.sessionId.truthy ? o.sessionId!.str : Self.stem(F.f)
    let s = sess("c:" + (F.sub ? F.f : id), "claude", Str.jsPrefix(F.sub ? F.parent : id, 8), F.sub)
    if o.cwd.truthy { s.cwd = o.cwd!.str }
    guard o.timestamp.truthy else { return }
    let at = o.timestamp!.str
    if s.startedAt.isEmpty { s.startedAt = at }
    var hasText = false, blocks: [ClaudeBlock] = []
    switch o.content {
    case .string: hasText = true
    case .blocks(let b): blocks = b; hasText = b.contains { $0.type == "text" }
    default: break
    }
    if o.type == "user", !o.isSidechain.truthy, !o.isMeta.truthy, hasText, o.originKind == "human" { mark(s, at, "work", "指示を受けた") }
    if o.type == "assistant", case .blocks = o.content {
      for b in blocks where b.type == "tool_use" {
        act(s, at, claudeTool(b.name ?? "", b.input ?? ClaudeToolInput(), s.cwd), b.id.orEmpty)
      }
      if o.stopReason == "end_turn" { mark(s, at, "idle", F.sub ? "" : "返答して、次の指示を待っている") }
    }
  }

  private func codexLine(_ F: FileRef, _ o: CodexLine) {
    let s = sess("x:" + F.f, "codex", Str.jsSuffix(Self.stem(F.f), 8), false)
    guard o.timestamp.truthy else { return }
    let at = o.timestamp!.str
    if o.type == "session_meta" || o.type == "turn_context" {
      if o.pCwd.truthy { s.cwd = o.pCwd!.str } else if o.cwd.truthy { s.cwd = o.cwd!.str }
      if s.startedAt.isEmpty { s.startedAt = at }
      return
    }
    if o.type == "event_msg" && o.pType == "task_started" { return mark(s, at, "work", "指示を受けた") }
    if o.type == "event_msg" && o.pType == "task_complete" { return mark(s, at, "idle", "返答して、次の指示を待っている") }
    if o.type == "response_item", o.pType == "function_call" || o.pType == "custom_tool_call" || o.pType == "local_shell_call" {
      // JS の p.arguments ?? p.input ?? JSON.stringify(p.action || {}) と、そのあとの String(raw || "")
      let raw: String
      if let r = o.pArguments ?? o.pInput { raw = r.truthy ? r.str : "" }
      else if let act = o.pAction, case .obj = act { raw = act.text }
      else if let act = o.pAction, case .arr = act { raw = act.text }
      else { raw = "{}" }
      let name = o.pName.truthy ? o.pName!.str : (o.pType ?? "")
      act(s, at, codexTool(name, raw, s.cwd), o.pCallId.truthy ? o.pCallId!.str : o.pId.orEmpty)
    }
  }

  static func stem(_ f: String) -> String { let b = P.basename(f); return b.hasSuffix(".jsonl") ? String(b.dropLast(6)) : b }

  // MARK: 読む

  private func readNew(_ F: FileRef) -> Bool {
    guard let st = FS.stat(F.f) else { return false }
    let size = Int(st.size)
    if files[F.f] == nil {
      let skip = size > Self.firstRead
      files[F.f] = FileState(offset: max(0, size - Self.firstRead), skipFirst: skip)
      // Codex の cwd は1行目にしかないので、途中から読むときも1行目だけは読む
      if F.agent == "codex" && skip, let h = FileHandle(forReadingAtPath: F.f) {
        let d = (try? h.read(upToCount: 65536)) ?? Data()
        try? h.close()
        let line = d.split(separator: 0x0A, maxSplits: 1, omittingEmptySubsequences: false).first ?? Data()
        if let o = try? JSONDecoder().decode(CodexLine.self, from: Data(line)) { codexLine(F, o) }
      }
    }
    var r = files[F.f]!
    if size < r.offset { r.offset = 0; r.rest = Data() }
    if size == r.offset { files[F.f] = r; return false }
    let len = min(size - r.offset, 8 << 20)
    // 前の残り（行の途中）に、新しく書き足された分を続けて読み込む（バッファは1つだけ作る）
    var buf = Data(count: r.rest.count + len)
    let fd = open(F.f, O_RDONLY)
    guard fd >= 0 else { return false }
    let got = buf.withUnsafeMutableBytes { p -> Int in
      _ = r.rest.copyBytes(to: p.bindMemory(to: UInt8.self))
      return pread(fd, p.baseAddress! + r.rest.count, len, off_t(r.offset))
    }
    close(fd)
    guard got > 0 else { return false }
    if got < len { buf.removeLast(len - got) }
    r.offset += got
    let before = actions.count
    let dec = JSONDecoder()
    var start = buf.startIndex, n = 0, first = r.skipFirst, skipped = 0
    while let nl = buf[start...].firstIndex(of: 0x0A) {
      let l = buf[start..<nl]
      start = nl + 1
      n += 1
      if first { first = false; skipped = 1; continue }   // 途中から読み始めたときの、切れた1行目
      if l.isEmpty || l.count > 4 << 20 { continue }
      // 読むのに使った一時的なものは、1行ごとに手放す
      autoreleasepool {
        if F.agent == "claude" { if let o = try? dec.decode(ClaudeLine.self, from: l) { claudeLine(F, o) } }
        else if let o = try? dec.decode(CodexLine.self, from: l) { codexLine(F, o) }
      }
    }
    r.skipFirst = false
    r.rest = buf.subdata(in: start..<buf.endIndex)   // 残りは写して持つ（大きなバッファを持ち続けない）
    files[F.f] = r
    return actions.count != before || n - skipped > 0
  }

  /// 新しく書き足された分を読む。何か読めたら true
  func poll() -> Bool {
    var changed = false
    for F in listFiles() where readNew(F) { changed = true }
    if changed {
      actions = actions.nodeSortedDesc(by: \.at)
      if actions.count > 300 { actions.removeSubrange(300...) }
      // 読み終わった記録のために使ったメモリを、OS に返す（返さないと、使い終わっても大きいまま残る）
      malloc_zone_pressure_relief(nil, 0)
    }
    return changed
  }

  /// 画面に出す形。6時間以内に動いたセッションだけを出す
  func view() -> (sessions: [AgentSession], actions: [AgentAction]) {
    let t = Time.nowMs(), cut = Time.iso(t - 6 * 3600e3)
    let list = sessionOrder.compactMap { sessions[$0] }
      .filter { $0.related || inside($0.cwd) }
      .filter { !$0.lastAt.isEmpty && $0.lastAt > cut }
      .map { s -> AgentSession in
        let idle = (t - (Time.parse(s.lastAt) ?? .nan)) / 1000
        let state = s.state == "idle" ? "idle" : (idle < 90 ? "work" : "quiet")
        return AgentSession(agent: s.agent, sub: s.sub, id: s.id, lastAt: s.lastAt, lastText: s.lastText, state: state, count: s.count, startedAt: s.startedAt,
                            where: s.cwd.isEmpty ? "" : (inside(s.cwd) ? rel(s.cwd) : "親のフォルダ"))
      }
    return (Array(list.nodeSortedDesc(by: \.lastAt).prefix(12)), Array(actions.prefix(60)))
  }

  /// 画面に出す60件のうち、lastAi より新しい操作（新しい順。Node 版と同じく60件の中から選ぶ）
  func actions(after lastAi: String) -> [AgentAction] { actions.prefix(60).filter { lastAi.isEmpty || $0.at > lastAi } }
}
