// 新しいタブ・新しい面で出す、プロジェクトの一覧。文字で絞り込み、↑↓ と Enter で開く。
import SwiftUI
import AppKit
import RetrieverCore

struct LauncherView: View {
  let open: (String) -> Void
  let pick: () -> Void
  @State private var q = ""
  @State private var sel = 0
  @State private var list: [ProjectEntry] = Home.projects()
  private let home = FileManager.default.homeDirectoryForCurrentUser.path

  var shown: [ProjectEntry] {
    let v = q.trimmingCharacters(in: .whitespaces).lowercased()
    return v.isEmpty ? list : list.filter { ($0.title + " " + $0.root).lowercased().contains(v) }
  }

  var body: some View {
    let items = shown
    VStack(alignment: .leading, spacing: 0) {
      Text("プロジェクトを開く").font(UI.mono(12.5, .semibold)).foregroundStyle(UI.green).padding(.bottom, 14)
      HStack(spacing: 10) {
        Text("❯").foregroundStyle(UI.faint)
        KeyField(text: $q, placeholder: "名前や場所で絞り込む", size: 13, focusOnAppear: true) { k in
          switch k {
          case .up: sel = max(0, sel - 1)
          case .down: sel = min(items.count - 1, sel + 1)
          case .enter: if let p = items[safe: sel] { open(p.root) }
          case .escape: q = ""
          }
          return true
        }
        .frame(height: 20)
      }
      .padding(.horizontal, 2).padding(.bottom, 10)
      Hairline()
      ScrollViewReader { r in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            if list.isEmpty { Text("まだプロジェクトがありません。下の「フォルダを選ぶ…」から足してください。").foregroundStyle(UI.faint).padding(10) }
            ForEach(Array(items.enumerated()), id: \.element.root) { i, p in
              HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 1) {
                  Text(p.title).fontWeight(.medium)
                  Text(p.root.replacingOccurrences(of: home, with: "~")).font(UI.small).foregroundStyle(UI.faint).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text(p.lastOpenedAt.map { When.ago($0) } ?? "").font(UI.small).foregroundStyle(UI.faint)
              }
              .padding(.horizontal, 10).padding(.vertical, 7)
              .background(RoundedRectangle(cornerRadius: 6).fill(i == sel ? UI.sel : .clear))
              .contentShape(Rectangle())
              .onHover { if $0 { sel = i } }
              .onTapGesture { open(p.root) }
              .id(i)
            }
          }
          .padding(.top, 10)
        }
        .onChange(of: sel) { r.scrollTo(sel) }
      }
      HStack(spacing: 20) {
        Text("フォルダを選ぶ…").foregroundStyle(UI.sub).onTapGesture(perform: pick)
        Text("↑↓ 選ぶ · Enter 開く").foregroundStyle(UI.faint)
      }
      .font(UI.small).padding(.top, 14)
    }
    .font(UI.body).foregroundStyle(UI.text)
    .frame(maxWidth: 680)
    .padding(.horizontal, 24).padding(.top, 56).padding(.bottom, 24)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .onChange(of: q) { sel = 0 }
  }
}

/// 読み込む前や、うまくいかなかったときの画面
struct MessageView: View {
  let title: String
  let detail: String
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(UI.mono(12.5, .semibold)).foregroundStyle(UI.green)
      Text(detail).foregroundStyle(UI.sub)
    }
    .font(UI.body)
    .frame(maxWidth: 560).padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// ---- 使い方（アプリの中に入れてある GUIDE.md を、資料と同じ見え方で出す）----
@MainActor
enum GuideWindow {
  private static var window: NSWindow?

  static var text: String {
    let cands = [Bundle.main.url(forResource: "GUIDE", withExtension: "md"),
                 ProcessInfo.processInfo.environment["RETRIEVER_GUIDE"].map { URL(fileURLWithPath: $0) }].compactMap { $0 }
    for u in cands { if let s = try? String(contentsOf: u, encoding: .utf8) { return s } }
    return "# Retriever の使い方\n\n使い方のファイル（GUIDE.md）が見つかりませんでした。アプリを組み立て直してください。"
  }

  static func show() {
    if let w = window { w.makeKeyAndOrderFront(nil); return }
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    w.title = "Retriever の使い方"
    w.appearance = NSAppearance(named: .darkAqua)
    w.backgroundColor = Palette.paneColor
    w.isReleasedWhenClosed = false
    w.contentView = NSHostingView(rootView: GuideView(blocks: Markdown.parse(text)))
    w.setFrameAutosaveName("retriever-guide")
    if !w.setFrameUsingName("retriever-guide") { w.center() }
    window = w
    w.makeKeyAndOrderFront(nil)
  }
}

struct GuideView: View {
  let blocks: [MDBlock]
  var body: some View {
    ScrollView {
      MarkdownView(blocks: blocks)
        .padding(.horizontal, 30).padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .foregroundStyle(UI.text)
  }
}
