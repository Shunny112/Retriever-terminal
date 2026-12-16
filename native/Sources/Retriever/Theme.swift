// 色・文字・好み（色と背景、お知らせ）。
// 面の中は、これまでのページの data-skin="pane" と同じ色にそろえる。いつも暗い色で出す。
import AppKit
import SwiftUI
import RetrieverCore

// ---- 色を作る ----
func hexRGB(_ s: String?) -> (Double, Double, Double)? {
  guard var h = s?.trimmingCharacters(in: .whitespaces), h.hasPrefix("#"), h.count == 7 else { return nil }
  h.removeFirst()
  guard let v = Int(h, radix: 16) else { return nil }
  return (Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
}

extension Color {
  init(rgb r: Int, _ g: Int, _ b: Int, _ a: Double = 1) { self.init(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: a) }
  init?(hex: String?) { guard let (r, g, b) = hexRGB(hex) else { return nil }; self.init(.sRGB, red: r, green: g, blue: b, opacity: 1) }
}

extension NSColor {
  /// 自分に other を t の割合で混ぜる（透明度は自分のまま）
  func mixed(with other: NSColor, _ t: CGFloat) -> NSColor {
    guard let a = usingColorSpace(.sRGB), let b = other.usingColorSpace(.sRGB) else { return self }
    return NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
                   green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                   blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t, alpha: a.alphaComponent)
  }
  static func hex(_ s: String?) -> NSColor? { hexRGB(s).map { NSColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 1) } }
}

// ---- 面の中の色と文字 ----
enum UI {
  static let text = Color(rgb: 228, 227, 232)
  static let sub = Color(rgb: 163, 161, 171)
  static let faint = Color(rgb: 111, 109, 120)
  static let line = Color.white.opacity(0.075)
  static let line2 = Color.white.opacity(0.13)
  static let hover = Color.white.opacity(0.045)
  static let sel = Color.white.opacity(0.08)
  static let fill = Color.white.opacity(0.055)
  static let fill0 = Color.white.opacity(0.02)
  static let green = Color(rgb: 72, 195, 105)
  static let blue = Color(rgb: 110, 160, 255)
  static let yellow = Color(rgb: 229, 192, 123)
  static let red = Color(rgb: 255, 107, 107)
  static let orange = Color(rgb: 255, 138, 92)
  /// グラフの線の色（3つまで。4つ目からは表だけに出す）
  static let series: [Color] = [blue, orange, green]
  /// 浮かせて出すもの（⌘K など）の地
  static let glass = Color(rgb: 30, 34, 46).opacity(0.98)

  /// 画面の文字。好みの「文字」（prefs.font）で字体が変わる。名前は mono のままだが、等幅とはかぎらない。
  @MainActor static func mono(_ size: CGFloat = 12.5, _ weight: Font.Weight = .regular) -> Font { face(PrefsStore.shared.prefs.font ?? "", size, weight) }
  /// 字体の見本などで、決まった字体を使うとき
  static func face(_ key: String, _ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    switch key {
    case "sans": return .system(size: size, weight: weight)
    case "maru": return .custom("Hiragino Maru Gothic ProN", size: size).weight(weight)
    case "mincho": return .custom("Hiragino Mincho ProN", size: size).weight(weight)
    default: return .system(size: size, weight: weight, design: .monospaced)   // 標準・等幅：SF Mono（かなはヒラギノ角ゴ）
    }
  }
  /// コードや場所は、選んだ字体にかかわらず等幅で出す
  static func code(_ size: CGFloat = 12) -> Font { .system(size: size, design: .monospaced) }
  @MainActor static var body: Font { mono() }
  @MainActor static var small: Font { mono(11.5) }
  @MainActor static var tiny: Font { mono(11) }
  @MainActor static var h2: Font { mono(15, .semibold) }
  @MainActor static var h3: Font { mono(12.5, .semibold) }
}

/// 文字の選び方（ページの FONTS と同じ）
let fontChoices: [(String, String)] = [("", "標準"), ("mono", "等幅"), ("sans", "ゴシック"), ("maru", "丸ゴシック"), ("mincho", "明朝")]

// ---- 好み（~/.dev-status/prefs.json。ブラウザ版と同じファイル）----
// 色：選んでいる所や印の色。背景：面の地に混ぜる色。
let accentChoices: [(String, String)] = [("赤", "#ef4f4f"), ("橙", "#f07a2a"), ("黄", "#d9a01c"), ("緑", "#28a35a"), ("青", "#2f7ae5"), ("藍", "#5b5bd6"), ("紫", "#8b5cf6"), ("桃", "#e0559b"), ("灰", "#6b6b73")]
let bgChoices: [(String, String, String)] = [("paper", "紙", "#d9a441"), ("sky", "空", "#3b82f6"), ("leaf", "若葉", "#2fa36b"), ("fuji", "藤", "#8b5cf6"), ("sakura", "桜", "#e0559b")]

extension Notification.Name { static let prefsChanged = Notification.Name("retriever.prefsChanged") }

@MainActor @Observable
final class PrefsStore {
  static let shared = PrefsStore()
  var prefs: Prefs
  private init() { prefs = Home.readPrefs() }

  var accentHex: String { hexRGB(prefs.accent) != nil ? prefs.accent!.lowercased() : "" }
  var accent: Color { Color(hex: prefs.accent) ?? Color(rgb: 255, 99, 99) }
  /// 背景に混ぜる色（無ければ nil）
  var tintHex: String? {
    let b = (prefs.bg ?? "").lowercased()
    if let c = bgChoices.first(where: { $0.0 == b }) { return c.2 }
    return hexRGB(b) != nil ? b : nil
  }
  var notify: NotifyPrefs { prefs.notify ?? NotifyPrefs() }

  func setAccent(_ hex: String) { prefs.accent = hex; save() }
  func setBg(_ v: String) { prefs.bg = v; save() }
  func setFont(_ v: String) { prefs.font = v; save() }
  func setNotify(_ f: (inout NotifyPrefs) -> Void) { var n = notify; f(&n); prefs.notify = n; save() }
  /// ほかのアプリ（ブラウザ版）が書き換えたかもしれないので、読み直す
  func reload() { let p = Home.readPrefs(); if p != prefs { prefs = p; NotificationCenter.default.post(name: .prefsChanged, object: nil) } }

  private func save() {
    Home.savePrefs(prefs)
    NotificationCenter.default.post(name: .prefsChanged, object: nil)
  }
}
