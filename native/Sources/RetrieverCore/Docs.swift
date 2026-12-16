// 資料（.md / .html）の一覧・必須の資料・カテゴリ。決め方は Node 版の listDocs・listPins・docCategory と同じ。
import Foundation

enum Docs {
  static let catOrder = ["状況・引き継ぎ", "要件", "設計", "意思決定の記録", "開発メモ", "手順", "運用", "会議・確認事項", "その他"]
  static let folderCat: [String: String] = [
    "adr": "意思決定の記録", "decisions": "意思決定の記録", "design": "設計", "architecture": "設計", "spec": "要件", "specs": "要件", "requirements": "要件",
    "development": "開発メモ", "dev": "開発メモ", "notes": "開発メモ", "guide": "手順", "guides": "手順", "howto": "手順", "setup": "手順",
    "ops": "運用", "runbook": "運用", "runbooks": "運用", "operations": "運用", "meeting": "会議・確認事項", "meetings": "会議・確認事項", "minutes": "会議・確認事項",
  ]
  static let nameCat: [(String, String)] = [
    ("status|handoff|引き継|todo|roadmap|progress|changelog|進捗", "状況・引き継ぎ"), ("requirement|要件|spec", "要件"),
    ("design|architecture|er[-_]|model|schema|flow|設計|構成", "設計"), ("question|meeting|会議|議事|確認", "会議・確認事項"),
    ("setup|guide|手順|install|how", "手順"), ("adr", "意思決定の記録"),
  ]

  static func category(_ rel: String, user: [String: String]) -> String {
    let parts = rel.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    if parts.count > 1 {
      for i in stride(from: parts.count - 1, through: 1, by: -1) { if let c = user[parts[0..<i].joined(separator: "/")] { return c } }
    }
    if let c = user[rel] { return c }
    if parts.count > 1 { return folderCat[parts[0].lowercased()] ?? parts[0] }
    if Re.test(rel, "^readme\\.", .caseInsensitive) { return "状況・引き継ぎ" }
    for (re, c) in nameCat where Re.test(rel, re, .caseInsensitive) { return c }
    return "その他"
  }

  static func isHtml(_ p: String) -> Bool { Re.test(p, "\\.html?$", .caseInsensitive) }

  /// 資料の題名：.html は <title>、.md は最初の「# 見出し」
  static func titleOf(_ s: String, html: Bool) -> String? {
    (html ? Re.match(s, "<title>([^<]+)</title>", .caseInsensitive) : Re.match(s, "^#\\s+(.+)$", .anchorsMatchLines))?[1] ?? nil
  }

  static func trimJS(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))) }

  static func list(dir docsDir: String, categories: [String: String]) -> [Doc] {
    var out: [String] = []
    func visit(_ dir: String, _ depth: Int) {
      guard let ents = FS.readdir(dir) else { return }
      for e in ents {
        if e.name.hasPrefix(".") || ["node_modules", "dist", "build", "旧版", "vendor"].contains(e.name) { continue }
        let p = dir + "/" + e.name
        if e.isDir { if depth < 2 && out.count < 200 { visit(p, depth + 1) } }
        else if Re.test(e.name, "\\.(md|markdown|html?)$", .caseInsensitive) && out.count < 200 { out.append(p) }
      }
    }
    visit(docsDir, 0)
    struct D { var doc: Doc; var ver: [Double] }
    var docs: [D] = out.map { p in
      let s = FS.head(p, 4096)
      let t = titleOf(s, html: isHtml(p))
      let rel = P.relative(docsDir, p)
      let at = FS.stat(p).map { Time.iso($0.mtimeMs) } ?? ""
      let title = trimJS(t ?? P.basename(p)).replacingOccurrences(of: "**", with: "")
      return D(doc: Doc(f: rel, title: title, cat: category(rel, user: categories), at: at, old: false), ver: [0])
    }
    // 番号違いの同じ資料は、いちばん新しい番号以外に「古い版」と付ける
    var fam: [String: [Int]] = [:], famOrder: [String] = []
    for (i, d) in docs.enumerated() {
      let dir = P.dirname(d.doc.f), file = P.basename(d.doc.f)
      let base = Re.replace(file, "\\.[^.]+$", "")
      let m = Re.match(base, "^(.*?)[_-]?v?(\\d+(?:\\.\\d+)*)$", .caseInsensitive)
      let stem = (m?[1] ?? nil)
      let key = dir + "/" + (m != nil ? (stem ?? "") : base).lowercased()
      docs[i].ver = (m != nil && !(stem ?? "").isEmpty) ? (m![2] ?? "0").split(separator: ".").map { Double($0) ?? 0 } : [0]
      if fam[key] == nil { famOrder.append(key) }
      fam[key, default: []].append(i)
    }
    func cmpVer(_ a: [Double], _ b: [Double]) -> Double {
      for i in 0..<max(a.count, b.count) { let x = (i < a.count ? a[i] : 0) - (i < b.count ? b[i] : 0); if x != 0 { return x } }
      return 0
    }
    for k in famOrder {
      let idx = fam[k]!
      guard idx.count > 1 else { continue }
      let sorted = idx.enumerated().sorted { a, b in
        let c = cmpVer(docs[b.element].ver, docs[a.element].ver)
        return c != 0 ? c < 0 : a.offset < b.offset
      }.map(\.element)
      for i in sorted.dropFirst() { docs[i].doc.old = true }
    }
    let ja = Locale(identifier: "ja")
    return docs.map(\.doc).enumerated().sorted { a, b in
      if a.element.old != b.element.old { return !a.element.old }
      let c = a.element.title.compare(b.element.title, locale: ja)
      return c != .orderedSame ? c == .orderedAscending : a.offset < b.offset
    }.map(\.element)
  }

  static func pins(_ pins: [PinConf], root: String) -> [PinnedDoc] {
    pins.map { p in
      var at = "", title = p.title, ok = true
      if let st = FS.stat(p.file) { at = Time.iso(st.mtimeMs) } else { ok = false }
      if title.isEmpty && ok, let d = FileManager.default.contents(atPath: p.file) {
        let s = Str.jsPrefix(String(decoding: d, as: UTF8.self), 4096)
        title = titleOf(s, html: isHtml(p.name)) ?? ""
      }
      return PinnedDoc(pin: p.i, f: "pin:\(p.i)", name: p.name, path: P.relative(root, p.file), title: trimJS(title.isEmpty ? p.name : title), at: at, ok: ok)
    }
  }

  /// 開いてよい資料かを確かめて、場所を返す（Node の /doc/・/pin/ と同じ確かめ方）。だめなら nil
  static func resolve(_ f: String, docsDir: String, pins: [PinConf]) -> String? {
    if let m = Re.match(f, "^pin:(\\d+)$"), let n = Int(m[1] ?? ""), let p = pins.first(where: { $0.i == n }) ?? (n < pins.count ? pins[n] : nil) {
      // 必須の資料そのもの（資料のフォルダの外にあってもよい）
      guard let real = P.realpath(p.file), let base = P.realpath(p.dir), real.hasPrefix(base + "/") else { return nil }
      return real
    }
    let file = P.resolve(docsDir, f)
    let rel = P.relative(docsDir, file)
    guard file.hasPrefix(docsDir + "/"), !rel.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0 == "node_modules" || $0 == "旧版" }) else { return nil }
    guard let real = P.realpath(file) else { return nil }
    let base = P.realpath(docsDir) ?? docsDir
    return real.hasPrefix(base + "/") ? real : nil
  }
}
