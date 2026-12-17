// 画面と読む側が受け渡すデータの型。
// 形は Node 版のサーバーの GET /state・GET /series・ページの CONFIG とそろえてある（JSON のキー名も同じ）。
// こうしておくと、Node 版の出す JSON をそのまま読み込んで画面を試せ、読む側の結果も Node 版と見比べられる。
// この型を変えるときは、読む側と画面の両方を合わせて直すこと。
import Foundation

// MARK: - 設定（.dev-status/config.json から作る）

public struct SiteDef: Codable, Hashable, Sendable {
  public var key: String          // "s0" など
  public var name: String
  public var url: String
  public var expectAccess: Bool   // Cloudflare Access で守られているはずか
  public init(key: String, name: String, url: String, expectAccess: Bool) { self.key = key; self.name = name; self.url = url; self.expectAccess = expectAccess }
}

public struct RepoDef: Codable, Hashable, Sendable {
  public var key: String          // "r0" など
  public var name: String
  public var repo: String?        // "owner/name"。GitHub に無ければ nil
  public var branch: String?
  public var local: Bool?         // 手元の git を見るか
  public var path: String?        // 手元のリポジトリの場所（プロジェクトのフォルダからの相対、無ければプロジェクトのフォルダ）
  public init(key: String, name: String, repo: String? = nil, branch: String? = nil, local: Bool? = nil, path: String? = nil) { self.key = key; self.name = name; self.repo = repo; self.branch = branch; self.local = local; self.path = path }
}

// MARK: - 本番の応答

public struct SiteState: Codable, Hashable, Sendable {
  public var ok: Bool
  public var code: Int?
  public var version: String?
  public var access: Bool?        // Access のログイン画面が出たか（nil は分からない）
  public var error: String?
  public var ms: Int?
  public var since: String?       // いまの状態（ok か否か）になった時刻（ISO 8601）
}

// MARK: - GitHub

public struct PullRequest: Codable, Hashable, Sendable {
  public var n: Int
  public var title: String
  public var draft: Bool?
  public var branch: String?
  public var at: String
  public var ci: String?          // "成功" "失敗あり" "実行中" など、Node 版と同じ言葉
  public var url: String
}

public struct HeadCommit: Codable, Hashable, Sendable {
  public var at: String
  public var msg: String
  public var sha: String
}

// 以下の3つは Node 版が足した項目（直接 push の運用でも GitHub の様子が分かるように）。古い JSON にも無くて読める。
public struct RepoCommit: Codable, Hashable, Sendable {
  public var sha: String
  public var msg: String
  public var author: String?
  public var at: String
  public var url: String?
}

public struct RepoRun: Codable, Hashable, Sendable {
  public var name: String
  public var title: String?
  public var result: String       // "成功" "失敗あり" "実行中" "取り消し" "スキップ"
  public var at: String
  public var url: String?
}

public struct RepoRelease: Codable, Hashable, Sendable {
  public var tag: String
  public var name: String?
  public var at: String
  public var url: String?
}

public struct RepoState: Codable, Hashable, Sendable {
  public var error: String?
  public var open: [PullRequest]
  public var merged: [PullRequest]
  public var mergedAll: [String]  // マージした時刻の一覧（グラフ用、30日）
  public var head: HeadCommit?
  public var commits: [RepoCommit]?       // 既定ブランチの最近のコミット（10件）
  public var runs: [RepoRun]?             // 既定ブランチの Actions の最近の実行（5件）。[] は「Actions なし」
  public var releases: [RepoRelease]?     // 最新のリリース（3件）
  public var commitsAll: [String]?        // 既定ブランチのコミット時刻の一覧（グラフ用、30日）
}

// MARK: - 手元の git

public struct ChangedFile: Codable, Hashable, Sendable {
  public var path: String
  public var st: String           // "変更" "追加" "削除" "新規" など、Node 版と同じ言葉
  public var add: Int?
  public var del: Int?
  public var at: String           // ファイルを最後に保存した時刻（分からなければ ""）
}

public struct Commit: Codable, Hashable, Sendable {
  public var sha: String
  public var at: String
  public var msg: String
}

public struct LocalState: Codable, Hashable, Sendable {
  public var error: String?
  public var branch: String?
  public var upstream: String?
  public var ahead: Int?
  public var behind: Int?
  public var changed: Int?
  public var untracked: Int?
  public var files: [ChangedFile]?
  public var added: Int?
  public var deleted: Int?
  public var commits: [Commit]?
}

// MARK: - いまの作業（ファイルの保存と AI の動き）

public struct Touch: Codable, Hashable, Sendable {
  public var path: String
  public var at: String
  public var kind: String         // "保存" "削除" など
}

public struct AgentSession: Codable, Hashable, Sendable {
  public var agent: String        // "claude" / "codex"
  public var sub: Bool
  public var id: String
  public var lastAt: String
  public var lastText: String
  public var state: String        // "work" / "wait" / "idle" など
  public var count: Int
  public var startedAt: String
  public var `where`: String?
}

public struct AgentAction: Codable, Hashable, Sendable {
  public var at: String
  public var agent: String
  public var sub: Bool
  public var session: String
  public var text: String
  public var file: String
  public var kind: String
}

public struct ActivityOn: Codable, Hashable, Sendable { public var files: Bool; public var agents: Bool }

public struct Activity: Codable, Hashable, Sendable {
  public var on: ActivityOn
  public var touches: [Touch]
  public var lastSave: String?
  public var bins: [[Double]]     // [区切りの始まり(ms), 保存の数, AI の操作の数]
  public var binMs: Int
  public var sessions: [AgentSession]
  public var actions: [AgentAction]
}

// MARK: - 変化の記録

public struct LogEvent: Codable, Hashable, Sendable {
  public var at: String
  public var text: String
}

public struct Checked: Codable, Hashable, Sendable {
  public var local: String?
  public var sites: String?
  public var repos: String?
}

// MARK: - 全体（GET /state と同じ形）

public struct ProjectState: Codable, Hashable, Sendable {
  public var sites: [String: SiteState]
  public var repos: [String: RepoState]
  public var local: [String: LocalState]
  public var events: [LogEvent]
  public var checked: Checked
  public var activity: Activity?
  public var siteDefs: [SiteDef]
  public var repoDefs: [RepoDef]
}

// MARK: - 応答時間のグラフ（GET /series と同じ形）

public struct SeriesPoint: Codable, Hashable, Sendable {
  public var t: Double            // 区切りの始まり（ms）
  public var ms: Double?          // 平均の応答時間（無ければ nil）
  public var n: Int               // 確かめた回数
  public var ok: Int              // 応答があった回数
}

public struct SiteSeries: Codable, Hashable, Sendable { public var points: [SeriesPoint] }

public struct Series: Codable, Hashable, Sendable {
  public var start: Double
  public var end: Double
  public var sites: [String: SiteSeries]
}

// MARK: - 資料（ページの CONFIG.docs・CONFIG.pins と同じ形）

public struct Doc: Codable, Hashable, Sendable {
  public var f: String            // 資料フォルダからの相対パス
  public var title: String
  public var cat: String          // カテゴリ（CONFIG.catOrder のどれか）
  public var at: String
  public var old: Bool            // 番号の古い版
}

public struct PinnedDoc: Codable, Hashable, Sendable {
  public var pin: Int
  public var f: String            // "pin:0" など
  public var name: String
  public var path: String
  public var title: String
  public var at: String?
  public var ok: Bool             // ファイルが見つかったか
}

// MARK: - メモ

public struct Memo: Codable, Hashable, Sendable {
  public var text: String
  public var rev: Int
  public var savedAt: String?
}

// MARK: - 登録してあるプロジェクト（~/.dev-status/projects.json）

public struct ProjectEntry: Codable, Hashable, Sendable {
  public var root: String
  public var title: String
  public var lastOpenedAt: String?
}
