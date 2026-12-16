// 本番：サイトごとの応答と版、応答時間のグラフ。GitHub：オープンの PR・既定ブランチの最新・最近のマージ・マージの数のグラフ。
import SwiftUI
import RetrieverCore

struct SitesScreen: View {
  @Bindable var m: ProjectModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScreenTitle(text: "本番")
      if let st = m.state {
        let keys = Array(st.siteDefs.prefix(3).enumerated().map { SeriesKey(key: $1.key, name: $1.name, color: UI.series[$0]) })
        VStack(spacing: 0) {
          Hairline(strong: true)
          HeadRow(cols: [("サイト", 150, .leading), ("応答", 110, .leading), ("動いている版", nil, .leading), ("この版を最初に見た時刻", 190, .leading), ("備考", 170, .leading)])
          ForEach(st.siteDefs, id: \.key) { d in siteRow(d, st.sites[d.key]) }
        }
        .padding(.bottom, 22)
        Block("本番の応答", trailing: {
          HStack(spacing: 2) {
            ForEach([(SeriesRange.h1, "1時間"), (.h6, "6時間"), (.h24, "24時間"), (.d7, "7日")], id: \.0) { r, n in
              PlainButton(title: n, on: m.range == r) { m.range = r }
            }
          }
        }) {
          if let s = m.series {
            Figures(s: s, keys: keys)
            HStack {
              Text("応答時間（ミリ秒、区切りごとの平均）").font(UI.mono(12)).foregroundStyle(UI.sub)
              Spacer()
              Legend(keys: keys)
            }
            .padding(.top, 14).padding(.bottom, 8)
            LineChart(s: s, keys: keys)
            Text(note(s, keys)).font(UI.small).foregroundStyle(UI.faint).padding(.top, 6)
            Fold(title: "表で見る") { SeriesTable(s: s, keys: keys) }
          } else {
            Text("読み込んでいます").foregroundStyle(UI.sub)
          }
        }
      }
    }
  }

  func siteRow(_ d: SiteDef, _ r: SiteState?) -> some View {
    Row {
      LinkText(text: d.name, url: d.url).lineLimit(1).col(150)
      if let r {
        (Text(r.ok ? "応答あり" : "応答なし").foregroundStyle(r.ok ? UI.text : UI.red) + Text(r.code.map { " \($0)" } ?? "").foregroundStyle(UI.sub)).col(110)
        Text(r.version ?? "—").font(UI.code()).lineLimit(1).truncationMode(.middle).col(nil)
        (Text(When.fmt(r.since)) + Text(r.since != nil ? "（\(When.ago(r.since, now: m.now))）" : "").foregroundStyle(UI.sub)).lineLimit(1).col(190)
        Group {
          if let e = r.err { Text(e).foregroundStyle(UI.red) }
          else if d.expectAccess { Text(r.access == true ? "Cloudflare Access あり" : "Access なしで開ける").foregroundStyle(r.access == true ? UI.sub : UI.red) }
          else { Text("") }
        }.lineLimit(2).col(170)
      } else {
        Text("確かめています").foregroundStyle(UI.sub).col(nil)
      }
    }
  }

  func note(_ s: Series, _ keys: [SeriesKey]) -> String {
    let samples = keys.reduce(0) { a, k in a + (s.sites[k.key]?.points.reduce(0) { $0 + $1.n } ?? 0) }
    let pts0 = s.sites[keys.first?.key ?? ""]?.points ?? []
    let fails = pts0.indices.filter { i in keys.contains { k in (s.sites[k.key]?.points[safe: i]).map { $0.n > $0.ok } ?? false } }.count
    return (samples == 0 ? "まだ記録がありません。30秒ごとに記録します。" : "") + (fails > 0 ? "赤い印は、どれかのサイトが応答しなかった時間帯です（\(fails)か所）。" : "この期間に応答しなかったことはありません。")
  }
}

/// サイトごとの応答率・平均・確かめた回数（表にする。大きな数字にはしない）
struct Figures: View {
  let s: Series
  let keys: [SeriesKey]
  var body: some View {
    VStack(spacing: 0) {
      HeadRow(cols: [("サイト", nil, .leading), ("応答率", 90, .trailing), ("平均", 90, .trailing), ("確かめた回数", 110, .trailing)])
      ForEach(keys, id: \.key) { k in
        let pts = s.sites[k.key]?.points ?? []
        let n = pts.reduce(0) { $0 + $1.n }, ok = pts.reduce(0) { $0 + $1.ok }
        let w = pts.filter { $0.ms != nil }.reduce((0.0, 0.0)) { ($0.0 + $1.ms! * Double(max(1, $1.ok)), $0.1 + Double(max(1, $1.ok))) }
        let up: Double? = n > 0 ? Double(ok) / Double(n) : nil
        Row {
          HStack(spacing: 7) { Rectangle().fill(k.color).frame(width: 12, height: 2); Text(k.name).lineLimit(1) }.col(nil)
          Text(up.map { $0 == 1 ? "100%" : String(format: "%.1f%%", $0 * 100) } ?? "—").foregroundStyle((up ?? 1) < 1 ? UI.red : UI.text).monospacedDigit().col(90, .trailing)
          Text(w.1 > 0 ? "\(Int((w.0 / w.1).rounded())) ms" : "記録なし").foregroundStyle(UI.sub).monospacedDigit().col(90, .trailing)
          Text("\(n) 回").foregroundStyle(UI.sub).monospacedDigit().col(110, .trailing)
        }
      }
    }
  }
}

struct SeriesTable: View {
  let s: Series
  let keys: [SeriesKey]
  var body: some View {
    let pts0 = s.sites[keys.first?.key ?? ""]?.points ?? []
    let rows = pts0.indices.reversed().filter { i in keys.contains { (s.sites[$0.key]?.points[safe: i]?.n ?? 0) > 0 } }.prefix(40)
    VStack(spacing: 0) {
      HeadRow(cols: [("時刻", 120, .leading)] + keys.map { ($0.name, nil, .trailing) })
      if rows.isEmpty { EmptyLine(text: "記録なし") }
      ForEach(Array(rows), id: \.self) { i in
        Row {
          Text(When.md(When.ms(pts0[i].t)) + " " + When.hm(When.ms(pts0[i].t))).foregroundStyle(UI.sub).col(120)
          ForEach(keys, id: \.key) { k in
            let q = s.sites[k.key]?.points[safe: i]
            Text(q == nil || q!.n == 0 ? "—" : q!.ms == nil ? "応答なし" : "\(Int(q!.ms!)) ms").monospacedDigit().foregroundStyle(q?.ms == nil && (q?.n ?? 0) > 0 ? UI.red : UI.text).col(nil, .trailing)
          }
        }
      }
    }
  }
}

struct GitHubScreen: View {
  let m: ProjectModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScreenTitle(text: "GitHub")
      if let st = m.state {
        let defs = st.repoDefs.filter { $0.repo != nil }
        TwoCols(minCol: 460) {
          ForEach(defs, id: \.key) { d in RepoRemote(d: d, r: st.repos[d.key], now: m.now) }
        }
        let keys = Array(defs.prefix(3).enumerated().map { SeriesKey(key: $1.key, name: $1.name, color: UI.series[$0]) })
        let cols = mergeDays(st, keys)
        Block("マージした PR の数（直近30日、1日ごと）", trailing: { Legend(keys: keys, box: true) }) {
          BarChart(cols: cols, keys: keys).padding(.top, 4)
          Fold(title: "表で見る") {
            let rows = cols.filter { c in keys.contains { (c.v[$0.key] ?? 0) > 0 } }.reversed()
            HeadRow(cols: [("日付", 120, .leading)] + keys.map { ($0.name, nil, .trailing) } + [("合計", 60, .trailing)])
            if rows.isEmpty { EmptyLine(text: "この30日のマージはありません") }
            ForEach(Array(rows)) { c in
              let cal = Calendar.current.dateComponents([.month, .day], from: c.day)
              Row {
                Text("\(cal.month!)月\(cal.day!)日").foregroundStyle(UI.sub).col(120)
                ForEach(keys, id: \.key) { k in Text("\(c.v[k.key] ?? 0)").monospacedDigit().col(nil, .trailing) }
                Text("\(keys.reduce(0) { $0 + (c.v[$1.key] ?? 0) })").monospacedDigit().col(60, .trailing)
              }
            }
          }
        }
      }
    }
  }
}

struct RepoRemote: View {
  let d: RepoDef
  let r: RepoState?
  let now: Date

  var body: some View {
    Block(d.name, trailing: { Text(d.repo ?? "").font(UI.code(11.5)).foregroundStyle(UI.faint).lineLimit(1) }) {
      VStack(alignment: .leading, spacing: 0) {
        if let e = r?.err { Text("読み取れませんでした：\(e)").foregroundStyle(UI.red).padding(.bottom, 6) }
        (Text("\(d.branch ?? "既定のブランチ") の最新 ").foregroundStyle(UI.sub)
         + Text(r?.head?.sha ?? "—").font(UI.code())
         + Text(" " + (r?.head?.msg ?? ""))
         + Text(r?.head.map { "（\(When.fmt($0.at))）" } ?? "").foregroundStyle(UI.sub))
          .lineLimit(2).padding(.bottom, 12)
        HeadRow(cols: [("PR", 44, .trailing), ("題名", nil, .leading), ("段階", 80, .leading), ("CI", 72, .leading), ("更新", 62, .trailing)])
        let open = r?.open ?? []
        if open.isEmpty { EmptyLine(text: "オープンの PR はありません。"); Hairline() }
        ForEach(open, id: \.n) { p in
          Row {
            LinkText(text: "#\(p.n)", url: p.url).col(44, .trailing)
            VStack(alignment: .leading, spacing: 1) {
              Text(p.title).lineLimit(2)
              if let b = p.branch { Text(b).font(UI.code(11)).foregroundStyle(UI.faint).lineLimit(1) }
            }.col(nil)
            Text(p.draft == true ? "下書き" : "レビュー待ち").foregroundStyle(UI.sub).col(80)
            Text(p.ci ?? "—").foregroundStyle(p.ci == "失敗あり" ? UI.red : UI.sub).lineLimit(1).col(72)
            Text(When.ago(p.at, now: now)).foregroundStyle(UI.sub).col(62, .trailing)
          }
        }
        Color.clear.frame(height: 14)
        HeadRow(cols: [("PR", 44, .trailing), ("最近マージしたもの", nil, .leading), ("日時", 96, .trailing)])
        let merged = r?.merged ?? []
        if merged.isEmpty { EmptyLine(text: "最近のマージはありません。") }
        ForEach(merged, id: \.n) { p in
          Row {
            LinkText(text: "#\(p.n)", url: p.url).col(44, .trailing)
            Text(p.title).lineLimit(2).col(nil)
            Text(When.fmt(p.at)).foregroundStyle(UI.sub).monospacedDigit().col(96, .trailing)
          }
        }
      }
    }
  }
}
