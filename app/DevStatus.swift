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
    if let installed = cands.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("scripts/start.sh").path) }) {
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

  // プロジェクトのサーバーを起動して（動いていればそのまま）、その URL を返す
  static func start(_ project: String) throws -> URL {
    let skill = try ensureSkill()
    let out = try shell("sh \"$0\" \"$1\"", [skill.appendingPathComponent("scripts/start.sh").path, project])
    let info = URL(fileURLWithPath: project).appendingPathComponent(".dev-status/server.json")
    guard let data = try? Data(contentsOf: info),
          let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let s = j["url"] as? String, let url = URL(string: s) else {
      throw Failure(localized("サイトを起動できませんでした。", "Could not start the dashboard."), out)
    }
    return url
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
  static var fontSize: Double { let v = UserDefaults.standard.double(forKey: "termFontSize"); return v > 0 ? v : 12.5 }
  static var optionMeta: Bool { UserDefaults.standard.bool(forKey: "termOptionMeta") }
  static var js: String { "window.T && T.prefs({ fontSize: \(fontSize), optionMeta: \(optionMeta) })" }
}

// ---- 設定の窓（⌘,）----
final class SettingsController: NSWindowController, NSWindowDelegate {
  weak var main: MainController?
  let translucent = NSButton(checkboxWithTitle: "", target: nil, action: nil)
  let fontPop = NSPopUpButton()
  let languagePop = NSPopUpButton()
  private var headings: [(NSTextField, () -> String)] = []
  let optMeta = NSButton(checkboxWithTitle: "", target: nil, action: nil)
  let themeBtn = NSButton(title: "", target: nil, action: nil)
  let noteBtn = NSButton(title: "", target: nil, action: nil)
  let verBtn = NSButton(title: "", target: nil, action: nil)
  let siteNote = NSTextField(wrappingLabelWithString: "")

  convenience init(main: MainController) {
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 10), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.title = localized("設定", "Settings"); w.appearance = NSAppearance(named: .darkAqua); w.isReleasedWhenClosed = false
    self.init(window: w)
    self.main = main; w.delegate = self
    func head(_ text: @autoclosure @escaping () -> String) -> NSTextField {
      let label = NSTextField(labelWithString: text())
      label.font = .systemFont(ofSize: 13, weight: .semibold)
      headings.append((label, text))
      return label
    }
    languagePop.addItems(withTitles: ["日本語", "English"])
    languagePop.target = self; languagePop.action = #selector(languageChanged)
    let languageRow = NSStackView(views: [head(localized("言語", "Language")), languagePop])
    languageRow.spacing = 8
    translucent.target = self; translucent.action = #selector(changed)
    optMeta.target = self; optMeta.action = #selector(changed)
    fontPop.target = self; fontPop.action = #selector(changed)
    fontPop.addItems(withTitles: TermPrefs.sizes.map { $0 == 12.5 ? localized("12.5（標準）", "12.5 (Default)") : String(format: "%g", $0) })
    let fontRow = NSStackView(views: [head(localized("文字の大きさ", "Font size")), fontPop]); fontRow.spacing = 8
    for (b, sel) in [(themeBtn, #selector(openTheme)), (noteBtn, #selector(openNote)), (verBtn, #selector(openVer))] { b.target = self; b.action = sel; b.bezelStyle = .rounded }
    let siteRow = NSStackView(views: [themeBtn, noteBtn, verBtn]); siteRow.spacing = 8
    siteNote.font = .systemFont(ofSize: 11.5); siteNote.textColor = .secondaryLabelColor
    let stack = NSStackView(views: [
      languageRow, head(localized("窓", "Window")), translucent,
      head(localized("ターミナル", "Terminal")), fontRow, optMeta,
      head(localized("サイト（すべてのプロジェクトで共通）", "Dashboard (all projects)")), siteRow, siteNote,
    ])
    stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
    stack.setCustomSpacing(18, after: translucent); stack.setCustomSpacing(18, after: optMeta)
    stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 22, right: 24)
    stack.translatesAutoresizingMaskIntoConstraints = false
    let root = NSView(); root.addSubview(stack); w.contentView = root
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: root.topAnchor), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: root.leadingAnchor), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      root.widthAnchor.constraint(equalToConstant: 480), siteNote.widthAnchor.constraint(equalToConstant: 432),
    ])
    refresh()
    w.center()
  }

  // いまの値を画面に出す。サイトのボタンは、サイトの面があるときだけ押せる。
  @objc func languageChanged() {
    main?.setLanguage(languagePop.indexOfSelectedItem == 1 ? "en" : "ja")
  }

  func refresh() {
    window?.title = localized("設定", "Settings")
    languagePop.selectItem(at: AppLanguage.code == "en" ? 1 : 0)
    for (label, text) in headings { label.stringValue = text() }
    if let index = TermPrefs.sizes.firstIndex(of: 12.5) { fontPop.item(at: index)?.title = localized("12.5（標準）", "12.5 (Default)") }
    translucent.title = localized("窓を透かす（後ろの壁紙をぼかして見せる。少し重くなります）", "Blur the background (may slow down the app)")
    optMeta.title = localized("Option キーを Meta キーとして使う（シェルで ⌥B・⌥F などを使うとき）", "Use Option as Meta for shell shortcuts such as ⌥B and ⌥F")
    themeBtn.title = localized("見た目と色…", "Appearance…")
    noteBtn.title = localized("お知らせ…", "Notifications…")
    verBtn.title = localized("新しい版・自動の更新…", "Updates…")
    translucent.state = Palette.translucent ? .on : .off
    optMeta.state = TermPrefs.optionMeta ? .on : .off
    fontPop.selectItem(at: TermPrefs.sizes.firstIndex(of: TermPrefs.fontSize) ?? 2)
    let ok = main?.sitePane() != nil
    for b in [themeBtn, noteBtn, verBtn] { b.isEnabled = ok }
    siteNote.stringValue = ok ? localized("見た目・お知らせ・自動の更新は、サイトの中の設定を開きます。どのプロジェクトで変えても、すべてに効きます。", "Appearance, notifications, and automatic updates open in the dashboard. Changes apply to all projects.") : localized("サイトの面がないので開けません。プロジェクトのサイトを開いてから選んでください。", "Open a project dashboard to access these settings.")
  }
  func windowDidBecomeKey(_ notification: Notification) { refresh() }

  @objc func changed() {
    UserDefaults.standard.set(TermPrefs.sizes[max(0, fontPop.indexOfSelectedItem)], forKey: "termFontSize")
    UserDefaults.standard.set(optMeta.state == .on, forKey: "termOptionMeta")
    if (translucent.state == .on) != Palette.translucent { main?.setTranslucent(translucent.state == .on) }
    main?.applyTermPrefs()
  }
  // サイトの中の設定の窓を、サイトの面で開く
  func runInSite(_ js: String) {
    guard let m = main, let p = m.sitePane() else { return refresh() }
    window?.close()
    m.window?.makeKeyAndOrderFront(nil); m.focus(p)
    p.web.evaluateJavaScript(js)
  }
  @objc func openTheme() { runInSite("typeof openTheme === 'function' && openTheme()") }
  @objc func openNote() { runInSite("typeof openNote === 'function' && openNote()") }
  @objc func openVer() { runInSite("typeof openVer === 'function' && (openVer(), typeof verLoad === 'function' && verLoad(true))") }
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
}

// ---- 面（ペイン）：見出し ＋ 画面 ----
final class Pane: NSView, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
  let web: PaneWeb
  // ターミナルの面のとき：シェルを動かしているフォルダと、シェル
  var termDir: String?
  var shell: Shell?
  var isTerm: Bool { termDir != nil }
  private var outBuf = Data(), outQueued = false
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
        let url = try Backend.start(project)
        DispatchQueue.main.async { self.baseURL = url; self.web.load(URLRequest(url: url)) }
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
    project = nil; baseURL = nil; setTitle(localized("新しいタブ", "New Tab"))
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
    web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    owner?.save()
  }

  func stopShell() {
    shell?.stop(); shell = nil
    termDir = nil; outBuf = Data(); outQueued = false
  }

  // シェルの出力は少しためてから、まとめて画面に送る（細かく送ると重くなるため）
  private func queueOutput(_ d: Data) {
    outBuf.append(d)
    if outQueued { return }
    outQueued = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { [weak self] in self?.flushOutput() }
  }
  private func flushOutput() {
    outQueued = false
    guard !outBuf.isEmpty else { return }
    let chunk = outBuf.prefix(262_144); outBuf.removeFirst(chunk.count)
    web.evaluateJavaScript("T.out('\(chunk.base64EncodedString())')")
    if !outBuf.isEmpty { outQueued = true; DispatchQueue.main.async { [weak self] in self?.flushOutput() } }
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
      self.flushOutput()
      self.web.evaluateJavaScript("T.exit(\(code))")
    }
    shell = s
  }

  func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
    guard m.frameInfo.isMainFrame, let body = m.body as? [String: Any], let t = body["t"] as? String ?? body["op"] as? String else { return }
    let url = m.frameInfo.request.url ?? web.url
    if m.name == "term" {
      // アプリに入っているターミナルの画面からだけ受け取る
      guard isTerm, let u = url, u.isFileURL, let page = Pane.termPage, u.standardizedFileURL.path == page.standardizedFileURL.path else { return }
      let cols = (body["cols"] as? NSNumber)?.intValue ?? 80, rows = (body["rows"] as? NSNumber)?.intValue ?? 24
      switch t {
      case "ready":
        web.evaluateJavaScript(TermPrefs.js)
        if let s = shell { s.resize(cols: cols, rows: rows) } else { startShell(cols: cols, rows: rows) }
      case "in": if let d = body["d"] as? String { shell?.write(Data(d.utf8)) }
      case "bin": if let d = body["d"] as? String { shell?.write(Data(d.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })) }
      case "size": shell?.resize(cols: cols, rows: rows)
      case "title": if let s = body["s"] as? String, let dir = termDir { setTitle(s.isEmpty ? localized("ターミナル — ", "Terminal — ") + URL(fileURLWithPath: dir).lastPathComponent : s) }
      case "link": if let s = body["u"] as? String, let u = URL(string: s), ["http", "https"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
      default: break
      }
    } else if m.name == "retriever" {
      // 手元のサイト（127.0.0.1）の「ターミナル」ボタンから。開く場所は、この面のプロジェクト。
      // そのプロジェクトの Retriever のサーバー（server.json のポート）の画面からだけ受け付ける。手元で動いているほかのサイトからは開かない。
      guard !isTerm, let u = url, u.scheme == "http", Pane.isLocal(u), Pane.isDashboard(u, project: project) else { return }
      if t == "terminal" { owner?.openTerminal(beside: self) }
      if t == "language", let code = body["language"] as? String { owner?.setLanguage(code) }
    }
  }

  // その URL が、そのプロジェクトで動いている Retriever のサーバーか（一度起動したプロジェクトで、ポートが server.json と同じ）
  static func isDashboard(_ u: URL, project: String?) -> Bool {
    guard let p = project, Backend.projects().contains(where: { $0.root == p }),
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
      IconButton("command", localized("なんでも探す（⌘K）", "Search Everything (⌘K)"), size: 13, box: 28, target: owner, action: #selector(MainController.openPalette)),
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
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(toggleTranslucent(_:)) { item.state = Palette.translucent ? .on : .off }
    return true
  }
  // ターミナルの面に、文字の大きさなどを当て直す
  func applyTermPrefs() {
    for t in tabs { for p in t.panes where p.isTerm { p.web.evaluateJavaScript(TermPrefs.js) } }
    for f in floats where f.pane.isTerm { f.pane.web.evaluateJavaScript(TermPrefs.js) }
  }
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
    settings?.refresh(); settings?.showWindow(nil); settings?.window?.makeKeyAndOrderFront(nil)
  }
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
  func windowDidBecomeKey(_ notification: Notification) { placeLights() }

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
  @objc func openBrowser() { currentTab?.active?.openBrowser() }
  @objc func toggleSide() { currentTab?.active?.web.evaluateJavaScript("typeof setSide === 'function' && setSide(!document.body.classList.contains('side-off'))") }
  @objc func openGuide() { currentTab?.active?.web.evaluateJavaScript("typeof openGuide === 'function' && openGuide()") }
  @objc func openPalette() { currentTab?.active?.web.evaluateJavaScript("document.getElementById('cmdk-open')?.click()") }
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
final class AppDelegate: NSObject, NSApplicationDelegate {
  var main: MainController!
  var monitor: Any?

  func applicationDidFinishLaunching(_ note: Notification) {
    let saved = (UserDefaults.standard.array(forKey: "tabs") as? [[String]] ?? [])
      .map { $0.filter { FileManager.default.fileExists(atPath: $0.hasPrefix("term:") ? String($0.dropFirst(5)) : $0) } }.filter { !$0.isEmpty }
    main = MainController(restore: saved, selected: UserDefaults.standard.integer(forKey: "tab"))
    buildMenu()
    main.showWindow(nil)
    main.placeLights()
    NSApp.activate(ignoringOtherApps: true)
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
    let view = NSMenu(title: localized("表示", "View"))
    item(view, localized("読み直す", "Reload"), #selector(MainController.reloadPane), "r", target: m)
    item(view, localized("なんでも探す", "Search Everything"), #selector(MainController.openPalette), "k", target: m)
    item(view, localized("左の一覧をしまう・出す", "Toggle Sidebar"), #selector(MainController.toggleSide), "s", [.command, .control], target: m)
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

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
