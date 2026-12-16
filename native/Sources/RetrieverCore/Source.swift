// 画面の側が読む側に求めること（ProjectSource）と、どのプロジェクトでも同じもの（好み・登録してあるプロジェクト）。
// 読む側は ProjectEngine（本物）が、画面を試すときは FixtureSource（Node 版の JSON を読むだけ）がこれを満たす。
import Foundation

// MARK: - 1つのプロジェクトのデータを出すもの

public enum SeriesRange: String, CaseIterable, Sendable { case h1 = "1h", h6 = "6h", h24 = "24h", d7 = "7d" }

public enum DocContent: Sendable {
  case markdown(String)           // .md：本文
  case html(URL)                  // .html：ファイルの場所（開いたときだけ WebKit で出す）
  case missing                    // 見つからない
}

public struct MemoVersion: Codable, Hashable, Sendable {
  public var name: String         // 前の版のファイル名（保存した時刻を含む）
  public var size: Int
  public init(name: String, size: Int) { self.name = name; self.size = size }
}

// お知らせ（Mac の通知に出すもの）。種類は Node 版の eventKind と同じ言葉：ai / sites / github / local / docs / update / test
public struct Notice: Hashable, Sendable {
  public var kind: String
  public var title: String
  public var body: String
  public init(kind: String, title: String, body: String) { self.kind = kind; self.title = title; self.body = body }
}

@MainActor
public protocol ProjectSource: AnyObject {
  var root: String { get }
  var title: String { get }
  var state: ProjectState? { get }        // まだ1回も読んでいなければ nil
  var docs: [Doc] { get }
  var pins: [PinnedDoc] { get }
  var catOrder: [String] { get }
  var memo: Memo { get }
  var running: Bool { get }               // 見張りを動かしているか
  /// state・docs・pins・memo のどれかが変わったら呼ぶ（画面が描き直す）
  var onChange: (() -> Void)? { get set }
  /// お知らせを出すときに呼ぶ（画面の側が、窓を見ているかなどを見て Mac の通知にする）
  var onNotice: ((Notice) -> Void)? { get set }
  func start()                            // 見張りと定期的な確認を始める
  func stop()
  func refresh()                          // 「確かめる」：すぐに全部を読み直す
  func series(_ range: SeriesRange) async -> Series?
  func docContent(_ f: String) async -> DocContent   // f は Doc.f か PinnedDoc.f（"pin:0" など）
  func saveMemo(_ text: String) async throws -> Memo
  func memoHistory() async -> [MemoVersion]
  func memoVersion(_ name: String) async -> String?
}

// MARK: - 好み（~/.dev-status/prefs.json。Node 版と同じファイル・同じ形）

public struct NotifyPrefs: Codable, Hashable, Sendable {
  public var on = true, ai = true, sites = true, github = true, local = false, docs = false
  public init() {}
}

public struct Prefs: Codable, Hashable, Sendable {
  public var theme: String? = "system"    // light / dark / system（アプリでは使わないが、ブラウザ版のために残す）
  public var accent: String? = ""         // "#rrggbb" か ""（はじめの色）
  public var bg: String? = ""             // "" / paper / sky / leaf / fuji / sakura / "#rrggbb"
  public var font: String? = ""           // "" 標準（アプリは等幅） / mono / sans / maru（丸ゴシック） / mincho（明朝）
  public var notify: NotifyPrefs? = NotifyPrefs()
  public var welcomedAt: String?
  public var autoUpdate: Bool?
  public init() {}
}

public enum Home {
  /// ~/.dev-status（DEV_STATUS_HOME があればそこ）
  public static var dir: URL {
    if let h = ProcessInfo.processInfo.environment["DEV_STATUS_HOME"], !h.isEmpty { return URL(fileURLWithPath: h) }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".dev-status")
  }

  public static func readPrefs() -> Prefs {
    guard let d = try? Data(contentsOf: dir.appendingPathComponent("prefs.json")),
          let p = try? JSONDecoder().decode(Prefs.self, from: d) else { return Prefs() }
    return p
  }

  /// 知らないキー（ブラウザ版だけが使うもの）は消さずに、渡したキーだけを上書きする
  public static func savePrefs(_ p: Prefs) {
    let url = dir.appendingPathComponent("prefs.json")
    var obj = ((try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
    if let d = try? JSONEncoder().encode(p), let mine = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { for (k, v) in mine { obj[k] = v } }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) { try? out.write(to: url, options: .atomic) }
  }

  /// 登録してあるプロジェクト（~/.dev-status/projects.json）。新しく開いた順。フォルダが無くなったものは除く。
  public static func projects() -> [ProjectEntry] {
    guard let d = try? Data(contentsOf: dir.appendingPathComponent("projects.json")),
          let j = try? JSONSerialization.jsonObject(with: d) as? [String: [String: Any]] else { return [] }
    return j.filter { FileManager.default.fileExists(atPath: $0.key) }
      .map { ProjectEntry(root: $0.key, title: $0.value["title"] as? String ?? URL(fileURLWithPath: $0.key).lastPathComponent, lastOpenedAt: $0.value["lastOpenedAt"] as? String) }
      .sorted { ($0.lastOpenedAt ?? "") > ($1.lastOpenedAt ?? "") }
  }

  /// 開いたことを残す（ほかのキーは消さない）
  public static func touchProject(_ root: String, title: String) {
    let url = dir.appendingPathComponent("projects.json")
    var j = ((try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
    var e = j[root] as? [String: Any] ?? [:]
    e["title"] = title
    e["lastOpenedAt"] = ISO8601DateFormatter.withMs.string(from: Date())
    j[root] = e
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let out = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys]) { try? out.write(to: url, options: .atomic) }
  }
}

public extension ISO8601DateFormatter {
  /// Node の toISOString() と同じ形（2026-12-16T12:33:36.314Z）
  nonisolated(unsafe) static let withMs: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
}
