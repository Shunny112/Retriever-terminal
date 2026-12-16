// Retriever（開発の現状）の Mac アプリ。
// 中身はこれまでと同じローカルのサイト（scripts/server.mjs）で、このアプリはそれを起動して自分のウィンドウに出すだけ。
// - 起動すると、最後に開いたプロジェクトのサーバーを起動して（動いていればそのまま）、ウィンドウに出す
// - スキルがまだ入っていなければ、アプリの中に入れてあるスキルを入れる（install.sh）
// - このパソコンの中（127.0.0.1）以外へのリンクは、いつものブラウザで開く
// - ウィンドウを閉じても、サーバーは裏で動き続ける（お知らせと自動の更新は続く）
import Cocoa
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate {
  var window: NSWindow!
  var web: WKWebView!
  let fm = FileManager.default
  var home: URL { fm.homeDirectoryForCurrentUser }
  var regDir: URL { home.appendingPathComponent(".dev-status") }
  var currentURL: URL?

  func applicationDidFinishLaunching(_ note: Notification) {
    buildMenu()
    let cfg = WKWebViewConfiguration()
    cfg.preferences.setValue(true, forKey: "developerExtrasEnabled")
    web = WKWebView(frame: .zero, configuration: cfg)
    web.navigationDelegate = self
    web.uiDelegate = self
    web.setValue(false, forKey: "drawsBackground")
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860),
                      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.title = "Retriever"
    window.minSize = NSSize(width: 720, height: 480)
    window.contentView = web
    window.center()
    window.setFrameAutosaveName("main")
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    message("起動しています…", "")
    DispatchQueue.global(qos: .userInitiated).async { self.boot(project: nil) }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  // ---- 起動 ----
  func boot(project: String?) {
    do {
      let skill = try ensureSkill()
      guard let proj = project ?? lastProject() else {
        DispatchQueue.main.async { self.chooseProject() }
        return
      }
      let out = try shell("sh \"$0\" \"$1\"", [skill.appendingPathComponent("scripts/start.sh").path, proj])
      let info = URL(fileURLWithPath: proj).appendingPathComponent(".dev-status/server.json")
      guard let data = try? Data(contentsOf: info),
            let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let s = j["url"] as? String, let url = URL(string: s) else {
        throw Failure("サイトを起動できませんでした。", out)
      }
      DispatchQueue.main.async {
        self.currentURL = url
        self.window.title = "Retriever — " + URL(fileURLWithPath: proj).lastPathComponent
        self.web.load(URLRequest(url: url))
      }
    } catch let f as Failure {
      DispatchQueue.main.async { self.message(f.title, f.detail) }
    } catch {
      DispatchQueue.main.async { self.message("起動できませんでした。", error.localizedDescription) }
    }
  }

  struct Failure: Error { let title: String; let detail: String; init(_ t: String, _ d: String) { title = t; detail = d } }

  // スキルの場所。無ければ、アプリに入れてあるスキルを入れる。
  func ensureSkill() throws -> URL {
    let cands = [".agents/skills/dev-status-site", ".claude/skills/dev-status-site"].map { home.appendingPathComponent($0) }
    if let s = cands.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("scripts/start.sh").path) }) {
      try needNode()
      return s
    }
    guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("skill"),
          fm.fileExists(atPath: bundled.appendingPathComponent("install.sh").path) else {
      throw Failure("スキルが見つかりません。", "スキルのフォルダで sh install.sh を実行してから、もう一度開いてください。")
    }
    try needNode()
    _ = try shell("sh \"$0\"", [bundled.appendingPathComponent("install.sh").path])
    guard let s = cands.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("scripts/start.sh").path) }) else {
      throw Failure("スキルを入れられませんでした。", "")
    }
    return s
  }

  func needNode() throws {
    if (try? shell("command -v node", [])) == nil {
      throw Failure("Node.js が入っていません。", "このアプリは Node.js（18 以上）を使います。https://nodejs.org/ から入れるか、Homebrew で brew install node を実行してから、もう一度開いてください。")
    }
  }

  // 最後に開いたプロジェクト（~/.dev-status/projects.json の lastOpenedAt がいちばん新しいもの）
  func lastProject() -> String? {
    guard let data = try? Data(contentsOf: regDir.appendingPathComponent("projects.json")),
          let j = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return nil }
    return j.filter { fm.fileExists(atPath: $0.key) }
      .max { ($0.value["lastOpenedAt"] as? String ?? "") < ($1.value["lastOpenedAt"] as? String ?? "") }?.key
  }

  func chooseProject() {
    message("プロジェクトを選んでください", "開発の様子を見たいプロジェクトのフォルダを選びます。")
    let p = NSOpenPanel()
    p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
    p.message = "開発の様子を見たいプロジェクトのフォルダを選んでください"
    p.prompt = "このフォルダを開く"
    p.beginSheetModal(for: window) { r in
      guard r == .OK, let u = p.url else { return }
      self.message("起動しています…", u.lastPathComponent)
      DispatchQueue.global(qos: .userInitiated).async { self.boot(project: u.path) }
    }
  }

  // ログインしたときと同じ環境（PATH など）で sh を動かす。Finder から開いたアプリは PATH が短く、node が見つからないため。
  // 引数は $0 $1 で渡し、文字列に埋め込まない。
  @discardableResult
  func shell(_ script: String, _ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-lc", script] + args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    try p.run(); p.waitUntilExit()
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    if p.terminationStatus != 0 { throw Failure("うまく動きませんでした。", out) }
    return out
  }

  // 読み込む前や、うまくいかなかったときの画面
  func message(_ title: String, _ detail: String) {
    func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
    let html = """
    <!doctype html><meta charset="utf-8"><style>
    :root { color-scheme: light dark; }
    body { margin:0; height:100vh; display:grid; place-items:center; font:14px -apple-system, "Hiragino Sans", sans-serif; background:Canvas; color:CanvasText; }
    div { max-width:520px; padding:24px; } h1 { font-size:18px; margin:0 0 8px; } p { opacity:.7; line-height:1.7; white-space:pre-wrap; margin:0; }
    </style><div><h1>\(esc(title))</h1><p>\(esc(detail))</p></div>
    """
    web.loadHTMLString(html, baseURL: nil)
  }

  // ---- リンクの扱い ----
  func isLocal(_ u: URL?) -> Bool {
    guard let u = u else { return false }
    if u.scheme == "about" || u.scheme == "data" || u.scheme == "blob" { return true }
    return (u.scheme == "http") && (u.host == "127.0.0.1" || u.host == "localhost")
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    if isLocal(action.request.url) || action.request.url == nil { return decisionHandler(.allow) }
    if let u = action.request.url, ["http", "https", "mailto"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
    decisionHandler(.cancel)
  }

  // 新しいタブで開くリンク（資料を「別のタブで開く」、本番や GitHub へのリンク）は、いつものブラウザで開く
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let u = action.request.url, ["http", "https"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
    return nil
  }

  func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
    let a = NSAlert(); a.messageText = message; a.addButton(withTitle: "OK")
    a.beginSheetModal(for: window) { _ in completionHandler() }
  }

  func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
    let a = NSAlert(); a.messageText = message; a.addButton(withTitle: "OK"); a.addButton(withTitle: "やめる")
    a.beginSheetModal(for: window) { r in completionHandler(r == .alertFirstButtonReturn) }
  }

  // サーバーが入れ替わって一瞬つながらなかったときは、少し待って読み直す
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    guard let u = currentURL else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.web.load(URLRequest(url: u)) }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    if let u = webView.url, isLocal(u), u.scheme == "http" { currentURL = URL(string: "\(u.scheme!)://\(u.host!):\(u.port ?? 80)/") }
    // ウィンドウの題に、プロジェクトの名前を出す（画面の中でプロジェクトを切り替えたときも変わる）
    webView.evaluateJavaScript("typeof CONFIG === 'object' && CONFIG.title ? CONFIG.title : ''") { r, _ in
      if let t = r as? String, !t.isEmpty { self.window.title = "Retriever — " + t }
    }
  }

  // ---- メニュー ----
  @objc func reload() { if let u = currentURL { web.load(URLRequest(url: u)) } else { web.reload() } }
  @objc func openInBrowser() { if let u = web.url ?? currentURL, isLocal(u) { NSWorkspace.shared.open(u) } }
  @objc func openOther() { chooseProject() }

  func buildMenu() {
    let main = NSMenu()
    func item(_ m: NSMenu, _ title: String, _ sel: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
      let i = NSMenuItem(title: title, action: sel, keyEquivalent: key); i.keyEquivalentModifierMask = mods; if let t = target { i.target = t }; m.addItem(i)
    }
    let app = NSMenu()
    item(app, "Retriever について", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "")
    app.addItem(.separator())
    item(app, "Retriever を隠す", #selector(NSApplication.hide(_:)), "h")
    item(app, "ほかを隠す", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
    app.addItem(.separator())
    item(app, "Retriever を終了", #selector(NSApplication.terminate(_:)), "q")
    let file = NSMenu(title: "ファイル")
    item(file, "ほかのプロジェクトのフォルダを開く…", #selector(openOther), "o", target: self)
    item(file, "ブラウザで開く", #selector(openInBrowser), "o", [.command, .shift], target: self)
    file.addItem(.separator())
    item(file, "ウィンドウを閉じる", #selector(NSWindow.performClose(_:)), "w")
    let edit = NSMenu(title: "編集")
    item(edit, "取り消す", Selector(("undo:")), "z")
    item(edit, "やり直す", Selector(("redo:")), "z", [.command, .shift])
    edit.addItem(.separator())
    item(edit, "カット", #selector(NSText.cut(_:)), "x")
    item(edit, "コピー", #selector(NSText.copy(_:)), "c")
    item(edit, "ペースト", #selector(NSText.paste(_:)), "v")
    item(edit, "すべてを選択", #selector(NSText.selectAll(_:)), "a")
    let view = NSMenu(title: "表示")
    item(view, "読み直す", #selector(reload), "r", target: self)
    item(view, "フルスクリーンにする", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
    let win = NSMenu(title: "ウインドウ")
    item(win, "しまう", #selector(NSWindow.performMiniaturize(_:)), "m")
    item(win, "拡大／縮小", #selector(NSWindow.performZoom(_:)), "")
    for (title, m) in [("Retriever", app), ("ファイル", file), ("編集", edit), ("表示", view), ("ウインドウ", win)] {
      let top = NSMenuItem(title: title, action: nil, keyEquivalent: ""); top.submenu = m; main.addItem(top)
    }
    NSApp.mainMenu = main
    NSApp.windowsMenu = win
  }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
