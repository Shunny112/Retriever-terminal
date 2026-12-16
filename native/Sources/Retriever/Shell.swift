// 外枠：上の帯のタブ・面（ペイン）の分割・浮かせた面。これまでのアプリ（DevStatus.swift）の外枠をそのまま使い、面の中身だけを SwiftUI の画面にした。
// - 灰色の窓の上に、丸い角の面をすき間をあけて並べる。選んでいない面は少し明るく沈ませる
// - 上の帯にタブを並べる（⌘T で新しいタブ、⌘1〜9・⇧⌘[ ⇧⌘] で移る、⇧⌘W で閉じる）
// - 1つのタブを左右・上下に分ける（⌘D・⇧⌘D、⌘[ ⌘] で面を移る、⇧⌘↩ で面を広げる、⌘W で面を閉じる）
// - 開いていたタブと面は、次に開いたときに戻す
import Cocoa
import SwiftUI
import RetrieverCore

// ---- 色 ----
@MainActor
enum Palette {
  static func c(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a) }
  static let strip = c(255, 255, 255, 0.075)  // タブの帯（窓の地より少し明るい）
  static let tabOn = c(255, 255, 255, 0.12)   // 選んでいるタブ
  static let tabHover = c(255, 255, 255, 0.045)
  static let tabLine = c(255, 255, 255, 0.13)  // 選んでいるタブのふち
  static let tabTop = c(255, 255, 255, 0.30)   // 選んでいるタブの上のふち
  static let tabText = c(208, 212, 222)
  static let pane = c(10, 12, 22, 0.42)       // 面（透かすとき）
  static let paneSolid = c(25, 29, 39)        // 面（通常）
  static let window = c(38, 44, 56)           // 窓の地（通常）
  // 窓を透かすか。表示メニューで切り替える。初めは透かさない。
  static var translucent: Bool { UserDefaults.standard.bool(forKey: "translucent") }
  /// 面の色。「背景」の色を選んでいれば、15% だけ混ぜる。
  static var paneColor: NSColor {
    let base = translucent ? pane : paneSolid
    guard let t = NSColor.hex(PrefsStore.shared.tintHex) else { return base }
    return base.mixed(with: t, 0.15)
  }
  static let paneLine = c(255, 255, 255, 0.07) // 面のふち
  static let veil = c(255, 255, 255, 0.035)   // 選んでいない面にかける薄い膜
  static let text = c(232, 231, 236)
  static let sub = c(172, 170, 178)
  static let faint = c(126, 124, 132)
  static let sep = c(255, 255, 255, 0.16)
  static let gap: CGFloat = 6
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
  init(_ symbol: String, _ tip: String, size: CGFloat = 11.5, box: CGFloat = 22, target: AnyObject?, action: Selector) {
    super.init(frame: .zero)
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    isBordered = false; imagePosition = .imageOnly; contentTintColor = normal
    toolTip = tip; self.target = target; self.action = action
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

@MainActor func appIcon(_ size: CGFloat) -> NSImage {
  let src = NSApp.applicationIconImage ?? NSImage()
  let img = NSImage(size: NSSize(width: size, height: size))
  img.lockFocus(); src.draw(in: NSRect(x: 0, y: 0, width: size, height: size)); img.unlockFocus()
  return img
}

// 中身を関数で持つメニューの項目
final class ClosureItem: NSMenuItem {
  let run: () -> Void
  init(title: String, _ run: @escaping () -> Void) { self.run = run; super.init(title: title, action: #selector(fire), keyEquivalent: ""); target = self }
  required init(coder: NSCoder) { fatalError() }
  @objc func fire() { run() }
}

// 浮かせた面を入れる小さな窓
final class FloatPanel: NSPanel, NSWindowDelegate {
  let pane: Pane
  weak var owner: MainController?
  var docking = false
  let blur = NSVisualEffectView()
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
    pane.frame = root.bounds.insetBy(dx: Palette.gap, dy: Palette.gap)
    pane.frame.size.height = root.bounds.height - 28 - Palette.gap
    pane.frame.origin.y = Palette.gap
    pane.autoresizingMask = [.width, .height]
    root.addSubview(pane)
    title = "Retriever — " + pane.title
    delegate = self
    applyLook()
  }
  func applyLook() {
    let on = Palette.translucent
    blur.isHidden = !on; isOpaque = !on
    backgroundColor = on ? .clear : Palette.window
    contentView?.layer?.backgroundColor = on ? nil : Palette.window.cgColor
    pane.paint()
  }
  func windowWillClose(_ notification: Notification) { owner?.floatClosed(self) }
}

// ---- 面（ペイン）：見出し ＋ 中身（SwiftUI）----
final class Pane: NSView {
  let host = NSHostingView(rootView: AnyView(EmptyView()))
  let titleLabel = NSTextField(labelWithString: "")
  let icon = NSImageView()
  let header = NSView()
  let veil = PassView()
  var buttons: [IconButton] = []
  var project: String?
  var model: ProjectModel?
  weak var owner: MainController?
  var active = false { didSet { paint() } }
  var title: String { titleLabel.stringValue }

  init(owner: MainController) {
    self.owner = owner
    super.init(frame: .zero)
    wantsLayer = true
    layer?.borderColor = Palette.paneLine.cgColor; layer?.borderWidth = 1
    layer?.cornerRadius = 10; layer?.cornerCurve = .continuous; layer?.masksToBounds = true
    veil.wantsLayer = true; veil.layer?.backgroundColor = Palette.veil.cgColor

    titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    icon.image = appIcon(14)
    buttons = [
      IconButton("rectangle.split.2x1", "右に分ける（⌘D）", target: self, action: #selector(splitRight)),
      IconButton("rectangle.split.1x2", "下に分ける（⇧⌘D）", target: self, action: #selector(splitDown)),
      IconButton("folder", "Finder で開く（⇧⌘O）", target: self, action: #selector(reveal)),
      IconButton("arrow.up.left.and.arrow.down.right", "この面を広げる（⇧⌘↩）", size: 10.5, target: self, action: #selector(zoomMe)),
      IconButton("xmark", "この面を閉じる（⌘W）", size: 10.5, target: self, action: #selector(closeMe)),
    ]
    let row = NSStackView(views: buttons); row.spacing = 2; row.orientation = .horizontal
    for v in [icon, titleLabel, row, header, host, veil] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
    addSubview(header); addSubview(host); addSubview(veil)
    header.addSubview(icon); header.addSubview(titleLabel); header.addSubview(row)
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: topAnchor), header.leadingAnchor.constraint(equalTo: leadingAnchor), header.trailingAnchor.constraint(equalTo: trailingAnchor),
      header.heightAnchor.constraint(equalToConstant: 30),
      host.topAnchor.constraint(equalTo: header.bottomAnchor), host.leadingAnchor.constraint(equalTo: leadingAnchor), host.trailingAnchor.constraint(equalTo: trailingAnchor), host.bottomAnchor.constraint(equalTo: bottomAnchor),
      veil.topAnchor.constraint(equalTo: topAnchor), veil.leadingAnchor.constraint(equalTo: leadingAnchor), veil.trailingAnchor.constraint(equalTo: trailingAnchor), veil.bottomAnchor.constraint(equalTo: bottomAnchor),
      icon.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 11), icon.centerYAnchor.constraint(equalTo: header.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 14), icon.heightAnchor.constraint(equalToConstant: 14),
      titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7), titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
      titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: row.leadingAnchor, constant: -8),
      row.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -7), row.centerYAnchor.constraint(equalTo: header.centerYAnchor),
    ])
    // 中身は小さくしても縮められるように（分けたときに窓が広がらないように）
    host.sizingOptions = []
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
  @objc func zoomMe() { owner?.toggleZoom(self) }
  @objc func reveal() { if let p = project { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) } }

  func setTitle(_ t: String) { titleLabel.stringValue = t; owner?.titlesChanged() }

  // ---- 開く ----
  func open(_ project: String?) {
    guard let project else { return launcher() }
    model?.close()
    self.project = project
    let m = ProjectModel(source: makeSource(root: project))
    m.actions = PaneActions(
      splitRight: { [weak self] in self?.splitRight() },
      splitDown: { [weak self] in self?.splitDown() },
      revealInFinder: { [weak self] in self?.reveal() },
      openProject: { [weak self] r in self?.open(r); self?.owner?.save() },
      isVisible: { [weak self] in
        guard let w = self?.window else { return false }
        return w.isVisible && w.occlusionState.contains(.visible)
      })
    model = m
    host.rootView = AnyView(ProjectView(m: m))
    setTitle(m.title)
    if ProcessInfo.processInfo.environment["RETRIEVER_DEBUG_SCREEN"] == nil { Home.touchProject(project, title: m.title) }
    owner?.save()
  }

  // プロジェクトの一覧（新しいタブ・新しい面で出す）
  func launcher() {
    model?.close(); model = nil
    project = nil; setTitle("新しいタブ")
    host.rootView = AnyView(LauncherView(open: { [weak self] r in self?.open(r) }, pick: { [weak self] in if let s = self { s.owner?.pickFolder(for: s) } }))
  }

  func message(_ title: String, _ detail: String) { host.rootView = AnyView(MessageView(title: title, detail: detail)) }

  func reload() { if let m = model { m.refresh() } else { launcher() } }

  func dispose() { model?.close(); model = nil; host.rootView = AnyView(EmptyView()) }

  // ---- 右クリック：面の操作 ----
  override func rightMouseDown(with event: NSEvent) {
    guard let o = owner else { return }
    o.focus(self)
    let menu = NSMenu()
    menu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "")
    menu.addItem(.separator())
    let floating = o.isFloating(self)
    if !floating {
      menu.addItem(ClosureItem(title: "右に分ける") { o.split(self, vertical: true) })
      menu.addItem(ClosureItem(title: "左に分ける") { o.split(self, vertical: true, before: true) })
      menu.addItem(ClosureItem(title: "下に分ける") { o.split(self, vertical: false) })
      menu.addItem(ClosureItem(title: "上に分ける") { o.split(self, vertical: false, before: true) })
    }
    menu.addItem(ClosureItem(title: floating ? "面を戻す" : "面を浮かせる") { o.float(self) })
    if !floating { menu.addItem(ClosureItem(title: o.tabOf(self)?.zoomed === self ? "面を元に戻す" : "面を広げる") { o.toggleZoom(self) }) }
    menu.addItem(.separator())
    menu.addItem(ClosureItem(title: "面を閉じる") { o.close(self) })
    menu.addItem(ClosureItem(title: "確かめる") { self.reload() })
    NSMenu.popUpContextMenu(menu, with: event, for: self)
  }
}

// ---- タブ：面の並び ----
@MainActor
final class Tab {
  let root = GapSplit()
  var panes: [Pane] = []
  var active: Pane?
  var zoomed: Pane?
  var zoomSlot: NSView?
  init() { root.isVertical = true; root.autoresizingMask = [.width, .height] }
  var title: String { active?.title.isEmpty == false ? active!.title : (panes.first?.title ?? "新しいタブ") }
  var layout: [String] { panes.compactMap { $0.project } }
}

// ---- 上の帯のタブ1つ ----
final class TabItem: NSView {
  let icon = NSImageView()
  let label = NSTextField(labelWithString: "")
  let more = IconButton("ellipsis", "このタブの操作", size: 12, box: 22, target: nil, action: #selector(TabItem.showMenu))
  let top = CALayer()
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
  static let lights: CGFloat = 84
  static let tabWidth: CGFloat = 240
  static let stripHeight: CGFloat = 34

  override var mouseDownCanMoveWindow: Bool { true }

  func setup(owner: MainController) {
    strip.wantsLayer = true; strip.layer?.backgroundColor = Palette.strip.cgColor
    strip.layer?.cornerRadius = 11; strip.layer?.cornerCurve = .continuous
    addSubview(strip)
    left = IconButton("square.on.square", "プロジェクトを選ぶ（⌘P）", size: 13, box: 28, target: owner, action: #selector(MainController.showLauncher))
    right = [
      IconButton("command", "なんでも探す（⌘K）", size: 13, box: 28, target: owner, action: #selector(MainController.openPalette)),
      IconButton("plus", "新しいタブ（⌘T）", size: 14, box: 28, target: owner, action: #selector(MainController.newTabAction)),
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
final class MainController: NSWindowController, NSWindowDelegate {
  let bar = TabBar()
  let area = NSView()
  let blur = NSVisualEffectView()
  /// 試すときに開いた並びは覚えない
  var keepLayout = true

  func applyLook() {
    let on = Palette.translucent
    blur.isHidden = !on
    window?.isOpaque = !on
    window?.backgroundColor = on ? .clear : Palette.window
    window?.contentView?.layer?.backgroundColor = on ? nil : Palette.window.cgColor
    for f in floats { f.applyLook() }
    for t in tabs { for p in t.panes { p.paint() } }
  }
  @objc func toggleTranslucent(_ sender: NSMenuItem) {
    UserDefaults.standard.set(!Palette.translucent, forKey: "translucent")
    sender.state = Palette.translucent ? .on : .off
    applyLook()
  }
  var tabs: [Tab] = []
  var current = 0
  var currentTab: Tab? { tabs.indices.contains(current) ? tabs[current] : nil }

  convenience init(restore: [[String?]], selected: Int, size: NSSize? = nil) {
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size ?? NSSize(width: 1360, height: 880)), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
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
    if restore.isEmpty { addTab([Home.projects().first?.root]) } else { for t in restore { addTab(t) } }
    selectTab(min(max(selected, 0), tabs.count - 1))
    if size == nil {
      w.setFrameAutosaveName("retriever-main")
      if !w.setFrameUsingName("retriever-main") { w.center() }
    } else { w.center() }
    placeLights()
    applyLook()
    NotificationCenter.default.addObserver(forName: .prefsChanged, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.applyLook() } }
  }

  // 左上の3つの丸を、上の帯の高さのまん中に置く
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
    t.root.removeFromSuperview(); t.zoomed?.removeFromSuperview()
    for p in t.panes { p.dispose() }
    selectTabForce(i < current ? current - 1 : min(current, tabs.count - 1))
    save()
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
    func add(_ t: String, _ f: @escaping () -> Void) { m.addItem(ClosureItem(title: t, f)) }
    add("確かめる") { [weak self] in self?.selectTab(i); self?.currentTab?.active?.reload() }
    add("Finder で開く") { [weak self] in self?.selectTab(i); self?.currentTab?.active?.reveal() }
    m.addItem(.separator())
    add("右に分ける") { [weak self] in self?.selectTab(i); self?.splitRight() }
    add("下に分ける") { [weak self] in self?.selectTab(i); self?.splitDown() }
    m.addItem(.separator())
    add("タブを閉じる") { [weak self] in self?.closeTab(i) }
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
  @discardableResult
  func split(_ pane: Pane, vertical: Bool, before: Bool = false, project: String? = nil) -> Pane? {
    guard let t = tabOf(pane) else { return nil }
    if t.zoomed != nil { toggleZoom(t.zoomed!) }
    guard let parent = pane.superview as? NSSplitView else { return nil }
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
    return newPane
  }

  // 面を閉じる。最後の1つならタブを閉じる。
  func close(_ pane: Pane) {
    if let f = floats.first(where: { $0.pane === pane }) { f.close(); return }
    guard let t = tabOf(pane), let ti = tabs.firstIndex(where: { $0 === t }) else { return }
    if t.panes.count == 1 { closeTab(ti); return }
    detach(pane, from: t)
    pane.dispose()
    save()
  }

  // 面をタブから外す（閉じる・浮かせるのどちらでも使う）
  func detach(_ pane: Pane, from t: Tab) {
    if t.zoomed === pane { toggleZoom(pane) }
    let parent = pane.superview as? NSSplitView
    t.panes.removeAll { $0 === pane }
    pane.removeFromSuperview()
    if let s = parent, s !== t.root, s.arrangedSubviews.count == 1, let only = s.arrangedSubviews.first, let pp = s.superview as? NSSplitView, let i = pp.arrangedSubviews.firstIndex(of: s) {
      only.removeFromSuperview(); s.removeFromSuperview(); pp.insertArrangedSubview(only, at: i)
    }
    DispatchQueue.main.async { self.equalizeAll(t.root) }
    if t === currentTab { focus(t.panes.first) } else { t.active = t.panes.first }
  }

  // ---- 浮かせた面 ----
  var floats: [FloatPanel] = []
  func isFloating(_ p: Pane) -> Bool { floats.contains { $0.pane === p } }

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
    f.makeFirstResponder(pane.host)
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
    if !f.docking { f.pane.removeFromSuperview(); f.pane.dispose() }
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
    guard let p, let t = tabOf(p) else { return }
    t.active = p
    for q in t.panes { q.active = (q === p) }
    // 面の中の入力欄で書いている最中なら、そのままにする
    let fr = window?.firstResponder as? NSView
    if fr == nil || !fr!.isDescendant(of: p) { window?.makeFirstResponder(p.host) }
    titlesChanged()
  }

  func focusNext(_ d: Int) {
    guard let t = currentTab, let a = t.active, t.panes.count > 1, t.zoomed == nil else { return }
    let ordered = t.panes.sorted { let fa = $0.convert($0.bounds, to: nil), fb = $1.convert($1.bounds, to: nil); return fa.minX != fb.minX ? fa.minX < fb.minX : fa.maxY > fb.maxY }
    let j = ordered.firstIndex { $0 === a } ?? 0
    focus(ordered[(j + d + ordered.count) % ordered.count])
  }

  func pickFolder(for pane: Pane) {
    guard let w = window else { return }
    let p = NSOpenPanel()
    p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
    p.message = "開発の様子を見たいプロジェクトのフォルダを選んでください"; p.prompt = "このフォルダを開く"
    p.beginSheetModal(for: w) { r in if r == .OK, let u = p.url { pane.open(u.path) } }
  }

  func titlesChanged() {
    bar.set(titles: tabs.map { $0.title }, active: current, owner: self)
    window?.title = currentTab.map { "Retriever — " + $0.title } ?? "Retriever"
    for t in tabs { for p in t.panes { p.paint() } }
  }

  /// いま操作の向く面（浮かせた面が前にあれば、そちら）
  var activePane: Pane? {
    if let f = NSApp.keyWindow as? FloatPanel { return f.pane }
    if NSApp.keyWindow === window { return currentTab?.active }
    return nil
  }

  // ---- メニューとボタンの操作 ----
  @objc func splitRight() { if let p = currentTab?.active { split(p, vertical: true) } }
  @objc func splitDown() { if let p = currentTab?.active { split(p, vertical: false) } }
  @objc func closePane() { if let p = activePane ?? currentTab?.active { close(p) } }
  @objc func zoomPane() { if let p = currentTab?.active { toggleZoom(p) } }
  @objc func nextPane() { focusNext(1) }
  @objc func prevPane() { focusNext(-1) }
  @objc func reloadPane() { (activePane ?? currentTab?.active)?.reload() }
  @objc func openFolder() { if let p = currentTab?.active { pickFolder(for: p) } }
  @objc func showLauncher() { currentTab?.active?.launcher() }
  @objc func revealPane() { (activePane ?? currentTab?.active)?.reveal() }
  @objc func openPalette() { if let m = (activePane ?? currentTab?.active)?.model { m.paletteOpen.toggle() } }
  @objc func selectTabMenu(_ sender: NSMenuItem) { selectTab(sender.tag) }

  // 面をクリックしたら、その面を選んでいる状態にする
  func clicked(_ e: NSEvent) {
    guard e.window === window, let t = currentTab else { return }
    for p in t.panes where p.window != nil && p.convert(p.bounds, to: nil).contains(e.locationInWindow) { if t.active !== p { focus(p) } }
  }

  // 開いていたタブと面のプロジェクトを覚える
  func save() {
    guard keepLayout else { return }
    UserDefaults.standard.set(tabs.map { $0.layout }.filter { !$0.isEmpty }, forKey: "tabs")
    UserDefaults.standard.set(current, forKey: "tab")
  }
  func windowWillClose(_ notification: Notification) {
    save()
    for t in tabs { for p in t.panes { p.dispose() } }
  }
}
