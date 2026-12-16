// 仮の中身：Node 版の JSON を型に読み込めるかだけを確かめる。読む側ができたら置き換える。
import Foundation
import RetrieverCore
let a = CommandLine.arguments
if a.count == 3, a[1] == "--decode-state" {
  let s = try JSONDecoder().decode(ProjectState.self, from: Data(contentsOf: URL(fileURLWithPath: a[2])))
  print("state ok: sites \(s.sites.count) repos \(s.repos.count) local \(s.local.count) events \(s.events.count) sessions \(s.activity?.sessions.count ?? 0)")
}
if a.count == 3, a[1] == "--decode-series" {
  let s = try JSONDecoder().decode(Series.self, from: Data(contentsOf: URL(fileURLWithPath: a[2])))
  print("series ok: sites \(s.sites.count)")
}
