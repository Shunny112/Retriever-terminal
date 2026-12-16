// 読む側のあちこちで使う小さな道具（パスの計算・時刻の書き方・Node と同じ並べ方など）。
// Node の path.resolve / path.relative と同じ答えになるように、文字列だけで計算する（シンボリックリンクはたどらない）。
import Foundation

enum P {
  /// path.normalize と同じ（"." と ".." を畳む。先頭の / は残す）
  static func normalize(_ p: String) -> String {
    let abs = p.hasPrefix("/")
    var out: [Substring] = []
    for c in p.split(separator: "/", omittingEmptySubsequences: true) {
      if c == "." { continue }
      if c == ".." { if let l = out.last, l != ".." { out.removeLast() } else if !abs { out.append(c) }; continue }
      out.append(c)
    }
    let s = out.joined(separator: "/")
    return abs ? "/" + s : (s.isEmpty ? "." : s)
  }

  /// path.resolve(base, p) と同じ
  static func resolve(_ base: String, _ p: String) -> String {
    if p.hasPrefix("/") { return normalize(p) }
    if p.isEmpty { return normalize(base) }
    return normalize(base + "/" + p)
  }

  static func join(_ a: String, _ b: String) -> String { normalize(a + "/" + b) }

  /// path.relative(from, to) と同じ（どちらも絶対パス）。同じなら ""
  static func relative(_ from: String, _ to: String) -> String {
    let f = normalize(from).split(separator: "/"), t = normalize(to).split(separator: "/")
    var i = 0
    while i < f.count, i < t.count, f[i] == t[i] { i += 1 }
    let up = Array(repeating: "..", count: f.count - i)
    return (up + t[i...].map(String.init)).joined(separator: "/")
  }

  /// ホームのフォルダ（Node の os.homedir() と同じく、HOME があればそれ）
  static var home: String {
    if let h = ProcessInfo.processInfo.environment["HOME"], !h.isEmpty { return h }
    return NSHomeDirectory()
  }

  static func basename(_ p: String) -> String { (p as NSString).lastPathComponent }
  static func dirname(_ p: String) -> String {
    let d = (p as NSString).deletingLastPathComponent
    return d.isEmpty ? "." : d
  }
  /// 拡張子（"." を含む・小文字）
  static func ext(_ p: String) -> String {
    let b = basename(p)
    guard let i = b.lastIndex(of: "."), i != b.startIndex else { return "" }
    return String(b[i...]).lowercased()
  }

  static func realpath(_ p: String) -> String? {
    guard let r = Darwin.realpath(p, nil) else { return nil }
    defer { free(r) }
    return String(cString: r)
  }

  /// ROOT の中か（ROOT そのものも含む）
  static func inside(_ p: String, _ root: String) -> Bool { !p.isEmpty && (p == root || p.hasPrefix(root + "/")) }
}

// MARK: - ファイルの情報

struct DirEntry { let name: String; let isDir: Bool; let isFile: Bool }

enum FS {
  /// readdir と同じ順で、Node の Dirent と同じ見分け方（シンボリックリンクはフォルダとみなさない）
  static func readdir(_ dir: String) -> [DirEntry]? {
    guard let d = opendir(dir) else { return nil }
    defer { closedir(d) }
    var out: [DirEntry] = []
    while let e = Darwin.readdir(d) {
      let name = withUnsafePointer(to: e.pointee.d_name) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) }
      }
      if name == "." || name == ".." { continue }
      var t = Int32(e.pointee.d_type)
      if t == DT_UNKNOWN {
        var st = Darwin.stat()
        if lstat(dir + "/" + name, &st) == 0 { t = (st.st_mode & S_IFMT) == S_IFDIR ? DT_DIR : ((st.st_mode & S_IFMT) == S_IFREG ? DT_REG : DT_LNK) }
      }
      out.append(DirEntry(name: name, isDir: t == DT_DIR, isFile: t == DT_REG))
    }
    return out
  }

  struct Stat { let isFile: Bool; let isDir: Bool; let size: Int64; let mtimeMs: Double }

  /// stat（リンクはたどる）。無ければ nil
  static func stat(_ p: String) -> Stat? {
    var st = Darwin.stat()
    guard cStat(p, &st) == 0 else { return nil }
    let m = st.st_mode & S_IFMT
    let ms = Double(st.st_mtimespec.tv_sec) * 1000 + Double(st.st_mtimespec.tv_nsec) / 1_000_000
    return Stat(isFile: m == S_IFREG, isDir: m == S_IFDIR, size: Int64(st.st_size), mtimeMs: ms)
  }

  static func exists(_ p: String) -> Bool { access(p, F_OK) == 0 }
  static func isDir(_ p: String) -> Bool { stat(p)?.isDir ?? false }

  /// 先頭の n バイトだけ読む（UTF-8 として。途中で切れた文字は置き換え文字になる。Node と同じ）
  static func head(_ p: String, _ n: Int) -> String {
    guard let h = FileHandle(forReadingAtPath: p) else { return "" }
    defer { try? h.close() }
    let d = (try? h.read(upToCount: n)) ?? Data()
    return String(decoding: d, as: UTF8.self)
  }

  /// 一時ファイルに書いて fsync してから置き換える（Node の writeAtomic と同じ）
  static func writeAtomic(_ file: String, _ data: Data) throws {
    let tmp = file + ".tmp-" + String(getpid())
    let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    var ok = true
    data.withUnsafeBytes { buf in
      var off = 0
      while off < buf.count {
        let n = write(fd, buf.baseAddress! + off, buf.count - off)
        if n <= 0 { ok = false; break }
        off += n
      }
    }
    fsync(fd); close(fd)
    guard ok else { unlink(tmp); throw POSIXError(.EIO) }
    guard rename(tmp, file) == 0 else { unlink(tmp); throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  }

  static func mkdirp(_ p: String) { try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true) }
}

/// C の stat()（FS.stat と名前がぶつかるので外に置く）
private func cStat(_ p: String, _ st: inout stat) -> Int32 { stat(p, &st) }

// MARK: - 時刻

enum Time {
  static func nowMs() -> Double { (Date().timeIntervalSince1970 * 1000).rounded(.down) }

  /// Node の new Date(ms).toISOString() と同じ形（ミリ秒は切り捨て）
  static func iso(_ ms: Double) -> String {
    let t = Int64(ms.rounded(.down))
    var sec = time_t(t >= 0 ? t / 1000 : (t - 999) / 1000)
    let milli = Int(t - Int64(sec) * 1000)
    var tmv = tm()
    gmtime_r(&sec, &tmv)
    return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", Int(tmv.tm_year) + 1900, Int(tmv.tm_mon) + 1, Int(tmv.tm_mday), Int(tmv.tm_hour), Int(tmv.tm_min), Int(tmv.tm_sec), milli)
  }
  static func nowIso() -> String { iso(nowMs()) }

  /// ISO 8601 の文字列をミリ秒にする（"Z" と "+09:00" の両方、秒の小数はあってもなくてもよい）。読めなければ nil
  static func parse(_ s: String) -> Double? {
    let u = Array(s.utf8)
    func num(_ a: Int, _ n: Int) -> Int? {
      guard a + n <= u.count else { return nil }
      var v = 0
      for i in a..<(a + n) { let c = u[i]; guard c >= 48, c <= 57 else { return nil }; v = v * 10 + Int(c - 48) }
      return v
    }
    guard let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2) else { return nil }
    var h = 0, mi = 0, se = 0, frac = 0.0, i = 10, off = 0
    if u.count > 10 {
      guard let hh = num(11, 2), let mm = num(14, 2) else { return nil }
      h = hh; mi = mm; i = 16
      if i < u.count, u[i] == 58, let ss = num(17, 2) { se = ss; i = 19 }
      if i < u.count, u[i] == 46 {
        i += 1; var scale = 0.1
        while i < u.count, u[i] >= 48, u[i] <= 57 { frac += Double(u[i] - 48) * scale; scale /= 10; i += 1 }
      }
      if i < u.count {
        if u[i] == 90 { off = 0 }
        else if u[i] == 43 || u[i] == 45, let oh = num(i + 1, 2) {
          let om = (i + 3 < u.count && u[i + 3] == 58) ? (num(i + 4, 2) ?? 0) : (num(i + 3, 2) ?? 0)
          off = (oh * 60 + om) * 60 * (u[i] == 43 ? 1 : -1)
        }
      }
    }
    var tmv = tm(); tmv.tm_year = Int32(y - 1900); tmv.tm_mon = Int32(mo - 1); tmv.tm_mday = Int32(d)
    tmv.tm_hour = Int32(h); tmv.tm_min = Int32(mi); tmv.tm_sec = Int32(se)
    let t = timegm(&tmv)
    return (Double(t - off) + frac) * 1000
  }
}

// MARK: - 並べ方

extension Array {
  /// Node の list.sort((a, b) => (a.k < b.k ? 1 : -1)) と同じ結果（新しい順。同じ値どうしは元の順の逆になる）
  func nodeSortedDesc(by key: (Element) -> String) -> [Element] {
    Array(reversed()).enumerated().sorted { a, b in
      let x = key(a.element), y = key(b.element)
      return x != y ? x > y : a.offset < b.offset
    }.map(\.element)
  }
}

// MARK: - 文字列

enum Str {
  /// UTF-16 の長さ（JS の length と同じ数え方）
  static func jsLength(_ s: String) -> Int { s.utf16.count }
  /// JS の s.slice(0, n)
  static func jsPrefix(_ s: String, _ n: Int) -> String {
    let u = s.utf16
    if u.count <= n { return s }
    return String(decoding: Array(u.prefix(n)), as: UTF16.self)
  }
  /// JS の s.slice(-n)
  static func jsSuffix(_ s: String, _ n: Int) -> String {
    let u = s.utf16
    if u.count <= n { return s }
    return String(decoding: Array(u.suffix(n)), as: UTF16.self)
  }

  /// agents.mjs の short()：空白をまとめて、長ければ切って「…」を付ける
  static func short(_ s: String?, _ n: Int = 60) -> String {
    let t = Re.replace(s ?? "", "\\s+", " ").trimmingCharacters(in: .whitespacesAndNewlines)
    return jsLength(t) > n ? jsPrefix(t, n - 1) + "…" : t
  }
}

/// NSRegularExpression を使い回す（同じ式を何度も作らない）
enum Re {
  nonisolated(unsafe) private static var cache: [String: NSRegularExpression] = [:]
  private static let lock = NSLock()

  static func get(_ pattern: String, _ opts: NSRegularExpression.Options = []) -> NSRegularExpression {
    let k = "\(opts.rawValue)|" + pattern
    lock.lock(); defer { lock.unlock() }
    if let r = cache[k] { return r }
    let r = try! NSRegularExpression(pattern: pattern, options: opts)
    cache[k] = r
    return r
  }

  static func test(_ s: String, _ pattern: String, _ opts: NSRegularExpression.Options = []) -> Bool {
    get(pattern, opts).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
  }

  /// 最初に一致したところの各グループ（一致しなかったグループは nil）。一致しなければ nil
  static func match(_ s: String, _ pattern: String, _ opts: NSRegularExpression.Options = []) -> [String?]? {
    guard let m = get(pattern, opts).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } }
  }

  static func matches(_ s: String, _ pattern: String, _ opts: NSRegularExpression.Options = []) -> [[String?]] {
    get(pattern, opts).matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in
      (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } }
    }
  }

  static func replace(_ s: String, _ pattern: String, _ with: String, _ opts: NSRegularExpression.Options = []) -> String {
    get(pattern, opts).stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
  }
}

/// JSON の値を JS の String(x) と同じように文字にする（null・undefined は ""）
func jsString(_ v: Any?) -> String {
  switch v {
  case nil, is NSNull: return ""
  case let s as String: return s
  case let n as NSNumber:
    if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
    let d = n.doubleValue
    if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
    return String(d)
  default: return String(describing: v!)
  }
}

/// JS の真偽（"" / 0 / null / false は偽）
func jsTruthy(_ v: Any?) -> Bool {
  switch v {
  case nil, is NSNull: return false
  case let s as String: return !s.isEmpty
  case let n as NSNumber: return n.doubleValue != 0 && !n.doubleValue.isNaN
  default: return true
  }
}
