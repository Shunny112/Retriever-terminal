// 1行の入力欄。↑↓・Enter・Esc を受け取れるように、AppKit の入力欄を包む。
import SwiftUI
import AppKit

enum FieldKey { case up, down, enter, escape }

/// 好みの「文字」に合わせた AppKit の字体
@MainActor func nsFont(_ size: CGFloat) -> NSFont {
  switch PrefsStore.shared.prefs.font ?? "" {
  case "sans": return .systemFont(ofSize: size)
  case "maru": return NSFont(name: "HiraMaruProN-W4", size: size) ?? .systemFont(ofSize: size)
  case "mincho": return NSFont(name: "HiraMinProN-W3", size: size) ?? .systemFont(ofSize: size)
  default: return .monospacedSystemFont(ofSize: size, weight: .regular)
  }
}

struct KeyField: NSViewRepresentable {
  @Binding var text: String
  var placeholder = ""
  var size: CGFloat = 12.5
  /// 値が変わったら入力欄に移る
  var focusToken = 0
  var focusOnAppear = false
  var onKey: (FieldKey) -> Bool = { _ in false }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: KeyField
    var token = 0
    init(_ p: KeyField) { parent = p; token = p.focusToken }
    func controlTextDidChange(_ n: Notification) {
      if let f = n.object as? NSTextField { parent.text = f.stringValue }
    }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
      switch sel {
      case #selector(NSResponder.moveUp(_:)): return parent.onKey(.up)
      case #selector(NSResponder.moveDown(_:)): return parent.onKey(.down)
      case #selector(NSResponder.insertNewline(_:)): return parent.onKey(.enter)
      case #selector(NSResponder.cancelOperation(_:)): return parent.onKey(.escape)
      default: return false
      }
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSTextField {
    let f = NSTextField(string: text)
    f.isBordered = false; f.drawsBackground = false; f.focusRingType = .none
    f.textColor = NSColor(srgbRed: 228 / 255, green: 227 / 255, blue: 232 / 255, alpha: 1)
    f.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.foregroundColor: NSColor(srgbRed: 111 / 255, green: 109 / 255, blue: 120 / 255, alpha: 1), .font: nsFont(size)])
    f.font = nsFont(size)
    f.cell?.isScrollable = true; f.cell?.wraps = false
    f.delegate = context.coordinator
    if focusOnAppear { DispatchQueue.main.async { f.window?.makeFirstResponder(f) } }
    return f
  }

  func updateNSView(_ f: NSTextField, context: Context) {
    context.coordinator.parent = self
    if f.stringValue != text { f.stringValue = text }
    f.font = nsFont(size)
    if context.coordinator.token != focusToken {
      context.coordinator.token = focusToken
      DispatchQueue.main.async { f.window?.makeFirstResponder(f); f.currentEditor()?.selectAll(nil) }
    }
  }
}
