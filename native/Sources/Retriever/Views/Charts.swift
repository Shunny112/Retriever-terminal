// グラフ：本番の応答時間（線）と、1日ごとにマージした PR の数（積み上げの棒）。
// 色は3つまで（青・橙・緑）。さわった所の値は小さな札で出す。
import SwiftUI
import RetrieverCore

struct SeriesKey: Hashable { let key: String; let name: String; let color: Color }

/// 目盛りのいちばん上（きりのよい数）
func niceMax(_ v: Double) -> Double {
  let m = max(v, 100) * 1.15
  let p = pow(10, floor(log10(m)))
  return ceil(m / p * 2) / 2 * p
}

/// 値を出す札
struct ChartTip: View {
  let title: String
  let rows: [(Color, String, String)]
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).foregroundStyle(UI.sub)
      ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
        HStack(spacing: 7) {
          Rectangle().fill(r.0).frame(width: 10, height: 2)
          Text(r.2).fontWeight(.semibold).monospacedDigit().frame(minWidth: 56, alignment: .trailing)
          Text(r.1)
        }
      }
    }
    .font(UI.mono(12))
    .padding(.horizontal, 10).padding(.vertical, 7)
    .background(RoundedRectangle(cornerRadius: 6).fill(UI.glass))
    .overlay(RoundedRectangle(cornerRadius: 6).stroke(UI.line2, lineWidth: 1))
    .fixedSize()
  }
}

// ---- 応答時間 ----
struct LineChart: View {
  let s: Series
  let keys: [SeriesKey]
  @State private var hover: Int?
  @State private var hoverX: CGFloat = 0
  @State private var hoverY: CGFloat = 0
  static let H: CGFloat = 240, L: CGFloat = 50, R: CGFloat = 120, T: CGFloat = 10, B: CGFloat = 26

  var pts0: [SeriesPoint] { s.sites[keys.first?.key ?? ""]?.points ?? [] }

  var body: some View {
    GeometryReader { g in
      let W = g.size.width, pw = max(10, W - Self.L - Self.R), ph = Self.H - Self.T - Self.B
      let all = keys.flatMap { (s.sites[$0.key]?.points ?? []).compactMap(\.ms) }
      let ymax = niceMax(all.max() ?? 500)
      let span = max(1, s.end - s.start)
      let X = { (t: Double) in Self.L + CGFloat((t - s.start) / span) * pw }
      let Y = { (v: Double) in Self.T + ph - CGFloat(v / ymax) * ph }
      let withDate = span > 24 * 3600e3 - 1
      ZStack(alignment: .topLeading) {
        Canvas { ctx, _ in
          for i in 0...4 {
            let v = ymax / 4 * Double(i), y = Y(v)
            var p = Path(); p.move(to: CGPoint(x: Self.L, y: y)); p.addLine(to: CGPoint(x: Self.L + pw, y: y))
            ctx.stroke(p, with: .color(i == 0 ? Color.white.opacity(0.3) : UI.line), lineWidth: 1)
            ctx.draw(Text("\(Int(v.rounded()))").font(UI.code(11)).foregroundColor(UI.faint), at: CGPoint(x: Self.L - 8, y: y), anchor: .trailing)
          }
          for i in 0...4 {
            let t = s.start + span / 4 * Double(i), d = When.ms(t)
            let label = withDate ? When.md(d) + " " + When.hm(d) : When.hm(d)
            ctx.draw(Text(label).font(UI.code(11)).foregroundColor(UI.faint), at: CGPoint(x: X(t), y: Self.H - 8), anchor: i == 0 ? .leading : i == 4 ? .trailing : .center)
          }
          // 応答しなかった区切り（赤い印）
          let n = max(1, pts0.count)
          for (i, p) in pts0.enumerated() where keys.contains(where: { k in (s.sites[k.key]?.points[safe: i]).map { $0.n > $0.ok } ?? false }) {
            let w = max(3, pw / CGFloat(n) - 2)
            ctx.fill(Path(CGRect(x: X(p.t) - w / 2, y: Self.T + ph - 6, width: w, height: 6)), with: .color(UI.red))
          }
          var ends: [(String, Color, CGFloat, Double)] = []
          for k in keys {
            let pts = s.sites[k.key]?.points ?? []
            var path = Path(); var pen = false; var last: SeriesPoint?
            for (i, p) in pts.enumerated() {
              guard let ms = p.ms else { pen = false; continue }
              let pt = CGPoint(x: X(p.t), y: Y(ms))
              if pen { path.addLine(to: pt) } else { path.move(to: pt) }
              let nextNull = i + 1 >= pts.count || pts[i + 1].ms == nil
              if !pen && nextNull { ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)), with: .color(k.color)) }
              pen = true; last = p
            }
            ctx.stroke(path, with: .color(k.color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            if let l = last, let ms = l.ms { ends.append((k.name, k.color, Y(ms), ms)) }
          }
          ends.sort { $0.2 < $1.2 }
          for i in ends.indices.dropFirst() where ends[i].2 - ends[i - 1].2 < 15 { ends[i].2 = ends[i - 1].2 + 15 }
          for e in ends {
            ctx.draw(Text("\(e.0) \(Int(e.3))").font(UI.mono(11.5, .semibold)).foregroundColor(UI.text), at: CGPoint(x: Self.L + pw + 8, y: e.2), anchor: .leading)
          }
          if let h = hover, let p = pts0[safe: h] {
            var c = Path(); c.move(to: CGPoint(x: X(p.t), y: Self.T)); c.addLine(to: CGPoint(x: X(p.t), y: Self.T + ph))
            ctx.stroke(c, with: .color(Color.white.opacity(0.3)), lineWidth: 1)
          }
        }
        .frame(width: W, height: Self.H)
        if let h = hover, let p = pts0[safe: h] {
          ChartTip(title: When.md(When.ms(p.t)) + " " + When.hm(When.ms(p.t)) + " ごろ", rows: keys.map { k in
            let q = s.sites[k.key]?.points[safe: h]
            let v: String = q == nil || q!.n == 0 ? "記録なし" : q!.ms == nil ? "応答なし" : "\(Int(q!.ms!)) ms" + (q!.n > q!.ok ? "（\(q!.n - q!.ok)回 応答なし）" : "")
            return (k.color, k.name, v)
          })
          .offset(x: hoverX + 14 + 260 > W ? hoverX - 270 : hoverX + 14, y: min(hoverY + 14, Self.H - 70))
          .allowsHitTesting(false)
        }
      }
      .contentShape(Rectangle())
      .onContinuousHover { ph in
        switch ph {
        case .active(let loc):
          let n = pts0.count
          guard n > 0, loc.x >= Self.L, loc.x <= Self.L + pw else { hover = nil; return }
          hover = max(0, min(n - 1, Int(((loc.x - Self.L) / pw * CGFloat(n) - 0.5).rounded())))
          hoverX = loc.x; hoverY = loc.y
        case .ended: hover = nil
        }
      }
    }
    .frame(height: Self.H)
  }
}

extension Array {
  subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// ---- マージした PR の数（直近30日） ----
struct MergeDay: Identifiable { let day: Date; var v: [String: Int]; var id: Date { day } }

func mergeDays(_ st: ProjectState, _ keys: [SeriesKey], days: Int = 30) -> [MergeDay] {
  let cal = Calendar.current
  let today = cal.startOfDay(for: Date())
  var cols = (0..<days).map { i in MergeDay(day: cal.date(byAdding: .day, value: -(days - 1 - i), to: today)!, v: [:]) }
  for k in keys {
    for at in st.repos[k.key]?.mergedAll ?? [] {
      guard let d = When.date(at) else { continue }
      let i = cal.dateComponents([.day], from: cols[0].day, to: cal.startOfDay(for: d)).day ?? -1
      if cols.indices.contains(i) { cols[i].v[k.key, default: 0] += 1 }
    }
  }
  return cols
}

struct BarChart: View {
  let cols: [MergeDay]
  let keys: [SeriesKey]
  @State private var hover: Int?
  @State private var hoverX: CGFloat = 0
  @State private var hoverY: CGFloat = 0
  static let H: CGFloat = 200, L: CGFloat = 50, R: CGFloat = 20, T: CGFloat = 16, B: CGFloat = 26

  func tot(_ c: MergeDay) -> Int { keys.reduce(0) { $0 + (c.v[$1.key] ?? 0) } }

  var body: some View {
    GeometryReader { g in
      let W = g.size.width, pw = max(10, W - Self.L - Self.R), ph = Self.H - Self.T - Self.B
      let maxv = max(4, cols.map(tot).max() ?? 0)
      let ymax = Double((maxv + 1) / 2 * 2)
      let Y = { (v: Double) in Self.T + ph - CGFloat(v / ymax) * ph }
      let slot = pw / CGFloat(max(1, cols.count)), bw = min(22, slot * 0.62)
      let best = cols.indices.max { tot(cols[$0]) < tot(cols[$1]) } ?? 0
      ZStack(alignment: .topLeading) {
        Canvas { ctx, _ in
          for i in 0...2 {
            let v = ymax / 2 * Double(i), y = Y(v)
            var p = Path(); p.move(to: CGPoint(x: Self.L, y: y)); p.addLine(to: CGPoint(x: Self.L + pw, y: y))
            ctx.stroke(p, with: .color(i == 0 ? Color.white.opacity(0.3) : UI.line), lineWidth: 1)
            ctx.draw(Text("\(Int(v))").font(UI.code(11)).foregroundColor(UI.faint), at: CGPoint(x: Self.L - 8, y: y), anchor: .trailing)
          }
          for (i, c) in cols.enumerated() {
            let cx = Self.L + slot * (CGFloat(i) + 0.5), x = cx - bw / 2
            if hover == i { ctx.fill(Path(CGRect(x: Self.L + slot * CGFloat(i), y: Self.T, width: slot, height: ph)), with: .color(UI.hover)) }
            var base = 0.0
            let segs = keys.filter { (c.v[$0.key] ?? 0) > 0 }
            for (j, k) in segs.enumerated() {
              let val = Double(c.v[k.key]!)
              let y0 = Y(base) - (j > 0 ? 2 : 0), y1 = Y(base + val)
              let rect = CGRect(x: x, y: y1, width: bw, height: max(1, y0 - y1))
              let path = j == segs.count - 1 ? Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(topLeading: 3, topTrailing: 3)) : Path(rect)
              ctx.fill(path, with: .color(k.color))
              base += val
            }
            let t = tot(c)
            if t > 0 && (i == best || i == cols.count - 1) {
              ctx.draw(Text("\(t)").font(UI.mono(11.5, .semibold)).foregroundColor(UI.text), at: CGPoint(x: cx, y: Y(Double(t)) - 5), anchor: .bottom)
            }
            if i % 5 == 4 || i == 0 {
              ctx.draw(Text(When.md(c.day)).font(UI.code(11)).foregroundColor(UI.faint), at: CGPoint(x: cx, y: Self.H - 8), anchor: .center)
            }
          }
        }
        .frame(width: W, height: Self.H)
        if let h = hover, let c = cols[safe: h] {
          let cal = Calendar.current.dateComponents([.month, .day], from: c.day)
          ChartTip(title: "\(cal.month!)月\(cal.day!)日", rows: keys.map { ($0.color, $0.name, "\(c.v[$0.key] ?? 0)件") } + [(.clear, "合計", "\(tot(c))件")])
            .offset(x: hoverX + 14 + 240 > W ? hoverX - 250 : hoverX + 14, y: min(hoverY + 14, Self.H - 60))
            .allowsHitTesting(false)
        }
      }
      .contentShape(Rectangle())
      .onContinuousHover { p in
        switch p {
        case .active(let loc):
          guard loc.x >= Self.L, loc.x <= Self.L + pw else { hover = nil; return }
          hover = max(0, min(cols.count - 1, Int((loc.x - Self.L) / slot)))
          hoverX = loc.x; hoverY = loc.y
        case .ended: hover = nil
        }
      }
    }
    .frame(height: Self.H)
  }
}

/// 凡例
struct Legend: View {
  let keys: [SeriesKey]
  var box = false
  var body: some View {
    HStack(spacing: 14) {
      ForEach(keys, id: \.key) { k in
        HStack(spacing: 6) {
          Rectangle().fill(k.color).frame(width: box ? 8 : 12, height: box ? 8 : 2)
          Text(k.name).lineLimit(1)
        }
      }
    }
    .font(UI.mono(12)).foregroundStyle(UI.sub)
  }
}
