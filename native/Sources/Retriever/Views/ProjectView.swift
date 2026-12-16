// 1つのプロジェクトの画面：左の一覧・上の帯・本文・下の帯。⌘K の窓は面の上に重ねる。
import SwiftUI
import RetrieverCore

struct ProjectView: View {
  @Bindable var m: ProjectModel

  var body: some View {
    HStack(spacing: 0) {
      if m.sidebar {
        Sidebar(m: m).frame(width: 196)
        Rectangle().fill(UI.line).frame(width: 1)
      }
      VStack(spacing: 0) {
        TopBar(m: m)
        Hairline()
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
        Hairline()
        StatusBar(m: m)
      }
    }
    .font(UI.body)
    .foregroundStyle(UI.text)
    .overlay { if m.paletteOpen { CommandPalette(m: m) } }
  }

  @ViewBuilder var content: some View {
    switch m.screen {
    case .docs: DocsScreen(m: m)
    case .memo: MemoScreen(m: m)
    default:
      ScrollViewReader { r in
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            switch m.screen {
            case .overview: OverviewScreen(m: m)
            case .local: LocalScreen(m: m)
            case .sites: SitesScreen(m: m)
            case .github: GitHubScreen(m: m)
            default: EmptyView()
            }
          }
          .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 28)
          .frame(maxWidth: 1280, alignment: .leading)
          .frame(maxWidth: .infinity, alignment: .leading)
          .id("top")
        }
        .scrollIndicators(.automatic)
        .onChange(of: m.scrollKey) { r.scrollTo("top", anchor: .top) }
      }
    }
  }
}

// ---- 左の一覧 ----
struct Sidebar: View {
  let m: ProjectModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(m.screens, id: \.self) { s in
            NavItem(label: s.label, count: count(s), selected: m.screen == s) { m.show(s) }
          }
          if !m.pins.isEmpty {
            HStack {
              Text("必須の資料"); Spacer(); Text("\(m.pins.count)")
            }
            .font(UI.tiny).foregroundStyle(UI.faint)
            .padding(.horizontal, 8).padding(.top, 16).padding(.bottom, 4)
            ForEach(Array(m.pins.enumerated()), id: \.element.f) { i, p in
              PinItem(no: i + 1, title: p.title, missing: !p.ok, current: m.screen == .docs && m.docCur == p.f) { m.openDoc(p.f) }
            }
          }
        }
        .padding(.horizontal, 8).padding(.top, 10)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text("⌘K 探す")
        Text("1〜6 画面　J K 資料")
        Text("⌃⌘S この一覧を閉じる")
      }
      .font(UI.tiny).foregroundStyle(UI.faint)
      .padding(.horizontal, 16).padding(.vertical, 12)
    }
  }

  /// 画面の名前の右の数
  func count(_ s: Screen) -> (String, Bool)? {
    guard let st = m.state else { return s == .docs && !m.docs.isEmpty ? ("\(m.docs.filter { !$0.old }.count)", false) : nil }
    switch s {
    case .local:
      let ch = st.repoDefs.filter { $0.local == true }.compactMap { st.local[$0.key] }.filter { $0.err == nil }.reduce(0) { $0 + ($1.changed ?? 0) }
      return ch > 0 ? ("\(ch)", false) : nil
    case .sites:
      let rs = st.siteDefs.compactMap { st.sites[$0.key] }
      guard !rs.isEmpty else { return nil }
      let ok = rs.filter(\.ok).count
      return ("\(ok)/\(st.siteDefs.count)", ok < st.siteDefs.count)
    case .github:
      let open = st.repoDefs.filter { $0.repo != nil }.flatMap { st.repos[$0.key]?.open ?? [] }
      let fail = open.filter { $0.ci == "失敗あり" }.count
      return open.isEmpty ? nil : ("\(open.count)", fail > 0)
    case .docs:
      return m.docs.isEmpty ? nil : ("\(m.docs.filter { !$0.old }.count)", false)
    default: return nil
    }
  }
}

struct NavItem: View {
  let label: String
  let count: (String, Bool)?
  let selected: Bool
  let action: () -> Void
  @State private var hover = false
  var body: some View {
    HStack {
      Text(label).foregroundStyle(selected || hover ? UI.text : UI.sub)
      Spacer(minLength: 4)
      if let c = count { Text(c.0).font(UI.small).foregroundStyle(c.1 ? UI.red : UI.faint).monospacedDigit() }
    }
    .padding(.horizontal, 8).padding(.vertical, 5)
    .background(RoundedRectangle(cornerRadius: 6).fill(selected ? UI.sel : hover ? UI.hover : .clear))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture(perform: action)
  }
}

struct PinItem: View {
  let no: Int
  let title: String
  let missing: Bool
  let current: Bool
  let action: () -> Void
  @State private var hover = false
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text("\(no)").foregroundStyle(UI.faint).frame(minWidth: 12, alignment: .trailing)
      Text(title).foregroundStyle(missing ? UI.red : current || hover ? UI.text : UI.sub).lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 0)
    }
    .font(UI.mono(12))
    .padding(.horizontal, 8).padding(.vertical, 4)
    .background(RoundedRectangle(cornerRadius: 6).fill(current ? UI.sel : hover ? UI.hover : .clear))
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .onTapGesture(perform: action)
    .help(title)
  }
}

// ---- 上の帯 ----
struct TopBar: View {
  @Bindable var m: ProjectModel
  @State private var searchHover = false

  var body: some View {
    HStack(spacing: 6) {
      if !m.sidebar {
        SymbolButton(symbol: "sidebar.left", help: "左の一覧を出す（⌃⌘S）") { m.sidebar = true }
      }
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").font(.system(size: 11))
        Text("画面・資料・操作を探す…").lineLimit(1)
        Spacer(minLength: 4)
        Text("⌘K").font(UI.tiny)
      }
      .foregroundStyle(searchHover ? UI.sub : UI.faint)
      .padding(.horizontal, 10).frame(height: 26).frame(maxWidth: 520)
      .background(RoundedRectangle(cornerRadius: 6).stroke(UI.line2, lineWidth: 1))
      .contentShape(Rectangle())
      .onHover { searchHover = $0 }
      .onTapGesture { m.paletteOpen = true }
      Spacer(minLength: 8)
      PlainButton(title: m.refreshing ? "確かめています…" : "確かめる", disabled: m.refreshing, help: "git・本番・GitHub を今すぐ確かめる") { m.refresh() }
      SymbolButton(symbol: PrefsStore.shared.notify.on ? "bell" : "bell.slash", help: "お知らせ：" + (PrefsStore.shared.notify.on ? "オン" : "オフ"), on: m.notifyOpen) { m.notifyOpen.toggle() }
        .popover(isPresented: $m.notifyOpen, arrowEdge: .bottom) { NotifySettings().presentationBackground(UI.glass).preferredColorScheme(.dark) }
      ThemeDot(on: m.colorsOpen) { m.colorsOpen.toggle() }
        .popover(isPresented: $m.colorsOpen, arrowEdge: .bottom) { ColorSettings().presentationBackground(UI.glass).preferredColorScheme(.dark) }
    }
    .padding(.horizontal, 12)
    .frame(height: 40)
  }
}

/// 右上の色の丸（いまの色を出す）
struct ThemeDot: View {
  let on: Bool
  let action: () -> Void
  @State private var hover = false
  var body: some View {
    Circle().fill(PrefsStore.shared.accent).frame(width: 12, height: 12)
      .overlay(Circle().stroke(UI.line2, lineWidth: 1).padding(-2.5))
      .frame(width: 26, height: 22)
      .background(RoundedRectangle(cornerRadius: 5).fill(on ? UI.sel : hover ? UI.hover : .clear))
      .contentShape(Rectangle())
      .onHover { hover = $0 }
      .onTapGesture(perform: action)
      .help("色と背景")
  }
}

// ---- 下の帯 ----
struct StatusBar: View {
  let m: ProjectModel
  static let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map { "v" + $0 } ?? "開発版"

  var body: some View {
    HStack(spacing: 14) {
      Text(conn.0).foregroundStyle(conn.1 ? UI.red : UI.sub).lineLimit(1)
      if let c = m.state?.checked {
        HStack(spacing: 12) {
          stamp("手元", c.local); stamp("本番", c.sites); stamp("GitHub", c.repos)
        }
        .lineLimit(1)
      }
      Spacer(minLength: 8)
      Text(Self.version).foregroundStyle(UI.faint)
    }
    .font(UI.small)
    .padding(.horizontal, 14)
    .frame(height: 26)
  }

  var conn: (String, Bool) {
    if m.state == nil { return ("読み込んでいます", false) }
    return m.running ? ("自動で更新中", false) : ("止まっています", true)
  }

  func stamp(_ k: String, _ iso: String?) -> some View {
    HStack(spacing: 5) { Text(k).foregroundStyle(UI.faint); Text(When.hm(iso)).foregroundStyle(UI.sub).monospacedDigit() }
      .help("最後に確かめた時刻")
  }
}
