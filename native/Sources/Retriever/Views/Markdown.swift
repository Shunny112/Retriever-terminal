// Markdown を Mac の部品で出す。ブラウザは使わない。
// 見出し・段落・箇条書き（入れ子）・番号付き・引用・コード・表・区切り線を扱う。行の中（太字・コード・リンク）は AttributedString に任せる。
import SwiftUI
import AppKit

enum MDBlock: Hashable {
  case heading(Int, String)
  case para(String)
  case item(indent: Int, mark: String, text: String)
  case quote(String)
  case code(String)
  case table([[String]], header: Bool)
  case rule
}

enum Markdown {
  static func parse(_ src: String) -> [MDBlock] {
    var out: [MDBlock] = []
    var lines = src.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")[...]
    var para: [String] = []
    func flush() { if !para.isEmpty { out.append(.para(para.joined(separator: " "))); para = [] } }
    // 前置きの --- で囲んだ設定（front matter）は出さない
    if lines.first?.trimmingCharacters(in: .whitespaces) == "---", let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
      lines = lines[(end + 1)...]
    }
    while let raw = lines.first {
      lines = lines.dropFirst()
      let t = raw.trimmingCharacters(in: .whitespaces)
      if t.hasPrefix("```") || t.hasPrefix("~~~") {
        flush()
        let fence = String(t.prefix(3))
        var code: [String] = []
        while let l = lines.first { lines = lines.dropFirst(); if l.trimmingCharacters(in: .whitespaces).hasPrefix(fence) { break }; code.append(l) }
        out.append(.code(code.joined(separator: "\n")))
        continue
      }
      if t.isEmpty { flush(); continue }
      if let h = heading(t) { flush(); out.append(h); continue }
      if t.count >= 3, Set(t.replacingOccurrences(of: " ", with: "")).count == 1, "-*_".contains(t.first!) { flush(); out.append(.rule); continue }
      if t.hasPrefix(">") {
        flush()
        var q = [String(t.dropFirst()).trimmingCharacters(in: .whitespaces)]
        while let l = lines.first, l.trimmingCharacters(in: .whitespaces).hasPrefix(">") { lines = lines.dropFirst(); q.append(String(l.trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces)) }
        out.append(.quote(q.joined(separator: "\n")))
        continue
      }
      if t.hasPrefix("|") {
        flush()
        var rows = [t]
        while let l = lines.first, l.trimmingCharacters(in: .whitespaces).hasPrefix("|") { lines = lines.dropFirst(); rows.append(l.trimmingCharacters(in: .whitespaces)) }
        let cells = rows.map(splitRow)
        let isSep = { (r: [String]) in !r.isEmpty && r.allSatisfy { c in !c.isEmpty && c.allSatisfy { "-: ".contains($0) } } }
        if cells.count > 1 && isSep(cells[1]) { out.append(.table([cells[0]] + cells.dropFirst(2), header: true)) }
        else { out.append(.table(cells, header: false)) }
        continue
      }
      if let it = item(raw) { flush(); out.append(it); continue }
      // 箇条書きの続きの行
      if para.isEmpty, case .item(let i, let m, let txt)? = out.last, raw.hasPrefix("  ") {
        out[out.count - 1] = .item(indent: i, mark: m, text: txt + " " + t); continue
      }
      para.append(t)
    }
    flush()
    return out
  }

  static func heading(_ t: String) -> MDBlock? {
    let n = t.prefix(while: { $0 == "#" }).count
    guard n >= 1, n <= 6, t.dropFirst(n).first == " " else { return nil }
    return .heading(n, String(t.dropFirst(n + 1)).trimmingCharacters(in: CharacterSet(charactersIn: " #")))
  }

  static func item(_ raw: String) -> MDBlock? {
    let sp = raw.prefix(while: { $0 == " " || $0 == "\t" }).count
    let t = raw.dropFirst(sp)
    let indent = sp / 2
    if let f = t.first, "-*+".contains(f), t.dropFirst().first == " " {
      var text = String(t.dropFirst(2))
      var mark = "・"
      if text.hasPrefix("[ ] ") { mark = "☐"; text.removeFirst(4) } else if text.lowercased().hasPrefix("[x] ") { mark = "☑"; text.removeFirst(4) }
      return .item(indent: indent, mark: mark, text: text)
    }
    let num = t.prefix(while: \.isNumber)
    if !num.isEmpty, num.count < 4, t.dropFirst(num.count).hasPrefix(". ") || t.dropFirst(num.count).hasPrefix(") ") {
      return .item(indent: indent, mark: num + ".", text: String(t.dropFirst(num.count + 2)))
    }
    return nil
  }

  static func splitRow(_ r: String) -> [String] {
    var s = r
    if s.hasPrefix("|") { s.removeFirst() }
    if s.hasSuffix("|") { s.removeLast() }
    // \| はセルの区切りにしない
    return s.replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|").map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
  }

  /// 行の中の書式。コードは地を少し明るく、リンクは青にする。
  static func inline(_ s: String) -> AttributedString {
    var a = (try? AttributedString(markdown: s, options: .init(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible))) ?? AttributedString(s)
    for run in a.runs {
      if let i = run.inlinePresentationIntent, i.contains(.code) {
        a[run.range].backgroundColor = Color.white.opacity(0.07)
        a[run.range].foregroundColor = Color(rgb: 236, 222, 200)
      }
      if run.link != nil { a[run.range].foregroundColor = UI.blue }
    }
    return a
  }
}

/// Markdown の本文
struct MarkdownView: View {
  let blocks: [MDBlock]

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
        // 箇条書きのあとに続く段落などは、少しあける
        block(b).padding(.top, i > 0 && isItem(blocks[i - 1]) && !isItem(b) ? 8 : 0)
      }
    }
    .textSelection(.enabled)
    .environment(\.openURL, OpenURLAction { u in
      if ["http", "https", "mailto"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
      return .handled
    })
  }

  func isItem(_ b: MDBlock) -> Bool { if case .item = b { return true }; return false }

  @ViewBuilder func block(_ b: MDBlock) -> some View {
    switch b {
    case .heading(let n, let t):
      VStack(alignment: .leading, spacing: 6) {
        Text(Markdown.inline(t)).font(UI.mono(n == 1 ? 17 : n == 2 ? 14.5 : 13, .semibold)).foregroundStyle(UI.text)
        if n <= 2 { Hairline(strong: n == 1) }
      }
      .padding(.top, n == 1 ? 4 : 18).padding(.bottom, 8)
    case .para(let t):
      Text(Markdown.inline(t)).font(UI.mono(13)).lineSpacing(5).foregroundStyle(UI.text).padding(.bottom, 10)
        .frame(maxWidth: 760, alignment: .leading)
    case .item(let i, let mark, let t):
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(mark).foregroundStyle(UI.faint).frame(minWidth: 14, alignment: .trailing)
        Text(Markdown.inline(t)).lineSpacing(4).frame(maxWidth: 740, alignment: .leading)
      }
      .font(UI.mono(13))
      .padding(.leading, CGFloat(i) * 20).padding(.bottom, 4)
    case .quote(let t):
      Text(Markdown.inline(t)).font(UI.mono(13)).foregroundStyle(UI.sub).lineSpacing(4)
        .padding(.leading, 14)
        .overlay(alignment: .leading) { Rectangle().fill(UI.line2).frame(width: 2) }
        .padding(.vertical, 4).padding(.bottom, 8)
    case .code(let t):
      ScrollView(.horizontal, showsIndicators: false) {
        Text(t).font(UI.code(12)).foregroundStyle(UI.text).padding(10).fixedSize(horizontal: true, vertical: false)
      }
      .background(Color.white.opacity(0.035))
      .overlay(Rectangle().stroke(UI.line, lineWidth: 1))
      .padding(.bottom, 12)
    case .table(let rows, let header):
      MDTable(rows: rows, header: header).padding(.bottom, 12)
    case .rule:
      Hairline(strong: true).padding(.vertical, 12)
    }
  }
}

struct MDTable: View {
  let rows: [[String]]
  let header: Bool
  var body: some View {
    let n = rows.map(\.count).max() ?? 0
    Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 0) {
      ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
        GridRow {
          ForEach(0..<n, id: \.self) { j in
            Text(Markdown.inline(r[safe: j] ?? ""))
              .font(i == 0 && header ? UI.small : UI.mono(12.5))
              .foregroundStyle(i == 0 && header ? UI.faint : UI.text)
              .padding(.vertical, 6)
              .frame(maxWidth: 420, alignment: .leading)
          }
        }
        Rectangle().fill(i == 0 && header ? UI.line2 : UI.line).frame(height: 1).gridCellUnsizedAxes(.horizontal)
      }
    }
  }
}
