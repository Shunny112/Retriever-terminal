// 1つの面で開いているプロジェクトの、画面の側の状態（どの画面か・どの資料か・メモの書きかけなど）。
// データは ProjectSource から受け取り、変わったら写し直す。
import AppKit
import SwiftUI
import RetrieverCore

enum Screen: String, CaseIterable {
  case overview, local, sites, github, docs, memo
  var label: String {
    switch self {
    case .overview: "概要"
    case .local: "手元の作業"
    case .sites: "本番"
    case .github: "GitHub"
    case .docs: "資料"
    case .memo: "メモ"
    }
  }
}

/// 外枠（面）に頼むこと
struct PaneActions {
  var splitRight: () -> Void = {}
  var splitDown: () -> Void = {}
  var revealInFinder: () -> Void = {}
  var openProject: (String) -> Void = { _ in }
  var isVisible: () -> Bool = { true }
}

@MainActor @Observable
final class ProjectModel {
  let source: any ProjectSource
  var actions = PaneActions()

  // データ（source の写し）
  private(set) var state: ProjectState?
  private(set) var docs: [Doc] = []
  private(set) var pins: [PinnedDoc] = []
  private(set) var running = false
  /// 「◯秒前」を進めるための今の時刻（5秒ごと）
  private(set) var now = Date()

  // 画面
  var screen: Screen = .overview { didSet { UserDefaults.standard.set(screen.rawValue, forKey: "tab:" + root) } }
  var sidebar = true { didSet { UserDefaults.standard.set(!sidebar, forKey: "side-off") } }
  var paletteOpen = false
  var notifyOpen = false
  var colorsOpen = false
  var refreshing = false
  /// 画面を変えたら、いちばん上まで戻すための印
  private(set) var scrollKey = 0

  // 資料
  var docCur = "" { didSet { UserDefaults.standard.set(docCur, forKey: "doc:" + root) } }
  var docQuery = ""
  var showOld = false
  var catOpen: [String: Bool] = [:]
  var docInfo = ""
  var docFocus = 0          // 「/」で資料の検索欄に移るための印

  // 変化の記録：最初に見たもの（これより後に来たものに印を付ける）
  private(set) var seenEvents: Set<String>?

  // 本番の応答のグラフ
  var range: SeriesRange = .h1 { didSet { loadSeries() } }
  private(set) var series: Series?

  // メモ
  var memoText = ""
  private(set) var memoSaved = ""
  private(set) var memoRev = 0
  private(set) var memoStatus = "読み込んでいます"
  private(set) var memoBad = false
  private(set) var memoConflict = false
  private var memoTimer: Timer?
  private var memoSaving = false
  var memoFocus = 0

  private var tick: Timer?
  private var seriesTimer: Timer?

  var root: String { source.root }
  var title: String { source.title }
  var catOrder: [String] { source.catOrder }

  init(source: any ProjectSource) {
    self.source = source
    let d = UserDefaults.standard
    screen = Screen(rawValue: d.string(forKey: "tab:" + source.root) ?? "") ?? .overview
    sidebar = !d.bool(forKey: "side-off")
    docCur = d.string(forKey: "doc:" + source.root) ?? ""
    source.onChange = { [weak self] in self?.pull() }
    source.onNotice = { [weak self] n in Notifier.shared.deliver(n, visible: self?.actions.isVisible() ?? false) }
    source.start()
    pull()
    memoLoad()
    tick = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in Task { @MainActor in self?.now = Date() } }
    seriesTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in Task { @MainActor in if self?.screen == .sites { self?.loadSeries() } } }
  }

  /// 面を閉じるとき
  func close() {
    if memoText != memoSaved { memoSave() }
    tick?.invalidate(); seriesTimer?.invalidate(); memoTimer?.invalidate()
    source.onChange = nil; source.onNotice = nil
    source.stop()
  }

  private func pull() {
    let first = state == nil
    state = source.state
    docs = source.docs
    pins = source.pins
    running = source.running
    if let st = state {
      let keys = Set(st.events.map { $0.at + $0.text })
      if seenEvents == nil { seenEvents = keys }
    }
    if first && state != nil && series == nil { loadSeries() }
    pickDefaultDoc()
    // メモがほかの所で書き換えられたとき
    let m = source.memo
    if m.rev != memoRev && !memoSaving {
      if memoText == memoSaved { applyMemo(m) } else { memoConflict = true; memoStatus = "別の画面で書き換えられました"; memoBad = true }
    }
    if !visible(screen) { screen = .overview }
  }

  func isNewEvent(_ e: LogEvent) -> Bool { seenEvents.map { !$0.contains(e.at + e.text) } ?? false }

  // ---- 画面 ----
  func visible(_ s: Screen) -> Bool {
    guard let st = state else { return s == .overview || s == .memo || (s == .docs && !(docs.isEmpty && pins.isEmpty)) }
    switch s {
    case .local: return st.repoDefs.contains { $0.local == true }
    case .sites: return !st.siteDefs.isEmpty
    case .github: return st.repoDefs.contains { $0.repo != nil }
    case .docs: return !(docs.isEmpty && pins.isEmpty)
    default: return true
    }
  }
  var screens: [Screen] { Screen.allCases.filter(visible) }

  func show(_ s: Screen) {
    guard visible(s) else { return }
    if screen != s { screen = s }
    scrollKey += 1
    if s == .sites { loadSeries() }
  }

  func refresh() {
    refreshing = true
    source.refresh()
    loadSeries()
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refreshing = false }
  }

  func loadSeries() {
    guard state?.siteDefs.isEmpty == false else { return }
    let r = range
    Task { [weak self] in
      guard let self else { return }
      let s = await self.source.series(r)
      if self.range == r { self.series = s }
    }
  }

  /// 1〜6・J・K・/ のキー（¥ と \ も、前からの使い方として残す）。使ったら true。
  func key(_ ch: String) -> Bool {
    if paletteOpen { return false }
    switch ch {
    case "1", "2", "3", "4", "5", "6":
      let all = Screen.allCases[Int(ch)! - 1]
      // 隠れている画面は飛ばさない（ページと同じ：その番号の画面が無ければ何もしない）
      if visible(all) { show(all); return true }
      return false
    case "j", "J": if screen == .docs { docStep(1); return true }
    case "k", "K": if screen == .docs { docStep(-1); return true }
    case "\\", "¥": sidebar.toggle(); return true
    case "/": if visible(.docs) { show(.docs); docFocus += 1; return true }
    default: break
    }
    return false
  }

  // ---- 資料 ----
  struct DocItem: Identifiable, Hashable { let f: String; let title: String; let sub: String; let old: Bool; let fresh: Bool; let missing: Bool; var id: String { f } }
  struct DocGroup: Identifiable { let name: String; let items: [DocItem]; let pinned: Bool; var id: String { (pinned ? "*" : "") + name } }

  var oldCount: Int { docs.filter(\.old).count }

  /// 左の一覧に出すもの（必須の資料と、カテゴリごと）
  var docGroups: [DocGroup] {
    var out: [DocGroup] = []
    if !pins.isEmpty {
      out.append(DocGroup(name: "必須の資料", items: pins.map { p in
        DocItem(f: p.f, title: p.title, sub: p.name + "・" + (p.ok ? When.ago(p.at, now: now) : "見つかりません"), old: false, fresh: false, missing: !p.ok)
      }, pinned: true))
    }
    let q = docQuery.trimmingCharacters(in: .whitespaces).lowercased()
    let hit = { (d: Doc) in (self.showOld || !d.old || d.f == self.docCur) && (q.isEmpty || d.title.lowercased().contains(q) || d.f.lowercased().contains(q)) }
    var cats: [String: [Doc]] = [:]
    for d in docs where hit(d) { cats[d.cat, default: []].append(d) }
    let order = catOrder
    func rank(_ c: String) -> Double { order.firstIndex(of: c).map(Double.init) ?? Double(order.count) - 1.5 }
    let names = cats.keys.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0.localizedStandardCompare($1) == .orderedAscending }
    for c in names {
      out.append(DocGroup(name: c, items: cats[c]!.map { d in
        DocItem(f: d.f, title: d.title, sub: d.f + "・" + When.ago(d.at, now: now), old: d.old, fresh: When.secs(d.at, now: now) < 86400, missing: false)
      }, pinned: false))
    }
    return out
  }

  func isOpen(_ g: DocGroup) -> Bool {
    if g.pinned { return catOpen["*"] ?? true }
    if !docQuery.trimmingCharacters(in: .whitespaces).isEmpty { return true }
    if g.items.contains(where: { $0.f == docCur }) { return true }
    return catOpen[g.name] ?? (g.items.count <= 8)
  }
  func toggle(_ g: DocGroup) { catOpen[g.pinned ? "*" : g.name] = !isOpen(g) }

  /// 一覧に並んでいる順（閉じたカテゴリの中も含める）
  var docOrder: [String] { docGroups.flatMap { $0.items.map(\.f) } }

  func docStep(_ d: Int) {
    let fs = docOrder
    guard let i = fs.firstIndex(of: docCur) else { if let f = fs.first { openDoc(f) }; return }
    let j = i + d
    if fs.indices.contains(j) { openDoc(fs[j]) }
  }

  func openDoc(_ f: String) {
    docCur = f
    docInfo = ""
    show(.docs)
  }

  func pickDefaultDoc() {
    if pins.contains(where: { $0.f == docCur }) || docs.contains(where: { $0.f == docCur }) { return }
    let first = catOrder.first
    docCur = (pins.first { $0.ok }?.f)
      ?? docs.first { $0.f.lowercased().hasPrefix("readme.") }?.f
      ?? docs.first { $0.cat == first && !$0.old }?.f
      ?? docs.first { !$0.old }?.f
      ?? docs.first?.f ?? ""
  }

  struct DocMeta { let title: String; let path: String }
  var docMeta: DocMeta? {
    if let p = pins.first(where: { $0.f == docCur }) { return DocMeta(title: p.title, path: "\(p.path)・必須の資料・更新 \(When.fmt(p.at))") }
    if let d = docs.first(where: { $0.f == docCur }) { return DocMeta(title: d.title, path: "\(d.f)・\(d.cat)・更新 \(When.fmt(d.at))") }
    return nil
  }
  /// 資料の更新時刻（変わったら読み直す）
  var docStamp: String {
    pins.first(where: { $0.f == docCur })?.at ?? docs.first(where: { $0.f == docCur })?.at ?? ""
  }

  // ---- メモ ----
  private func applyMemo(_ m: Memo) {
    memoText = m.text; memoSaved = m.text; memoRev = m.rev
    memoConflict = false; memoBad = false
    memoStatus = m.savedAt.map { "保存済み（\(stamp($0))）" } ?? "まだ何も書かれていません"
  }
  private func stamp(_ iso: String) -> String { When.date(iso).map { When.md($0) + " " + When.hms($0) } ?? "" }

  func memoLoad() { applyMemo(source.memo) }

  func memoEdited() {
    guard memoText != memoSaved else { return }
    memoStatus = "書きかけ（まもなく保存します）"; memoBad = false
    memoTimer?.invalidate()
    memoTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in Task { @MainActor in self?.memoSave() } }
  }

  func memoSave(force: Bool = false) {
    if memoSaving { return }
    if memoConflict && !force { return }
    let text = memoText
    if text == memoSaved && !force { return }
    memoSaving = true; memoTimer?.invalidate()
    memoStatus = "保存しています…"; memoBad = false
    Task {
      do {
        let m = try await source.saveMemo(text)
        memoSaved = text; memoRev = m.rev; memoConflict = false
        memoStatus = "保存しました（\(m.savedAt.map(stamp) ?? "")）"
        memoSaving = false
        if memoText != memoSaved { memoEdited() }
      } catch {
        memoSaving = false
        memoStatus = "保存できませんでした：\(error.localizedDescription)。書いた内容はこの画面に残っています。"; memoBad = true
      }
    }
  }

  func memoTakeTheirs() { applyMemo(source.memo) }
  func memoForce() { memoConflict = false; memoSave(force: true) }
}
