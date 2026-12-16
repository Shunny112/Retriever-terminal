// 概要：いまの状態の表・必須の資料・いま作業していること・AI のセッション・最近保存したファイル・変化の記録。
import SwiftUI
import RetrieverCore

let agentNames = ["claude": "Claude Code", "codex": "Codex"]
func agentName(_ agent: String, _ sub: Bool) -> String { (agentNames[agent] ?? agent) + (sub ? "（サブエージェント）" : "") }

struct OverviewScreen: View {
  let m: ProjectModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScreenTitle(text: "概要")
      if let st = m.state {
        StatusTable(m: m, st: st)
        if !m.pins.isEmpty { PinsBlock(m: m) }
        if let a = st.activity, a.on.files || a.on.agents { ActivityBlocks(m: m, st: st, a: a) }
        EventsBlock(m: m, events: st.events)
      } else {
        Text("読み込んでいます").foregroundStyle(UI.sub)
      }
    }
  }
}

/// いまの作業の言葉：作業中 / 手が止まっている / 離れている
func workLabel(_ a: Activity, now: Date) -> (label: String, last: String) {
  let lastAi = a.actions.first?.at ?? ""
  let working = a.sessions.contains { $0.state != "idle" && When.secs($0.lastAt, now: now) < 90 }
  let last: String = [a.lastSave ?? "", lastAi].filter { !$0.isEmpty }.max { (When.date($0) ?? .distantPast) < (When.date($1) ?? .distantPast) } ?? ""
  let idle = When.secs(last, now: now)
  if working || idle < 120 { return ("作業中", last) }
  if idle < 15 * 60 { return ("手が止まっている", last) }
  return (last.isEmpty ? "動きなし" : "離れている", last)
}

// ---- いまの状態の表（名前 | 値 | くわしく）。色を付けるのは困っているときだけ ----
struct StatusTable: View {
  let m: ProjectModel
  let st: ProjectState

  struct Line: Identifiable { let go: Screen; let k: String; let v: String; let bad: Bool; let d: String; var id: String { k } }

  var lines: [Line] {
    var t: [Line] = []
    let now = m.now
    if let a = st.activity, a.on.files || a.on.agents {
      let w = workLabel(a, now: now)
      let live = a.sessions.filter { $0.state != "idle" && When.secs($0.lastAt, now: now) < 90 }.count
      t.append(Line(go: .overview, k: "いまの作業", v: w.label, bad: false, d: w.last.isEmpty ? "まだ動きはありません" : "最後の動き \(When.ago2(w.last, now: now))" + (live > 0 ? "・AI \(live)件が作業中" : "")))
    }
    let loc = st.repoDefs.filter { $0.local == true }.compactMap { st.local[$0.key] }.filter { $0.err == nil }
    if !loc.isEmpty {
      let ch = loc.reduce(0) { $0 + ($1.changed ?? 0) }, ah = loc.reduce(0) { $0 + ($1.ahead ?? 0) }, be = loc.reduce(0) { $0 + ($1.behind ?? 0) }
      let d = [ah > 0 ? "未 push \(ah)件" : "", be > 0 ? "未取り込み \(be)件" : ""].filter { !$0.isEmpty }.joined(separator: "・")
      t.append(Line(go: .local, k: "コミットしていない変更", v: "\(ch) ファイル", bad: false, d: d.isEmpty ? "リモートと同じ" : d))
    }
    if !st.siteDefs.isEmpty {
      let rs = st.siteDefs.compactMap { st.sites[$0.key] }, ok = rs.filter(\.ok).count
      let warn = st.siteDefs.contains { $0.expectAccess && st.sites[$0.key]?.access == false }
      t.append(Line(go: .sites, k: "本番", v: rs.isEmpty ? "確かめています" : "\(ok) / \(st.siteDefs.count) 応答あり", bad: !rs.isEmpty && ok < st.siteDefs.count, d: warn ? "Access なしで開けるサイトがあります" : "すべて読み取りだけで確認"))
    }
    let gh = st.repoDefs.filter { $0.repo != nil }
    if !gh.isEmpty {
      let open = gh.flatMap { st.repos[$0.key]?.open ?? [] }, fail = open.filter { $0.ci == "失敗あり" }.count
      t.append(Line(go: .github, k: "オープンの PR", v: "\(open.count)件", bad: fail > 0, d: fail > 0 ? "CI の失敗 \(fail)件" : open.isEmpty ? "レビュー待ちはありません" : "CI の失敗なし"))
    }
    return t
  }

  var body: some View {
    VStack(spacing: 0) {
      Hairline(strong: true)
      ForEach(lines) { l in
        Row(action: { if l.go != .overview { m.show(l.go) } }) {
          Text(l.k).foregroundStyle(UI.sub).lineLimit(1).col(190)
          Text(l.v).foregroundStyle(l.bad ? UI.red : UI.text).monospacedDigit().lineLimit(1).col(170)
          Text(l.d).font(UI.mono(12)).foregroundStyle(UI.faint).lineLimit(1).col(nil)
        }
      }
    }
    .padding(.bottom, 22)
  }
}

// ---- 必須の資料 ----
struct PinsBlock: View {
  let m: ProjectModel
  var body: some View {
    Block("必須の資料") {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 14, alignment: .top)], alignment: .leading, spacing: 2) {
        ForEach(Array(m.pins.enumerated()), id: \.element.f) { i, p in
          PinRow(no: i + 1, p: p, now: m.now) { m.openDoc(p.f) }
        }
      }
    }
  }
}

struct PinRow: View {
  let no: Int
  let p: PinnedDoc
  let now: Date
  let action: () -> Void
  @State private var hover = false
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text("\(no)").font(UI.mono(12)).foregroundStyle(UI.faint).frame(width: 16, alignment: .trailing)
      VStack(alignment: .leading, spacing: 1) {
        Text(p.title).foregroundStyle(p.ok ? UI.text : UI.red).lineLimit(2)
        Text(p.ok ? "\(p.name)・更新 \(When.ago(p.at, now: now))" : "ファイルが見つかりません").font(UI.small).foregroundStyle(UI.faint).lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 5)
    .background(hover ? UI.hover : .clear)
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture(perform: action)
  }
}

// ---- いま作業していること・AI・ファイル ----
struct ActivityBlocks: View {
  let m: ProjectModel
  let st: ProjectState
  let a: Activity

  var body: some View {
    let now = m.now
    let w = workLabel(a, now: now)
    Block("いま作業していること") {
      VStack(alignment: .leading, spacing: 4) {
        Text(w.label + (w.label == "手が止まっている" ? "（\(When.ago(w.last, now: now))から）" : w.label == "離れている" ? "（最後の動きは\(When.ago(w.last, now: now))）" : ""))
          .font(UI.mono(13, .medium))
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 18) { saveLine(now); aiLine(now) }
          VStack(alignment: .leading, spacing: 2) { saveLine(now); aiLine(now) }
        }
        .font(UI.mono(12)).foregroundStyle(UI.sub)
        ActivityStrip(a: a).padding(.top, 12)
      }
    }
    TwoCols {
      if a.on.agents { AISessions(a: a, now: now) }
      if a.on.files { RecentFiles(st: st, a: a, now: now) }
    }
  }

  @ViewBuilder func saveLine(_ now: Date) -> some View {
    if a.on.files { Text("最後の保存 " + (a.touches.first.map { "\(When.ago2($0.at, now: now))（\($0.path)）" } ?? "—")).lineLimit(1) }
  }
  @ViewBuilder func aiLine(_ now: Date) -> some View {
    if a.on.agents { Text("AI の最後の操作 " + (a.actions.first.map { "\(When.ago2($0.at, now: now))（\($0.text)）" } ?? "—")).lineLimit(1) }
  }
}

/// 直近12時間を10分ごとに区切った帯。動きが多いほど濃く塗る。
struct ActivityStrip: View {
  let a: Activity
  var body: some View {
    let bins = a.bins
    let m0 = max(1, bins.map { $0.count > 1 ? $0[1] : 0 }.max() ?? 1), m1 = max(1, bins.map { $0.count > 2 ? $0[2] : 0 }.max() ?? 1)
    VStack(alignment: .leading, spacing: 3) {
      if a.on.files { line("ファイルの保存", bins.map { $0.count > 1 ? $0[1] : 0 }, m0, UI.blue, "保存") }
      if a.on.agents { line("AI の操作", bins.map { $0.count > 2 ? $0[2] : 0 }, m1, UI.orange, "操作") }
      if bins.count > 48 {
        HStack {
          Text(When.hm(When.ms(bins[0][0]))); Spacer(); Text(When.hm(When.ms(bins[24][0]))); Spacer(); Text(When.hm(When.ms(bins[48][0]))); Spacer(); Text("今")
        }
        .font(UI.tiny).foregroundStyle(UI.faint).monospacedDigit()
        .padding(.leading, 112)
      }
    }
  }

  func line(_ label: String, _ v: [Double], _ max: Double, _ color: Color, _ what: String) -> some View {
    HStack(spacing: 8) {
      Text(label).font(UI.small).foregroundStyle(UI.faint).frame(width: 104, alignment: .leading).lineLimit(1)
      HStack(spacing: 2) {
        ForEach(Array(v.enumerated()), id: \.offset) { i, x in
          RoundedRectangle(cornerRadius: 1.5)
            .fill(x > 0 ? color.opacity(0.35 + 0.65 * min(1, x / max)) : UI.fill)
            .frame(maxWidth: .infinity)
            .help("\(When.hm(When.ms(a.bins[i][0])))〜 \(what) \(Int(x))回")
        }
      }
      .frame(height: 14)
    }
  }
}

struct AISessions: View {
  let a: Activity
  let now: Date

  func stateOf(_ s: AgentSession) -> (String, Bool) {
    if s.state == "idle" { return ("指示待ち", false) }
    return When.secs(s.lastAt, now: now) < 90 ? ("作業中", true) : ("動きなし（\(When.ago(s.lastAt, now: now))から）", false)
  }

  var body: some View {
    let live = a.sessions.filter { $0.state != "idle" }, waiting = a.sessions.filter { $0.state == "idle" }
    Block("AI のセッション") {
      HeadRow(cols: [("AI", 130, .leading), ("状態", 100, .leading), ("最後の操作", nil, .leading), ("時刻", 64, .trailing)])
      if live.isEmpty { EmptyLine(text: a.sessions.isEmpty ? "この6時間に、このプロジェクトで動いた Claude Code・Codex はありません。" : "いま動いている AI はありません。"); Hairline() }
      ForEach(live, id: \.id) { row($0) }
      if !waiting.isEmpty {
        Fold(title: "指示待ちのセッション \(waiting.count)件を見る") { ForEach(waiting, id: \.id) { row($0) } }
      }
      Text("AI の操作（新しい順）").font(UI.h3).padding(.top, 14).padding(.bottom, 6)
      Hairline()
      if a.actions.isEmpty { EmptyLine(text: "まだ記録はありません。") }
      ForEach(Array(a.actions.prefix(10).enumerated()), id: \.offset) { _, x in
        Row {
          Text(When.date(x.at).map { When.hms($0) } ?? "—").font(UI.mono(12)).foregroundStyle(UI.faint).monospacedDigit().col(64)
          (Text(agentName(x.agent, x.sub) + "  ").foregroundStyle(UI.faint).font(UI.small) + Text(x.text)).lineLimit(2).col(nil)
        }
      }
    }
  }

  func row(_ s: AgentSession) -> some View {
    let (t, busy) = stateOf(s)
    return Row {
      VStack(alignment: .leading, spacing: 1) {
        Text(agentName(s.agent, s.sub)).lineLimit(2)
        Text(s.id + ((s.where ?? ".") != "." ? "・" + (s.where ?? "") : "")).font(UI.tiny).foregroundStyle(UI.faint).lineLimit(1)
      }.col(130)
      Text(t).foregroundStyle(busy ? UI.text : UI.sub).lineLimit(2).col(100)
      Text(s.lastText).lineLimit(2).col(nil)
      Text(When.ago2(s.lastAt, now: now)).foregroundStyle(UI.sub).lineLimit(1).col(64, .trailing)
    }
  }
}

struct RecentFiles: View {
  let st: ProjectState
  let a: Activity
  let now: Date
  var body: some View {
    Block("最近保存したファイル") {
      HeadRow(cols: [("ファイル", nil, .leading), ("種類", 40, .leading), ("時刻", 64, .trailing)])
      if a.touches.isEmpty { EmptyLine(text: "まだ保存はありません。"); Hairline() }
      ForEach(Array(a.touches.prefix(10).enumerated()), id: \.offset) { _, f in
        Row {
          Text(f.path).font(UI.code()).lineLimit(1).truncationMode(.middle).col(nil).help(f.path)
          Text(f.kind).font(UI.small).foregroundStyle(UI.faint).col(40)
          Text(When.ago2(f.at, now: now)).foregroundStyle(UI.sub).lineLimit(1).col(64, .trailing)
        }
      }
      let loc = st.local.values.filter { $0.err == nil }
      if !loc.isEmpty {
        let ch = loc.reduce(0) { $0 + ($1.changed ?? 0) }, ad = loc.reduce(0) { $0 + ($1.added ?? 0) }, de = loc.reduce(0) { $0 + ($1.deleted ?? 0) }
        Text("コミットしていない変更は \(ch) ファイル、+\(ad) −\(de) 行です。").font(UI.mono(12)).foregroundStyle(UI.sub).padding(.top, 10)
      }
    }
  }
}

// ---- 変化の記録 ----
struct EventsBlock: View {
  let m: ProjectModel
  let events: [LogEvent]
  var body: some View {
    Block("変化の記録") {
      if events.isEmpty {
        EmptyLine(text: "まだ変化はありません。コミット、ブランチの切り替え、PR の作成やマージ、本番の版の変更があると、ここに出ます。")
      }
      ForEach(Array(events.prefix(12).enumerated()), id: \.offset) { _, e in row(e) }
      if events.count > 12 {
        Fold(title: "前の \(events.count - 12)件を見る") { ForEach(Array(events.dropFirst(12).enumerated()), id: \.offset) { _, e in row(e) } }
      }
    }
  }
  func row(_ e: LogEvent) -> some View {
    Row {
      Text(When.fmt(e.at)).font(UI.mono(12)).foregroundStyle(UI.faint).monospacedDigit().col(96)
      Text(e.text).col(nil)
      if m.isNewEvent(e) { Text("新しい").font(UI.tiny).foregroundStyle(PrefsStore.shared.accent) }
    }
  }
}
