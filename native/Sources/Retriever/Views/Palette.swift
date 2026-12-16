// ⌘K の窓（画面・資料・プロジェクト・操作を探す）と、お知らせ・色の設定の窓。
import SwiftUI
import AppKit
import RetrieverCore

struct PaletteItem: Identifiable {
  let sec: String
  let t: String
  var s = ""
  var r = ""
  let run: () -> Void
  var id: String { sec + "|" + t + "|" + s }
}

struct CommandPalette: View {
  let m: ProjectModel
  @State private var q = ""
  @State private var sel = 0
  @State private var projects: [ProjectEntry] = Home.projects()

  var items: [PaletteItem] {
    var it: [PaletteItem] = []
    let q = q.trimmingCharacters(in: .whitespaces).lowercased()
    for (i, s) in Screen.allCases.enumerated() where m.visible(s) { it.append(PaletteItem(sec: "画面", t: s.label, r: "\(i + 1)") { m.show(s) }) }
    for (i, p) in m.pins.enumerated() { it.append(PaletteItem(sec: "必須の資料", t: p.title, s: p.name, r: "資料 \(i + 1)") { m.openDoc(p.f) }) }
    if !q.isEmpty { for d in m.docs where !d.old || m.showOld { it.append(PaletteItem(sec: "資料", t: d.title, s: d.f, r: d.cat) { m.openDoc(d.f) }) } }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    for p in projects where p.root != m.root {
      it.append(PaletteItem(sec: "プロジェクト", t: p.title, s: p.root.replacingOccurrences(of: home, with: "~"), r: "この面で開く") { m.actions.openProject(p.root) })
    }
    it.append(PaletteItem(sec: "操作", t: "今すぐ確かめる", r: "git・本番・GitHub") { m.refresh() })
    it.append(PaletteItem(sec: "操作", t: m.sidebar ? "左の一覧を閉じる" : "左の一覧を出す", r: "⌃⌘S") { m.sidebar.toggle() })
    it.append(PaletteItem(sec: "操作", t: "色と文字を変える", r: "色・背景・文字") { m.colorsOpen = true })
    it.append(PaletteItem(sec: "操作", t: "お知らせの設定") { m.notifyOpen = true })
    it.append(PaletteItem(sec: "操作", t: "メモを書く", r: "6") { m.show(.memo); m.memoFocus += 1 })
    it.append(PaletteItem(sec: "操作", t: "右に分ける", r: "⌘D") { m.actions.splitRight() })
    it.append(PaletteItem(sec: "操作", t: "下に分ける", r: "⇧⌘D") { m.actions.splitDown() })
    it.append(PaletteItem(sec: "操作", t: "Finder で開く", r: "⇧⌘O") { m.actions.revealInFinder() })
    it.append(PaletteItem(sec: "操作", t: "使い方を見る", r: "⌘?") { GuideWindow.show() })
    if q.isEmpty { return it }
    return Array(it.filter { ($0.t + " " + $0.s + " " + $0.sec).lowercased().contains(q) }.prefix(80))
  }

  func close() { m.paletteOpen = false }
  func run(_ x: PaletteItem?) { guard let x else { return }; close(); DispatchQueue.main.async { x.run() } }

  var body: some View {
    let list = items
    ZStack(alignment: .top) {
      Color.black.opacity(0.45).contentShape(Rectangle()).onTapGesture { close() }
      VStack(spacing: 0) {
        KeyField(text: $q, placeholder: "画面・資料・プロジェクト・操作を探す…", size: 15, focusOnAppear: true) { k in
          switch k {
          case .up: sel = max(0, sel - 1)
          case .down: sel = min(list.count - 1, sel + 1)
          case .enter: run(list[safe: sel])
          case .escape: close()
          }
          return true
        }
        .frame(height: 26).padding(.horizontal, 16).padding(.vertical, 12)
        Hairline()
        ScrollViewReader { r in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              if list.isEmpty { Text("「\(q)」に当たるものはありません。").foregroundStyle(UI.sub).padding(14) }
              ForEach(Array(list.enumerated()), id: \.element.id) { i, x in
                if i == 0 || list[i - 1].sec != x.sec {
                  Text(x.sec).font(UI.tiny.weight(.semibold)).foregroundStyle(UI.faint).padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
                }
                HStack(spacing: 10) {
                  (Text(x.t) + Text(x.s.isEmpty ? "" : "  " + x.s).foregroundStyle(UI.faint).font(UI.mono(12))).lineLimit(1)
                  Spacer(minLength: 8)
                  Text(x.r).font(UI.small).foregroundStyle(UI.faint).lineLimit(1)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(i == sel ? UI.sel : .clear))
                .contentShape(Rectangle())
                .onHover { if $0 { sel = i } }
                .onTapGesture { run(x) }
                .id(i)
              }
            }
            .padding(6)
          }
          .onChange(of: sel) { r.scrollTo(sel) }
        }
        Hairline()
        HStack {
          Text("↑↓ 選ぶ"); Spacer(); Text("⏎ 開く　esc 閉じる")
        }
        .font(UI.small).foregroundStyle(UI.faint).padding(.horizontal, 12).padding(.vertical, 7)
      }
      .frame(maxWidth: 600, maxHeight: 460)
      .background(RoundedRectangle(cornerRadius: 10).fill(UI.glass))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(UI.line2, lineWidth: 1))
      .padding(.horizontal, 16).padding(.top, 56)
    }
    .font(UI.body).foregroundStyle(UI.text)
    .onChange(of: q) { sel = 0 }
  }
}

// ---- お知らせの設定 ----
struct NotifySettings: View {
  @State private var status: String = ""
  var body: some View {
    let p = PrefsStore.shared.notify
    VStack(alignment: .leading, spacing: 2) {
      Text("お知らせ").font(UI.tiny.weight(.semibold)).foregroundStyle(UI.faint).padding(.horizontal, 8).padding(.bottom, 4)
      Check(title: "お知らせを受け取る", on: p.on) {
        let on = !p.on
        PrefsStore.shared.setNotify { $0.on = on }
        if on { Notifier.shared.ask { ok in status = ok ? "" : "Mac でお知らせが止められています。システム設定 → 通知 で Retriever を許可してください。" } }
      }
      Group {
        Check(title: "AI（Claude Code・Codex）の作業が終わったとき", on: p.ai, disabled: !p.on) { PrefsStore.shared.setNotify { $0.ai.toggle() } }
        Check(title: "本番が応答しなくなった・戻った・版が変わったとき", on: p.sites, disabled: !p.on) { PrefsStore.shared.setNotify { $0.sites.toggle() } }
        Check(title: "PR が出た・マージされた・既定ブランチが進んだとき", on: p.github, disabled: !p.on) { PrefsStore.shared.setNotify { $0.github.toggle() } }
        Check(title: "手元で新しいコミットができた・ブランチが変わったとき", on: p.local, disabled: !p.on) { PrefsStore.shared.setNotify { $0.local.toggle() } }
        Check(title: "資料が直されたとき", on: p.docs, disabled: !p.on) { PrefsStore.shared.setNotify { $0.docs.toggle() } }
      }
      .padding(.leading, 12)
      Text(status.isEmpty ? (Notifier.shared.available ? "このプロジェクトを見ていないときに、Mac の通知に出します。" : "アプリとして開いたときだけ出せます。") : status)
        .font(UI.mono(12)).foregroundStyle(status.isEmpty ? UI.sub : UI.red)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8).padding(.vertical, 6)
      Hairline()
      HStack { PlainButton(title: "試しに1件出す") { Notifier.shared.test() }; Spacer() }.padding(.top, 6)
    }
    .font(UI.body).foregroundStyle(UI.text)
    .padding(10)
    .frame(width: 440)
    .onAppear {
      Notifier.shared.refreshStatus { st in if st == .denied && p.on { status = "Mac でお知らせが止められています。システム設定 → 通知 で Retriever を許可してください。" } }
    }
  }
}

// ---- 色と文字 ----
struct ColorSettings: View {
  var body: some View {
    let ps = PrefsStore.shared
    VStack(alignment: .leading, spacing: 6) {
      head("色", "選んでいる所や印の色")
      HStack(spacing: 7) {
        ForEach(accentChoices, id: \.1) { n, c in Swatch(color: Color(hex: c)!, on: ps.accentHex == c, help: n) { ps.setAccent(c) } }
        CustomSwatch(hex: accentChoices.contains { $0.1 == ps.accentHex } ? nil : (ps.accentHex.isEmpty ? nil : ps.accentHex), help: "好きな色を選ぶ") { ps.setAccent($0) }
      }
      HStack(spacing: 8) {
        Text(ps.accentHex.isEmpty ? "いまは、はじめの色です。" : accentChoices.first { $0.1 == ps.accentHex }.map { "いまは「\($0.0)」です。" } ?? "いまは \(ps.accentHex) です。")
        if !ps.accentHex.isEmpty { Text("はじめの色に戻す").foregroundStyle(UI.blue).onTapGesture { ps.setAccent("") } }
      }
      .font(UI.mono(12)).foregroundStyle(UI.sub)
      head("背景", "面の地に混ぜる色").padding(.top, 8)
      HStack(spacing: 7) {
        Swatch(color: Color(rgb: 25, 29, 39), on: ps.tintHex == nil, help: "標準", ring: true) { ps.setBg("") }
        ForEach(bgChoices, id: \.0) { k, n, c in Swatch(color: Color(hex: c)!.opacity(0.55), on: (ps.prefs.bg ?? "") == k, help: n) { ps.setBg(k) } }
        CustomSwatch(hex: bgChoices.contains { $0.0 == ps.prefs.bg } ? nil : ps.tintHex, help: "背景に好きな色を選ぶ") { ps.setBg($0) }
      }
      head("文字", "画面の字体").padding(.top, 8)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
        ForEach(fontChoices, id: \.0) { k, n in FontButton(key: k, name: n, on: (ps.prefs.font ?? "") == k) { ps.setFont(k) } }
      }
      Text("アプリの中は、いつも暗い色で出します。").font(UI.mono(11.5)).foregroundStyle(UI.faint).padding(.top, 6)
    }
    .font(UI.body).foregroundStyle(UI.text)
    .padding(14)
    .frame(width: 360)
  }

  func head(_ t: String, _ s: String) -> some View {
    HStack(spacing: 8) { Text(t).font(UI.tiny.weight(.semibold)).foregroundStyle(UI.faint); Text(s).font(UI.tiny).foregroundStyle(UI.faint.opacity(0.8)) }
  }
}

struct Swatch: View {
  let color: Color
  let on: Bool
  let help: String
  var ring = false
  let action: () -> Void
  var body: some View {
    Circle().fill(color).frame(width: 22, height: 22)
      .overlay(Circle().stroke(ring ? UI.line2 : .clear, lineWidth: 1))
      .overlay(Circle().stroke(on ? UI.text : .clear, lineWidth: 1.5).padding(-3.5))
      .contentShape(Circle())
      .onTapGesture(perform: action)
      .help(help)
  }
}

/// 好きな色（Mac の色の窓で選ぶ）。虹色の丸を押すと色の窓が出る。
struct CustomSwatch: View {
  let hex: String?
  let help: String
  let pick: (String) -> Void
  var body: some View {
    Circle()
      .fill(AngularGradient(colors: [Color(hex: "#ef4f4f")!, Color(hex: "#f3c34f")!, Color(hex: "#28a35a")!, Color(hex: "#2f7ae5")!, Color(hex: "#8b5cf6")!, Color(hex: "#e0559b")!, Color(hex: "#ef4f4f")!], center: .center))
      .frame(width: 22, height: 22)
      .overlay(Circle().fill(Color(hex: hex) ?? .clear).padding(5))
      .overlay(Circle().stroke(hex != nil ? UI.text : .clear, lineWidth: 1.5).padding(-3.5))
      .contentShape(Circle())
      .onTapGesture { ColorPanel.shared.open(hex) { pick($0) } }
      .help(help)
  }
}

/// Mac の色の窓。動かしている間も色を変える。
@MainActor final class ColorPanel: NSObject {
  static let shared = ColorPanel()
  private var done: ((String) -> Void)?
  func open(_ hex: String?, _ f: @escaping (String) -> Void) {
    done = f
    let p = NSColorPanel.shared
    p.showsAlpha = false
    p.isContinuous = true
    p.setTarget(nil); p.setAction(nil)
    if let c = NSColor.hex(hex) { p.color = c }
    p.setTarget(self); p.setAction(#selector(changed(_:)))
    p.orderFront(nil)
  }
  @objc func changed(_ p: NSColorPanel) {
    guard let n = p.color.usingColorSpace(.sRGB) else { return }
    done?(String(format: "#%02x%02x%02x", Int((n.redComponent * 255).rounded()), Int((n.greenComponent * 255).rounded()), Int((n.blueComponent * 255).rounded())))
  }
}

struct FontButton: View {
  let key: String
  let name: String
  let on: Bool
  let action: () -> Void
  @State private var hover = false
  var body: some View {
    VStack(spacing: 2) {
      Text("あア Aa").font(UI.face(key, 13)).foregroundStyle(UI.text).lineLimit(1)
      Text(name).font(.system(size: 10.5)).foregroundStyle(UI.sub)
    }
    .frame(maxWidth: .infinity).padding(.vertical, 7)
    .background(RoundedRectangle(cornerRadius: 6).fill(on ? UI.sel : hover ? UI.hover : .clear))
    .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? PrefsStore.shared.accent : UI.line, lineWidth: 1))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture(perform: action)
  }
}
