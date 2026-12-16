// プロジェクトのデータを出すものを作る所。
// ふだんは読む側（ProjectEngine）で、そのプロジェクトの git・GitHub・本番・資料・AI の作業記録を読む。
// 画面を試すときだけ、RETRIEVER_FIXTURES に試しのデータのフォルダを渡すと、そのデータを出す。
import Foundation
import RetrieverCore

@MainActor
func makeSource(root: String) -> any ProjectSource {
  if let d = ProcessInfo.processInfo.environment["RETRIEVER_FIXTURES"], !d.isEmpty {
    return FixtureSource(root: root, fixtures: URL(fileURLWithPath: d))
  }
  return ProjectEngine(root: root)
}
