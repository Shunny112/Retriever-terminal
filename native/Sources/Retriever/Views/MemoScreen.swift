// メモ：入力すると自動で保存する。前の版の一覧から中身を見て、戻せる。
import SwiftUI
import RetrieverCore

struct MemoScreen: View {
  @Bindable var m: ProjectModel
  @State private var histOpen = false
  @State private var hist: [MemoVersion] = []
  @State private var picked: String?
  @State private var pickedText = ""
  @State private var askRestore = false
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScreenTitle(text: "メモ").padding(.horizontal, 24).padding(.top, 18)
      Hairline(strong: true).padding(.horizontal, 24)
      TextEditor(text: $m.memoText)
        .font(UI.mono(13.5))
        .lineSpacing(5)
        .scrollContentBackground(.hidden)
        .foregroundStyle(UI.text)
        .focused($focused)
        .padding(.horizontal, 20).padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
          if m.memoText.isEmpty {
            Text("ここに書いたことは、このパソコンのファイル（.dev-status/memo/memo.md）に保存されます。").font(UI.mono(13.5)).foregroundStyle(UI.faint)
              .padding(.horizontal, 25).padding(.vertical, 10).allowsHitTesting(false)
          }
        }
        .onChange(of: m.memoText) { m.memoEdited() }
        .onChange(of: m.memoFocus) { focused = true }
        .onChange(of: focused) { if !focused { m.memoSave() } }
      Hairline().padding(.horizontal, 24)
      if m.memoConflict {
        HStack(spacing: 10) {
          Text("別の画面でメモが書き換えられました。こちらの書きかけはまだ保存していません。").foregroundStyle(UI.red)
          PlainButton(title: "別の画面の内容を読み込む") { m.memoTakeTheirs() }
          PlainButton(title: "こちらの内容で上書きする") { m.memoForce() }
        }
        .font(UI.mono(12)).padding(.horizontal, 24).padding(.vertical, 6)
      }
      HStack {
        Text(m.memoStatus).foregroundStyle(m.memoBad ? UI.red : UI.sub).lineLimit(2)
        Spacer()
        PlainButton(title: histOpen ? "前の版を閉じる" : "前の版", on: histOpen) { histOpen.toggle(); if histOpen { loadHist() } }
        PlainButton(title: "今すぐ保存", help: "⌘S") { m.memoSave() }
          .keyboardShortcut("s", modifiers: .command)
      }
      .font(UI.mono(12)).padding(.horizontal, 24).padding(.vertical, 8)
      if histOpen { history.frame(height: 220).padding(.horizontal, 24).padding(.bottom, 12) }
    }
    .alert("この版の内容に戻しますか？", isPresented: $askRestore) {
      Button("戻す") { m.memoText = pickedText; m.memoSave(force: true) }
      Button("やめる", role: .cancel) {}
    } message: { Text("今の内容は前の版として残ります。") }
  }

  var history: some View {
    HStack(alignment: .top, spacing: 14) {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if hist.isEmpty { Text("まだ前の版はありません。").foregroundStyle(UI.sub).padding(6) }
          ForEach(hist, id: \.name) { h in
            PlainButton(title: label(h.name), on: h.name == picked) { pick(h.name) }
          }
        }
      }
      .frame(width: 200)
      Rectangle().fill(UI.line).frame(width: 1)
      VStack(alignment: .leading, spacing: 8) {
        ScrollView {
          Text(picked == nil ? "左の一覧から版を選ぶと、ここに中身が出ます。" : pickedText.isEmpty ? "（空）" : pickedText)
            .font(UI.mono(12.5)).foregroundStyle(picked == nil ? UI.sub : UI.text)
            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
        if picked != nil { PlainButton(title: "この版に戻す") { askRestore = true } }
      }
    }
    .font(UI.mono(12))
  }

  /// memo-2026-12-16_22-05-01.md → 12月16日 22:05:01
  func label(_ name: String) -> String {
    guard let r = name.range(of: #"(\d{4})-(\d\d)-(\d\d)_(\d\d)-(\d\d)-(\d\d)"#, options: .regularExpression) else { return name }
    let p = name[r].split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
    return "\(Int(p[1])!)月\(Int(p[2])!)日 \(p[3]):\(p[4]):\(p[5])"
  }

  func loadHist() { Task { hist = await m.source.memoHistory() } }
  func pick(_ name: String) {
    Task {
      pickedText = await m.source.memoVersion(name) ?? ""
      picked = name
    }
  }
}
