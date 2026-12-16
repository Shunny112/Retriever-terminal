// RetrieverCore が読んだ結果を JSON で出す道具。Node 版の /state・/series・CONFIG と見比べるのに使う。
// 使い方: retriever-dump <プロジェクトのフォルダ> [--wait 秒] [--series 1h|6h|24h|7d] [--docs] [--pins] [--state] [--memo] [--write]
//                       [--watch 秒] [--save-memo 文] [--doc f]
// - はじめの読み込みが終わるまで（または --wait の秒数まで）待ってから出す。
// - 何も指定しなければ state を出す。いくつか指定したら {"state":…, "series":…} のようにまとめて出す。
// - いつもは読むだけ（プロジェクトの中にもホームの .dev-status にも書かない）。--write を付けると、アプリと同じように書く。
// - --watch を付けると、読み終わってからその秒数だけ動かし続け、変化とお知らせを1行ずつ標準エラーに出す（見張りを確かめる用）。
// - --save-memo はメモを保存する（--write が要る）。--doc は資料の中身の種類と長さを出す。
// - 古い形式の --decode-state <file> / --decode-series <file> は、Node 版の JSON を型に読み込めるかだけを確かめる。
import Foundation
import RetrieverCore

let a = Array(CommandLine.arguments.dropFirst())
func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(2) }

if a.count == 2, a[0] == "--decode-state" {
  let s = try JSONDecoder().decode(ProjectState.self, from: Data(contentsOf: URL(fileURLWithPath: a[1])))
  print("state ok: sites \(s.sites.count) repos \(s.repos.count) local \(s.local.count) events \(s.events.count) sessions \(s.activity?.sessions.count ?? 0)")
  exit(0)
}
if a.count == 2, a[0] == "--decode-series" {
  let s = try JSONDecoder().decode(Series.self, from: Data(contentsOf: URL(fileURLWithPath: a[1])))
  print("series ok: sites \(s.sites.count)")
  exit(0)
}

var root: String?, wait: Double = 60, range: SeriesRange?, wantDocs = false, wantPins = false, wantState = false, write = false
var watch: Double = 0, saveMemo: String?, wantMemo = false, docF: String?
var i = 0
while i < a.count {
  switch a[i] {
  case "--wait": i += 1; guard i < a.count, let v = Double(a[i]) else { fail("--wait には秒数を書いてください") }; wait = v
  case "--series": i += 1; guard i < a.count, let r = SeriesRange(rawValue: a[i]) else { fail("--series は 1h / 6h / 24h / 7d のどれか") }; range = r
  case "--docs": wantDocs = true
  case "--pins": wantPins = true
  case "--state": wantState = true
  case "--write": write = true
  case "--memo": wantMemo = true
  case "--watch": i += 1; guard i < a.count, let v = Double(a[i]) else { fail("--watch には秒数を書いてください") }; watch = v
  case "--save-memo": i += 1; guard i < a.count else { fail("--save-memo には文を書いてください") }; saveMemo = a[i]
  case "--doc": i += 1; guard i < a.count else { fail("--doc には資料の f を書いてください") }; docF = a[i]
  case let x where x.hasPrefix("--"): fail("知らない指定です: \(x)")
  default: root = a[i]
  }
  i += 1
}
guard let root else { fail("使い方: retriever-dump <プロジェクトのフォルダ> [--wait 秒] [--series 1h|6h|24h|7d] [--docs] [--pins] [--state] [--write]") }
if range == nil && !wantDocs && !wantPins && !wantMemo && docF == nil { wantState = true }

let engine = ProjectEngine(root: root, readOnly: !write)
if let e = engine.configError { FileHandle.standardError.write(Data((e + "\n").utf8)) }
engine.start()
let ok = await engine.waitUntilLoaded(timeout: wait)
if !ok { FileHandle.standardError.write(Data("\(Int(wait))秒で読み終わらなかったので、そこまでの結果を出します。\n".utf8)) }

func note(_ s: String) { FileHandle.standardError.write(Data((Time.stamp() + " " + s + "\n").utf8)) }
enum Time { static func stamp() -> String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: Date()) } }

if watch > 0 {
  var lastEvents = engine.state?.events.first?.at ?? ""
  var lastTouch = engine.state?.activity?.touches.first.map { $0.at + $0.path } ?? ""
  engine.onNotice = { n in note("お知らせ [\(n.kind)] \(n.title) ／ \(n.body)") }
  engine.onChange = {
    guard let s = engine.state else { return }
    for e in s.events.prefix(5).reversed() where e.at > lastEvents { note("記録: \(e.text)") }
    lastEvents = s.events.first?.at ?? lastEvents
    if let t = s.activity?.touches.first, t.at + t.path != lastTouch { lastTouch = t.at + t.path; note("保存: \(s.activity!.touches.prefix(5).map { "\($0.kind) \($0.path)" }.joined(separator: ", "))") }
    note("変化: docs \(engine.docs.count) pins \(engine.pins.count) memo rev \(engine.memo.rev) local \(s.local.mapValues { "\($0.branch ?? "-") changed \($0.changed ?? 0)" })")
  }
  try? await Task.sleep(nanoseconds: UInt64(watch * 1_000_000_000))
}
if let saveMemo {
  do { let m = try await engine.saveMemo(saveMemo); note("メモを保存しました: rev \(m.rev)") } catch { note("メモを保存できませんでした: \(error)") }
}

let enc = JSONEncoder()
enc.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
func json<T: Encodable>(_ v: T) -> Any { (try? JSONSerialization.jsonObject(with: enc.encode(v))) ?? NSNull() }

var out: [String: Any] = [:]
if wantState { out["state"] = engine.state.map { json($0) } ?? NSNull() }
if let range { out["series"] = await engine.series(range).map { json($0) } ?? NSNull() }
if wantDocs { out["docs"] = json(engine.docs) }
if wantPins { out["pins"] = json(engine.pins) }
if wantMemo {
  let h = await engine.memoHistory()
  var first: Any = NSNull()
  if let f = h.first { first = await engine.memoVersion(f.name) ?? NSNull() }
  out["memo"] = ["memo": json(engine.memo), "history": json(h), "first": first] as [String: Any]
}
if let docF {
  switch await engine.docContent(docF) {
  case .markdown(let t): out["doc"] = ["kind": "markdown", "length": t.count]
  case .html(let u): out["doc"] = ["kind": "html", "file": u.lastPathComponent]
  case .missing: out["doc"] = ["kind": "missing"]
  }
}
let value: Any = out.count == 1 ? out.values.first! : out
let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes, .fragmentsAllowed])
FileHandle.standardOutput.write(data + Data("\n".utf8))
engine.stop()
exit(0)
