// swift-tools-version:5.10
// Retriever を Mac の部品だけで作り直したもの（ブラウザの画面と Node.js のサーバーを使わない）。
// - RetrieverCore: プロジェクトを読む側（git・GitHub・本番の応答・AI の作業記録・資料・メモ）。画面を持たない。
// - Retriever: アプリ（タブと分割の外枠は AppKit、中身は SwiftUI）。
// - retriever-dump: RetrieverCore が読んだ結果を JSON で出す道具。Node 版の /state と比べて、読み方がそろっているかを確かめるのに使う。
import PackageDescription

let package = Package(
  name: "Retriever",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "Retriever", targets: ["Retriever"]),
    .executable(name: "retriever-dump", targets: ["retriever-dump"]),
  ],
  targets: [
    .target(name: "RetrieverCore", path: "Sources/RetrieverCore"),
    .executableTarget(name: "Retriever", dependencies: ["RetrieverCore"], path: "Sources/Retriever"),
    .executableTarget(name: "retriever-dump", dependencies: ["RetrieverCore"], path: "Sources/retriever-dump"),
  ]
)
