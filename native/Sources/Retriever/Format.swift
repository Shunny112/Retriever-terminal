// 時刻の読み取りと「◯分前」などの書き方。ページ（index.html）の fmt・ago・ago2 と同じ言葉にする。
import Foundation

enum When {
  nonisolated(unsafe) private static let withMs: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
  nonisolated(unsafe) private static let plain: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()

  static func date(_ iso: String?) -> Date? {
    guard let s = iso, !s.isEmpty else { return nil }
    return withMs.date(from: s) ?? plain.date(from: s)
  }

  static func secs(_ iso: String?, now: Date = Date()) -> Double {
    guard let d = date(iso) else { return .infinity }
    return now.timeIntervalSince(d)
  }

  /// 今 / 5分前 / 3時間前 / 2日前
  static func ago(_ iso: String?, now: Date = Date()) -> String {
    let s = secs(iso, now: now)
    if s == .infinity { return "" }
    if s < 60 { return "今" }
    if s < 3600 { return "\(Int(s / 60))分前" }
    if s < 86400 { return "\(Int(s / 3600))時間前" }
    return "\(Int(s / 86400))日前"
  }

  /// たった今 / 12秒前 / それより前は ago と同じ
  static func ago2(_ iso: String?, now: Date = Date()) -> String {
    let s = secs(iso, now: now)
    if s == .infinity { return "—" }
    if s < 10 { return "たった今" }
    if s < 60 { return "\(Int(s))秒前" }
    return ago(iso, now: now)
  }

  private static let cal = Calendar(identifier: .gregorian)

  /// 12/16 22:04
  static func fmt(_ iso: String?) -> String {
    guard let d = date(iso) else { return "—" }
    return md(d) + " " + hm(d)
  }
  static func md(_ d: Date) -> String { let c = cal.dateComponents([.month, .day], from: d); return "\(c.month!)/\(c.day!)" }
  static func hm(_ d: Date) -> String { let c = cal.dateComponents([.hour, .minute], from: d); return String(format: "%02d:%02d", c.hour!, c.minute!) }
  static func hms(_ d: Date) -> String { let c = cal.dateComponents([.hour, .minute, .second], from: d); return String(format: "%02d:%02d:%02d", c.hour!, c.minute!, c.second!) }
  static func hm(_ iso: String?) -> String { date(iso).map { hm($0) } ?? "—" }
  static func ms(_ t: Double) -> Date { Date(timeIntervalSince1970: t / 1000) }
  static func iso(_ d: Date) -> String { withMs.string(from: d) }
}

// Node 版は「エラーなし」を "" で出すことがあるので、空の文字はエラーなしとして読む
import RetrieverCore
extension LocalState { var err: String? { error?.isEmpty == false ? error : nil } }
extension RepoState { var err: String? { error?.isEmpty == false ? error : nil } }
extension SiteState { var err: String? { error?.isEmpty == false ? error : nil } }
