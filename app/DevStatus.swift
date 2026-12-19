// Retriever（開発の現状）の Mac アプリ。
// 中身はこれまでと同じローカルのサイト（scripts/server.mjs）で、このアプリはそれを起動して自分のウィンドウに出す。
// 見た目と使い心地はターミナルの多重化ソフトに寄せている:
// - 灰色の窓の上に、丸い角の面（ペイン）をすき間をあけて並べる。選んでいない面は少し明るく沈ませる
// - 上の帯にタブを並べる（⌘T で新しいタブ、⌘1〜9・⇧⌘[ ⇧⌘] で移る、⇧⌘W で閉じる）
// - 1つのタブを左右・上下に分ける（⌘D・⇧⌘D、⌘[ ⌘] で面を移る、⇧⌘↩ で面を広げる、⌘W で面を閉じる）
// - 新しい面ではプロジェクトの一覧を出し、文字を打って絞り込み、Enter で開く
// - 開いていたタブと面は、次に開いたときに戻す
// そのほか:
// - スキルがまだ入っていなければ、アプリの中に入れてあるスキルを入れる（install.sh）
// - このパソコンの中（127.0.0.1）以外へのリンクは、いつものブラウザで開く
// - ウィンドウを閉じても、サーバーは裏で動き続ける（お知らせと自動の更新は続く）
import Cocoa
import WebKit
import UserNotifications

enum AppLanguage {
  static let key = "retrieverLanguage"
  static var code: String { UserDefaults.standard.string(forKey: key) == "en" ? "en" : "ja" }
  static let changed = Notification.Name("RetrieverLanguageChanged")
  static var script: WKUserScript {
    WKUserScript(source: "window.retrieverLanguage = '\(code)';", injectionTime: .atDocumentStart, forMainFrameOnly: true)
  }
}

private func localized(_ ja: String, _ en: String) -> String { AppLanguage.code == "en" ? en : ja }

// ---- 色 ----
enum Palette {
  static func c(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a) }
  // 窓の地は、後ろの壁紙をぼかして透かす（NSVisualEffectView）。その上に半透明の色を重ねる。
  static let strip = c(255, 255, 255, 0.075)  // タブの帯（窓の地より少し明るい）
  static let tabOn = c(255, 255, 255, 0.12)   // 選んでいるタブ
  static let tabHover = c(255, 255, 255, 0.045)
  static let tabLine = c(255, 255, 255, 0.13)  // 選んでいるタブのふち
  static let tabTop = c(255, 255, 255, 0.30)   // 選んでいるタブの上のふち（光が当たって見える所）
  static let tabText = c(208, 212, 222)
  static let pane = c(10, 12, 22, 0.42)       // 面（透かすとき）
  static let paneSolid = c(25, 29, 39)        // 面（通常）
  static let window = c(38, 44, 56)           // 窓の地（通常）
  // 窓を透かすか。表示メニューで切り替える。初めは透かさない。
  static var translucent: Bool { UserDefaults.standard.bool(forKey: "translucent") }
  static var paneColor: NSColor { translucent ? pane : paneSolid }
  static let paneLine = c(255, 255, 255, 0.07) // 面のふち
  static let veil = c(255, 255, 255, 0.035)   // 選んでいない面にかける薄い膜
  static let text = c(232, 231, 236)
  static let sub = c(172, 170, 178)
  static let faint = c(126, 124, 132)
  static let sep = c(255, 255, 255, 0.16)
  static let gap: CGFloat = 6
}

// ---- サーバーの起動など（画面に関係しない処理）----
enum Backend {
  static let fm = FileManager.default
  static var home: URL { fm.homeDirectoryForCurrentUser }
  static var regDir: URL { home.appendingPathComponent(".dev-status") }

  struct Failure: Error { let title: String; let detail: String; init(_ t: String, _ d: String) { title = t; detail = d } }

  // ログインしたときと同じ環境（PATH など）で sh を動かす。Finder から開いたアプリは PATH が短く、node が見つからないため。
  // 引数は $0 $1 で渡し、文字列に埋め込まない。
  @discardableResult
  static func shell(_ script: String, _ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-lc", script] + args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    try p.run(); p.waitUntilExit()
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    if p.terminationStatus != 0 { throw Failure(localized("うまく動きませんでした。", "The command failed."), out) }
    return out
  }

  static func needNode() throws {
    if (try? shell("command -v node", [])) == nil {
      throw Failure(localized("Node.js が入っていません。", "Node.js is missing."), localized("このアプリは Node.js（20 以上）を使います。https://nodejs.org/ から入れるか、Homebrew で brew install node を実行してから、もう一度開いてください。", "Retriever requires Node.js 20 or later. Install it from https://nodejs.org/ or run brew install node with Homebrew, then reopen Retriever."))
    }
  }

  // スキルの場所。無ければ、アプリに入れてあるスキルを入れる。
  static func ensureSkill() throws -> URL {
    let cands = [".agents/skills/dev-status-site", ".claude/skills/dev-status-site"].map { home.appendingPathComponent($0) }
    try needNode()
    if var installed = cands.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("scripts/start.sh").path) }) {
      // アプリに入れてあるスキルのほうが新しければ入れ直す（アプリを新しくしても、古いサーバーのままにならないように）。
      // 入れ直すと、動いているサーバーは自分のファイルが変わったことに気づいて新しい版に入れ替わる。
      if let bundled = Bundle.main.resourceURL?.appendingPathComponent("skill"),
         fm.fileExists(atPath: bundled.appendingPathComponent("install.sh").path) {
        let ver = { (u: URL) in ((try? String(contentsOf: u.appendingPathComponent("VERSION"), encoding: .utf8)) ?? "0.0.0").trimmingCharacters(in: .whitespacesAndNewlines) }
        if AppUpdater.newer(ver(bundled), than: ver(installed)) {
          _ = try? shell("sh \"$0\"", [bundled.appendingPathComponent("install.sh").path])
          if let s = cands.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("scripts/start.sh").path) }) { installed = s }
        }
      }
      // 古いスキルを上書きせず、言語切り替えに対応した同梱版を使う。
      if !fm.fileExists(atPath: installed.appendingPathComponent("scripts/language.js").path),
         let bundled = Bundle.main.resourceURL?.appendingPathComponent("skill"),
         fm.fileExists(atPath: bundled.appendingPathComponent("scripts/language.js").path) { return bundled }
      return installed
    }
    guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("skill"),
          fm.fileExists(atPath: bundled.appendingPathComponent("install.sh").path) else {
      throw Failure(localized("スキルが見つかりません。", "Skill not found."), localized("スキルのフォルダで sh install.sh を実行してから、もう一度開いてください。", "Run sh install.sh in the skill folder, then reopen Retriever."))
    }
    _ = try shell("sh \"$0\"", [bundled.appendingPathComponent("install.sh").path])
    guard let s = cands.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("scripts/start.sh").path) }) else {
      throw Failure(localized("スキルを入れられませんでした。", "Could not install the skill."), "")
    }
    return s
  }

  // シンボリックリンクをたどった本当の場所（無い場所はそのまま返す）
  static func real(_ p: String) -> String {
    guard let r = realpath(p, nil) else { return p }
    defer { free(r) }
    return String(cString: r)
  }

  // start.sh・サーバーと同じ決め方で、プロジェクトの一番上を出す（本当の場所。git のリポジトリならその一番上。ホームか / ならそのフォルダ）。
  // ~/.dev-status/projects.json と server.json はこの場所で書かれるので、面もこの場所で覚えておかないと、サイトの「ターミナル」ボタンを受け付けられない。
  static func root(_ dir: String) -> String {
    let script = "D=$(cd \"$0\" && pwd -P) || exit 1; T=$(git -C \"$D\" rev-parse --show-toplevel 2>/dev/null); H=$(cd \"$HOME\" && pwd -P)\n"
      + "if [ -n \"$T\" ] && [ \"$T\" != \"$H\" ] && [ \"$T\" != / ]; then printf '%s\\n' \"$T\"; else printf '%s\\n' \"$D\"; fi"
    // ログインシェルの設定が何か表示しても混ざらないよう、最後の行だけを使う
    let last = ((try? shell(script, [dir])) ?? "").split(separator: "\n").last.map(String.init) ?? ""
    return last.hasPrefix("/") && fm.fileExists(atPath: last) ? last : real(dir)
  }

  // プロジェクトのサーバーを起動して（動いていればそのまま）、その URL と、プロジェクトの一番上の場所を返す
  static func start(_ dir: String) throws -> (url: URL, root: String) {
    let skill = try ensureSkill()
    let project = root(dir)
    let out = try shell("sh \"$0\" \"$1\"", [skill.appendingPathComponent("scripts/start.sh").path, project])
    let info = URL(fileURLWithPath: project).appendingPathComponent(".dev-status/server.json")
    guard let data = try? Data(contentsOf: info),
          let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let s = j["url"] as? String, let url = URL(string: s) else {
      throw Failure(localized("サイトを起動できませんでした。", "Could not start the dashboard."), out)
    }
    return (url, project)
  }

  struct Project { let root: String; let title: String; let lastOpenedAt: String; let running: Bool }

  // 一度起動したプロジェクト（~/.dev-status/projects.json）。新しく開いた順。
  static func projects() -> [Project] {
    guard let data = try? Data(contentsOf: regDir.appendingPathComponent("projects.json")),
          let j = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return [] }
    return j.filter { fm.fileExists(atPath: $0.key) }.map { k, v in
      var running = false
      if let d = try? Data(contentsOf: URL(fileURLWithPath: k).appendingPathComponent(".dev-status/server.json")),
         let i = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let pid = (i["pid"] as? NSNumber)?.int32Value { running = kill(pid, 0) == 0 }
      return Project(root: k, title: v["title"] as? String ?? URL(fileURLWithPath: k).lastPathComponent, lastOpenedAt: v["lastOpenedAt"] as? String ?? "", running: running)
    }.sorted { $0.lastOpenedAt > $1.lastOpenedAt }
  }

  static func esc(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;")
  }
}

// ---- ターミナルの面で動かすシェル ----
// 疑似端末（forkpty）の上で、ログインシェル（いつも使っているシェル）を動かす。
// 出力は onOutput で、終わったら onExit で知らせる（どちらもメインスレッド）。入力・大きさの変更は write・resize で送る。
final class Shell {
  let pid: pid_t
  private let fd: Int32
  private let q = DispatchQueue(label: "retriever.shell")
  private var src: DispatchSourceRead?
  private var closed = false   // q の上でだけ読み書きする
  private var paused = false   // 読むのを止めているか（q の上でだけ読み書きする）
  var onOutput: ((Data) -> Void)?
  var onExit: ((Int32) -> Void)?

  static func loginShell() -> String {
    if let pw = getpwuid(getuid()), let s = pw.pointee.pw_shell, case let p = String(cString: s), FileManager.default.isExecutableFile(atPath: p) { return p }
    return "/bin/zsh"
  }

  init?(dir: String, cols: Int, rows: Int) {
    let shell = Shell.loginShell()
    var env = ProcessInfo.processInfo.environment
    for k in ["TERM_SESSION_ID", "TERM_PROGRAM_VERSION", "ITERM_SESSION_ID", "OLDPWD"] { env.removeValue(forKey: k) }
    env["TERM"] = "xterm-256color"; env["COLORTERM"] = "truecolor"; env["TERM_PROGRAM"] = "Retriever"; env["PWD"] = dir
    if (env["LANG"] ?? "").isEmpty { env["LANG"] = "ja_JP.UTF-8" }
    // fork のあとは C の関数だけを使う（Swift の文字列や配列はここで用意しておく）
    let cPath = strdup(shell), cDir = strdup(dir)
    let cArgs: [UnsafeMutablePointer<CChar>?] = [strdup("-" + URL(fileURLWithPath: shell).lastPathComponent), nil]  // 先頭の - でログインシェルになる
    let cEnv: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { free(cPath); free(cDir); cArgs.forEach { free($0) }; cEnv.forEach { free($0) } }
    var ws = winsize(ws_row: UInt16(max(2, min(rows, 1000))), ws_col: UInt16(max(2, min(cols, 1000))), ws_xpixel: 0, ws_ypixel: 0)
    var master: Int32 = -1
    let p = forkpty(&master, nil, nil, &ws)
    if p == 0 { _ = chdir(cDir); execve(cPath, cArgs, cEnv); _exit(127) }
    if p < 0 { return nil }
    pid = p; fd = master
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: q)
    s.setEventHandler { [weak self, fd] in
      var buf = [UInt8](repeating: 0, count: 65536)
      let n = read(fd, &buf, buf.count)
      if n > 0 { let d = Data(buf[0..<n]); DispatchQueue.main.async { self?.onOutput?(d) } }
      else if n == 0 || (errno != EAGAIN && errno != EINTR) { self?.src?.cancel() }
    }
    s.setCancelHandler { [weak self, fd, pid] in
      self?.closed = true
      close(fd)
      Shell.reap(pid) { code in DispatchQueue.main.async { self?.onExit?(code) } }
    }
    src = s
    s.resume()
  }

  // 終わったプロセスを片づけて、終了コードを返す。まだ動いていれば、少し待ってから強く止める。
  static func reap(_ pid: pid_t, tries: Int = 0, _ done: @escaping (Int32) -> Void) {
    var st: Int32 = 0
    let r = waitpid(pid, &st, WNOHANG)
    if r == pid || r < 0 { return done(r < 0 ? 0 : ((st & 0x7f) == 0 ? (st >> 8) & 0xff : 128 + (st & 0x7f))) }
    if tries == 10 { kill(pid, SIGKILL) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { reap(pid, tries: tries + 1, done) }
  }

  func write(_ d: Data) {
    q.async { [fd] in
      guard !self.closed else { return }
      d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        guard let base = b.baseAddress else { return }
        var off = 0, waits = 0
        while off < b.count {
          let n = Darwin.write(fd, base + off, b.count - off)
          if n > 0 { off += n; continue }
          if (errno == EAGAIN || errno == EINTR) && waits < 2000 { waits += 1; usleep(1000); continue }
          break
        }
      }
    }
  }

  // 画面が追いつかないときは pty から読むのを止める（シェル側のプログラムが書くのを待つ）。Ctrl+C などの入力は止めない
  func pause() { q.async { guard !self.closed, !self.paused, let s = self.src, !s.isCancelled else { return }; s.suspend(); self.paused = true } }
  func resume() { q.async { guard self.paused, let s = self.src else { return }; self.paused = false; s.resume() } }

  func resize(cols: Int, rows: Int) {
    q.async { [fd] in
      guard !self.closed else { return }
      var ws = winsize(ws_row: UInt16(max(2, min(rows, 1000))), ws_col: UInt16(max(2, min(cols, 1000))), ws_xpixel: 0, ws_ypixel: 0)
      _ = ioctl(fd, TIOCSWINSZ, &ws)
    }
  }

  // 面を閉じるとき。シェルに「端末が閉じた」（SIGHUP）を送ってから片づける。
  func stop() {
    onOutput = nil; onExit = nil
    // 終了処理と同じキューで確認し、回収済みの PID には送らない。
    q.async {
      guard !self.closed, let source = self.src, !source.isCancelled else { return }
      if self.paused { self.paused = false; source.resume() }  // 止めたままだと片づけ（cancel）が動かないため
      kill(self.pid, SIGHUP)
      source.cancel()
    }
  }
}

// WKUserContentController は受け手を強く持つので、面を弱く持つ中継ぎをはさむ（面を閉じたら消えるように）
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?
  init(_ t: WKScriptMessageHandler) { target = t }
  func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}

// ---- ターミナルの設定（設定の窓で変える）----
enum TermPrefs {
  static let sizes: [Double] = [11, 12, 12.5, 13, 14, 15, 16, 18]
  // 標準は 12（Menlo 12pt）。前の標準の 12.5 のまま覚えていたものは、一度だけ新しい標準に移す
  static var fontSize: Double {
    let d = UserDefaults.standard
    if !d.bool(forKey: "termFontSizeV2") { if d.double(forKey: "termFontSize") == 12.5 { d.removeObject(forKey: "termFontSize") }; d.set(true, forKey: "termFontSizeV2") }
    let v = d.double(forKey: "termFontSize"); return v > 0 ? v : 12
  }
  static var optionMeta: Bool { UserDefaults.standard.bool(forKey: "termOptionMeta") }
  static var js: String { "window.T && T.prefs({ fontSize: \(fontSize), optionMeta: \(optionMeta) })" }
}

// ---- ターミナルの面に入れるファイル・画像 ----
// ドロップや ⌘V で受け取ったファイルは、シェル用に書き直した場所を入力として入れる（Enter は送らない）。
// ファイルでない画像（クリップボードの画像・ブラウザからドラッグした画像）は、一時フォルダ（$TMPDIR/retriever-images）に PNG で保存して、その場所を入れる。
enum TermFiles {
  static var dir: URL { FileManager.default.temporaryDirectory.appendingPathComponent("retriever-images", isDirectory: true) }
  static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("public.heic"), .init("com.compuserve.gif"), .init("org.webmproject.webp")]

  // シェルにそのまま渡せる書き方にする（Terminal.app と同じく、記号は \ で守る。改行などが入った名前は $'…' で書く）
  static func quote(_ path: String) -> String {
    let us = path.unicodeScalars
    if us.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) {
      var out = "$'"
      for u in us {
        switch u {
        case "\\": out += "\\\\"
        case "'": out += "\\'"
        case "\n": out += "\\n"
        case "\t": out += "\\t"
        case "\r": out += "\\r"
        default: if u.value < 0x20 || u.value == 0x7f { out += String(format: "\\x%02x", u.value) } else { out.unicodeScalars.append(u) }
        }
      }
      return out + "'"
    }
    let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./,:@%+")
    var out = ""
    for u in us {
      if u.value >= 0x80 || safe.contains(u) { out.unicodeScalars.append(u) } else { out += "\\"; out.unicodeScalars.append(u) }
    }
    return out
  }

  // Finder などから来たファイルの場所
  static func filePaths(_ pb: NSPasteboard) -> [String] {
    ((pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []).map { $0.path }
  }
  static func hasImage(_ pb: NSPasteboard) -> Bool { (pb.pasteboardItems ?? []).contains { $0.availableType(from: imageTypes) != nil } }

  // 画像のデータを PNG にして保存し、その場所を返す（いくつもあれば全部）
  static func saveImages(_ pb: NSPasteboard) -> [String] {
    (pb.pasteboardItems ?? []).compactMap { item in
      guard let t = item.availableType(from: imageTypes), let d = item.data(forType: t) else { return nil }
      let png = t == .png ? d : NSBitmapImageRep(data: d)?.representation(using: .png, properties: [:])
      return png.flatMap(save)
    }
  }
  static func save(_ png: Data) -> String? {
    guard let folder = makeDir() else { return nil }
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
    let u = folder.appendingPathComponent("image-\(f.string(from: Date()))-\(UUID().uuidString.prefix(6).lowercased()).png")
    return FileManager.default.createFile(atPath: u.path, contents: png, attributes: [.posixPermissions: 0o600]) ? u.path : nil
  }
  // ブラウザなどが「あとでファイルを渡す」形（ファイルの約束）で来たときの置き場所。1 回ごとに別のフォルダにする（名前がぶつからないように）
  static func promiseDir() -> URL? {
    guard let folder = makeDir() else { return nil }
    let u = folder.appendingPathComponent("drop-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    return (try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])) != nil ? u : nil
  }
  private static func makeDir() -> URL? {
    let d = dir
    do { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return nil }
    return d
  }

  // 後始末: 1 日より前に作ったものを消す（アプリを開いたときと終わるとき）。いま使っているかもしれないので、新しいものは残す
  static func cleanUp(olderThan age: TimeInterval = 86400) {
    let fm = FileManager.default, limit = Date().addingTimeInterval(-age)
    guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
    for u in items where u.lastPathComponent.hasPrefix("image-") || u.lastPathComponent.hasPrefix("drop-") {
      if let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, m < limit { try? fm.removeItem(at: u) }
    }
  }
}

// ---- 設定の窓（⌘,）----
// 左に検索と項目の一覧、右に丸い角の箱で設定を並べる。サイトの設定（自動の更新・お知らせ）は、動いているサーバーの /prefs・/update で読み書きする
// （サイトの画面と同じ所を変えるので、どちらで変えても合う）。

// 動いているサーバーとのやり取り（このパソコンの中だけ）
enum LocalAPI {
  static func base() -> URL? {
    for p in Backend.projects() where p.running {
      // server.json はプロジェクトのフォルダにあるので、そのまま信じない。このパソコンの中（127.0.0.1・localhost）の http で、
      // ポートとプロジェクトの場所が書いてあるとおりのときだけ使う（よそのサーバーに設定を送らないように）。
      if let d = try? Data(contentsOf: URL(fileURLWithPath: p.root).appendingPathComponent(".dev-status/server.json")),
         let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let s = j["url"] as? String, let u = URL(string: s),
         u.scheme == "http", u.host == "127.0.0.1" || u.host == "localhost", let port = (j["port"] as? NSNumber)?.intValue,
         (1024...65535).contains(port), u.port == port, (j["project"] as? String) == p.root { return URL(string: "http://\(u.host!):\(port)/") }
    }
    return nil
  }
  static func call(_ path: String, post body: [String: Any]? = nil, _ done: @escaping ([String: Any]?) -> Void) {
    guard let b = base(), let u = URL(string: path, relativeTo: b) else { return done(nil) }
    var r = URLRequest(url: u, timeoutInterval: 20)
    r.setValue("1", forHTTPHeaderField: "x-memo")
    if let body = body { r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "content-type"); r.httpBody = try? JSONSerialization.data(withJSONObject: body) }
    URLSession.shared.dataTask(with: r) { d, _, _ in
      let j = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
      DispatchQueue.main.async { done(j) }
    }.resume()
  }
  // サイトの設定（~/.dev-status/prefs.json）。書くときはサーバーを通す。
  static func prefs() -> [String: Any] {
    guard let d = try? Data(contentsOf: Backend.regDir.appendingPathComponent("prefs.json")), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
    return j
  }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

// 押すと中身の関数を呼ぶボタン・スイッチ
final class ActionButton: NSButton {
  var run: () -> Void = {}
  convenience init(_ title: String, _ run: @escaping () -> Void) { self.init(title: title, target: nil, action: nil); self.run = run; target = self; action = #selector(fire); bezelStyle = .rounded; controlSize = .large }
  @objc func fire() { run() }
}
final class ActionSwitch: NSSwitch {
  var run: (Bool) -> Void = { _ in }
  convenience init(_ on: Bool, _ run: @escaping (Bool) -> Void) { self.init(); state = on ? .on : .off; self.run = run; target = self; action = #selector(fire) }
  @objc func fire() { run(state == .on) }
}

// 色の見本の丸を横に並べる。押すとその値を渡す。最後に「好きな色」（色のパネル）を置ける
final class SwatchRow: NSStackView {
  var onPick: (String) -> Void = { _ in }
  var buttons: [(String, NSButton)] = []
  var well: NSColorWell?
  convenience init(_ items: [(String, String, NSColor?)], selected: String, custom: Bool, _ pick: @escaping (String) -> Void) {
    self.init(frame: .zero); orientation = .horizontal; spacing = 6; alignment = .centerY; onPick = pick
    for (key, name, color) in items {
      let b = NSButton(title: "", target: self, action: #selector(tap(_:))); b.isBordered = false; b.wantsLayer = true
      b.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 22), b.heightAnchor.constraint(equalToConstant: 22)])
      b.layer?.cornerRadius = 11; b.layer?.backgroundColor = (color ?? NSColor(white: 1, alpha: 0.03)).cgColor
      b.toolTip = name; b.setAccessibilityLabel(name); b.identifier = NSUserInterfaceItemIdentifier(key)
      addArrangedSubview(b); buttons.append((key, b))
    }
    if custom {
      let w = NSColorWell(); if #available(macOS 13.0, *) { w.colorWellStyle = .minimal }
      w.isContinuous = false; w.target = self; w.action = #selector(wellChanged(_:))
      w.toolTip = localized("好きな色を選ぶ", "Custom color"); w.setAccessibilityLabel(localized("好きな色を選ぶ", "Custom color"))
      w.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([w.widthAnchor.constraint(equalToConstant: 34), w.heightAnchor.constraint(equalToConstant: 22)])
      if let c = NSColor.fromHex(selected) { w.color = c }
      addArrangedSubview(w); well = w
    }
    mark(selected)
  }
  func setEnabled(_ on: Bool) { for (_, b) in buttons { b.isEnabled = on; b.alphaValue = on ? 1 : 0.4 }; well?.isEnabled = on }
  func mark(_ key: String) {
    for (k, b) in buttons {
      let on = k == key
      b.layer?.borderWidth = on ? 2 : 1; b.layer?.borderColor = NSColor(white: 1, alpha: on ? 0.9 : 0.16).cgColor
      b.setAccessibilityValue(on ? localized("選んでいます", "Selected") : nil)
    }
  }
  @objc func tap(_ b: NSButton) { let k = b.identifier?.rawValue ?? ""; mark(k); onPick(k) }
  @objc func wellChanged(_ w: NSColorWell) {
    guard let c = w.color.usingColorSpace(.sRGB) else { return }
    let hex = String(format: "#%02x%02x%02x", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    mark(hex); onPick(hex)
  }
}
extension NSColor {
  // "#rrggbb" から色を作る（それ以外は nil）
  static func fromHex(_ s: String) -> NSColor? {
    guard s.count == 7, s.hasPrefix("#"), let v = UInt32(s.dropFirst(), radix: 16) else { return nil }
    return NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
  }
}

// 左の一覧の印。角の丸い四角に、上から下へのグラデーション・うすい内側のふち・上半分の光沢・小さな影をつけ、絵を重ねる。
final class SettingsIcon: NSView {
  enum Glyph { case symbol(String, NSColor), color(String), text(String, NSColor) }
  init(_ glyph: Glyph, _ top: NSColor, _ bottom: NSColor, size: CGFloat = 22) {
    super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
    wantsLayer = true
    let r = size * 0.27
    // 影（地の外に出す）
    layer?.shadowColor = NSColor.black.cgColor; layer?.shadowOpacity = 0.45; layer?.shadowRadius = 1.2; layer?.shadowOffset = CGSize(width: 0, height: -0.6)
    layer?.masksToBounds = false
    let base = CAGradientLayer(); base.frame = bounds; base.cornerRadius = r; base.cornerCurve = .continuous
    base.colors = [top.cgColor, bottom.cgColor]; base.startPoint = CGPoint(x: 0.5, y: 1); base.endPoint = CGPoint(x: 0.5, y: 0)
    base.masksToBounds = true
    // 上半分の光沢
    let shine = CAGradientLayer(); shine.frame = bounds
    shine.colors = [NSColor(white: 1, alpha: 0.30).cgColor, NSColor(white: 1, alpha: 0.06).cgColor, NSColor(white: 1, alpha: 0).cgColor]
    shine.locations = [0, 0.48, 0.5]; shine.startPoint = CGPoint(x: 0.5, y: 1); shine.endPoint = CGPoint(x: 0.5, y: 0)
    base.addSublayer(shine)
    // 内側のふち（上は明るく、下は暗く見えるよう、明るい線と暗い線を重ねる）
    let rim = CALayer(); rim.frame = bounds; rim.cornerRadius = r; rim.cornerCurve = .continuous
    rim.borderWidth = 0.5; rim.borderColor = NSColor(white: 1, alpha: 0.28).cgColor
    let edge = CALayer(); edge.frame = bounds.insetBy(dx: -0.5, dy: -0.5); edge.cornerRadius = r + 0.5; edge.cornerCurve = .continuous
    edge.borderWidth = 0.5; edge.borderColor = NSColor(white: 0, alpha: 0.35).cgColor
    layer?.addSublayer(base); layer?.addSublayer(edge); base.addSublayer(rim)
    // 絵
    switch glyph {
    case .symbol(let name, let tint):
      let iv = NSImageView(frame: bounds.insetBy(dx: size * 0.19, dy: size * 0.19))
      iv.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size * 0.56, weight: .semibold))
      iv.contentTintColor = tint; iv.imageScaling = .scaleProportionallyUpOrDown
      iv.wantsLayer = true; iv.shadow = { let s = NSShadow(); s.shadowColor = NSColor(white: 0, alpha: 0.25); s.shadowOffset = NSSize(width: 0, height: -0.5); s.shadowBlurRadius = 0.8; return s }()
      addSubview(iv)
    case .color(let name):
      let iv = NSImageView(frame: bounds.insetBy(dx: size * 0.15, dy: size * 0.15))
      iv.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size * 0.6, weight: .regular).applying(.preferringMulticolor()))
      iv.imageScaling = .scaleProportionallyUpOrDown
      addSubview(iv)
    case .text(let t, let color):
      let l = NSTextField(labelWithString: t); l.font = .monospacedSystemFont(ofSize: size * 0.42, weight: .heavy); l.textColor = color
      l.alignment = .center; l.sizeToFit()
      l.frame = NSRect(x: (size - l.frame.width) / 2 + size * 0.02, y: (size - l.frame.height) / 2 + size * 0.02, width: l.frame.width, height: l.frame.height)
      l.shadow = { let s = NSShadow(); s.shadowColor = color.withAlphaComponent(0.6); s.shadowOffset = .zero; s.shadowBlurRadius = 2; return s }()
      addSubview(l)
    }
    translatesAutoresizingMaskIntoConstraints = false
    widthAnchor.constraint(equalToConstant: size).isActive = true; heightAnchor.constraint(equalToConstant: size).isActive = true
  }
  required init?(coder: NSCoder) { fatalError() }
}

// 左の一覧の1行。文字は普通の太さで、選んだ行だけ少し太く、色味のついた控えめな帯を出す。
final class SidebarRow: NSView {
  let key: String
  let words: String
  var onClick: () -> Void = {}
  var selected = false { didSet { paint() } }
  private var hover = false { didSet { paint() } }
  let titleField: NSTextField
  let sub = NSTextField(labelWithString: "")
  static let font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
  static let fontOn = NSFont.systemFont(ofSize: 13.5, weight: .medium)
  init(key: String, title: String, icon: NSView, words: String, subtitle: String? = nil) {
    self.key = key; self.words = (title + " " + words).lowercased()
    titleField = NSTextField(labelWithString: title)
    super.init(frame: .zero)
    wantsLayer = true; layer?.cornerRadius = 7; layer?.cornerCurve = .continuous
    titleField.font = SidebarRow.font; titleField.textColor = Palette.c(226, 224, 234)
    sub.font = .systemFont(ofSize: 11.5); sub.textColor = Palette.sub; sub.stringValue = subtitle ?? ""; sub.isHidden = subtitle == nil
    let texts = NSStackView(views: [titleField, sub]); texts.orientation = .vertical; texts.alignment = .leading; texts.spacing = 0
    let row = NSStackView(views: [icon, texts]); row.spacing = 9; row.alignment = .centerY
    row.translatesAutoresizingMaskIntoConstraints = false; addSubview(row)
    translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), row.centerYAnchor.constraint(equalTo: centerYAnchor),
      heightAnchor.constraint(equalToConstant: subtitle == nil ? 30 : 46),
    ])
  }
  required init?(coder: NSCoder) { fatalError() }
  func paint() {
    layer?.backgroundColor = selected ? Palette.c(150, 135, 255, 0.17).cgColor : hover ? NSColor(white: 1, alpha: 0.035).cgColor : nil
    titleField.font = selected ? SidebarRow.fontOn : SidebarRow.font
    titleField.textColor = selected ? .white : Palette.c(226, 224, 234)
  }
  // 中身を入れ替えたあとは、マウスの印を消す（離れたときの知らせが来ないことがあり、印が残るため）
  func clearHover() { hover = false }
  override func updateTrackingAreas() { super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)) }
  override func mouseEntered(with e: NSEvent) { hover = true }
  override func mouseExited(with e: NSEvent) { hover = false }
  override func mouseDown(with e: NSEvent) { hover = false; onClick() }
}

final class SettingsController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
  weak var main: MainController?
  struct Section { let key: String; let title: String; let icon: () -> SettingsIcon; let words: String }
  static let white = NSColor.white
  static var sections: [[Section]] { [
    [Section(key: "general", title: localized("一般", "General"), icon: { SettingsIcon(.symbol("gearshape.fill", white), Palette.c(152, 154, 164), Palette.c(96, 98, 110)) }, words: "版 バージョン 更新 自動 dock ドック general version update language 言語"),
     Section(key: "projects", title: localized("プロジェクト", "Projects"), icon: { SettingsIcon(.symbol("folder.fill", white), Palette.c(104, 178, 255), Palette.c(34, 108, 232)) }, words: "フォルダ サイト 開く 追加 サーバー projects folder open add server")],
    [Section(key: "look", title: localized("見た目", "Appearance"), icon: { SettingsIcon(.color("paintpalette.fill"), Palette.c(255, 255, 255), Palette.c(214, 216, 228)) }, words: "透かす 色 アクセント テーマ 背景 ダーク 文字 フォント 書体 明朝 ゴシック 大きさ サイズ 拡大 appearance color accent theme background font typeface text size zoom blur")],
    [Section(key: "terminal", title: localized("ターミナル", "Terminal"), icon: { SettingsIcon(.text(">_", Palette.c(96, 232, 128)), Palette.c(62, 66, 76), Palette.c(16, 18, 22)) }, words: "シェル 文字 大きさ フォント option meta terminal shell font size"),
     Section(key: "keys", title: localized("ショートカット", "Shortcuts"), icon: { SettingsIcon(.symbol("command", white), Palette.c(146, 148, 158), Palette.c(84, 86, 98)) }, words: "キー ⌘ コマンド shortcuts keys command"),
     Section(key: "notify", title: localized("お知らせ", "Notifications"), icon: { SettingsIcon(.symbol("bell.fill", white), Palette.c(255, 128, 96), Palette.c(232, 48, 64)) }, words: "通知 知らせ ai pr 本番 notifications alerts")],
    [Section(key: "help", title: localized("ヘルプ", "Help"), icon: { SettingsIcon(.symbol("questionmark", white), Palette.c(84, 214, 184), Palette.c(20, 142, 122)) }, words: "使い方 ガイド 説明 help guide")],
  ] }
  var rows: [SidebarRow] = []
  var serverRow: SidebarRow!
  let search = NSTextField()
  let titleLabel = NSTextField(labelWithString: "")
  let content = NSStackView()
  let scroll = NSScrollView()
  let back = IconButton("chevron.left", localized("戻る", "Back"), size: 14, box: 34, target: nil, action: #selector(SettingsController.goBack))
  let fwd = IconButton("chevron.right", localized("進む", "Forward"), size: 14, box: 34, target: nil, action: #selector(SettingsController.goFwd))
  var history: [String] = [], pos = -1
  var current = "general"
  var builtLanguage = AppLanguage.code
  // 設定の窓を作り直すかどうかを決める印。窓が前に出るたびに作り直すと、操作の途中で部品（色のパネルとつながった色の見本など）が
  // 壊れたり、保存が終わる前の古い値に戻って見えたり、スクロールが一番上に戻ったりするため、中身が変わったときだけ作り直す。
  var lastSig = ""
  // サイトの好みを変えた直後の値。サーバーに保存が届くまでの間も、この値を見せる（8秒たつと、保存された値だけを見る）
  var prefOverride: [String: (String, Date)] = [:]
  func sitePrefs() -> [String: Any] {
    prefOverride = prefOverride.filter { Date().timeIntervalSince($0.value.1) < 8 }
    var p = LocalAPI.prefs(); for (k, v) in prefOverride { p[k] = v.0 }
    return p
  }
  func stateSig() -> String {
    let reg = (try? Data(contentsOf: Backend.regDir.appendingPathComponent("projects.json"))) ?? Data()
    let prefs = sitePrefs().sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
    let run = Backend.projects().filter { $0.running }.map { $0.root }.sorted().joined(separator: "|")
    let ud = UserDefaults.standard.dictionaryRepresentation().filter { k, _ in !(k.hasPrefix("NS") || k.hasPrefix("Apple") || k.hasPrefix("com.apple") || k.hasPrefix("tab")) }
      .sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
    return [AppLanguage.code, current, prefs, run, String(reg.count), ud, main?.sitePane() != nil ? "1" : "0"].joined(separator: "#")
  }

  convenience init(main: MainController) {
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    w.title = localized("設定", "Settings"); w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true
    w.appearance = NSAppearance(named: .darkAqua); w.isReleasedWhenClosed = false
    w.minSize = NSSize(width: 760, height: 480); w.isMovableByWindowBackground = true
    w.backgroundColor = Palette.c(29, 26, 38)   // 少し紫がかった暗い色
    self.init(window: w)
    self.main = main; w.delegate = self
    build()
    show("general")
    w.center()
  }

  func build() {
    guard let w = window else { return }
    rows = []; builtLanguage = AppLanguage.code
    let root = NSView(); w.contentView = root
    // 左：検索とサーバーと項目
    let side = NSView(); side.wantsLayer = true; side.layer?.backgroundColor = Palette.c(25, 22, 33).cgColor
    let line = NSView(); line.wantsLayer = true; line.layer?.backgroundColor = NSColor(white: 1, alpha: 0.09).cgColor
    // 検索欄は、ふちのない欄を、少し明るい丸い帯の中に置く
    search.placeholderString = localized("設定を探す", "Search settings"); search.font = .systemFont(ofSize: 13.5); search.delegate = self
    search.focusRingType = .none; search.isBordered = false; search.drawsBackground = false; search.isBezeled = false
    search.textColor = Palette.text; search.cell?.usesSingleLineMode = true; search.cell?.wraps = false; search.cell?.isScrollable = true
    search.placeholderAttributedString = NSAttributedString(string: localized("設定を探す", "Search settings"), attributes: [.foregroundColor: Palette.faint, .font: NSFont.systemFont(ofSize: 13.5)])
    let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))!)
    glass.contentTintColor = Palette.faint
    let searchPill = NSView(); searchPill.wantsLayer = true; searchPill.layer?.backgroundColor = NSColor(white: 1, alpha: 0.07).cgColor
    searchPill.layer?.cornerRadius = 9; searchPill.layer?.cornerCurve = .continuous
    searchPill.layer?.borderWidth = 0.5; searchPill.layer?.borderColor = NSColor(white: 1, alpha: 0.06).cgColor
    serverRow = SidebarRow(key: "projects", title: "Retriever", icon: {
      let v = NSImageView(image: appIcon(34)); v.translatesAutoresizingMaskIntoConstraints = false
      v.wantsLayer = true; v.layer?.cornerRadius = 17; v.layer?.masksToBounds = true
      v.layer?.borderWidth = 0.5; v.layer?.borderColor = NSColor(white: 1, alpha: 0.15).cgColor
      v.widthAnchor.constraint(equalToConstant: 34).isActive = true; v.heightAnchor.constraint(equalToConstant: 34).isActive = true; return v
    }(), words: "", subtitle: localized("確かめています", "Checking"))
    serverRow.onClick = { [weak self] in self?.show("projects") }
    let list = NSStackView(); list.orientation = .vertical; list.alignment = .leading; list.spacing = 2
    list.addArrangedSubview(serverRow); list.setCustomSpacing(14, after: serverRow)
    for (gi, g) in SettingsController.sections.enumerated() {
      for s in g {
        let r = SidebarRow(key: s.key, title: s.title, icon: s.icon(), words: s.words)
        r.onClick = { [weak self] in self?.show(s.key) }
        rows.append(r); list.addArrangedSubview(r)
        r.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
      }
      if gi < SettingsController.sections.count - 1, let last = list.arrangedSubviews.last { list.setCustomSpacing(14, after: last) }
    }
    serverRow.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
    // 右：見出し（戻る・進む）と中身
    back.target = self; back.action = #selector(goBack); fwd.target = self; fwd.action = #selector(goFwd)
    for b in [back, fwd] { b.normal = Palette.text; b.contentTintColor = Palette.text }
    let pill = NSView(); pill.wantsLayer = true; pill.layer?.backgroundColor = NSColor(white: 1, alpha: 0.07).cgColor; pill.layer?.cornerRadius = 19
    let bar = NSView(); bar.wantsLayer = true; bar.layer?.backgroundColor = NSColor(white: 1, alpha: 0.12).cgColor
    titleLabel.font = .systemFont(ofSize: 20, weight: .semibold); titleLabel.textColor = Palette.text
    content.orientation = .vertical; content.alignment = .leading; content.spacing = 10
    content.edgeInsets = NSEdgeInsets(top: 8, left: 40, bottom: 40, right: 40)
    let doc = FlippedView(); doc.addSubview(content)
    scroll.documentView = doc; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.automaticallyAdjustsContentInsets = false
    for v in [side, line, searchPill, glass, search, list, pill, back, fwd, bar, titleLabel, scroll, content, doc] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
    root.addSubview(side); root.addSubview(line); side.addSubview(searchPill); searchPill.addSubview(glass); searchPill.addSubview(search); side.addSubview(list)
    root.addSubview(scroll); root.addSubview(pill); pill.addSubview(back); pill.addSubview(bar); pill.addSubview(fwd); root.addSubview(titleLabel)
    NSLayoutConstraint.activate([
      side.topAnchor.constraint(equalTo: root.topAnchor), side.bottomAnchor.constraint(equalTo: root.bottomAnchor), side.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      side.widthAnchor.constraint(equalToConstant: 250),
      line.topAnchor.constraint(equalTo: root.topAnchor), line.bottomAnchor.constraint(equalTo: root.bottomAnchor), line.leadingAnchor.constraint(equalTo: side.trailingAnchor), line.widthAnchor.constraint(equalToConstant: 1),
      searchPill.topAnchor.constraint(equalTo: side.topAnchor, constant: 52), searchPill.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 14), searchPill.trailingAnchor.constraint(equalTo: side.trailingAnchor, constant: -14),
      searchPill.heightAnchor.constraint(equalToConstant: 32),
      glass.leadingAnchor.constraint(equalTo: searchPill.leadingAnchor, constant: 10), glass.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor),
      search.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 6), search.trailingAnchor.constraint(equalTo: searchPill.trailingAnchor, constant: -10), search.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor),
      list.topAnchor.constraint(equalTo: searchPill.bottomAnchor, constant: 14), list.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 12), list.trailingAnchor.constraint(equalTo: side.trailingAnchor, constant: -12),
      pill.topAnchor.constraint(equalTo: root.topAnchor, constant: 12), pill.leadingAnchor.constraint(equalTo: line.trailingAnchor, constant: 18),
      pill.widthAnchor.constraint(equalToConstant: 84), pill.heightAnchor.constraint(equalToConstant: 38),
      back.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 5), back.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
      fwd.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -5), fwd.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
      bar.centerXAnchor.constraint(equalTo: pill.centerXAnchor), bar.centerYAnchor.constraint(equalTo: pill.centerYAnchor), bar.widthAnchor.constraint(equalToConstant: 1), bar.heightAnchor.constraint(equalToConstant: 20),
      titleLabel.leadingAnchor.constraint(equalTo: pill.trailingAnchor, constant: 18), titleLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
      scroll.topAnchor.constraint(equalTo: pill.bottomAnchor, constant: 14), scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: line.trailingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor), doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
      content.topAnchor.constraint(equalTo: doc.topAnchor), content.leadingAnchor.constraint(equalTo: doc.leadingAnchor), content.trailingAnchor.constraint(equalTo: doc.trailingAnchor), content.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
    ])
  }

  // ---- 部品 ----
  func text(_ s: String, _ size: CGFloat, _ color: NSColor = Palette.text, weight: NSFont.Weight = .regular) -> NSTextField {
    let l = NSTextField(wrappingLabelWithString: s); l.font = .systemFont(ofSize: size, weight: weight); l.textColor = color; l.isSelectable = false; return l
  }
  func header(_ s: String) { let h = text(s, 15, Palette.text, weight: .semibold); if let last = content.arrangedSubviews.last { content.setCustomSpacing(26, after: last) }; content.addArrangedSubview(h) }
  func note(_ s: String) { let n = text(s, 12, Palette.faint); add(n) }
  func add(_ v: NSView) { content.addArrangedSubview(v); v.translatesAutoresizingMaskIntoConstraints = false; v.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -80).isActive = true }
  // 行：左に名前と説明、右に操作
  func row(_ title: String, _ detail: String? = nil, _ accessory: NSView? = nil, icon: NSView? = nil) -> NSView {
    let v = NSView()
    let t = text(title, 14.5); let texts = NSStackView(views: [t]); texts.orientation = .vertical; texts.alignment = .leading; texts.spacing = 2
    if let d = detail, !d.isEmpty { texts.addArrangedSubview(text(d, 12.5, Palette.sub)) }
    let h = NSStackView(views: (icon.map { [$0] } ?? []) + [texts]); h.spacing = 12; h.alignment = .centerY
    for x in [h, texts] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false }
    v.addSubview(h)
    var cs = [h.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 18), h.topAnchor.constraint(equalTo: v.topAnchor, constant: 12), h.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -12),
              v.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)]
    if let a = accessory {
      a.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(a)
      a.setContentHuggingPriority(.required, for: .horizontal); a.setContentCompressionResistancePriority(.required, for: .horizontal)
      cs += [a.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -18), a.centerYAnchor.constraint(equalTo: v.centerYAnchor), h.trailingAnchor.constraint(lessThanOrEqualTo: a.leadingAnchor, constant: -16)]
    } else { cs.append(h.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -18)) }
    NSLayoutConstraint.activate(cs)
    return v
  }
  // 丸い角の箱に行を並べ、間に細い線を引く
  func group(_ items: [NSView]) {
    let box = NSStackView(); box.orientation = .vertical; box.spacing = 0
    box.wantsLayer = true; box.layer?.backgroundColor = NSColor(white: 1, alpha: 0.045).cgColor; box.layer?.cornerRadius = 12; box.layer?.cornerCurve = .continuous
    for (i, it) in items.enumerated() {
      if i > 0 { let s = NSView(); s.wantsLayer = true; s.layer?.backgroundColor = NSColor(white: 1, alpha: 0.07).cgColor; box.addArrangedSubview(s); s.translatesAutoresizingMaskIntoConstraints = false; s.heightAnchor.constraint(equalToConstant: 1).isActive = true; s.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -36).isActive = true }
      box.addArrangedSubview(it); it.translatesAutoresizingMaskIntoConstraints = false; it.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
    }
    add(box)
  }
  func kbd(_ s: String) -> NSTextField { let l = text(s, 13, Palette.sub, weight: .medium); l.font = .monospacedSystemFont(ofSize: 13, weight: .medium); return l }
  func noServer() { note(localized("動いているサーバーがありません。プロジェクトのサイトを開いてから、もう一度開いてください。", "No server is running. Open a project dashboard, then come back here.")) }

  // ---- 項目を出す ----
  func show(_ key: String, record: Bool = true, keepScroll: Bool = false) {
    let off = scroll.contentView.bounds.origin
    current = key
    if record { history = Array(history.prefix(pos + 1)) + [key]; pos = history.count - 1 }
    back.isEnabled = pos > 0; fwd.isEnabled = pos < history.count - 1
    back.alphaValue = back.isEnabled ? 1 : 0.35; fwd.alphaValue = fwd.isEnabled ? 1 : 0.35
    for r in rows { r.clearHover(); r.selected = r.key == key }
    serverRow.clearHover(); serverRow.selected = false
    titleLabel.stringValue = SettingsController.sections.joined().first { $0.key == key }?.title ?? ""
    content.arrangedSubviews.forEach { $0.removeFromSuperview() }
    switch key {
    case "general": general()
    case "projects": projects()
    case "look": look()
    case "terminal": terminal()
    case "keys": keys()
    case "notify": notify()
    case "help": help()
    default: break
    }
    scroll.contentView.scroll(to: keepScroll ? off : .zero); scroll.reflectScrolledClipView(scroll.contentView)
    lastSig = stateSig()
  }
  @objc func goBack() { if pos > 0 { pos -= 1; show(history[pos], record: false) } }
  @objc func goFwd() { if pos < history.count - 1 { pos += 1; show(history[pos], record: false) } }
  func refresh(force: Bool = false) {
    // 言語を変えたら、窓の中身を作り直す（項目の名前も変わるため）
    var force = force
    if builtLanguage != AppLanguage.code { build(); search.stringValue = ""; force = true }
    window?.title = localized("設定", "Settings")
    let n = Backend.projects().filter { $0.running }.count
    serverRow.sub.stringValue = n > 0 ? localized("動いているサーバー \(n) 個", "\(n) servers running") : localized("サーバーは止まっています", "Servers are stopped")
    if !force && stateSig() == lastSig { return } // 変わっていなければ、触らない
    show(current, record: false, keepScroll: true)
  }
  func windowDidBecomeKey(_ notification: Notification) { refresh() }

  // 検索：名前と言葉で一覧を絞る。Enter で最初の項目を開く
  func controlTextDidChange(_ obj: Notification) {
    let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
    for r in rows { r.isHidden = !q.isEmpty && !r.words.contains(q) }
    serverRow.isHidden = !q.isEmpty && !"サーバー server retriever".contains(q)
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
    if sel == #selector(NSResponder.insertNewline(_:)), let r = rows.first(where: { !$0.isHidden }) { show(r.key); return true }
    return false
  }

  // ---- 一般 ----
  func general() {
    let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    let status = text(localized("確かめています…", "Checking…"), 12.5, Palette.sub)
    let icon = NSImageView(image: appIcon(40)); icon.translatesAutoresizingMaskIntoConstraints = false
    icon.widthAnchor.constraint(equalToConstant: 40).isActive = true; icon.heightAnchor.constraint(equalToConstant: 40).isActive = true
    let check = ActionButton(localized("今すぐ確かめる", "Check Now")) {}
    let top = row("Retriever \(ver)", nil, check, icon: icon)
    if let texts = (top.subviews.first as? NSStackView)?.arrangedSubviews.last as? NSStackView { texts.addArrangedSubview(status) }
    let prefs = LocalAPI.prefs()
    let auto = ActionSwitch(prefs["autoUpdate"] as? Bool ?? true) { on in LocalAPI.call("/prefs", post: ["autoUpdate": on]) { _ in } }
    group([top, row(localized("自動で新しい版にする", "Update automatically"), localized("起動して1分後と6時間ごとに、GitHub のリリースを確かめて入れ直します", "Checks GitHub releases one minute after launch and every 6 hours, then reinstalls"), auto)])
    func paint(_ j: [String: Any]?) {
      guard let j = j else { status.stringValue = localized("サーバーが動いていないので確かめられません", "Cannot check because no server is running"); check.isEnabled = false; auto.isEnabled = false; return }
      let cur = j["current"] as? String ?? "", lat = j["latest"] as? String ?? "", err = j["error"] as? String ?? ""
      status.stringValue = (j["busy"] as? Bool == true) ? localized("確かめています…", "Checking…") : !err.isEmpty ? err : lat.isEmpty ? localized("スキル v\(cur)", "Skill v\(cur)") : cur == lat ? localized("スキル v\(cur) は最新です", "Skill v\(cur) is up to date") : localized("スキル v\(cur)（最新は v\(lat)）", "Skill v\(cur) (latest: v\(lat))")
      check.isEnabled = true
    }
    check.run = { status.stringValue = localized("確かめています…", "Checking…"); LocalAPI.call("/update", post: [:]) { paint($0) } }
    LocalAPI.call("/update") { paint($0) }
    header(localized("言語", "Language"))
    let lang = NSPopUpButton(); lang.controlSize = .large; lang.addItems(withTitles: ["日本語", "English"])
    lang.selectItem(at: AppLanguage.code == "en" ? 1 : 0); lang.target = self; lang.action = #selector(languageChanged(_:))
    group([row(localized("表示の言語", "Display language"), localized("アプリとサイトの表示に使う言葉。資料やメモの中身は元のままです", "Used for the app and dashboards. Documents and notes stay as written"), lang)])
    header("Dock")
    group([row(localized("Dock に置く", "Keep in Dock"), localized("アプリを閉じたあとも、Dock から開けるようにします", "Lets you open Retriever from the Dock after quitting"), ActionButton(localized("Dock に追加", "Add to Dock")) { (NSApp.delegate as? AppDelegate)?.pinToDockMenu() })])
  }

  // ---- プロジェクト ----
  func projects() {
    let list = Backend.projects()
    let n = list.filter { $0.running }.count
    note(n > 0 ? localized("\(list.count) 件のうち \(n) 件のサーバーが動いています。止まっているものは、開くとその場で起動します。", "\(n) of \(list.count) servers are running. Stopped ones start when you open them.") : localized("一度起動したプロジェクトの一覧です。開くとその場で起動します。", "Projects you have started before. Opening one starts its server."))
    if list.isEmpty { group([row(localized("まだプロジェクトがありません", "No projects yet"), localized("下の「フォルダを選んで開く」から足してください", "Add one with “Open a Folder” below"))]) }
    else {
      group(list.map { p in
        let dot = text(p.running ? localized("● 動いている", "● Running") : localized("○ 止まっている", "○ Stopped"), 12, p.running ? Palette.c(72, 195, 105) : Palette.faint)
        let open = ActionButton(localized("開く", "Open")) { [weak self] in self?.main?.openProjectInNewTab(p.root); self?.window?.close() }
        let acc = NSStackView(views: [dot, open]); acc.spacing = 14; acc.alignment = .centerY
        return row(p.title, p.root.replacingOccurrences(of: Backend.home.path, with: "~"), acc)
      })
    }
    header(localized("追加", "Add"))
    group([row(localized("フォルダを選んで開く", "Open a Folder"), localized("git を使っていないフォルダも開けます", "Folders without git work too"), ActionButton(localized("選ぶ…", "Choose…")) { [weak self] in self?.window?.close(); self?.main?.openFolderInNewTab() })])
  }

  // ---- 見た目 ----
  func look() {
    group([row(localized("窓を透かす", "Translucent window"), localized("後ろの壁紙をぼかして見せます。少し重くなります", "Blurs the wallpaper behind the window. Slightly slower"), ActionSwitch(Palette.translucent) { [weak self] on in self?.main?.setTranslucent(on) })])
    header(localized("サイト", "Dashboard"))
    // 色・背景・文字・文字の大きさ。サイトの右上の色の窓と同じもの。どのプロジェクトでも共通（prefs.json）
    let prefs = sitePrefs(), can = main?.sitePane() != nil || LocalAPI.base() != nil
    let accent = SwatchRow(SettingsController.accents, selected: (prefs["accent"] as? String ?? "").lowercased(), custom: true) { [weak self] v in self?.sitePref("accent", v) }
    let bg = SwatchRow(SettingsController.backgrounds, selected: (prefs["bg"] as? String ?? "").lowercased(), custom: true) { [weak self] v in self?.sitePref("bg", v) }
    accent.setEnabled(can); bg.setEnabled(can)
    group([row(localized("色", "Accent color"), localized("選んでいる所や印の色", "Selections and indicators"), accent),
           row(localized("背景", "Background"), localized("画面の地の色", "Page color"), bg),
           row(localized("文字の種類", "Typeface"), localized("サイトの文字", "Typeface of the dashboard"), fontPopup()),
           row(localized("文字の大きさ", "Text size"), localized("サイトの文字と画面の大きさ", "Size of the dashboard text and layout"), sizeControl())])
    note(localized("すべてのプロジェクトで共通です。開いているサイトにも、すぐに当たります。", "Shared by all projects. Open dashboards update right away."))
    if !can { note(localized("動いているサーバーがないので、変えられません。プロジェクトのサイトを開いてから選んでください。", "No server is running. Open a project dashboard first.")) }
  }
  // 色の見本（サイトの COLORS・BGS と同じ）。"" は標準
  static var accents: [(String, String, NSColor?)] {
    [("", localized("標準", "Default"), nil)] + [("#ef4f4f", localized("赤", "Red")), ("#f07a2a", localized("橙", "Orange")), ("#d9a01c", localized("黄", "Yellow")), ("#28a35a", localized("緑", "Green")), ("#2f7ae5", localized("青", "Blue")),
      ("#5b5bd6", localized("藍", "Indigo")), ("#8b5cf6", localized("紫", "Purple")), ("#e0559b", localized("桃", "Pink")), ("#6b6b73", localized("灰", "Gray"))].map { ($0.0, $0.1, NSColor.fromHex($0.0)) }
  }
  static var backgrounds: [(String, String, NSColor?)] {
    [("", localized("標準", "Default"), nil)] + [("paper", localized("紙", "Paper"), "#d9a441"), ("sky", localized("空", "Sky"), "#3b82f6"), ("leaf", localized("若葉", "Leaf"), "#2fa36b"),
      ("fuji", localized("藤", "Wisteria"), "#8b5cf6"), ("sakura", localized("桜", "Cherry"), "#e0559b")].map { ($0.0, $0.1, NSColor.fromHex($0.2)?.withAlphaComponent(0.45)) }
  }
  func sizeControl() -> NSSegmentedControl {
    let seg = NSSegmentedControl(labels: SettingsController.sizes.map { $0.1 }, trackingMode: .selectOne, target: self, action: #selector(siteSizeSeg(_:)))
    seg.controlSize = .large
    let cur = sitePrefs()["size"] as? String ?? ""
    seg.selectedSegment = SettingsController.sizes.firstIndex { $0.0 == cur } ?? 1
    seg.isEnabled = main?.sitePane() != nil || LocalAPI.base() != nil
    return seg
  }
  @objc func siteSizeSeg(_ s: NSSegmentedControl) { sitePref("size", SettingsController.sizes[max(0, s.selectedSegment)].0) }
  // サイトの文字の種類（prefs.json の font）。開いているサイトの面には、その場で当てる。
  static var fonts: [(String, String)] { [("", localized("標準", "Default")), ("mono", localized("等幅", "Monospace")), ("sans", localized("ゴシック", "Sans-serif")), ("maru", localized("丸ゴシック", "Rounded")), ("mincho", localized("明朝", "Serif"))] }
  func fontPopup() -> NSPopUpButton {
    let pop = NSPopUpButton(); pop.controlSize = .large
    pop.addItems(withTitles: SettingsController.fonts.map { $0.1 })
    let cur = sitePrefs()["font"] as? String ?? ""
    pop.selectItem(at: SettingsController.fonts.firstIndex { $0.0 == cur } ?? 0)
    pop.target = self; pop.action = #selector(siteFontChanged(_:))
    pop.isEnabled = main?.sitePane() != nil || LocalAPI.base() != nil
    return pop
  }
  @objc func siteFontChanged(_ p: NSPopUpButton) {
    sitePref("font", SettingsController.fonts[max(0, p.indexOfSelectedItem)].0)
  }
  // サイトの文字と画面の大きさ（prefs.json の size）
  static var sizes: [(String, String)] { [("s", localized("小", "Small")), ("", localized("標準", "Default")), ("l", localized("大", "Large")), ("xl", localized("特大", "Extra large"))] }
  // サイトの好みを変える。サーバーに保存し（ほかのサーバーと開いている画面には、サーバーから知らせが届く）、
  // 開いているサイトの面にもその場で当てる（古い画面でも効くように、知らせを待たない）。
  func sitePref(_ key: String, _ v: String) {
    prefOverride[key] = (v, Date()); lastSig = stateSig() // 自分で変えた分では、窓を作り直さない
    LocalAPI.call("/prefs", post: [key: v]) { _ in }
    let js = "typeof applyPrefs === 'function' ? applyPrefs({\(key): '\(v)'}) : location.reload()"
    let zoom: [String: Double] = ["s": 0.9, "l": 1.12, "xl": 1.25]
    for pane in main?.sitePanes() ?? [] {
      pane.web.evaluateJavaScript(js)
      if key == "size" { pane.web.pageZoom = CGFloat(zoom[v] ?? 1) }
    }
  }

  // ---- ヘルプ ----
  func help() {
    let ok = main?.sitePane() != nil
    let b = ActionButton(localized("使い方を開く", "Open Guide")) { [weak self] in self?.runInSite("typeof openGuide === 'function' && openGuide()") }; b.isEnabled = ok
    group([row(localized("使い方", "Guide"), localized("画面の見方と、よく使う操作の説明を、サイトの中で開きます", "Opens the guide to the screens and common actions in the dashboard"), b)])
    if !ok { note(localized("サイトの面がないので開けません。プロジェクトのサイトを開いてから選んでください。", "Needs an open dashboard. Open a project dashboard first.")) }
  }

  // ---- ターミナル ----
  func terminal() {
    let pop = NSPopUpButton(); pop.controlSize = .large
    pop.addItems(withTitles: TermPrefs.sizes.map { $0 == 12 ? localized("12（標準）", "12 (Default)") : String(format: "%g", $0) })
    pop.selectItem(at: TermPrefs.sizes.firstIndex(of: TermPrefs.fontSize) ?? 1)
    pop.target = self; pop.action = #selector(fontChanged(_:))
    group([
      row(localized("文字の大きさ", "Font size"), nil, pop),
      row(localized("Option キーを Meta キーとして使う", "Use Option as Meta key"), localized("シェルで ⌥B・⌥F（単語ごとに動く）などを使うときにオンにします", "Turn on to use ⌥B, ⌥F (word movement) and similar in the shell"), ActionSwitch(TermPrefs.optionMeta) { [weak self] on in UserDefaults.standard.set(on, forKey: "termOptionMeta"); self?.main?.applyTermPrefs() }),
    ])
    header(localized("開き方", "Opening"))
    group([
      row(localized("選んでいる面の右に開く", "Open to the right of the current pane"), nil, kbd("⌘J")),
      row(localized("シェル", "Shell"), localized("いつも使っているログインシェルを、そのプロジェクトのフォルダで動かします", "Runs your login shell in the project folder"), kbd(Shell.loginShell())),
    ])
  }
  @objc func languageChanged(_ p: NSPopUpButton) { main?.setLanguage(p.indexOfSelectedItem == 1 ? "en" : "ja") }
  @objc func fontChanged(_ p: NSPopUpButton) {
    UserDefaults.standard.set(TermPrefs.sizes[max(0, p.indexOfSelectedItem)], forKey: "termFontSize"); main?.applyTermPrefs()
  }

  // ---- ショートカット ----
  func keys() {
    let k: [(String, String)] = [(localized("新しいタブ", "New Tab"), "⌘T"), (localized("ターミナルを右に開く", "Open Terminal on the Right"), "⌘J"), (localized("右に分ける ／ 下に分ける", "Split Right / Split Down"), "⌘D ／ ⇧⌘D"), (localized("次の面 ／ 前の面", "Next / Previous Pane"), "⌘] ／ ⌘["),
      (localized("面を広げる・戻す", "Zoom / Unzoom Pane"), "⇧⌘↩"), (localized("面を閉じる ／ タブを閉じる", "Close Pane / Close Tab"), "⌘W ／ ⇧⌘W"), (localized("タブを移る", "Switch Tabs"), "⌘1〜⌘9"), (localized("プロジェクトを選ぶ", "Choose Project"), "⌘P"),
      (localized("フォルダを選んで開く", "Open a Folder"), "⌘O"), (localized("ブラウザで開く", "Open in Browser"), "⇧⌘O"), (localized("探す", "Search"), "⌘K"), (localized("読み直す", "Reload"), "⌘R"), (localized("設定", "Settings"), "⌘,")]
    group(k.map { row($0.0, nil, kbd($0.1)) })
  }

  // ---- お知らせ ----
  func notify() {
    guard LocalAPI.base() != nil else { return noServer() }
    let n = LocalAPI.prefs()["notify"] as? [String: Any] ?? [:]
    let kinds: [(String, String, String)] = [("ai", localized("AI の作業が終わったとき", "When AI finishes"), localized("Claude Code・Codex が指示待ちになったとき", "When Claude Code or Codex waits for input")), ("sites", localized("本番が変わったとき", "When production changes"), localized("応答しなくなった・戻った・版が変わった", "Went down, came back, or changed version")),
      ("github", localized("GitHub が動いたとき", "When GitHub changes"), localized("PR が出た・マージされた・既定のブランチが進んだ", "PR opened or merged, default branch moved")), ("local", localized("手元が変わったとき", "When local work changes"), localized("新しいコミットができた・ブランチが変わった", "New commit or branch switch")), ("docs", localized("資料が直されたとき", "When documents change"), "")]
    var subs: [ActionSwitch] = []
    let on = ActionSwitch(n["on"] as? Bool ?? false) { v in LocalAPI.call("/prefs", post: ["notify": ["on": v]]) { _ in }; subs.forEach { $0.isEnabled = v } }
    group([row(localized("お知らせを受け取る", "Receive notifications"), localized("その画面を見ていないときに、Mac の通知センターに出します", "Shows them in Notification Center when you are not looking at the dashboard"), on)])
    header(localized("知らせること", "Notify me about"))
    group(kinds.map { k in
      let s = ActionSwitch(n[k.0] as? Bool ?? (k.0 != "docs")) { v in LocalAPI.call("/prefs", post: ["notify": [k.0: v]]) { _ in } }
      s.isEnabled = on.state == .on; subs.append(s)
      return row(k.1, k.2, s)
    })
    header(localized("試す", "Test"))
    group([row(localized("試しに1件出す", "Send a test notification"), localized("出ないときは、システム設定 → 通知 で「Retriever」または「スクリプトエディタ」の通知をオンにしてください", "If nothing appears, turn on notifications for Retriever or Script Editor in System Settings → Notifications"), ActionButton(localized("出す", "Send")) { LocalAPI.call("/notify-test", post: [:]) { _ in } })])
  }

  // サイトの中の設定を、サイトの面で開く
  func runInSite(_ js: String) {
    guard let m = main, let p = m.sitePane() else { return refresh() }
    window?.close()
    m.window?.makeKeyAndOrderFront(nil); m.focus(p)
    p.web.evaluateJavaScript(js)
  }
}

// ---- 小さな部品 ----

// クリックを下に通す膜
final class PassView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// 面と面のすき間（窓の色が見える）
final class GapSplit: NSSplitView {
  override var dividerThickness: CGFloat { Palette.gap }
  override func drawDivider(in rect: NSRect) {}
}

// 記号だけのボタン。上に乗ると明るくなる。
final class IconButton: NSButton {
  var normal = Palette.faint
  private let tipText: () -> String
  @objc private func refreshTip(_ notification: Notification? = nil) {
    let text = tipText()
    toolTip = text
    setAccessibilityLabel(text)
  }
  init(_ symbol: String, _ tip: @autoclosure @escaping () -> String, size: CGFloat = 11.5, box: CGFloat = 22, target: AnyObject?, action: Selector) {
    tipText = tip
    super.init(frame: .zero)
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip())?.withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    isBordered = false; imagePosition = .imageOnly; contentTintColor = normal
    NotificationCenter.default.addObserver(self, selector: #selector(refreshTip(_:)), name: AppLanguage.changed, object: nil)
    refreshTip()
    self.target = target; self.action = action
    wantsLayer = true; layer?.cornerRadius = 5
    translatesAutoresizingMaskIntoConstraints = false
    widthAnchor.constraint(equalToConstant: box).isActive = true
    heightAnchor.constraint(equalToConstant: box - 2).isActive = true
  }
  required init?(coder: NSCoder) { fatalError() }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with e: NSEvent) { contentTintColor = Palette.text; layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor }
  override func mouseExited(with e: NSEvent) { contentTintColor = normal; layer?.backgroundColor = nil }
}

func appIcon(_ size: CGFloat) -> NSImage {
  let src = NSApp.applicationIconImage ?? NSImage()
  let img = NSImage(size: NSSize(width: size, height: size))
  img.lockFocus(); src.draw(in: NSRect(x: 0, y: 0, width: size, height: size)); img.unlockFocus()
  return img
}

// 右クリックのメニューを、面の操作に入れ替える画面
final class PaneWeb: WKWebView {
  weak var pane: Pane?
  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    menu.removeAllItems()
    guard let p = pane, let o = p.owner else { return }
    o.focus(p)
    menu.addItem(withTitle: localized("コピー", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "")
    menu.addItem(withTitle: localized("ペースト", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "")
    menu.addItem(.separator())
    menu.addItem(ClosureItem(title: localized("ターミナルを右に開く", "Open Terminal on the Right")) { o.openTerminal(beside: p) })
    menu.addItem(.separator())
    let floating = o.isFloating(p)
    if !floating {
      menu.addItem(ClosureItem(title: localized("右に分ける", "Split Right")) { o.split(p, vertical: true) })
      menu.addItem(ClosureItem(title: localized("左に分ける", "Split Left")) { o.split(p, vertical: true, before: true) })
      menu.addItem(ClosureItem(title: localized("下に分ける", "Split Down")) { o.split(p, vertical: false) })
      menu.addItem(ClosureItem(title: localized("上に分ける", "Split Up")) { o.split(p, vertical: false, before: true) })
    }
    menu.addItem(ClosureItem(title: floating ? localized("面を戻す", "Dock Pane") : localized("面を浮かせる", "Float Pane")) { o.float(p) })
    if !floating { menu.addItem(ClosureItem(title: o.tabOf(p)?.zoomed === p ? localized("面を元に戻す", "Restore Pane") : localized("面を広げる", "Maximize Pane")) { o.toggleZoom(p) }) }
    menu.addItem(.separator())
    menu.addItem(ClosureItem(title: localized("面を閉じる", "Close Pane")) { o.close(p) })
    if !p.isTerm { menu.addItem(ClosureItem(title: localized("読み直す", "Reload")) { p.reload() }) }
  }

  // ---- ターミナルの面のコピー・ペースト・すべてを選択・ドロップ ----
  // ターミナルの面だけ、アプリで受けて xterm.js に渡す。サイトの面は WKWebView のいつもの動き（webAction）のまま。
  private var term: Pane? { pane.flatMap { $0.isTerm ? $0 : nil } }
  private func webAction(_ sel: Selector, _ sender: Any?) {
    guard let m = class_getInstanceMethod(WKWebView.self, sel) else { return }
    typealias Action = @convention(c) (AnyObject, Selector, Any?) -> Void
    unsafeBitCast(method_getImplementation(m), to: Action.self)(self, sel, sender)
  }
  // ⌘C: xterm.js で選んでいる文字（画面の選択は Web の選択ではないので、アプリでクリップボードに入れる）
  @objc func copy(_ sender: Any?) {
    guard term != nil else { return webAction(#selector(NSText.copy(_:)), sender) }
    evaluateJavaScript("T.selection()") { r, _ in
      guard let s = r as? String, !s.isEmpty else { return }
      NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
    }
  }
  // ⌘V: 文字はいつもどおり（xterm.js がブラケットペーストで送る）。ファイル・画像だけのときは、その場所を入れる
  @objc func paste(_ sender: Any?) {
    if let p = term, p.pasteFiles(NSPasteboard.general) { return }
    webAction(#selector(NSText.paste(_:)), sender)
  }
  override func selectAll(_ sender: Any?) {
    guard term != nil else { return super.selectAll(sender) }
    evaluateJavaScript("T.selectAll()")
  }
  override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
    if term != nil, let a = item.action, [#selector(NSText.copy(_:)), #selector(NSText.paste(_:)), #selector(NSText.selectAll(_:))].contains(a) { return true }
    return super.validateUserInterfaceItem(item)
  }

  // ドロップ: Finder のファイルは場所を、ブラウザの画像は一時ファイルに保存してその場所を、文字はそのまま入れる
  private func calls(_ sel: Selector) -> Bool { WKWebView.instancesRespond(to: sel) }
  private func accepts(_ info: NSDraggingInfo) -> NSDragOperation {
    let pb = info.draggingPasteboard
    let ok = pb.availableType(from: [.fileURL, .string] + TermFiles.imageTypes) != nil || pb.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
    return ok ? .copy : []
  }
  override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
    guard term != nil else { return calls(#selector(draggingEntered(_:))) ? super.draggingEntered(info) : [] }
    let op = accepts(info)
    evaluateJavaScript("T.dropHint(\(!op.isEmpty))")
    return op
  }
  override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
    guard term != nil else { return calls(#selector(draggingUpdated(_:))) ? super.draggingUpdated(info) : [] }
    return accepts(info)
  }
  override func draggingExited(_ info: NSDraggingInfo?) {
    guard term != nil else { if calls(#selector(draggingExited(_:))) { super.draggingExited(info) }; return }
    evaluateJavaScript("T.dropHint(false)")
  }
  override func prepareForDragOperation(_ info: NSDraggingInfo) -> Bool {
    guard term != nil else { return calls(#selector(prepareForDragOperation(_:))) ? super.prepareForDragOperation(info) : true }
    return true
  }
  override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
    guard let p = term else { return calls(#selector(performDragOperation(_:))) ? super.performDragOperation(info) : false }
    evaluateJavaScript("T.dropHint(false)")
    return p.dropFiles(info.draggingPasteboard)
  }
  override func concludeDragOperation(_ info: NSDraggingInfo?) {
    guard term != nil else { if calls(#selector(concludeDragOperation(_:))) { super.concludeDragOperation(info) }; return }
  }
}

// 浮かせた面を入れる小さな窓
final class FloatPanel: NSPanel, NSWindowDelegate {
  let pane: Pane
  weak var owner: MainController?
  var docking = false
  init(pane: Pane, owner: MainController, frame: NSRect) {
    self.pane = pane; self.owner = owner
    super.init(contentRect: frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    titlebarAppearsTransparent = true; titleVisibility = .hidden
    isFloatingPanel = true; level = .floating; hidesOnDeactivate = false
    isOpaque = false; backgroundColor = .clear
    isReleasedWhenClosed = false
    appearance = NSAppearance(named: .darkAqua)
    minSize = NSSize(width: 420, height: 300)
    let root = NSView(); root.wantsLayer = true
    blur.material = .hudWindow; blur.blendingMode = .behindWindow; blur.state = .active
    blur.frame = root.bounds; blur.autoresizingMask = [.width, .height]
    root.addSubview(blur)
    contentView = root
    pane.frame = root.bounds.insetBy(dx: Palette.gap, dy: Palette.gap).offsetBy(dx: 0, dy: -12)
    pane.frame.size.height = root.bounds.height - 28 - Palette.gap
    pane.frame.origin.y = Palette.gap
    pane.autoresizingMask = [.width, .height]
    root.addSubview(pane)
    title = "Retriever — " + pane.title
    delegate = self
    applyLook()
  }
  let blur = NSVisualEffectView()
  func applyLook() {
    let on = Palette.translucent
    blur.isHidden = !on; isOpaque = !on
    backgroundColor = on ? .clear : Palette.window
    contentView?.layer?.backgroundColor = on ? nil : Palette.window.cgColor
    pane.paint()
  }
  func windowWillClose(_ notification: Notification) { owner?.floatClosed(self) }
  func windowDidBecomeKey(_ notification: Notification) { pane.sendActive() }
  func windowDidResignKey(_ notification: Notification) { pane.sendActive() }
}

// ---- 面（ペイン）：見出し ＋ 画面 ----
final class Pane: NSView, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
  let web: PaneWeb
  // ターミナルの面のとき：シェルを動かしているフォルダと、シェル
  var termDir: String?
  var shell: Shell?
  var isTerm: Bool { termDir != nil }
  private var outBuf = Data(), outQueued = false
  // 画面に送ったが、まだ描き終えていない量。多すぎるときはシェルから読むのを止める（Ctrl+C がすぐ効くように）
  private var unacked = 0, readPaused = false
  private static let highWater = 262_144, lowWater = 65_536
  // 開いていた面を覚えるときの書き方（ターミナルは "term:" を付ける）
  var layoutKey: String? { termDir.map { "term:" + $0 } ?? project }
  static var termPage: URL? {
    guard let u = Bundle.main.resourceURL?.appendingPathComponent("term/index.html"), FileManager.default.fileExists(atPath: u.path) else { return nil }
    return u
  }
  let titleLabel = NSTextField(labelWithString: "")
  let icon = NSImageView()
  let header = NSView()
  let veil = PassView()
  var buttons: [IconButton] = []
  var project: String?
  var baseURL: URL?
  weak var owner: MainController?
  var active = false { didSet { paint() } }
  var title: String { titleLabel.stringValue }

  // サイトに「アプリの中」と知らせる印。サイトはこれを見て、面と同じ色・等幅の文字にする。
  static let skin = WKUserScript(source: "document.documentElement.setAttribute('data-skin','pane');", injectionTime: .atDocumentStart, forMainFrameOnly: true)

  init(owner: MainController) {
    self.owner = owner
    let cfg = WKWebViewConfiguration()
    cfg.preferences.setValue(true, forKey: "developerExtrasEnabled")
    cfg.userContentController.addUserScript(Pane.skin)
    cfg.userContentController.addUserScript(AppLanguage.script)
    web = PaneWeb(frame: .zero, configuration: cfg)
    super.init(frame: .zero)
    web.pane = self
    // term: ターミナルの画面とのやり取り。retriever: サイトの「ターミナル」ボタンから、この面の隣にターミナルを開く。
    cfg.userContentController.add(WeakScriptHandler(self), name: "term")
    cfg.userContentController.add(WeakScriptHandler(self), name: "retriever")
    wantsLayer = true
    layer?.backgroundColor = Palette.paneColor.cgColor
    layer?.borderColor = Palette.paneLine.cgColor; layer?.borderWidth = 1
    layer?.cornerRadius = 10; layer?.cornerCurve = .continuous; layer?.masksToBounds = true
    web.navigationDelegate = self; web.uiDelegate = self
    web.setValue(false, forKey: "drawsBackground")
    veil.wantsLayer = true; veil.layer?.backgroundColor = Palette.veil.cgColor

    titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    icon.image = appIcon(14)
    buttons = [
      IconButton("rectangle.split.2x1", localized("右に分ける（⌘D）", "Split Right (⌘D)"), target: self, action: #selector(splitRight)),
      IconButton("rectangle.split.1x2", localized("下に分ける（⇧⌘D）", "Split Down (⇧⌘D)"), target: self, action: #selector(splitDown)),
      IconButton("terminal", localized("ターミナルを右に開く（⌘J）", "Open Terminal on the Right (⌘J)"), target: self, action: #selector(openTerm)),
      IconButton("square.on.square", localized("ブラウザで開く（⇧⌘O）", "Open in Browser (⇧⌘O)"), target: self, action: #selector(openBrowser)),
      IconButton("arrow.up.left.and.arrow.down.right", localized("この面を広げる（⇧⌘↩）", "Maximize Pane (⇧⌘↩)"), size: 10.5, target: self, action: #selector(zoomMe)),
      IconButton("xmark", localized("この面を閉じる（⌘W）", "Close Pane (⌘W)"), size: 10.5, target: self, action: #selector(closeMe)),
    ]
    let row = NSStackView(views: buttons); row.spacing = 2; row.orientation = .horizontal
    for v in [icon, titleLabel, row, header, web, veil] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
    addSubview(header); addSubview(web); addSubview(veil)
    header.addSubview(icon); header.addSubview(titleLabel); header.addSubview(row)
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: topAnchor), header.leadingAnchor.constraint(equalTo: leadingAnchor), header.trailingAnchor.constraint(equalTo: trailingAnchor),
      header.heightAnchor.constraint(equalToConstant: 30),
      web.topAnchor.constraint(equalTo: header.bottomAnchor), web.leadingAnchor.constraint(equalTo: leadingAnchor), web.trailingAnchor.constraint(equalTo: trailingAnchor), web.bottomAnchor.constraint(equalTo: bottomAnchor),
      veil.topAnchor.constraint(equalTo: topAnchor), veil.leadingAnchor.constraint(equalTo: leadingAnchor), veil.trailingAnchor.constraint(equalTo: trailingAnchor), veil.bottomAnchor.constraint(equalTo: bottomAnchor),
      icon.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 11), icon.centerYAnchor.constraint(equalTo: header.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 14), icon.heightAnchor.constraint(equalToConstant: 14),
      titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7), titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
      titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: row.leadingAnchor, constant: -8),
      row.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -7), row.centerYAnchor.constraint(equalTo: header.centerYAnchor),
    ])
    paint()
  }
  required init?(coder: NSCoder) { fatalError() }

  // 選んでいる面ははっきり、ほかは薄い膜をかけて沈ませる（線や帯の印は使わない）
  func paint() {
    layer?.backgroundColor = Palette.paneColor.cgColor
    veil.isHidden = active || (owner?.tabOf(self)?.panes.count ?? 1) < 2
    titleLabel.textColor = active ? Palette.sub : Palette.faint
    icon.alphaValue = active ? 1 : 0.6
  }

  @objc func closeMe() { owner?.close(self) }
  @objc func splitRight() { owner?.split(self, vertical: true) }
  @objc func splitDown() { owner?.split(self, vertical: false) }
  @objc func openTerm() { owner?.openTerminal(beside: self) }
  @objc func zoomMe() { owner?.toggleZoom(self) }
  @objc func openBrowser() { if let u = web.url ?? baseURL, u.scheme == "http", Pane.isLocal(u) { NSWorkspace.shared.open(u) } }

  func applyLanguage() {
    let controller = web.configuration.userContentController
    controller.removeAllUserScripts()
    controller.addUserScript(Pane.skin)
    controller.addUserScript(AppLanguage.script)
    let code = AppLanguage.code
    web.evaluateJavaScript("window.retrieverLanguage = '\(code)'; window.setRetrieverLanguage?.('\(code)');")
    if let dir = termDir {
      let name = URL(fileURLWithPath: dir).lastPathComponent
      if title == "ターミナル — " + name || title == "Terminal — " + name {
        setTitle(localized("ターミナル — ", "Terminal — ") + name)
      }
    } else if project == nil {
      setTitle(localized("新しいタブ", "New Tab"))
    }
  }

  func setTitle(_ t: String) { titleLabel.stringValue = t; owner?.titlesChanged() }

  // ---- 開く ----
  func open(_ project: String?) {
    guard let project = project else { return launcher() }
    if project.hasPrefix("term:") { return openTerminal(String(project.dropFirst(5))) }
    stopShell()
    self.project = project
    setTitle(URL(fileURLWithPath: project).lastPathComponent)
    message(localized("起動しています…", "Starting…"), project.replacingOccurrences(of: Backend.home.path, with: "~"))
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let (url, root) = try Backend.start(project)
        DispatchQueue.main.async {
          // 起動を待つ間に、この面で別のもの（ターミナルなど）を開いていたら、何もしない
          guard self.project == project, !self.isTerm else { return }
          // 面のプロジェクトは、サーバーと同じ場所（本当の場所・git の一番上）で覚え直す
          if root != project { self.project = root; self.setTitle(URL(fileURLWithPath: root).lastPathComponent); self.owner?.save() }
          self.baseURL = url; self.web.load(URLRequest(url: url))
        }
      } catch let f as Backend.Failure {
        DispatchQueue.main.async { self.message(f.title, f.detail) }
      } catch {
        DispatchQueue.main.async { self.message(localized("起動できませんでした。", "Could not start the dashboard."), error.localizedDescription) }
      }
    }
  }

  static let pageCSS = """
  :root { color-scheme: dark; --bg:transparent; --text:#e4e3e8; --sub:#a3a1ab; --faint:#6f6d78; --line:rgba(255,255,255,.08); --sel:rgba(110,160,255,.16); --green:#48c369; }
  html, body { margin:0; background:var(--bg); color:var(--text); font:12.5px/1.6 "SF Mono", Menlo, "Hiragino Sans", monospace; -webkit-font-smoothing:antialiased; }
  ::selection { background:rgba(110,160,255,.35); }
  """

  // プロジェクトの一覧（新しいタブ・新しい面で出す）。文字で絞り込み、↑↓ と Enter で開く。
  func launcher() {
    stopShell()
    project = nil; baseURL = nil; web.pageZoom = 1; setTitle(localized("新しいタブ", "New Tab"))
    let list = Backend.projects()
    let rows = list.enumerated().map { i, p in
      "<li data-i=\"\(i)\" data-k=\"\(Backend.esc((p.title + " " + p.root).lowercased()))\"><a href=\"retriever://open?root=\(p.root.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")\"><b>\(Backend.esc(p.title))</b><span>\(Backend.esc(p.root.replacingOccurrences(of: Backend.home.path, with: "~")))</span><i class=\"\(p.running ? "on" : "")\">\(p.running ? "● 動いている" : "○ 止まっている")</i></a></li>"
    }.joined()
    let html = """
    <!doctype html><meta charset="utf-8"><style>\(Pane.pageCSS)
    .box { max-width:680px; margin:56px auto; padding:0 24px; }
    h1 { font-size:12.5px; font-weight:600; color:var(--green); margin:0 0 14px; }
    .q { display:flex; align-items:center; gap:10px; padding:0 2px 10px; border-bottom:1px solid var(--line); }
    .q span { color:var(--faint); }
    input { flex:1; font:inherit; font-size:13px; border:0; background:none; color:inherit; outline:none; caret-color:var(--text); }
    input::placeholder { color:var(--faint); }
    ul { list-style:none; margin:10px 0 0; padding:0; }
    a { display:grid; grid-template-columns:1fr auto; gap:0 16px; padding:7px 10px; border-radius:6px; color:inherit; text-decoration:none; }
    a b { font-weight:500; } a span { grid-column:1; color:var(--faint); font-size:11.5px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    a i { grid-column:2; grid-row:1 / 3; align-self:center; font-style:normal; font-size:11.5px; color:var(--faint); }
    a i.on { color:var(--green); }
    li.sel a { background:var(--sel); } a:hover { background:rgba(255,255,255,.04); }
    .more { margin-top:18px; display:flex; gap:20px; color:var(--faint); font-size:11.5px; }
    .more a { display:inline; padding:0; color:var(--sub); } .more a:hover { background:none; color:var(--text); }
    .none { color:var(--faint); padding:10px; }
    </style><div class="box">
    <h1>プロジェクトを開く</h1>
    <div class="q"><span>❯</span><input id="q" placeholder="名前や場所で絞り込む" autofocus></div>
    <ul id="l">\(rows.isEmpty ? "<li class=\"none\">まだプロジェクトがありません。下の「フォルダを選ぶ」から足してください。</li>" : rows)</ul>
    <div class="more"><a href="retriever://pick">フォルダを選ぶ…</a><a href="retriever://term">ターミナルを開く</a><span>↑↓ 選ぶ · Enter 開く</span></div>
    </div><script>
    const q = document.getElementById("q"), items = [...document.querySelectorAll("li[data-i]")]; let sel = 0;
    function show() { const v = q.value.trim().toLowerCase(); const vis = items.filter(li => { const ok = !v || li.dataset.k.includes(v); li.hidden = !ok; return ok; }); sel = Math.min(sel, Math.max(0, vis.length - 1)); items.forEach(li => li.classList.remove("sel")); if (vis[sel]) { vis[sel].classList.add("sel"); vis[sel].scrollIntoView({ block: "nearest" }); } return vis; }
    q.addEventListener("input", () => { sel = 0; show(); });
    q.addEventListener("keydown", e => { const vis = show(); if (e.key === "ArrowDown") { sel = Math.min(sel + 1, vis.length - 1); show(); e.preventDefault(); } if (e.key === "ArrowUp") { sel = Math.max(sel - 1, 0); show(); e.preventDefault(); } if (e.key === "Enter" && vis[sel]) { location.href = vis[sel].querySelector("a").href; } });
    window.setRetrieverLanguage = lang => {
      document.documentElement.lang = lang;
      const en = lang === 'en';
      const update = (selector, ja, english) => {
        const node = document.querySelector(selector);
        if (node) node.textContent = en ? english : ja;
      };
      update('h1', 'プロジェクトを開く', 'Open a Project');
      q.placeholder = en ? 'Filter by name or path' : '名前や場所で絞り込む';
      update('.none', 'まだプロジェクトがありません。下の「フォルダを選ぶ」から足してください。', 'No projects yet. Choose a folder below to add one.');
      update('.more a:first-child', 'フォルダを選ぶ…', 'Choose Folder…');
      update('.more a:nth-child(2)', 'ターミナルを開く', 'Open Terminal');
      update('.more span', '↑↓ 選ぶ · Enter 開く', '↑↓ Select · Enter Open');
      for (const status of document.querySelectorAll('li a i')) {
        status.textContent = status.classList.contains('on') ? (en ? '● Running' : '● 動いている') : (en ? '○ Stopped' : '○ 止まっている');
      }
    };
    window.setRetrieverLanguage(window.retrieverLanguage);
    show(); q.focus();
    </script>
    """
    web.loadHTMLString(html, baseURL: nil)
  }

  // 読み込む前や、うまくいかなかったときの画面
  func message(_ title: String, _ detail: String) {
    let html = """
    <!doctype html><meta charset="utf-8"><style>\(Pane.pageCSS)
    body { height:100vh; display:grid; place-items:center; }
    div { max-width:560px; padding:24px; } h1 { font-size:12.5px; color:var(--green); margin:0 0 8px; font-weight:600; } p { color:var(--sub); white-space:pre-wrap; margin:0; }
    </style><div><h1>\(Backend.esc(title))</h1><p>\(Backend.esc(detail))</p></div>
    """
    web.loadHTMLString(html, baseURL: nil)
  }

  func reload() { if isTerm { return }; if let u = baseURL { web.load(URLRequest(url: u)) } else if project == nil { launcher() } else { web.reload() } }

  // ---- ターミナル ----
  // この面をターミナルにする。シェルは、画面の準備ができて文字の大きさが決まってから（"ready" を受けてから）起こす。
  func openTerminal(_ dir: String) {
    stopShell()
    var isDir: ObjCBool = false
    let d = FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) && isDir.boolValue ? dir : Backend.home.path
    project = d; termDir = d; baseURL = nil
    setTitle(localized("ターミナル — ", "Terminal — ") + URL(fileURLWithPath: d).lastPathComponent)
    guard let page = Pane.termPage else { return message(localized("ターミナルの画面が見つかりません。", "Terminal resources are missing."), localized("アプリを入れ直してください（app/term がアプリに入っていません）。", "Reinstall Retriever. The app/term folder is missing from the app.")) }
    termReady = false; termLoads += 1
    web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    // 画面から「準備できた」が届かないまま 8 秒たったら、真っ白のままにせず、わけを出す（記録は ~/.dev-status/terminal.log）
    let load = termLoads
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
      guard let self = self, self.isTerm, !self.termReady, self.termLoads == load else { return }
      Pane.termLog("8 秒待っても、ターミナルの画面の準備ができませんでした（\(page.path)）")
      self.termFailed()
    }
    // ファイル・画像・ブラウザの画像（ファイルの約束）のドロップを受けられるようにする（WKWebView がもともと受ける種類に足す）
    web.registerForDraggedTypes(Array(Set(web.registeredDraggedTypes + [.fileURL, .string] + TermFiles.imageTypes + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })))
    owner?.save()
  }

  // ---- ターミナルにファイルの場所や文字を入れる（貼り付けと同じ扱い。Enter は送らない）----
  func insertText(_ s: String) {
    guard isTerm, !s.isEmpty else { return }
    web.evaluateJavaScript("T.paste('\(Data(s.utf8).base64EncodedString())')")
  }
  // Terminal.app と同じく、場所はスペースで区切り、最後にもスペースを 1 つ付ける
  func insertPaths(_ paths: [String]) { if !paths.isEmpty { insertText(paths.map(TermFiles.quote).joined(separator: " ") + " ") } }

  // ⌘V で、ファイルか画像だけのときに場所を入れる。文字があれば false（いつもの貼り付けにまかせる）
  func pasteFiles(_ pb: NSPasteboard) -> Bool {
    let files = TermFiles.filePaths(pb)
    if !files.isEmpty { insertPaths(files); return true }
    if pb.availableType(from: [.string]) != nil || !TermFiles.hasImage(pb) { return false }
    let saved = TermFiles.saveImages(pb)
    if saved.isEmpty { NSSound.beep() } else { insertPaths(saved) }
    return true
  }

  // ドロップされたもの: ファイル → 画像のデータ → ファイルの約束（ブラウザの画像など）→ 文字 の順に見る
  func dropFiles(_ pb: NSPasteboard) -> Bool {
    defer { owner?.focus(self) }
    let files = TermFiles.filePaths(pb)
    if !files.isEmpty { insertPaths(files); return true }
    let saved = TermFiles.saveImages(pb)
    if !saved.isEmpty { insertPaths(saved); return true }
    if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver], !promises.isEmpty, let to = TermFiles.promiseDir() {
      for r in promises {
        r.receivePromisedFiles(atDestination: to, options: [:], operationQueue: Pane.promiseQueue) { [weak self] u, err in
          guard err == nil else { return }
          DispatchQueue.main.async { self?.insertPaths([u.path]) }
        }
      }
      return true
    }
    // ドロップした文字は 1 行にする（改行で動き出さないように）。制御文字は画面の側（T.paste）で取り除く
    if let s = pb.string(forType: .string), !s.isEmpty { insertText(s.components(separatedBy: .newlines).joined(separator: " ")); return true }
    return false
  }
  static let promiseQueue: OperationQueue = { let q = OperationQueue(); q.qualityOfService = .userInitiated; return q }()

  func sendActive() { if isTerm { web.evaluateJavaScript("window.T && T.active(\(window?.isKeyWindow == true))") } }

  // ターミナルの画面の準備ができたか（"ready" を受けたか）と、何回目に読んだ画面か（古い見張りを無視するため）
  private var termReady = false, termLoads = 0, termCrashes = 0

  // ターミナルで起きたことを ~/.dev-status/terminal.log に書き足す（開けない人に送ってもらうため）。大きくなりすぎたら作り直す
  static func termLog(_ s: String) {
    NSLog("Retriever terminal: %@", s)
    let f = Backend.regDir.appendingPathComponent("terminal.log")
    try? FileManager.default.createDirectory(at: Backend.regDir, withIntermediateDirectories: true)
    let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    let line = "\(ISO8601DateFormatter().string(from: Date())) v\(v) macOS \(ProcessInfo.processInfo.operatingSystemVersionString): \(s)\n"
    if let h = try? FileHandle(forWritingTo: f), ((try? h.seekToEnd()) ?? 0) < 1_000_000 { h.write(Data(line.utf8)); try? h.close() }
    else { try? Data(line.utf8).write(to: f) }
  }

  // ターミナルの画面が動かなかったとき。面にわけと、記録の場所を出す
  func termFailed() {
    shell?.stop(); shell = nil
    message(localized("ターミナルを開けませんでした。", "Could not open the terminal."),
            localized("記録を ~/.dev-status/terminal.log に残しました。⌘J でもう一度開けます。直らないときは、この記録を送ってください。",
                      "Details were written to ~/.dev-status/terminal.log. Press ⌘J to try again. If it keeps failing, please send that file."))
  }

  func stopShell() {
    shell?.stop(); shell = nil
    termDir = nil; outBuf = Data(); outQueued = false; unacked = 0; readPaused = false
  }

  // シェルの出力は少しためてから、まとめて画面に送る（細かく送ると重くなるため）
  private func queueOutput(_ d: Data) {
    outBuf.append(d)
    if !readPaused && unacked + outBuf.count > Pane.highWater { readPaused = true; shell?.pause() }
    if outQueued { return }
    outQueued = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { [weak self] in self?.flushOutput() }
  }
  private func flushOutput(all: Bool = false) {
    outQueued = false
    guard !outBuf.isEmpty else { return }
    // 画面がまだ描き終えていない量が多いときは、描き終えた知らせ（ack）を待つ
    if !all && unacked >= Pane.highWater { return }
    let chunk = outBuf.prefix(all ? outBuf.count : 131_072); outBuf.removeFirst(chunk.count)
    unacked += chunk.count
    web.evaluateJavaScript("T.out('\(chunk.base64EncodedString())')")
    if !outBuf.isEmpty { outQueued = true; DispatchQueue.main.async { [weak self] in self?.flushOutput() } }
  }
  private func acked(_ n: Int) {
    unacked = max(0, unacked - n)
    if readPaused && unacked + outBuf.count < Pane.lowWater { readPaused = false; shell?.resume() }
    if !outBuf.isEmpty && !outQueued { flushOutput() }
  }

  private func startShell(cols: Int, rows: Int) {
    guard let dir = termDir else { return }
    guard let s = Shell(dir: dir, cols: cols, rows: rows) else {
      queueOutput(Data(localized("シェルを起動できませんでした。\r\n", "Could not start the shell.\r\n").utf8))
      return
    }
    s.onOutput = { [weak self] d in self?.queueOutput(d) }
    s.onExit = { [weak self] code in
      guard let self = self else { return }
      self.flushOutput(all: true)
      self.web.evaluateJavaScript("T.exit(\(code))")
    }
    shell = s
  }

  func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
    guard m.frameInfo.isMainFrame, let body = m.body as? [String: Any], let t = body["t"] as? String ?? body["op"] as? String else { return }
    let url = m.frameInfo.request.url ?? web.url
    if m.name == "term" {
      // アプリに入っているターミナルの画面からだけ受け取る
      // 場所は本当の場所どうしで比べる（アプリの置き場所にシンボリックリンクが入っていても受け取れるように）
      guard isTerm, let u = url, u.isFileURL, let page = Pane.termPage, Backend.real(u.path) == Backend.real(page.path) else {
        if isTerm { Pane.termLog("受け取らなかった知らせ: \(t) from \(url?.absoluteString ?? "?")") }
        return
      }
      let cols = (body["cols"] as? NSNumber)?.intValue ?? 80, rows = (body["rows"] as? NSNumber)?.intValue ?? 24
      switch t {
      case "error": if let s = body["m"] as? String { Pane.termLog(s) }
      case "fatal":
        termReady = true
        Pane.termLog("ターミナルの画面を読み込めませんでした: " + ((body["m"] as? String) ?? ""))
      case "ready":
        termReady = true
        web.evaluateJavaScript(TermPrefs.js); sendActive()
        unacked = 0; if readPaused { readPaused = false; shell?.resume() }
        if let s = shell { s.resize(cols: cols, rows: rows) } else { startShell(cols: cols, rows: rows) }
      case "in": if let d = body["d"] as? String { shell?.write(Data(d.utf8)) }
      case "bin": if let d = body["d"] as? String { shell?.write(Data(d.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })) }
      case "size": shell?.resize(cols: cols, rows: rows)
      case "ack": if let n = (body["n"] as? NSNumber)?.intValue, n > 0 { acked(n) }
      case "title": if let s = body["s"] as? String, let dir = termDir { setTitle(s.isEmpty ? localized("ターミナル — ", "Terminal — ") + URL(fileURLWithPath: dir).lastPathComponent : s) }
      case "link": if let s = body["u"] as? String, let u = URL(string: s), ["http", "https"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
      default: break
      }
    } else if m.name == "retriever" {
      // 手元のサイト（127.0.0.1）の「ターミナル」ボタンから。開く場所は、この面のプロジェクト。
      // そのプロジェクトの Retriever のサーバー（server.json のポート）の画面からだけ受け付ける。手元で動いているほかのサイトからは開かない。
      guard !isTerm, let u = url, u.scheme == "http", Pane.isLocal(u), Pane.isDashboard(u, project: project) else { return }
      if t == "terminal" { owner?.openTerminal(beside: self) }
      // 文字の大きさ（サイトの好み）。面ごと拡大・縮小する（ページの中で拡大すると、浮かぶ窓の位置がずれるため）
      if t == "zoom", let z = (body["z"] as? NSNumber)?.doubleValue { web.pageZoom = CGFloat(min(1.5, max(0.75, z))) }
      if t == "language", let code = body["language"] as? String { owner?.setLanguage(code) }
      // サイトの ⌘K（文字を変える・お知らせの設定・新しい版を確かめる）から。アプリの中では、これらは設定の窓で変える
      if t == "settings" { let s = body["section"] as? String ?? ""; owner?.openSettingsSection(["look", "notify", "general"].contains(s) ? s : "general") }
    }
  }

  // その URL が、そのプロジェクトで動いている Retriever のサーバーか（一度起動したプロジェクトで、ポートが server.json と同じ）
  static func isDashboard(_ u: URL, project: String?) -> Bool {
    // 場所は本当の場所どうしで比べる（シンボリックリンクを通った場所で開いていても、同じプロジェクトとわかるように）
    guard let p = project.map(Backend.real), Backend.projects().contains(where: { Backend.real($0.root) == p }),
          let d = try? Data(contentsOf: URL(fileURLWithPath: p).appendingPathComponent(".dev-status/server.json")),
          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let port = (j["port"] as? NSNumber)?.intValue else { return false }
    return u.port == port
  }

  // ---- リンクの扱い ----
  static func isLocal(_ u: URL?) -> Bool {
    guard let u = u else { return true }
    if ["about", "data", "blob"].contains(u.scheme ?? "") { return true }
    return u.scheme == "http" && (u.host == "127.0.0.1" || u.host == "localhost")
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    let u = action.request.url
    if u?.scheme == "retriever" {
      decisionHandler(.cancel)
      // retriever:// は、アプリが自分で出しているプロジェクトの一覧（launcher）からだけ受け付ける。手元のサイトなど、ほかの画面からは動かさない。
      guard project == nil, !isTerm, baseURL == nil, webView.url?.scheme != "http" else { return }
      if u?.host == "pick" { owner?.pickFolder(for: self) }
      if u?.host == "term" { openTerminal(Backend.home.path); owner?.focus(self) }
      // "term:" で始まる場所は、開いていた面を戻すときだけに使う（リンクからは開かない）
      if u?.host == "open", let c = URLComponents(url: u!, resolvingAgainstBaseURL: false), let root = c.queryItems?.first(where: { $0.name == "root" })?.value, !root.hasPrefix("term:") { open(root) }
      return
    }
    // ターミナルの面は、アプリに入っている画面（term/）だけを読む
    if let u = u, u.isFileURL {
      if isTerm, let dir = Pane.termPage?.deletingLastPathComponent().standardizedFileURL.path, u.standardizedFileURL.path.hasPrefix(dir + "/") { return decisionHandler(.allow) }
      return decisionHandler(.cancel)
    }
    if Pane.isLocal(u) { return decisionHandler(.allow) }
    if let u = u, ["http", "https", "mailto"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
    decisionHandler(.cancel)
  }

  // 新しいタブで開くリンク（資料を「別のタブで開く」、本番や GitHub へのリンク）は、いつものブラウザで開く
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let u = action.request.url, ["http", "https"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
    return nil
  }

  func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
    let a = NSAlert(); a.messageText = message; a.addButton(withTitle: "OK")
    if let w = window { a.beginSheetModal(for: w) { _ in completionHandler() } } else { a.runModal(); completionHandler() }
  }

  func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
    let a = NSAlert(); a.messageText = message; a.addButton(withTitle: "OK"); a.addButton(withTitle: localized("やめる", "Cancel"))
    if let w = window { a.beginSheetModal(for: w) { r in completionHandler(r == .alertFirstButtonReturn) } } else { completionHandler(a.runModal() == .alertFirstButtonReturn) }
  }

  // 画面を動かしている処理が落ちたとき（GPU の描画で落ちることがある）。ターミナルなら、GPU を使わない描き方で読み直す。
  // シェルは動いたままなので、読み直した画面が "ready" を送ると、そのままつながる。3 回落ちたら、読み直すのをやめて、わけを出す。
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard isTerm, let page = Pane.termPage else { return }
    Pane.termLog("ターミナルの画面の処理が止まりました（\(termCrashes + 1) 回目）。GPU を使わずに読み直します")
    termCrashes += 1
    if termCrashes > 2 { return termFailed() }
    termReady = false; termLoads += 1
    let u = URL(string: page.absoluteString + "?gpu=0") ?? page
    web.loadFileURL(u, allowingReadAccessTo: page.deletingLastPathComponent())
  }

  // サーバーが入れ替わって一瞬つながらなかったときは、少し待って読み直す
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    guard let u = baseURL else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if self.baseURL == u { self.web.load(URLRequest(url: u)) } }
  }

  // 画面の中でプロジェクトを切り替えたときも、面の名前とプロジェクトを合わせる
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    // 読み込みの途中で設定が変わった場合も、表示中の言語をそろえる。
    let code = AppLanguage.code
    webView.evaluateJavaScript("if (window.retrieverLanguage !== '\(code)') { window.retrieverLanguage = '\(code)'; window.setRetrieverLanguage?.('\(code)'); }")
    guard let u = webView.url, u.scheme == "http", Pane.isLocal(u) else { return }
    baseURL = URL(string: "http://\(u.host!):\(u.port ?? 80)/")
    webView.evaluateJavaScript("typeof CONFIG === 'object' ? [CONFIG.title || '', CONFIG.root || ''] : null") { r, _ in
      if let a = r as? [String], a.count == 2 {
        if !a[1].isEmpty { self.project = a[1] }
        if !a[0].isEmpty { self.setTitle(a[0]) }
        self.owner?.save()
      }
    }
  }
}

// ---- タブ：面の並び ----
final class Tab {
  let root = GapSplit()
  var panes: [Pane] = []
  var active: Pane?
  var zoomed: Pane?
  var zoomSlot: NSView?
  init() { root.isVertical = true; root.autoresizingMask = [.width, .height] }
  var title: String { active?.title.isEmpty == false ? active!.title : (panes.first?.title ?? localized("新しいタブ", "New Tab")) }
  // 追加順ではなく、分割ビューの並びで保存する。拡大中の面は元の位置で数える。
  var layout: [String] {
    func keys(_ view: NSView) -> [String] {
      if let split = view as? NSSplitView { return split.arrangedSubviews.flatMap(keys) }
      let pane = view === zoomSlot ? zoomed : view as? Pane
      return pane?.layoutKey.map { [$0] } ?? []
    }
    return keys(root)
  }
}

// ---- 上の帯のタブ1つ ----
final class TabItem: NSView {
  let icon = NSImageView()
  let label = NSTextField(labelWithString: "")
  let more = IconButton("ellipsis", localized("このタブの操作", "Tab Actions"), size: 12, box: 22, target: nil, action: #selector(TabItem.showMenu))
  let top = CALayer()   // 選んでいるタブの上のふち
  var on = false { didSet { paint() } }
  var hover = false { didSet { paint() } }
  var select: (() -> Void)?
  var close: (() -> Void)?
  var menuItems: (() -> NSMenu)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true; layer?.cornerRadius = 11; layer?.cornerCurve = .continuous; layer?.masksToBounds = true
    layer?.addSublayer(top)
    icon.image = appIcon(18)
    icon.wantsLayer = true; icon.layer?.cornerRadius = 4.5; icon.layer?.masksToBounds = true
    label.font = .systemFont(ofSize: 13, weight: .regular)
    label.lineBreakMode = .byTruncatingTail
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    more.target = self; more.normal = Palette.sub; more.contentTintColor = Palette.sub
    for v in [icon, label] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
    addSubview(more)
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 18), icon.heightAnchor.constraint(equalToConstant: 18),
      label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10), label.centerYAnchor.constraint(equalTo: centerYAnchor),
      label.trailingAnchor.constraint(lessThanOrEqualTo: more.leadingAnchor, constant: -4),
      more.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7), more.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    paint()
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    CATransaction.begin(); CATransaction.setDisableActions(true)
    top.frame = NSRect(x: 8, y: bounds.height - 1, width: bounds.width - 16, height: 1)
    CATransaction.commit()
  }

  func paint() {
    layer?.backgroundColor = on ? Palette.tabOn.cgColor : hover ? Palette.tabHover.cgColor : nil
    layer?.borderWidth = on ? 1 : 0
    layer?.borderColor = Palette.tabLine.cgColor
    top.backgroundColor = Palette.tabTop.cgColor
    top.isHidden = !on
    label.textColor = on ? .white : Palette.tabText
    more.isHidden = !on
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with e: NSEvent) { hover = true }
  override func mouseExited(with e: NSEvent) { hover = false }
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with e: NSEvent) { select?() }
  override func otherMouseDown(with e: NSEvent) { if e.buttonNumber == 2 { close?() } }
  override func rightMouseDown(with e: NSEvent) { if let m = menuItems?() { NSMenu.popUpContextMenu(m, with: e, for: self) } }
  @objc func showMenu() { select?(); if let m = menuItems?() { m.popUp(positioning: nil, at: NSPoint(x: more.frame.minX, y: more.frame.minY - 4), in: self) } }
}

// ---- 上の帯 ----
// 帯はタブの数だけの長さ（1つ 240 ほど）。窓が狭いときは、帯を縮めてタブを等分に細くする。
final class TabBar: NSView {
  let strip = NSView()
  var items: [TabItem] = []
  var seps: [NSView] = []
  var left: IconButton!
  var right: [IconButton] = []
  static let height: CGFloat = 46
  static let lights: CGFloat = 84   // 左上の3つの丸の分
  static let tabWidth: CGFloat = 240
  static let stripHeight: CGFloat = 34

  override var mouseDownCanMoveWindow: Bool { true }

  func setup(owner: MainController) {
    strip.wantsLayer = true; strip.layer?.backgroundColor = Palette.strip.cgColor
    strip.layer?.cornerRadius = 11; strip.layer?.cornerCurve = .continuous
    addSubview(strip)
    left = IconButton("square.on.square", localized("プロジェクトを選ぶ（⌘P）", "Choose Project (⌘P)"), size: 13, box: 28, target: owner, action: #selector(MainController.showLauncher))
    right = [
      IconButton("command", localized("探す（⌘K）", "Search (⌘K)"), size: 13, box: 28, target: owner, action: #selector(MainController.openPalette)),
      IconButton("plus", localized("新しいタブ（⌘T）", "New Tab (⌘T)"), size: 14, box: 28, target: owner, action: #selector(MainController.newTabAction)),
    ]
    for b in [left!] + right { b.normal = Palette.sub; b.contentTintColor = Palette.sub; b.translatesAutoresizingMaskIntoConstraints = true; b.frame.size = NSSize(width: 28, height: 26); addSubview(b) }
  }

  func set(titles: [String], active: Int, owner: MainController) {
    while items.count < titles.count {
      let s = NSView(); s.wantsLayer = true; s.layer?.backgroundColor = Palette.sep.cgColor
      strip.addSubview(s); seps.append(s)
      let t = TabItem(frame: .zero)
      strip.addSubview(t); items.append(t)
    }
    while items.count > titles.count { items.removeLast().removeFromSuperview(); seps.removeLast().removeFromSuperview() }
    for (i, t) in items.enumerated() {
      t.label.stringValue = titles[i]; t.toolTip = titles[i]; t.on = (i == active)
      t.select = { [weak owner] in owner?.selectTab(i) }
      t.close = { [weak owner] in owner?.closeTab(i) }
      t.menuItems = { [weak owner] in owner?.tabMenu(i) ?? NSMenu() }
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let h = bounds.height, by = (h - 26) / 2
    left.frame.origin = NSPoint(x: TabBar.lights, y: by)
    var x = bounds.width - 12
    for b in right.reversed() { x -= 28; b.frame.origin = NSPoint(x: x, y: by); x -= 6 }
    let sx = left.frame.maxX + 8
    let room = max(80, x - 10 - sx)
    let n = CGFloat(max(items.count, 1))
    let w = min(TabBar.tabWidth, room / n)
    strip.frame = NSRect(x: sx, y: (h - TabBar.stripHeight) / 2, width: w * n, height: TabBar.stripHeight)
    for (i, t) in items.enumerated() {
      t.frame = NSRect(x: CGFloat(i) * w, y: 0, width: w, height: TabBar.stripHeight)
      // 区切りの線：タブの右はしに。選んでいるタブの両わきと、いちばん右には出さない
      let s = seps[i]
      s.frame = NSRect(x: t.frame.maxX - 0.5, y: (TabBar.stripHeight - 16) / 2, width: 1, height: 16)
      s.isHidden = t.on || i == items.count - 1 || items[i + 1].on
    }
  }

  override func mouseUp(with e: NSEvent) {
    if e.clickCount == 2 { window?.performZoom(nil) }
  }
}

// ---- 窓 ----
final class MainController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
  let bar = TabBar()
  let area = NSView()
  let blur = NSVisualEffectView()

  // 透かすかどうかを窓・面・浮かせた面に当てる
  func applyLook() {
    let on = Palette.translucent
    blur.isHidden = !on
    window?.isOpaque = !on
    window?.backgroundColor = on ? .clear : Palette.window
    window?.contentView?.layer?.backgroundColor = on ? nil : Palette.window.cgColor
    for f in floats { f.applyLook() }
    for t in tabs { for p in t.panes { p.paint() } }
  }
  @objc func toggleTranslucent(_ sender: NSMenuItem) { setTranslucent(!Palette.translucent) }
  func setTranslucent(_ on: Bool) {
    UserDefaults.standard.set(on, forKey: "translucent")
    applyLook()
    settings?.refresh()
  }
  // メニューの「窓を透かす」のチェックを、いまの値に合わせる（設定の窓で変えても合うように）
  // ⌘K は、ターミナルの面ではターミナルの表示を消す（Terminal.app と同じ）。メニューの名前もそれに合わせる
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(toggleTranslucent(_:)) { item.state = Palette.translucent ? .on : .off }
    if item.action == #selector(openPalette) { item.title = keyPane?.isTerm == true ? localized("ターミナルの表示を消す", "Clear Terminal") : localized("探す", "Search") }
    if item.action == #selector(findInTerminal) { return keyPane?.isTerm == true }
    return true
  }
  // いま操作の対象になる面（浮かせた面が前にあれば、そちら）
  var keyPane: Pane? { (NSApp.keyWindow as? FloatPanel)?.pane ?? currentTab?.active }
  // ターミナルの面に、文字の大きさなどを当て直す
  func applyTermPrefs() {
    for t in tabs { for p in t.panes where p.isTerm { p.web.evaluateJavaScript(TermPrefs.js) } }
    for f in floats where f.pane.isTerm { f.pane.web.evaluateJavaScript(TermPrefs.js) }
  }
  // サイトを出している面すべて（浮かせた面も）
  func sitePanes() -> [Pane] { (tabs.flatMap { $0.panes } + floats.map { $0.pane }).filter { !$0.isTerm && $0.baseURL != nil } }
  // サイトを出している面（選んでいる面を先に）
  func sitePane() -> Pane? {
    let isSite = { (p: Pane) in !p.isTerm && p.baseURL != nil }
    if let a = currentTab?.active, isSite(a) { return a }
    return currentTab?.panes.first(where: isSite) ?? tabs.lazy.flatMap { $0.panes }.first(where: isSite)
  }
  func setLanguage(_ code: String) {
    guard ["ja", "en"].contains(code), code != AppLanguage.code else { return }
    UserDefaults.standard.set(code, forKey: AppLanguage.key)
    for tab in tabs { for pane in tab.panes { pane.applyLanguage() } }
    for panel in floats { panel.pane.applyLanguage() }
    settings?.refresh()
    NotificationCenter.default.post(name: AppLanguage.changed, object: nil)
    (NSApp.delegate as? AppDelegate)?.buildMenu()
  }

  var settings: SettingsController?
  @objc func openSettings() {
    if settings == nil { settings = SettingsController(main: self) }
    settings?.refresh(force: true); settings?.showWindow(nil); settings?.window?.makeKeyAndOrderFront(nil)
  }
  // 設定の窓を、決まった欄（"look" など）を出して開く
  func openSettingsSection(_ key: String) { openSettings(); settings?.show(key) }
  var tabs: [Tab] = []
  var current = 0
  var currentTab: Tab? { tabs.indices.contains(current) ? tabs[current] : nil }

  convenience init(restore: [[String]], selected: Int) {
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 880), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    w.titlebarAppearsTransparent = true
    w.titleVisibility = .hidden
    w.appearance = NSAppearance(named: .darkAqua)
    w.isOpaque = false
    w.backgroundColor = .clear
    w.minSize = NSSize(width: 760, height: 480)
    w.title = "Retriever"
    w.tabbingMode = .disallowed
    w.titlebarSeparatorStyle = .none
    self.init(window: w)
    w.delegate = self
    // 地：通常は灰色。透かすときは、後ろの壁紙をぼかした板（blur）を見せる。
    let root = NSView(); root.wantsLayer = true
    blur.material = .hudWindow; blur.blendingMode = .behindWindow; blur.state = .active
    blur.frame = root.bounds; blur.autoresizingMask = [.width, .height]
    root.addSubview(blur)
    w.contentView = root
    bar.translatesAutoresizingMaskIntoConstraints = false
    area.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(area); root.addSubview(bar)
    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: root.topAnchor), bar.leadingAnchor.constraint(equalTo: root.leadingAnchor), bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      bar.heightAnchor.constraint(equalToConstant: TabBar.height),
      area.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 2),
      area.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Palette.gap), area.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Palette.gap),
      area.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Palette.gap),
    ])
    bar.setup(owner: self)
    if restore.isEmpty { addTab([Backend.projects().first?.root]) } else { for t in restore { addTab(t) } }
    selectTab(min(max(selected, 0), tabs.count - 1))
    w.setFrameAutosaveName("retriever-main")
    if !w.setFrameUsingName("retriever-main") { w.center() }
    placeLights()
    applyLook()
  }

  // 左上の3つの丸を、上の帯の高さのまん中に置く。窓の大きさが変わるたびに置き直す。
  func placeLights() {
    guard let w = window, let close = w.standardWindowButton(.closeButton), let bar = close.superview, let box = bar.superview else { return }
    let h = TabBar.height
    box.frame = NSRect(x: 0, y: w.frame.height - h, width: box.frame.width, height: h)
    bar.frame = box.bounds
    for (i, t) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
      if let b = w.standardWindowButton(t) { b.setFrameOrigin(NSPoint(x: 18 + CGFloat(i) * 20, y: (h - b.frame.height) / 2)) }
    }
  }
  func windowDidResize(_ notification: Notification) { placeLights() }
  func windowDidEndLiveResize(_ notification: Notification) { placeLights() }
  func windowDidExitFullScreen(_ notification: Notification) { placeLights() }
  func windowDidBecomeKey(_ notification: Notification) { placeLights(); termActive() }
  func windowDidResignKey(_ notification: Notification) { termActive() }
  // ターミナルの面に、窓が前にある（キーの窓）かを知らせる。後ろにあるときはカーソルの点滅を止めて、待機中に描き直さないようにする
  func termActive() {
    for p in tabs.flatMap({ $0.panes }) + floats.map({ $0.pane }) where p.isTerm { p.sendActive() }
  }

  // ---- タブ ----
  @discardableResult
  func addTab(_ projects: [String?]) -> Tab {
    let t = Tab()
    tabs.append(t)
    for p in (projects.isEmpty ? [nil] : projects) { addPane(p, to: t, into: t.root) }
    t.active = t.panes.first
    return t
  }

  @objc func newTabAction() { addTab([nil]); selectTab(tabs.count - 1) }

  func selectTab(_ i: Int) {
    guard tabs.indices.contains(i) else { return }
    currentTab?.root.removeFromSuperview()
    if let z = currentTab?.zoomed { z.removeFromSuperview() }
    current = i
    let t = tabs[i]
    if let z = t.zoomed { z.frame = area.bounds; z.autoresizingMask = [.width, .height]; area.addSubview(z) }
    else { t.root.frame = area.bounds; area.addSubview(t.root); DispatchQueue.main.async { self.equalizeAll(t.root) } }
    focus(t.active ?? t.panes.first)
    titlesChanged()
  }

  func closeTab(_ i: Int) {
    guard tabs.indices.contains(i) else { return }
    if tabs.count == 1 { window?.performClose(nil); return }
    let t = tabs.remove(at: i)
    for p in t.panes { p.stopShell() }
    t.root.removeFromSuperview(); t.zoomed?.removeFromSuperview()
    selectTabForce(i < current ? current - 1 : min(current, tabs.count - 1))
  }

  func selectTabForce(_ i: Int) {
    for v in area.subviews { v.removeFromSuperview() }
    current = -1; selectTab(max(0, min(i, tabs.count - 1)))
  }

  @objc func closeTabAction() { closeTab(current) }
  @objc func nextTab() { if !tabs.isEmpty { selectTab((current + 1) % tabs.count) } }
  @objc func prevTab() { if !tabs.isEmpty { selectTab((current - 1 + tabs.count) % tabs.count) } }

  func tabMenu(_ i: Int) -> NSMenu {
    let m = NSMenu()
    func add(_ t: String, _ f: @escaping () -> Void) { let it = ClosureItem(title: t, f); m.addItem(it) }
    add(localized("読み直す", "Reload")) { [weak self] in self?.selectTab(i); self?.currentTab?.active?.reload() }
    add(localized("ブラウザで開く", "Open in Browser")) { [weak self] in self?.selectTab(i); self?.currentTab?.active?.openBrowser() }
    m.addItem(.separator())
    add(localized("右に分ける", "Split Right")) { [weak self] in self?.selectTab(i); self?.splitRight() }
    add(localized("下に分ける", "Split Down")) { [weak self] in self?.selectTab(i); self?.splitDown() }
    m.addItem(.separator())
    add(localized("タブを閉じる", "Close Tab")) { [weak self] in self?.closeTab(i) }
    return m
  }

  // ---- 面 ----
  @discardableResult
  func addPane(_ project: String?, to t: Tab, into split: NSSplitView, after: NSView? = nil, before: Bool = false) -> Pane {
    let p = Pane(owner: self)
    if let a = after, let i = split.arrangedSubviews.firstIndex(of: a) { split.insertArrangedSubview(p, at: before ? i : i + 1) } else { split.addArrangedSubview(p) }
    t.panes.append(p)
    p.open(project)
    return p
  }

  func equalize(_ split: NSSplitView) {
    split.layoutSubtreeIfNeeded()
    let n = split.arrangedSubviews.count; guard n > 1 else { return }
    let total = (split.isVertical ? split.bounds.width : split.bounds.height) - split.dividerThickness * CGFloat(n - 1)
    for i in 0..<(n - 1) { split.setPosition(total * CGFloat(i + 1) / CGFloat(n) + split.dividerThickness * CGFloat(i), ofDividerAt: i) }
  }
  func equalizeAll(_ v: NSView) { if let s = v as? NSSplitView { equalize(s); s.arrangedSubviews.forEach(equalizeAll) } }

  func tabOf(_ p: Pane) -> Tab? { tabs.first { $0.panes.contains { $0 === p } } }

  // 面を分ける：同じ向きならその隣に、違う向きなら、その面を新しい入れ物で包んでから足す
  func split(_ pane: Pane, vertical: Bool, before: Bool = false, open project: String? = nil) {
    guard let t = tabOf(pane) else { return }
    if t.zoomed != nil { toggleZoom(t.zoomed!) }
    guard let parent = pane.superview as? NSSplitView else { return }
    let newPane: Pane
    if parent.isVertical == vertical || parent.arrangedSubviews.count == 1 {
      parent.isVertical = vertical
      newPane = addPane(project, to: t, into: parent, after: pane, before: before)
      DispatchQueue.main.async { self.equalizeAll(parent) }
    } else {
      let inner = GapSplit(); inner.isVertical = vertical
      let i = parent.arrangedSubviews.firstIndex(of: pane)!
      pane.removeFromSuperview()
      parent.insertArrangedSubview(inner, at: i)
      inner.addArrangedSubview(pane)
      newPane = addPane(project, to: t, into: inner, after: pane, before: before)
      DispatchQueue.main.async { self.equalizeAll(parent) }
    }
    focus(newPane)
    save()
  }

  // 面を閉じる。最後の1つならタブを閉じる。
  func close(_ pane: Pane) {
    if let f = floats.first(where: { $0.pane === pane }) { f.close(); return }
    guard let t = tabOf(pane), let ti = tabs.firstIndex(where: { $0 === t }) else { return }
    if t.panes.count == 1 { closeTab(ti); return }
    pane.stopShell()
    detach(pane, from: t)
    save()
  }

  // 面をタブから外す（閉じる・浮かせるのどちらでも使う）
  func detach(_ pane: Pane, from t: Tab) {
    if t.zoomed === pane { toggleZoom(pane) }
    let parent = pane.superview as? NSSplitView
    t.panes.removeAll { $0 === pane }
    pane.removeFromSuperview()
    // 中身が1つだけになった入れ物は、ほどいて親に戻す
    if let s = parent, s !== t.root, s.arrangedSubviews.count == 1, let only = s.arrangedSubviews.first, let pp = s.superview as? NSSplitView, let i = pp.arrangedSubviews.firstIndex(of: s) {
      only.removeFromSuperview(); s.removeFromSuperview(); pp.insertArrangedSubview(only, at: i)
    }
    DispatchQueue.main.async { self.equalizeAll(t.root) }
    if t === currentTab { focus(t.panes.first) } else { t.active = t.panes.first }
  }

  // ---- 浮かせた面 ----
  var floats: [FloatPanel] = []
  func isFloating(_ p: Pane) -> Bool { floats.contains { $0.pane === p } }

  // 面を小さな窓に浮かせる。浮いている面なら、いまのタブに戻す。
  func float(_ pane: Pane) {
    if let f = floats.first(where: { $0.pane === pane }) { return dock(f) }
    guard let t = tabOf(pane), let parent = pane.superview as? NSSplitView else { return }
    if t.panes.count == 1 { addPane(nil, to: t, into: parent, after: pane) }
    let r = pane.convert(pane.bounds, to: nil)
    detach(pane, from: t)
    pane.autoresizingMask = []
    var frame = window.map { $0.convertToScreen(r) } ?? NSRect(x: 200, y: 200, width: 640, height: 480)
    frame.size = NSSize(width: max(520, min(frame.width, 760)), height: max(380, min(frame.height, 620)))
    frame.origin.x += 40; frame.origin.y -= 40
    let f = FloatPanel(pane: pane, owner: self, frame: frame)
    floats.append(f)
    pane.active = true
    f.makeKeyAndOrderFront(nil)
    f.makeFirstResponder(pane.web)
    save()
  }

  func dock(_ f: FloatPanel) {
    guard let t = currentTab else { return }
    let pane = f.pane
    f.docking = true
    pane.removeFromSuperview(); pane.autoresizingMask = []
    if t.zoomed != nil { toggleZoom(t.zoomed!) }
    let target = t.active ?? t.panes.last
    if let a = target, let parent = a.superview as? NSSplitView, let i = parent.arrangedSubviews.firstIndex(of: a) { parent.insertArrangedSubview(pane, at: i + 1) } else { t.root.addArrangedSubview(pane) }
    t.panes.append(pane)
    floats.removeAll { $0 === f }
    f.close()
    DispatchQueue.main.async { self.equalizeAll(t.root) }
    window?.makeKeyAndOrderFront(nil)
    focus(pane)
    save()
  }

  func floatClosed(_ f: FloatPanel) {
    floats.removeAll { $0 === f }
    if !f.docking { f.pane.stopShell(); f.pane.removeFromSuperview() }
  }

  // 面を広げる（もう一度で戻す）
  func toggleZoom(_ pane: Pane) {
    guard let t = tabOf(pane), t.panes.count > 1 || t.zoomed != nil else { return }
    if let z = t.zoomed, let slot = t.zoomSlot, let s = slot.superview as? NSSplitView, let i = s.arrangedSubviews.firstIndex(of: slot) {
      z.removeFromSuperview(); slot.removeFromSuperview(); s.insertArrangedSubview(z, at: i)
      t.zoomed = nil; t.zoomSlot = nil
      if t === currentTab { t.root.frame = area.bounds; area.addSubview(t.root) }
      DispatchQueue.main.async { self.equalizeAll(t.root) }
    } else if let s = pane.superview as? NSSplitView, let i = s.arrangedSubviews.firstIndex(of: pane) {
      let slot = NSView()
      pane.removeFromSuperview(); s.insertArrangedSubview(slot, at: i)
      t.zoomed = pane; t.zoomSlot = slot
      t.root.removeFromSuperview()
      pane.frame = area.bounds; pane.autoresizingMask = [.width, .height]; area.addSubview(pane)
    }
    focus(pane)
  }

  func focus(_ p: Pane?) {
    guard let p = p, let t = tabOf(p) else { return }
    t.active = p
    for q in t.panes { q.active = (q === p) }
    window?.makeFirstResponder(p.web)
    if p.isTerm { p.web.evaluateJavaScript("window.T && T.focus()") }
    titlesChanged()
  }

  // ターミナルを、その面の右に開く。場所はその面のプロジェクト（無ければホーム）。浮かせた面からは、いまのタブに開く。
  func openTerminal(beside pane: Pane?) {
    let dir = pane?.project ?? currentTab?.active?.project ?? Backend.home.path
    let floating = pane.map { isFloating($0) } ?? false
    guard let b = (pane == nil || floating) ? currentTab?.active : pane else { return }
    if floating { window?.makeKeyAndOrderFront(nil) }
    split(b, vertical: true, open: "term:" + dir)
  }

  func focusNext(_ d: Int) {
    guard let t = currentTab, let a = t.active, t.panes.count > 1, t.zoomed == nil else { return }
    // 画面の並び（左上から）の順に移る
    let ordered = t.panes.sorted { let fa = $0.convert($0.bounds, to: nil), fb = $1.convert($1.bounds, to: nil); return fa.minX != fb.minX ? fa.minX < fb.minX : fa.maxY > fb.maxY }
    let j = ordered.firstIndex { $0 === a } ?? 0
    focus(ordered[(j + d + ordered.count) % ordered.count])
  }

  func pickFolder(for pane: Pane) {
    guard let w = window else { return }
    let p = NSOpenPanel()
    p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
    p.message = localized("開発の様子を見たいプロジェクトのフォルダを選んでください", "Choose a project folder to view its development status."); p.prompt = localized("このフォルダを開く", "Open Folder")
    p.beginSheetModal(for: w) { r in if r == .OK, let u = p.url { pane.open(u.path) } }
  }

  func titlesChanged() {
    bar.set(titles: tabs.map { $0.title }, active: current, owner: self)
    window?.title = currentTab.map { "Retriever — " + $0.title } ?? "Retriever"
    for t in tabs { for p in t.panes { p.paint() } }
  }

  // ---- メニューとボタンの操作 ----
  @objc func splitRight() { if let p = currentTab?.active { split(p, vertical: true) } }
  @objc func splitDown() { if let p = currentTab?.active { split(p, vertical: false) } }
  @objc func closePane() { if let p = currentTab?.active { close(p) } }
  @objc func zoomPane() { if let p = currentTab?.active { toggleZoom(p) } }
  @objc func nextPane() { focusNext(1) }
  @objc func prevPane() { focusNext(-1) }
  @objc func reloadPane() { currentTab?.active?.reload() }
  @objc func openFolder() { if let p = currentTab?.active { pickFolder(for: p) } }
  @objc func showLauncher() { currentTab?.active?.launcher() }
  @objc func openTerminalAction() { openTerminal(beside: currentTab?.active) }
  // 設定の窓から：プロジェクトを新しいタブで開く・フォルダを選んで新しいタブで開く
  func openProjectInNewTab(_ root: String) { addTab([root]); selectTab(tabs.count - 1); window?.makeKeyAndOrderFront(nil); save() }
  func openFolderInNewTab() {
    window?.makeKeyAndOrderFront(nil)
    let t = addTab([nil]); selectTab(tabs.count - 1)
    if let p = t.panes.first { pickFolder(for: p) }
  }
  @objc func openBrowser() { currentTab?.active?.openBrowser() }
  @objc func toggleSide() { currentTab?.active?.web.evaluateJavaScript("typeof setSide === 'function' && setSide(!document.body.classList.contains('side-off'))") }
  @objc func openGuide() { currentTab?.active?.web.evaluateJavaScript("typeof openGuide === 'function' && openGuide()") }
  @objc func openPalette() {
    if let p = keyPane, p.isTerm { p.web.evaluateJavaScript("window.T && T.clear()"); return }
    currentTab?.active?.web.evaluateJavaScript("document.getElementById('cmdk-open')?.click()")
  }
  @objc func findInTerminal() { if let p = keyPane, p.isTerm { p.web.evaluateJavaScript("window.T && T.find()") } }
  @objc func selectTabMenu(_ sender: NSMenuItem) { selectTab(sender.tag) }

  // 面をクリックしたら、その面を選んでいる状態にする
  func clicked(_ e: NSEvent) {
    guard e.window === window, let t = currentTab else { return }
    for p in t.panes where p.window != nil && p.convert(p.bounds, to: nil).contains(e.locationInWindow) { if t.active !== p { focus(p) } }
  }

  // 開いていたタブと面のプロジェクトを覚える
  func save() {
    UserDefaults.standard.set(tabs.map { $0.layout }.filter { !$0.isEmpty }, forKey: "tabs")
    UserDefaults.standard.set(current, forKey: "tab")
  }
  func windowWillClose(_ notification: Notification) { save() }
}

// 中身を関数で持つメニューの項目
final class ClosureItem: NSMenuItem {
  let run: () -> Void
  init(title: String, _ run: @escaping () -> Void) { self.run = run; super.init(title: title, action: #selector(fire), keyEquivalent: ""); target = self }
  required init(coder: NSCoder) { fatalError() }
  @objc func fire() { run() }
}

// ---- アプリ ----
// ---- アプリ本体の自動の更新 ----
// サイト（スキル）の自動の更新と同じく、GitHub の最新のリリースを確かめる。起動して1分後と、そのあと6時間ごと。
// アプリより新しい版があれば、その版の中身を取ってきて、このパソコンで組み立て直し、「アプリケーション」フォルダのものを入れ替える。
// 入れ替えたあとは、開き直すかを聞く（作業中のタブを勝手に閉じないため）。自動の更新をオフにしていれば、メニューから選んだときだけ動く。
final class AppUpdater {
  static let shared = AppUpdater()
  let repo = ProcessInfo.processInfo.environment["RETRIEVER_REPO"] ?? "Shunny112/Retriever-terminal"
  private var busy = false
  private var installed: String?  // 入れ替え済みで、開き直すのを待っている版
  private var timer: Timer?

  var current: String {
    guard let u = Bundle.main.resourceURL?.appendingPathComponent("skill/VERSION"),
          let v = try? String(contentsOf: u, encoding: .utf8) else { return "0.0.0" }
    return v.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  static func newer(_ a: String, than b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) { let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0; if p != q { return p > q } }
    return false
  }
  // サイトと同じ好み（prefs.json の autoUpdate）に従う。書いていなければオン
  var autoOn: Bool {
    let home = ProcessInfo.processInfo.environment["DEV_STATUS_HOME"] ?? (NSHomeDirectory() + "/.dev-status")
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: home + "/prefs.json")),
          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return true }
    return (o["autoUpdate"] as? Bool) != false
  }
  // 「アプリケーション」フォルダに入っているものだけ入れ替える（作りかけのものや別の場所のものは触らない）
  var canInstall: Bool { Bundle.main.bundlePath == "/Applications/Retriever.app" && FileManager.default.isExecutableFile(atPath: "/usr/bin/swiftc") }

  func start() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { self.check(manual: false) }
    timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in self.check(manual: false) }
  }

  func check(manual: Bool) {
    if busy { if manual { say(localized("いま新しい版を入れています。終わったらお知らせします。", "An update is being installed. You will be told when it is done.")) }; return }
    if let v = installed { askRelaunch(v); return }
    if !manual && !autoOn { return }
    var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept"); req.timeoutInterval = 20
    URLSession.shared.dataTask(with: req) { data, _, err in
      let tag = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["tag_name"] as? String
      DispatchQueue.main.async {
        guard let tag else { if manual { self.say(localized("新しい版を確かめられませんでした。ネットにつながっているか確かめてください。", "Could not check for updates. Check your internet connection."), err?.localizedDescription ?? "") }; return }
        let ver = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard AppUpdater.newer(ver, than: self.current) else { if manual { self.say(localized("最新の版です（\(self.current)）。", "Retriever is up to date (\(self.current)).")) }; return }
        guard self.canInstall else {
          if manual { self.say(localized("新しい版（\(ver)）があります。", "Version \(ver) is available."), localized("ターミナルで、入れたときの1行（curl … get.sh | sh）をもう一度実行してください。", "Run the install line (curl … get.sh | sh) in Terminal again.")) }
          return
        }
        self.install(tag: tag, ver: ver, manual: manual)
      }
    }.resume()
  }

  private func install(tag: String, ver: String, manual: Bool) {
    busy = true
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", """
      set -e
      T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
      curl -fsSL "https://codeload.github.com/$REPO/tar.gz/refs/tags/$TAG" | tar -xz -C "$T"
      D=$(ls -d "$T"/*/ | head -1)
      [ "$(cat "$D/VERSION")" = "$VER" ]
      sh "$D/app/build.sh" --install
      """]
    var env = ProcessInfo.processInfo.environment
    env["REPO"] = repo; env["TAG"] = tag; env["VER"] = ver
    env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
    p.environment = env
    let log = Pipe(); p.standardOutput = log; p.standardError = log
    p.terminationHandler = { proc in
      let out = String(data: log.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
      DispatchQueue.main.async {
        self.busy = false
        if proc.terminationStatus == 0 { self.installed = ver; self.askRelaunch(ver) }
        else if manual { self.say(localized("新しい版（\(ver)）を入れられませんでした。", "Could not install version \(ver)."), String(out.suffix(600))) }
      }
    }
    do { try p.run() } catch { busy = false; if manual { say(localized("新しい版を入れられませんでした。", "Could not install the update."), error.localizedDescription) } }
  }

  private func askRelaunch(_ ver: String) {
    let a = NSAlert()
    a.messageText = localized("Retriever \(ver) を入れました", "Retriever \(ver) is installed")
    a.informativeText = localized("開き直すと新しい版になります。いま開いているタブと面は、開き直しても戻ります。", "Relaunch to use the new version. Your tabs and panes will be restored.")
    a.addButton(withTitle: localized("開き直す", "Relaunch")); a.addButton(withTitle: localized("あとで", "Later"))
    NSApp.activate(ignoringOtherApps: true)
    guard a.runModal() == .alertFirstButtonReturn else { return }
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "sleep 1; open /Applications/Retriever.app"]
    try? p.run()
    NSApp.terminate(nil)
  }

  private func say(_ title: String, _ detail: String = "") {
    let a = NSAlert(); a.messageText = title; a.informativeText = detail
    NSApp.activate(ignoringOtherApps: true); a.runModal()
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  var main: MainController!
  var monitor: Any?

  @objc func checkUpdates() { AppUpdater.shared.check(manual: true) }
  func applicationDidFinishLaunching(_ note: Notification) {
    let saved = (UserDefaults.standard.array(forKey: "tabs") as? [[String]] ?? [])
      .map { $0.filter { FileManager.default.fileExists(atPath: $0.hasPrefix("term:") ? String($0.dropFirst(5)) : $0) } }.filter { !$0.isEmpty }
    main = MainController(restore: saved, selected: UserDefaults.standard.integer(forKey: "tab"))
    buildMenu()
    AppUpdater.shared.start()
    main.showWindow(nil)
    main.placeLights()
    DispatchQueue.global(qos: .utility).async { TermFiles.cleanUp() }
    NSApp.activate(ignoringOtherApps: true)
    // 通知を「Retriever」の名前で出せるように、まだ聞いていなければ、通知の許可を一度だけ求める（許可は システム設定 → 通知 で変えられる）
    UNUserNotificationCenter.current().getNotificationSettings { st in
      if st.authorizationStatus == .notDetermined { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] e in self?.main.clicked(e); return e }
    // はじめて開いたときだけ、Dock に置いておくかを聞く
    if !UserDefaults.standard.bool(forKey: "dockAsked") && canPin && !inDock {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.askDock() }
    }
  }

  // ---- Dock ----
  // アプリケーションフォルダに入っているときだけ置ける（ダウンロードしたままの場所だと、あとで消えてしまうため）
  var canPin: Bool {
    let p = Bundle.main.bundlePath
    return p.hasPrefix("/Applications/") || p.hasPrefix(Backend.home.path + "/Applications/")
  }
  var inDock: Bool {
    let out = (try? Backend.shell("defaults read com.apple.dock persistent-apps", [])) ?? ""
    let name = Bundle.main.bundleURL.lastPathComponent
    return out.contains(name) || out.contains(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name)
  }
  func askDock() {
    UserDefaults.standard.set(true, forKey: "dockAsked")
    guard let w = main.window else { return }
    let a = NSAlert()
    a.messageText = localized("Retriever を Dock に置いておきますか？", "Keep Retriever in the Dock?")
    a.informativeText = localized("Dock に置くと、アプリを閉じたあとも Dock から開けます。追加すると、Dock が一瞬消えて戻ります。あとからでも「Retriever」メニューの「Dock に追加」で置けます。", "Open Retriever from the Dock even after quitting. The Dock will restart briefly. You can also choose Keep in Dock from the Retriever menu later.")
    a.addButton(withTitle: localized("Dock に追加", "Keep in Dock")); a.addButton(withTitle: localized("あとで", "Later"))
    a.beginSheetModal(for: w) { r in if r == .alertFirstButtonReturn { self.pinToDock() } }
  }
  @objc func pinToDockMenu() {
    if !canPin { return message(localized("アプリケーションフォルダに入れてから追加してください。", "Move Retriever to Applications first."), localized("Retriever.app を「アプリケーション」フォルダに移してから、もう一度選んでください。", "Move Retriever.app to the Applications folder and try again.")) }
    if inDock { return message(localized("もう Dock に入っています。", "Retriever is already in the Dock."), "") }
    pinToDock()
  }
  func pinToDock() {
    let url = Bundle.main.bundleURL.absoluteString
    let tile = "<dict><key>tile-data</key><dict><key>file-data</key><dict><key>_CFURLString</key><string>$0</string><key>_CFURLStringType</key><integer>15</integer></dict></dict></dict>"
    do { try Backend.shell("defaults write com.apple.dock persistent-apps -array-add \"\(tile)\" && killall Dock", [url]) }
    catch { message(localized("Dock に追加できませんでした。", "Could not add Retriever to the Dock."), localized("Dock の Retriever を右クリックして「オプション」→「Dock に追加」を選んでください。", "Right-click Retriever in the Dock and choose Options → Keep in Dock.")) }
  }
  func message(_ title: String, _ text: String) {
    let a = NSAlert(); a.messageText = title; a.informativeText = text
    if let w = main.window { a.beginSheetModal(for: w) } else { a.runModal() }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationWillTerminate(_ notification: Notification) {
    main?.save()
    for t in main?.tabs ?? [] { for p in t.panes { p.shell?.stop() } }
    for f in main?.floats ?? [] { f.pane.shell?.stop() }
    TermFiles.cleanUp()
  }

  func buildMenu() {
    let bar = NSMenu()
    let m = main!
    func item(_ menu: NSMenu, _ title: String, _ sel: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil, tag: Int = 0) {
      let i = NSMenuItem(title: title, action: sel, keyEquivalent: key); i.keyEquivalentModifierMask = mods; i.tag = tag; if let t = target { i.target = t }; menu.addItem(i)
    }
    let app = NSMenu()
    item(app, localized("Retriever について", "About Retriever"), #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "")
    item(app, localized("設定…", "Settings…"), #selector(MainController.openSettings), ",", target: m)
    item(app, localized("新しい版を確かめる…", "Check for Updates…"), #selector(checkUpdates), "", target: self)
    item(app, localized("Dock に追加", "Keep in Dock"), #selector(pinToDockMenu), "", target: self)
    app.addItem(.separator())
    item(app, localized("Retriever を隠す", "Hide Retriever"), #selector(NSApplication.hide(_:)), "h")
    item(app, localized("ほかを隠す", "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
    app.addItem(.separator())
    item(app, localized("Retriever を終了", "Quit Retriever"), #selector(NSApplication.terminate(_:)), "q")
    let file = NSMenu(title: localized("ファイル", "File"))
    item(file, localized("新しいタブ", "New Tab"), #selector(MainController.newTabAction), "t", target: m)
    item(file, localized("右に分ける", "Split Right"), #selector(MainController.splitRight), "d", target: m)
    item(file, localized("下に分ける", "Split Down"), #selector(MainController.splitDown), "d", [.command, .shift], target: m)
    item(file, localized("ターミナルを右に開く", "Open Terminal on the Right"), #selector(MainController.openTerminalAction), "j", target: m)
    file.addItem(.separator())
    item(file, localized("プロジェクトを選ぶ…", "Choose Project…"), #selector(MainController.showLauncher), "p", target: m)
    item(file, localized("フォルダを選んで開く…", "Open Folder…"), #selector(MainController.openFolder), "o", target: m)
    item(file, localized("ブラウザで開く", "Open in Browser"), #selector(MainController.openBrowser), "o", [.command, .shift], target: m)
    file.addItem(.separator())
    item(file, localized("面を閉じる", "Close Pane"), #selector(MainController.closePane), "w", target: m)
    item(file, localized("タブを閉じる", "Close Tab"), #selector(MainController.closeTabAction), "w", [.command, .shift], target: m)
    let edit = NSMenu(title: localized("編集", "Edit"))
    item(edit, localized("取り消す", "Undo"), Selector(("undo:")), "z")
    item(edit, localized("やり直す", "Redo"), Selector(("redo:")), "z", [.command, .shift])
    edit.addItem(.separator())
    item(edit, localized("カット", "Cut"), #selector(NSText.cut(_:)), "x")
    item(edit, localized("コピー", "Copy"), #selector(NSText.copy(_:)), "c")
    item(edit, localized("ペースト", "Paste"), #selector(NSText.paste(_:)), "v")
    item(edit, localized("すべてを選択", "Select All"), #selector(NSText.selectAll(_:)), "a")
    edit.addItem(.separator())
    item(edit, localized("ターミナルの中を探す…", "Find in Terminal…"), #selector(MainController.findInTerminal), "f", target: m)
    let view = NSMenu(title: localized("表示", "View"))
    item(view, localized("読み直す", "Reload"), #selector(MainController.reloadPane), "r", target: m)
    item(view, localized("探す", "Search"), #selector(MainController.openPalette), "k", target: m)
    item(view, localized("左の一覧をしまう・出す", "Toggle Sidebar"), #selector(MainController.toggleSide), "b", target: m)
    view.addItem(.separator())
    item(view, localized("次の面", "Next Pane"), #selector(MainController.nextPane), "]", target: m)
    item(view, localized("前の面", "Previous Pane"), #selector(MainController.prevPane), "[", target: m)
    item(view, localized("面を広げる／戻す", "Toggle Pane Zoom"), #selector(MainController.zoomPane), "\r", [.command, .shift], target: m)
    view.addItem(.separator())
    item(view, localized("次のタブ", "Next Tab"), #selector(MainController.nextTab), "]", [.command, .shift], target: m)
    item(view, localized("前のタブ", "Previous Tab"), #selector(MainController.prevTab), "[", [.command, .shift], target: m)
    view.addItem(.separator())
    let tr = NSMenuItem(title: localized("窓を透かす", "Translucent Window"), action: #selector(MainController.toggleTranslucent(_:)), keyEquivalent: "")
    tr.target = m; tr.state = Palette.translucent ? .on : .off; view.addItem(tr)
    item(view, localized("フルスクリーンにする", "Enter Full Screen"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
    let help = NSMenu(title: localized("ヘルプ", "Help"))
    item(help, localized("Retriever の使い方", "Retriever Guide"), #selector(MainController.openGuide), "?", target: m)
    let win = NSMenu(title: localized("ウインドウ", "Window"))
    item(win, localized("しまう", "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")
    item(win, localized("拡大／縮小", "Zoom"), #selector(NSWindow.performZoom(_:)), "")
    win.addItem(.separator())
    for i in 0..<9 { item(win, localized("タブ \(i + 1)", "Tab \(i + 1)"), #selector(MainController.selectTabMenu(_:)), "\(i + 1)", target: m, tag: i) }
    for (title, menu) in [("Retriever", app), (localized("ファイル", "File"), file), (localized("編集", "Edit"), edit), (localized("表示", "View"), view), (localized("ウインドウ", "Window"), win), (localized("ヘルプ", "Help"), help)] {
      let top = NSMenuItem(title: title, action: nil, keyEquivalent: ""); top.submenu = menu; bar.addItem(top)
    }
    NSApp.mainMenu = bar
    NSApp.helpMenu = help
  }
}

// 通知だけ出して終わるモード（サーバーが呼ぶ）: DevStatus --notify <題> <本文>
// 通知センターに「Retriever」の通知として出すため、アプリ自身が出す（osascript だと「スクリプトエディタ」の通知になってしまう）。
// 終わりの番号: 0=出した ／ 2=通知が許可されていない（ユーザーが切っている） ／ 1=出せなかった
if let i = CommandLine.arguments.firstIndex(of: "--notify"), CommandLine.arguments.count > i + 2 {
  let title = CommandLine.arguments[i + 1], body = CommandLine.arguments[i + 2]
  // 画面は出さない（Dock にも出ない）アプリとして動かし、通知を出したら終わる
  let nApp = NSApplication.shared
  nApp.setActivationPolicy(.accessory)
  let center = UNUserNotificationCenter.current()
  func finish(_ code: Int32) { DispatchQueue.main.async { exit(code) } }
  center.requestAuthorization(options: [.alert, .sound]) { ok, err in
    if let err = err { FileHandle.standardError.write(Data("requestAuthorization: \(err)\n".utf8)) }
    guard ok else { finish(err == nil ? 2 : 1); return }
    let c = UNMutableNotificationContent()
    c.title = title; c.body = body; c.sound = .default
    center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)) { e in
      if let e = e { FileHandle.standardError.write(Data("add: \(e)\n".utf8)) }
      // 通知センターに渡るまで、少し待ってから終わる
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { exit(e == nil ? 0 : 1) }
    }
  }
  DispatchQueue.main.asyncAfter(deadline: .now() + 8) { exit(1) }
  nApp.run()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
