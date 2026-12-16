// フォルダの変化を macOS の FSEvents で知らせてもらう（フォルダ全体を定期的に読み直さない）。
// 知らせはファイルごと（kFSEventStreamCreateFlagFileEvents）。届いたパスは実体のパス（/private/tmp など）になる。
import CoreServices
import Foundation

final class FileWatcher {
  private var stream: FSEventStreamRef?
  private let handler: ([String]) -> Void

  /// paths: 見張るフォルダ。exclude: 知らせなくてよいフォルダ（8つまで。.git や node_modules など）。latency: まとめる秒数
  /// handler はメインスレッドで呼ばれる
  init?(paths: [String], exclude: [String] = [], latency: TimeInterval, handler: @escaping ([String]) -> Void) {
    self.handler = handler
    guard !paths.isEmpty else { return nil }
    var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let cb: FSEventStreamCallback = { _, info, n, paths, _, _ in
      guard let info else { return }
      let me = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
      let arr = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
      if n > 0 { me.handler(arr) }
    }
    let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
    guard let s = FSEventStreamCreate(nil, cb, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return nil }
    if !exclude.isEmpty { FSEventStreamSetExclusionPaths(s, Array(exclude.prefix(8)) as CFArray) }
    FSEventStreamSetDispatchQueue(s, DispatchQueue.main)
    guard FSEventStreamStart(s) else { FSEventStreamInvalidate(s); FSEventStreamRelease(s); return nil }
    stream = s
  }

  func stop() {
    guard let s = stream else { return }
    FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s)
    stream = nil
  }

  deinit { stop() }
}
