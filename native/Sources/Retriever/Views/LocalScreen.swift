// 手元の作業：リポジトリごとに、ブランチ・まだコミットしていない変更・リモートとの差・変更中のファイル・最近のコミット。
import SwiftUI
import RetrieverCore

struct LocalScreen: View {
  let m: ProjectModel
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScreenTitle(text: "手元の作業")
      if let st = m.state {
        let defs = st.repoDefs.filter { $0.local == true }
        ForEach(defs, id: \.key) { d in RepoLocal(d: d, r: st.local[d.key], now: m.now) }
      }
    }
  }
}

struct RepoLocal: View {
  let d: RepoDef
  let r: LocalState?
  let now: Date

  var body: some View {
    Block(d.name, trailing: {
      if let r, r.err == nil {
        Text((r.branch ?? "—") + (r.upstream.map { " → " + $0 } ?? "")).font(UI.code(11.5)).foregroundStyle(UI.faint).lineLimit(1).help("作業中のブランチ")
      }
    }) {
      if let r {
        if let e = r.err { Text("読み取れませんでした：\(e)").foregroundStyle(UI.red) } else { content(r) }
      } else {
        Text("確かめています").foregroundStyle(UI.sub)
      }
    }
  }

  @ViewBuilder func content(_ r: LocalState) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Row {
        Text("まだコミットしていない変更").foregroundStyle(UI.sub).col(220)
        Group {
          if let c = r.changed, c > 0 {
            Text("\(c) ファイル") + Text(r.untracked.map { $0 > 0 ? "（新しいファイル \($0)）" : "" } ?? "").foregroundStyle(UI.sub)
          } else { Text("なし").foregroundStyle(UI.sub) }
        }.col(nil)
      }
      Row {
        Text("リモートとの差").foregroundStyle(UI.sub).col(220)
        Group {
          if r.upstream == nil { Text("リモートとの対応なし").foregroundStyle(UI.sub) }
          else if (r.ahead ?? 0) > 0 || (r.behind ?? 0) > 0 {
            Text([(r.ahead ?? 0) > 0 ? "未 push \(r.ahead!)件" : "", (r.behind ?? 0) > 0 ? "未取り込み \(r.behind!)件" : ""].filter { !$0.isEmpty }.joined(separator: "　")).foregroundStyle(UI.red)
          } else { Text("リモートと同じ").foregroundStyle(UI.sub) }
        }.col(nil)
      }
      let files = r.files ?? []
      if !files.isEmpty {
        Color.clear.frame(height: 14)
        HeadRow(cols: [("変更中のファイル（新しく保存した順）", nil, .leading), ("行", 90, .trailing), ("最後の保存", 80, .trailing)])
        ForEach(Array(files.prefix(6).enumerated()), id: \.offset) { _, f in fileRow(f) }
        if files.count > 6 {
          Fold(title: "ほか \((r.changed ?? files.count) - 6) ファイルを見る") {
            ForEach(Array(files.dropFirst(6).enumerated()), id: \.offset) { _, f in fileRow(f) }
            if (r.changed ?? 0) > files.count { Text("一覧に出すのは新しい順に \(files.count) ファイルまでです。").font(UI.small).foregroundStyle(UI.faint).padding(.vertical, 6) }
          }
        }
      }
      Color.clear.frame(height: 14)
      HeadRow(cols: [("コミット", 70, .leading), ("最近のコミット", nil, .leading), ("時期", 70, .trailing)])
      let commits = r.commits ?? []
      if commits.isEmpty { EmptyLine(text: "コミットはまだありません。") }
      ForEach(Array(commits.enumerated()), id: \.offset) { _, c in
        Row {
          Text(c.sha).font(UI.code()).foregroundStyle(UI.sub).col(70)
          Text(c.msg).lineLimit(2).col(nil)
          Text(When.ago(c.at, now: now)).foregroundStyle(UI.sub).col(70, .trailing)
        }
      }
    }
  }

  func fileRow(_ f: ChangedFile) -> some View {
    Row {
      (Text(f.path).font(UI.code()) + Text("  " + f.st).font(UI.small).foregroundStyle(UI.faint)).lineLimit(1).truncationMode(.middle).col(nil).help(f.path)
      Group {
        if let a = f.add { Text("+\(a)").foregroundStyle(UI.green) + Text(" −\(f.del ?? 0)").foregroundStyle(UI.red) } else { Text("—").foregroundStyle(UI.faint) }
      }.monospacedDigit().col(90, .trailing)
      Text(f.at.isEmpty ? "—" : When.ago2(f.at, now: now)).foregroundStyle(UI.sub).col(80, .trailing)
    }
  }
}
