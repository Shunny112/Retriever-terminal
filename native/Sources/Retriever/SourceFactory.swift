// プロジェクトのデータを出すものを作る所。読む側（ProjectEngine）ができたら、ここだけを入れ替える。
import Foundation
import RetrieverCore

@MainActor
func makeSource(root: String) -> any ProjectSource {
  let dir = ProcessInfo.processInfo.environment["RETRIEVER_FIXTURES"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
  return FixtureSource(root: root, fixtures: dir)
}
