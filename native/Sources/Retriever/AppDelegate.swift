// アプリ：メニュー・キー・Dock・通知の準備。
// 試すとき（スクリーンショットなど）は、次の環境変数で開き方を決められる。並びは覚えない。
//   RETRIEVER_DEBUG_ROOT=プロジェクトの場所   RETRIEVER_DEBUG_PANES=面の数（1〜4）
//   RETRIEVER_DEBUG_SCREEN=overview|local|sites|github|docs|memo|palette|notify|colors|launcher|guide
//   RETRIEVER_DEBUG_DOC=資料（Doc.f）   RETRIEVER_DEBUG_SIZE=1360x880
import Cocoa
import RetrieverCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  var main: MainController!
  var monitors: [Any] = []
  let env = ProcessInfo.processInfo.environment

  func applicationDidFinishLaunching(_ note: Notification) {
    Notifier.shared.setup()
    if let screen = env["RETRIEVER_DEBUG_SCREEN"] { debugLaunch(screen) } else {
      let saved = (UserDefaults.standard.array(forKey: "tabs") as? [[String]] ?? [])
        .map { $0.filter { FileManager.default.fileExists(atPath: $0) } }.filter { !$0.isEmpty }
      main = MainController(restore: saved.map { $0.map { Optional($0) } }, selected: UserDefaults.standard.integer(forKey: "tab"))
    }
    buildMenu()
    main.showWindow(nil)
    main.placeLights()
    NSApp.activate(ignoringOtherApps: true)
    monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] e in self?.main.clicked(e); return e } as Any)
    monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] e in self?.key(e) == true ? nil : e } as Any)
    // ほかのアプリ（ブラウザ版）が好みを変えたかもしれないので、前に来たときに読み直す
    NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { PrefsStore.shared.reload() } }
    if env["RETRIEVER_DEBUG_SCREEN"] == nil && !UserDefaults.standard.bool(forKey: "dockAsked") && canPin && !inDock {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.askDock() }
    }
  }

  /// 1〜6・J・K・/ を、いま選んでいる面に渡す（入力欄で書いているときは渡さない）。⌃⌘S は左の一覧をしまう・出す
  func key(_ e: NSEvent) -> Bool {
    if e.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command, .control], e.charactersIgnoringModifiers?.lowercased() == "s",
       let m = main.activePane?.model { m.sidebar.toggle(); return true }
    if !e.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
    guard let w = NSApp.keyWindow, !(w.firstResponder is NSTextView), let m = main.activePane?.model else { return false }
    guard let ch = e.charactersIgnoringModifiers, !ch.isEmpty else { return false }
    if e.keyCode == 53, m.paletteOpen { m.paletteOpen = false; return true }   // Esc
    return m.key(ch)
  }

  // ---- 試すときの開き方 ----
  func debugLaunch(_ screen: String) {
    var root = env["RETRIEVER_DEBUG_ROOT"]
    if root == nil, let d = env["RETRIEVER_FIXTURES"], let data = try? Data(contentsOf: URL(fileURLWithPath: d).appendingPathComponent("config.json")),
       let c = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { root = c["root"] as? String }
    let n = max(1, min(4, Int(env["RETRIEVER_DEBUG_PANES"] ?? "1") ?? 1))
    var size: NSSize?
    if let s = env["RETRIEVER_DEBUG_SIZE"]?.split(separator: "x"), s.count == 2, let w = Double(s[0]), let h = Double(s[1]) { size = NSSize(width: w, height: h) }
    main = MainController(restore: [[screen == "launcher" ? nil : root]], selected: 0, size: size)
    main.keepLayout = false
    if let first = main.currentTab?.active {
      var last = first
      for i in 1..<n { if let p = main.split(last, vertical: i % 2 == 1, project: root) { last = p } }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
      for p in self.main.currentTab?.panes ?? [] {
        guard let m = p.model else { continue }
        if let f = self.env["RETRIEVER_DEBUG_DOC"] { m.openDoc(f) }
        if let s = Screen(rawValue: screen) { m.show(s) }
      }
      let m = self.main.currentTab?.active?.model
      switch screen {
      case "palette": m?.paletteOpen = true
      case "notify": m?.notifyOpen = true
      case "colors": m?.colorsOpen = true
      case "guide": GuideWindow.show()
      default: break
      }
    }
  }

  // ---- Dock ----
  // アプリケーションフォルダに入っているときだけ置ける
  var canPin: Bool {
    let p = Bundle.main.bundlePath
    return p.hasPrefix("/Applications/") || p.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/Applications/")
  }
  func shell(_ script: String, _ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-lc", script] + args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    try p.run(); p.waitUntilExit()
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    if p.terminationStatus != 0 { throw NSError(domain: "shell", code: Int(p.terminationStatus)) }
    return out
  }
  var inDock: Bool {
    let out = (try? shell("defaults read com.apple.dock persistent-apps", [])) ?? ""
    let name = Bundle.main.bundleURL.lastPathComponent
    return out.contains(name) || out.contains(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name)
  }
  func askDock() {
    UserDefaults.standard.set(true, forKey: "dockAsked")
    guard let w = main.window else { return }
    let a = NSAlert()
    a.messageText = "Retriever を Dock に置いておきますか？"
    a.informativeText = "Dock に置くと、アプリを閉じたあとも Dock から開けます。追加すると、Dock が一瞬消えて戻ります。あとからでも「Retriever」メニューの「Dock に追加」で置けます。"
    a.addButton(withTitle: "Dock に追加"); a.addButton(withTitle: "あとで")
    a.beginSheetModal(for: w) { r in if r == .alertFirstButtonReturn { self.pinToDock() } }
  }
  @objc func pinToDockMenu() {
    if !canPin { return message("アプリケーションフォルダに入れてから追加してください。", "Retriever を「アプリケーション」フォルダに移してから、もう一度選んでください。") }
    if inDock { return message("もう Dock に入っています。", "") }
    pinToDock()
  }
  func pinToDock() {
    let url = Bundle.main.bundleURL.absoluteString
    let tile = "<dict><key>tile-data</key><dict><key>file-data</key><dict><key>_CFURLString</key><string>$0</string><key>_CFURLStringType</key><integer>15</integer></dict></dict></dict>"
    do { _ = try shell("defaults write com.apple.dock persistent-apps -array-add \"\(tile)\" && killall Dock", [url]) }
    catch { message("Dock に追加できませんでした。", "Dock の Retriever を右クリックして「オプション」→「Dock に追加」を選んでください。") }
  }
  func message(_ title: String, _ text: String) {
    let a = NSAlert(); a.messageText = title; a.informativeText = text
    if let w = main.window { a.beginSheetModal(for: w) } else { a.runModal() }
  }

  @objc func showGuide() { GuideWindow.show() }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationWillTerminate(_ notification: Notification) { main?.save() }

  func buildMenu() {
    let bar = NSMenu()
    let m = main!
    func item(_ menu: NSMenu, _ title: String, _ sel: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil, tag: Int = 0) {
      let i = NSMenuItem(title: title, action: sel, keyEquivalent: key); i.keyEquivalentModifierMask = mods; i.tag = tag; if let t = target { i.target = t }; menu.addItem(i)
    }
    let app = NSMenu()
    item(app, "Retriever について", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "")
    item(app, "Dock に追加", #selector(pinToDockMenu), "", target: self)
    app.addItem(.separator())
    item(app, "Retriever を隠す", #selector(NSApplication.hide(_:)), "h")
    item(app, "ほかを隠す", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
    app.addItem(.separator())
    item(app, "Retriever を終了", #selector(NSApplication.terminate(_:)), "q")
    let file = NSMenu(title: "ファイル")
    item(file, "新しいタブ", #selector(MainController.newTabAction), "t", target: m)
    item(file, "右に分ける", #selector(MainController.splitRight), "d", target: m)
    item(file, "下に分ける", #selector(MainController.splitDown), "d", [.command, .shift], target: m)
    file.addItem(.separator())
    item(file, "プロジェクトを選ぶ…", #selector(MainController.showLauncher), "p", target: m)
    item(file, "フォルダを選んで開く…", #selector(MainController.openFolder), "o", target: m)
    item(file, "Finder で開く", #selector(MainController.revealPane), "o", [.command, .shift], target: m)
    file.addItem(.separator())
    item(file, "面を閉じる", #selector(MainController.closePane), "w", target: m)
    item(file, "タブを閉じる", #selector(MainController.closeTabAction), "w", [.command, .shift], target: m)
    let edit = NSMenu(title: "編集")
    item(edit, "取り消す", Selector(("undo:")), "z")
    item(edit, "やり直す", Selector(("redo:")), "z", [.command, .shift])
    edit.addItem(.separator())
    item(edit, "カット", #selector(NSText.cut(_:)), "x")
    item(edit, "コピー", #selector(NSText.copy(_:)), "c")
    item(edit, "ペースト", #selector(NSText.paste(_:)), "v")
    item(edit, "すべてを選択", #selector(NSText.selectAll(_:)), "a")
    let view = NSMenu(title: "表示")
    item(view, "確かめる", #selector(MainController.reloadPane), "r", target: m)
    item(view, "探す", #selector(MainController.openPalette), "k", target: m)
    view.addItem(.separator())
    item(view, "次の面", #selector(MainController.nextPane), "]", target: m)
    item(view, "前の面", #selector(MainController.prevPane), "[", target: m)
    item(view, "面を広げる／戻す", #selector(MainController.zoomPane), "\r", [.command, .shift], target: m)
    view.addItem(.separator())
    item(view, "次のタブ", #selector(MainController.nextTab), "]", [.command, .shift], target: m)
    item(view, "前のタブ", #selector(MainController.prevTab), "[", [.command, .shift], target: m)
    view.addItem(.separator())
    let tr = NSMenuItem(title: "窓を透かす", action: #selector(MainController.toggleTranslucent(_:)), keyEquivalent: "")
    tr.target = m; tr.state = Palette.translucent ? .on : .off; view.addItem(tr)
    item(view, "フルスクリーンにする", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
    let win = NSMenu(title: "ウインドウ")
    item(win, "しまう", #selector(NSWindow.performMiniaturize(_:)), "m")
    item(win, "拡大／縮小", #selector(NSWindow.performZoom(_:)), "")
    win.addItem(.separator())
    for i in 0..<9 { item(win, "タブ \(i + 1)", #selector(MainController.selectTabMenu(_:)), "\(i + 1)", target: m, tag: i) }
    let help = NSMenu(title: "ヘルプ")
    item(help, "Retriever の使い方", #selector(showGuide), "?", target: self)
    for (title, menu) in [("Retriever", app), ("ファイル", file), ("編集", edit), ("表示", view), ("ウインドウ", win), ("ヘルプ", help)] {
      let top = NSMenuItem(title: title, action: nil, keyEquivalent: ""); top.submenu = menu; bar.addItem(top)
    }
    NSApp.mainMenu = bar
    NSApp.helpMenu = help
  }
}
