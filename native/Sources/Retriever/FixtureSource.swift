// 画面を試すための ProjectSource。Node 版が出した JSON（state.json・series.json・docs.json・pins.json）を読むだけで、見張りはしない。
// フォルダは RETRIEVER_FIXTURES で渡す。config.json があれば、名前・カテゴリの順・資料のフォルダもそこから読む。
// 資料の中身は、プロジェクトのフォルダに本物のファイルがあればそれを出す。メモは覚えておくだけ（ファイルには書かない）。
import Foundation
import RetrieverCore

@MainActor
final class FixtureSource: ProjectSource {
  let root: String
  private(set) var title: String
  private(set) var state: ProjectState?
  private(set) var docs: [Doc] = []
  private(set) var pins: [PinnedDoc] = []
  private(set) var catOrder: [String] = []
  private(set) var memo: Memo
  private(set) var running = false
  var onChange: (() -> Void)?
  var onNotice: ((Notice) -> Void)?

  private let dir: URL?
  private var docsDir = "."
  private var configRoot: String?
  private var history: [(name: String, text: String)] = []
  private var lastKept = Date.distantPast

  init(root: String, fixtures: URL?) {
    self.root = root
    self.dir = fixtures
    title = URL(fileURLWithPath: root).lastPathComponent
    memo = FixtureSource.makeMemo(text: "", rev: 0, savedAt: nil)
  }

  // Memo には外から使える init が無いので、JSON を通して作る
  static func makeMemo(text: String, rev: Int, savedAt: String?) -> Memo {
    var o: [String: Any] = ["text": text, "rev": rev]
    if let s = savedAt { o["savedAt"] = s }
    let d = try! JSONSerialization.data(withJSONObject: o)
    return try! JSONDecoder().decode(Memo.self, from: d)
  }

  private func read<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
    guard let d = dir, let data = try? Data(contentsOf: d.appendingPathComponent(name)) else { return nil }
    do { return try JSONDecoder().decode(T.self, from: data) } catch { NSLog("fixture %@: %@", name, String(describing: error)); return nil }
  }

  private func load() {
    if let d = dir, let data = try? Data(contentsOf: d.appendingPathComponent("config.json")),
       let c = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      configRoot = c["root"] as? String
      docsDir = c["docsDir"] as? String ?? "."
      catOrder = c["catOrder"] as? [String] ?? []
      if let t = c["title"] as? String, configRoot == root { title = t }
    }
    state = read("state.json", ProjectState.self)
    docs = read("docs.json", [Doc].self) ?? []
    pins = read("pins.json", [PinnedDoc].self) ?? []
  }

  func start() {
    guard !running else { return }
    running = true
    load()
    onChange?()
    if ProcessInfo.processInfo.environment["RETRIEVER_DEBUG_NOTICE"] != nil {
      DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
        guard let self else { return }
        self.onNotice?(Notice(kind: "ai", title: "\(self.title)：Claude Code の作業が終わりました", body: "最後にしていたこと：試しの知らせ"))
      }
    }
  }

  func stop() { running = false }

  func refresh() { load(); onChange?() }

  func series(_ range: SeriesRange) async -> Series? { read("series.json", Series.self) }

  /// 資料の場所。プロジェクトのフォルダに無ければ、config.json の root から探す。
  private func fileURL(_ f: String) -> URL? {
    let rel: String
    if f.hasPrefix("pin:") {
      guard let p = pins.first(where: { $0.f == f }) else { return nil }
      rel = p.path
    } else {
      rel = docsDir == "." ? f : docsDir + "/" + f
    }
    for base in [root, configRoot].compactMap({ $0 }) {
      let u = URL(fileURLWithPath: base).appendingPathComponent(rel).standardizedFileURL
      if FileManager.default.fileExists(atPath: u.path) { return u }
    }
    return nil
  }

  func docContent(_ f: String) async -> DocContent {
    guard let u = fileURL(f) else { return .missing }
    let ext = u.pathExtension.lowercased()
    if ext == "html" || ext == "htm" { return .html(u) }
    guard let s = try? String(contentsOf: u, encoding: .utf8) else { return .missing }
    return .markdown(s)
  }

  func saveMemo(_ text: String) async throws -> Memo {
    // 5分ごとに前の版を1つ残す（Node 版と同じ考え方）
    if !memo.text.isEmpty, Date().timeIntervalSince(lastKept) > 300 {
      let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
      let name = String(format: "memo-%04d-%02d-%02d_%02d-%02d-%02d.md", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
      history.insert((name, memo.text), at: 0)
      lastKept = Date()
    }
    memo = FixtureSource.makeMemo(text: text, rev: memo.rev + 1, savedAt: When.iso(Date()))
    onChange?()
    return memo
  }

  func memoHistory() async -> [MemoVersion] { history.map { MemoVersion(name: $0.name, size: $0.text.utf8.count) } }

  func memoVersion(_ name: String) async -> String? { history.first { $0.name == name }?.text }
}
