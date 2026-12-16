// 資料：左にカテゴリごとの一覧と検索、右に中身。.md は Mac の部品で出し、.html は開いたときだけ WebKit を作って出す。
import SwiftUI
import WebKit
import RetrieverCore

struct DocsScreen: View {
  @Bindable var m: ProjectModel

  var body: some View {
    HStack(spacing: 0) {
      DocList(m: m).frame(width: 260)
      Rectangle().fill(UI.line).frame(width: 1)
      DocViewer(m: m).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

struct DocList: View {
  @Bindable var m: ProjectModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      KeyField(text: $m.docQuery, placeholder: "題名やファイル名で探す（/）", focusToken: m.docFocus, onKey: { k in
        if k == .escape { m.docQuery = ""; return true }
        return false
      })
      .frame(height: 24)
      .padding(.horizontal, 8)
      .overlay(RoundedRectangle(cornerRadius: 5).stroke(UI.line2, lineWidth: 1))
      .padding(.horizontal, 10).padding(.top, 10)
      if m.oldCount > 0 {
        Check(title: "古い版も出す（\(m.oldCount)件）", on: m.showOld) { m.showOld.toggle() }
          .font(UI.small).padding(.horizontal, 4).padding(.top, 6)
      }
      ScrollViewReader { r in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            let groups = m.docGroups
            if groups.allSatisfy({ $0.pinned }) && !m.docQuery.isEmpty {
              Text("「\(m.docQuery)」に当たる資料はありません。").foregroundStyle(UI.sub).padding(10)
            }
            ForEach(groups) { g in
              let open = m.isOpen(g)
              HStack {
                Text((g.pinned ? "★ " : open ? "▾ " : "▸ ") + g.name).foregroundStyle(g.pinned ? UI.yellow.opacity(0.9) : UI.faint)
                Spacer()
                Text("\(g.items.count)").foregroundStyle(UI.faint)
              }
              .font(UI.tiny.weight(.semibold))
              .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 3)
              .contentShape(Rectangle())
              .onTapGesture { m.toggle(g) }
              if open {
                ForEach(g.items) { d in DocRow(d: d, current: d.f == m.docCur) { m.openDoc(d.f) }.id(d.f) }
              }
            }
          }
          .padding(.horizontal, 6).padding(.bottom, 12)
        }
        .onChange(of: m.docCur) { r.scrollTo(m.docCur) }
      }
    }
  }
}

struct DocRow: View {
  let d: ProjectModel.DocItem
  let current: Bool
  let action: () -> Void
  @State private var hover = false
  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(d.title).foregroundStyle(d.missing ? UI.red : d.old ? UI.sub : UI.text).lineLimit(2)
        if d.old { Text("古い版").font(UI.mono(10.5)).foregroundStyle(UI.faint) }
        if d.fresh { Text("最近更新").font(UI.mono(10.5)).foregroundStyle(UI.green) }
      }
      Text(d.sub).font(UI.tiny).foregroundStyle(UI.faint).lineLimit(1).truncationMode(.middle)
    }
    .font(UI.mono(12.5))
    .padding(.horizontal, 8).padding(.vertical, 5)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 6).fill(current ? UI.sel : hover ? UI.hover : .clear))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture(perform: action)
  }
}

struct DocViewer: View {
  let m: ProjectModel
  @State private var content: Loaded = .none
  enum Loaded { case none, loading, md([MDBlock]), html(URL), missing }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let meta = m.docMeta {
        HStack(alignment: .center, spacing: 12) {
          VStack(alignment: .leading, spacing: 2) {
            Text(meta.title).font(UI.mono(14, .semibold)).lineLimit(2)
            Text(meta.path).font(UI.code(11)).foregroundStyle(UI.faint).lineLimit(1).truncationMode(.middle)
          }
          Spacer(minLength: 8)
          let order = m.docOrder, i = order.firstIndex(of: m.docCur) ?? -1
          PlainButton(title: "‹ 前", disabled: i <= 0, help: "前の資料（K）") { m.docStep(-1) }
          PlainButton(title: "次 ›", disabled: i < 0 || i >= order.count - 1, help: "次の資料（J）") { m.docStep(1) }
        }
        .padding(.horizontal, 22).padding(.vertical, 10)
        Hairline()
        switch content {
        case .md(let blocks):
          ScrollViewReader { r in
            ScrollView {
              MarkdownView(blocks: blocks).id(m.docCur)
                .padding(.horizontal, 26).padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: m.docCur) { r.scrollTo(m.docCur, anchor: .top) }
          }
        case .html(let u):
          HTMLDoc(url: u, stamp: m.docStamp)
        case .missing:
          Text("この資料のファイルが見つかりません。").foregroundStyle(UI.red).padding(22)
          Spacer()
        case .loading, .none:
          Spacer()
        }
      } else {
        Text("資料はまだありません。").foregroundStyle(UI.sub).padding(22)
        Spacer()
      }
    }
    .task(id: m.docCur + "|" + m.docStamp) { await load() }
  }

  func load() async {
    let f = m.docCur
    guard !f.isEmpty else { content = .none; return }
    let c = await m.source.docContent(f)
    guard f == m.docCur else { return }
    switch c {
    case .markdown(let s):
      let blocks = await Task.detached(priority: .userInitiated) { Markdown.parse(s) }.value
      content = .md(blocks)
    case .html(let u): content = .html(u)
    case .missing: content = .missing
    }
  }
}

/// .html の資料。この部品があるときだけ WebKit が動く（閉じると消える）。
struct HTMLDoc: NSViewRepresentable {
  let url: URL
  let stamp: String

  final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    var loaded: String = ""
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
      guard let u = a.request.url else { return decisionHandler(.cancel) }
      if u.isFileURL || u.scheme == "about" { return decisionHandler(.allow) }
      // 外へのリンクは、いつものブラウザで開く
      if ["http", "https", "mailto"].contains(u.scheme ?? ""), a.navigationType == .linkActivated { NSWorkspace.shared.open(u); return decisionHandler(.cancel) }
      decisionHandler(a.targetFrame?.isMainFrame == false ? .allow : .cancel)
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
      if let u = a.request.url, ["http", "https"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
      return nil
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> WKWebView {
    let cfg = WKWebViewConfiguration()
    cfg.websiteDataStore = .nonPersistent()
    let w = WKWebView(frame: .zero, configuration: cfg)
    w.navigationDelegate = context.coordinator
    w.uiDelegate = context.coordinator
    return w
  }

  func updateNSView(_ w: WKWebView, context: Context) {
    let key = url.path + "|" + stamp
    guard context.coordinator.loaded != key else { return }
    context.coordinator.loaded = key
    w.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
  }

  static func dismantleNSView(_ w: WKWebView, coordinator: Coordinator) {
    w.stopLoading()
    w.navigationDelegate = nil; w.uiDelegate = nil
  }
}
