// Retriever（開発の現状）の Mac アプリ。ブラウザの画面も Node.js のサーバーも使わず、Mac の部品だけで出す。
// 外枠（タブ・分割）は AppKit、面の中身は SwiftUI。データは ProjectSource（SourceFactory.swift）から受け取る。
import Cocoa
import RetrieverCore

MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.regular)
  app.run()
}
