// 画面で使う小さな部品。箱やカードにはせず、罫線と文字だけで組む。
import SwiftUI
import AppKit

/// 1本の細い線
struct Hairline: View {
  var strong = false
  var body: some View { Rectangle().fill(strong ? UI.line2 : UI.line).frame(height: 1) }
}

/// 画面の見出し（説明の小見出しは付けない）
struct ScreenTitle: View {
  let text: String
  var body: some View { Text(text).font(UI.h2).foregroundStyle(UI.text).padding(.bottom, 14) }
}

/// 区切り：上に1本の線を引き、見出しと中身を置く
struct Block<Trailing: View, Content: View>: View {
  let title: String
  var trailing: Trailing
  var content: Content
  init(_ title: String, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) { self.title = title; self.trailing = trailing(); self.content = content() }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Hairline(strong: true)
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        if !title.isEmpty { Text(title).font(UI.h3).foregroundStyle(UI.text) }
        Spacer(minLength: 0)
        trailing
      }
      .padding(.top, 12).padding(.bottom, 8)
      content
    }
    .padding(.bottom, 22)
  }
}
extension Block where Trailing == EmptyView {
  init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.trailing = EmptyView(); self.content = content() }
}

/// 表の列。width が nil の列は残りの幅を使う。
extension View {
  func col(_ w: CGFloat?, _ a: Alignment = .leading) -> some View {
    Group {
      if let w { frame(width: w, alignment: a) } else { frame(maxWidth: .infinity, alignment: a) }
    }
  }
}

/// 表の頭の行
struct HeadRow: View {
  let cols: [(String, CGFloat?, Alignment)]
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 14) {
        ForEach(Array(cols.enumerated()), id: \.offset) { _, c in
          Text(c.0).font(UI.tiny).foregroundStyle(UI.faint).lineLimit(1).col(c.1, c.2)
        }
      }
      .padding(.vertical, 6)
      Hairline()
    }
  }
}

/// 表の1行（下に線）。押せる行は、さわったときだけ地を出す。
struct Row<Content: View>: View {
  var action: (() -> Void)?
  @ViewBuilder var content: Content
  @State private var hover = false
  var body: some View {
    VStack(spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 14) { content }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .background(hover && action != nil ? UI.fill0 : .clear)
        .onHover { h in if action != nil { hover = h } }
        .onTapGesture { action?() }
      Hairline()
    }
  }
}

/// 中身が無いときの1行
struct EmptyLine: View {
  let text: String
  var body: some View { Text(text).font(UI.body).foregroundStyle(UI.sub).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading) }
}

/// 開け閉めできる続き（「ほか 3 ファイルを見る」など）
struct Fold<Content: View>: View {
  let title: String
  @ViewBuilder var content: Content
  @State private var open = false
  @State private var hover = false
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        Text(open ? "▾" : "▸").foregroundStyle(UI.faint)
        Text(title).foregroundStyle(hover ? UI.text : UI.sub)
      }
      .font(UI.body)
      .padding(.vertical, 7)
      .contentShape(Rectangle())
      .onHover { hover = $0 }
      .onTapGesture { open.toggle() }
      if open { content }
    }
  }
}

/// 枠の無い文字だけのボタン。さわったときだけ地を出す。
struct PlainButton: View {
  let title: String
  var on = false
  var disabled = false
  var help: String?
  let action: () -> Void
  @State private var hover = false
  var body: some View {
    Text(title)
      .font(UI.body)
      .foregroundStyle(disabled ? UI.faint.opacity(0.6) : (hover || on) ? UI.text : UI.sub)
      .padding(.horizontal, 8).padding(.vertical, 3)
      .background(RoundedRectangle(cornerRadius: 5).fill(on ? UI.sel : hover && !disabled ? UI.hover : .clear))
      .contentShape(Rectangle())
      .onHover { hover = $0 }
      .onTapGesture { if !disabled { action() } }
      .help(help ?? "")
  }
}

/// 記号だけのボタン
struct SymbolButton: View {
  let symbol: String
  let help: String
  var on = false
  let action: () -> Void
  @State private var hover = false
  var body: some View {
    Image(systemName: symbol)
      .font(.system(size: 12))
      .foregroundStyle(hover || on ? UI.text : UI.sub)
      .frame(width: 26, height: 22)
      .background(RoundedRectangle(cornerRadius: 5).fill(on ? UI.sel : hover ? UI.hover : .clear))
      .contentShape(Rectangle())
      .onHover { hover = $0 }
      .onTapGesture(perform: action)
      .help(help)
  }
}

/// 外のリンク（いつものブラウザで開く）
struct LinkText: View {
  let text: String
  let url: String
  @State private var hover = false
  var body: some View {
    Text(text).foregroundStyle(UI.blue).underline(hover)
      .onHover { hover = $0 }
      .onTapGesture { if let u = URL(string: url), ["http", "https"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) } }
      .help(url)
  }
}

/// 押せる小さな四角（チェックボックス）。印は好みの色。
struct Check: View {
  let title: String
  let on: Bool
  var disabled = false
  let action: () -> Void
  @State private var hover = false
  var body: some View {
    HStack(spacing: 9) {
      ZStack {
        RoundedRectangle(cornerRadius: 3).stroke(on ? PrefsStore.shared.accent : UI.line2, lineWidth: 1).frame(width: 13, height: 13)
        if on { RoundedRectangle(cornerRadius: 2).fill(PrefsStore.shared.accent).frame(width: 7, height: 7) }
      }
      Text(title).foregroundStyle(disabled ? UI.faint : UI.text)
      Spacer(minLength: 0)
    }
    .font(UI.body)
    .padding(.horizontal, 8).padding(.vertical, 5)
    .background(RoundedRectangle(cornerRadius: 5).fill(hover && !disabled ? UI.hover : .clear))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture { if !disabled { action() } }
  }
}

/// 2つずつ並べる。広いときは横に2列、狭いときは縦に積む。
struct TwoCols: Layout {
  var minCol: CGFloat = 400
  var gap: CGFloat = 32
  private func cols(_ w: CGFloat) -> Int { w >= minCol * 2 + gap ? 2 : 1 }
  private func rows(_ w: CGFloat, _ subviews: Subviews) -> (CGFloat, [[(LayoutSubview, CGFloat)]]) {
    let n = cols(w), cw = n == 2 ? (w - gap) / 2 : w
    var out: [[(LayoutSubview, CGFloat)]] = []
    for (i, v) in subviews.enumerated() {
      let h = v.sizeThatFits(.init(width: cw, height: nil)).height
      if i % n == 0 { out.append([]) }
      out[out.count - 1].append((v, h))
    }
    return (cw, out)
  }
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let w = proposal.width ?? 900
    return CGSize(width: w, height: rows(w, subviews).1.reduce(0) { $0 + ($1.map(\.1).max() ?? 0) })
  }
  func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let (cw, rs) = rows(b.width, subviews)
    var y = b.minY
    for r in rs {
      for (j, (v, _)) in r.enumerated() { v.place(at: CGPoint(x: b.minX + CGFloat(j) * (cw + gap), y: y), proposal: .init(width: cw, height: nil)) }
      y += r.map(\.1).max() ?? 0
    }
  }
}
