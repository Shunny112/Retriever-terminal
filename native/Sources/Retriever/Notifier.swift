// お知らせを Mac の通知にする。
// - 好み（prefs.json の notify）で、オフの種類は出さない
// - そのプロジェクトの面が見えていて、このアプリが前にあるときは出さない（見ているので）
// - 許可は、お知らせをオンにしたとき（または「試しに1件出す」）にはじめて聞く
import AppKit
import UserNotifications
import RetrieverCore

@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  static let shared = Notifier()

  /// .app の中で動いているときだけ通知を使える（swift run のままだと使えない）
  var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }
  private var center: UNUserNotificationCenter? { available ? UNUserNotificationCenter.current() : nil }
  private(set) var status: UNAuthorizationStatus = .notDetermined

  func setup() {
    guard let c = center else { return }
    c.delegate = self
    refreshStatus()
  }

  func refreshStatus(_ done: (@MainActor (UNAuthorizationStatus) -> Void)? = nil) {
    guard let c = center else { done?(.denied); return }
    c.getNotificationSettings { s in
      let st = s.authorizationStatus
      Task { @MainActor in self.status = st; done?(st) }
    }
  }

  /// 許可を聞く（まだ聞いていなければ）。結果を返す。
  func ask(_ done: @escaping @MainActor (Bool) -> Void) {
    guard let c = center else { done(false); return }
    c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
      Task { @MainActor in self.refreshStatus(); done(ok) }
    }
  }

  /// visible：そのプロジェクトの面が見えているか
  func deliver(_ n: Notice, visible: Bool) {
    let p = PrefsStore.shared.notify
    if n.kind != "test" {
      guard p.on else { return }
      let allowed: Bool
      switch n.kind {
      case "ai": allowed = p.ai
      case "sites": allowed = p.sites
      case "github": allowed = p.github
      case "local": allowed = p.local
      case "docs": allowed = p.docs
      default: allowed = true
      }
      guard allowed else { return }
      if visible && NSApp.isActive { return }
    }
    guard let c = center else { return }
    let content = UNMutableNotificationContent()
    content.title = n.title
    content.body = n.body
    let id = n.kind + "|" + n.title + "|" + n.body
    c.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
  }

  func test() {
    ask { ok in if ok { self.deliver(Notice(kind: "test", title: "Retriever：お知らせの試し", body: "このように出ます。"), visible: false) } }
  }

  // アプリが前にあっても（別のタブを見ているときなど）、出すと決めたものは出す
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .sound])
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
    Task { @MainActor in NSApp.activate(ignoringOtherApps: true) }
    completionHandler()
  }
}
