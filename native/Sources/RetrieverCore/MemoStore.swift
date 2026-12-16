// メモ。ファイルも決まりも Node 版と同じなので、Node 版の画面とアプリで同じメモを読み書きできる。
// - 本文は .dev-status/memo/memo.md、版の番号などは memo/meta.json。
// - 保存は「一時ファイルに書いて fsync してから置き換える」。
// - 前の版は memo/history/ に残す（5分に1つまで、最大500個。元に戻すときは必ず残す）。
import Foundation

struct MemoStore {
  let dir: String
  var file: String { dir + "/memo.md" }
  var hist: String { dir + "/history" }
  var meta: String { dir + "/meta.json" }

  init(data: String) { dir = data + "/memo" }

  /// ファイルから読む（無ければ空）。lastSnap は前の版を最後に残した時刻（ms）
  func load() -> (memo: Memo, lastSnap: Double) {
    let text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
    var rev = 0, savedAt: String? = nil, lastSnap = 0.0
    if let d = FileManager.default.contents(atPath: meta), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
      rev = (j["rev"] as? NSNumber)?.intValue ?? 0
      savedAt = j["savedAt"] as? String
      lastSnap = (j["lastSnap"] as? NSNumber)?.doubleValue ?? 0
    }
    return (Memo(text: text, rev: rev, savedAt: savedAt), lastSnap)
  }

  /// 前の版のファイル名に使う時刻（この Mac の時刻で）
  static func stamp(_ ms: Double) -> String {
    var t = time_t(ms / 1000), tmv = tm()
    localtime_r(&t, &tmv)
    return String(format: "%04d-%02d-%02d_%02d-%02d-%02d", Int(tmv.tm_year) + 1900, Int(tmv.tm_mon) + 1, Int(tmv.tm_mday), Int(tmv.tm_hour), Int(tmv.tm_min), Int(tmv.tm_sec))
  }

  /// 保存する。保存する直前にファイルを読み直すので、Node 版が先に書いていても版の番号は続きになる
  func save(_ text: String, forceSnap: Bool) throws -> Memo {
    FS.mkdirp(hist)
    let (cur, snap) = load()
    var lastSnap = snap
    let t = Time.nowMs()
    if !cur.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && cur.text != text && (forceSnap || t - lastSnap > 5 * 60e3) {
      try FS.writeAtomic(hist + "/" + Self.stamp(t) + ".md", Data(cur.text.utf8))
      lastSnap = t
      let all = ((try? FileManager.default.contentsOfDirectory(atPath: hist)) ?? []).filter { $0.hasSuffix(".md") }.sorted()
      for f in all.prefix(max(0, all.count - 500)) { unlink(hist + "/" + f) }
    }
    try FS.writeAtomic(file, Data(text.utf8))
    let m = Memo(text: text, rev: cur.rev + 1, savedAt: Time.iso(t))
    let metaObj: [String: Any] = ["rev": m.rev, "savedAt": m.savedAt ?? "", "lastSnap": lastSnap]
    try FS.writeAtomic(meta, try JSONSerialization.data(withJSONObject: metaObj))
    return m
  }

  /// 前の版の一覧（新しい順、100個まで）
  func history() -> [MemoVersion] {
    let all = ((try? FileManager.default.contentsOfDirectory(atPath: hist)) ?? []).filter { $0.hasSuffix(".md") }.sorted().reversed().prefix(100)
    return all.map { MemoVersion(name: $0, size: Int(FS.stat(hist + "/" + $0)?.size ?? 0)) }
  }

  func version(_ name: String) -> String? {
    guard Re.test(name, "^\\d{4}-\\d\\d-\\d\\d_\\d\\d-\\d\\d-\\d\\d\\.md$") else { return nil }
    return try? String(contentsOfFile: hist + "/" + name, encoding: .utf8)
  }
}
