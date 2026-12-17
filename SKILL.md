---
name: dev-status-site
description: 今いるプロジェクトの開発の現状を、ローカルのサイト（http://127.0.0.1:8160/ など）で自動更新しながら見られるようにする。手元の git（ブランチ・未コミット・未push・最近のコミット）、GitHub の PR と CI、本番サイトの応答と版、応答時間とマージ数のグラフ、資料（.md/.html）、消えないメモ欄を1画面に出す。「状況サイトを開いて」「開発の現状をローカルで見たい」「ステータスページを立ち上げて」「dev-status」と言われたとき、または止めたい・設定を直したいときに使う。Claude Code と Codex のどちらでも使える。
---

# Retriever — 開発の現状サイト（dev-status-site）

今いるプロジェクトの状況を、このパソコンの中だけで開けるサイトにする。Node.js だけで動き、依存パッケージはない。サイトは AI のトークンを使わない（git・gh・HTTP の読み取りだけ）。

このファイルと同じフォルダを `SKILL_DIR` と呼ぶ。スクリプトは `SKILL_DIR/scripts/` にある。

## 起動する

1. 対象のプロジェクトを決める。ユーザーが指定しなければ、今の作業フォルダを使う（git のリポジトリなら、その一番上のフォルダになる）。git を使っていないフォルダでもよい。その場合は手元の git と GitHub の欄が出ないだけで、ファイルの保存・AI の動き・資料・メモは使える。ホームのフォルダ全体を git で管理していても、ホーム全体をプロジェクトとは見なさない。
2. 設定がまだ無ければ（`<プロジェクト>/.dev-status/config.json` が無ければ）、下書きを作って中身を確かめる:
   ```sh
   node "SKILL_DIR/scripts/detect.mjs" --project <プロジェクト> --write
   ```
   - 出てきた `sites`（本番の URL）は README などから拾った候補なので、プロジェクトのものか確かめる。関係ない URL は消す。本番の URL が分かっていて見つからなければ足す。分からなければ空のままでよい（その欄は出ない）。
   - `repos` は見つかった git リポジトリ。GitHub 以外なら `repo` が空になり、手元の git だけを表示する。
   - `docs.dir` は資料のフォルダ（docs/ など）。無ければ `"."`（プロジェクト直下の .md/.html）。
3. 必須の資料を決める（設定を新しく作ったときだけ）。設計書・構成図・引き継ぎ・現状のまとめなど、そのプロジェクトで「これだけは必ず見る」資料を、概要のタブのいちばん上と資料のタブの先頭に固定できる。
   - 候補を出す: `node "SKILL_DIR/scripts/pin.mjs" --project <プロジェクト> candidates`
   - 候補と、ユーザーが前から言っている資料を見せて、どれを必須にするかをユーザーに聞く。勝手に決めない。設計書がプロジェクトの外のフォルダにあるなら、その場所も聞く。
   - 登録する: `node "SKILL_DIR/scripts/pin.mjs" --project <プロジェクト> add <ファイル> --title "画面に出す名前"`（プロジェクトの外のファイルも指定できる。.md と .html だけ）
   - 外す・確かめる: `remove <ファイルか番号>`、`list`
   - ユーザーは画面からも登録できる（資料のタブで資料を開き「☆ 必須にする」を押す）。決まらなければ飛ばしてよい。
4. 裏で起動して URL を受け取る:
   ```sh
   sh "SKILL_DIR/scripts/start.sh" <プロジェクト>
   ```
   すでに動いていれば、その URL を返すだけで二重には起動しない。ポートは 8160 から空いている番号を順に使う。
5. ブラウザで開く（macOS なら `open <URL>`）。URL をユーザーに伝える。

Codex の sandbox では、裏で動くプロセスやネットワーク（gh・本番サイトの確認）が止められることがある。その場合は権限を上げて実行するか、ユーザーに次のコマンドを自分のターミナルで実行してもらう:
`sh "SKILL_DIR/scripts/start.sh" <プロジェクト>`

## 必須の資料

`pin.mjs` で登録した資料は、概要のタブのいちばん上に番号つきで並び、資料のタブでも先頭に別枠で出る。登録の中身はそのプロジェクトの `.dev-status/config.json` にだけ書かれ、スキルのフォルダには入らない（資料そのものも、スキルと一緒に配られることはない）。

## プロジェクトを切り替える

画面の上の「プロジェクト」から、これまでに起動したプロジェクトを選べる。最近 Claude Code・Codex で作業した git のリポジトリも候補に出て、選ぶとその場で一覧に足して起動する。候補にないフォルダは「フォルダを指定して追加する…」から足せる。Mac ではいつものフォルダ選択の画面で選べ、ほかでは画面の中の一覧でたどって選ぶ。git を使っていないフォルダも足せる。ホームのフォルダそのものと、その上のフォルダは断る。動いていればそのサイトに移り、止まっていればその場で起動してから開く。一覧は `~/.dev-status/projects.json`（フォルダの場所と名前だけ）にあり、`start.sh` で起動したプロジェクトが自動で足される。一覧から外すときは、このファイルの該当する行を消す。

## 止める

```sh
sh "SKILL_DIR/scripts/stop.sh" <プロジェクト>
```

## 新しい版にする

サイトは、GitHub でリリースが付いた版を自動で取りに行って入れ直す（起動して1分後と6時間ごと。`scripts/update.mjs`）。入れ直すと、動いているサーバーは自分のファイルが変わったことに気づき、同じポートで新しい版に入れ替わる。ユーザーに「更新して」と言われたら、画面の下の帯の版を押して「今すぐ確かめる」を案内するか、`curl -s -X POST -H 'x-memo: 1' -H 'content-type: application/json' -d '{}' http://127.0.0.1:<ポート>/update` を実行する。自動の更新は画面の同じ所でオフにできる（`~/.dev-status/prefs.json` の `autoUpdate`）。配る版を決めるのは、作っている人が `sh release.sh <版>` で行う。

## 設定（`<プロジェクト>/.dev-status/config.json`）

```json
{
  "title": "画面の上に出す名前",
  "port": 8160,
  "repos": [
    { "name": "画面", "repo": "owner/frontend", "path": ".", "branch": "main" },
    { "name": "API", "repo": "owner/backend", "path": "backend", "branch": "main" }
  ],
  "sites": [
    { "name": "Webサイト", "url": "https://example.workers.dev/", "kind": "page" },
    { "name": "API", "url": "https://api.example.workers.dev/health", "kind": "health" },
    { "name": "管理画面", "url": "https://admin.example.workers.dev/", "kind": "page", "expectAccess": true }
  ],
  "docs": { "dir": "docs" },
  "intervals": { "sites": 30, "github": 60, "local": 10 },
  "activity": { "files": true, "agents": true }
}
```

- `repos[].path`: 手元の git を見るフォルダ（プロジェクトからの相対パス）。省くと GitHub だけを見る。
- `repos[].repo`: GitHub の `owner/name`。省くと GitHub の欄に出さない。`gh auth login` が済んでいる必要がある。
- `sites[].kind`: `health` は JSON の `status: "ok"` と `version` を読む。`page` は HTML の JS ファイル名から版を読む。
- `sites[].expectAccess`: Cloudflare Access の内側にあるはずのサイトなら true。Access なしで開けると赤字で出す。
- グラフの色は3つまで。4つ目以降のサイトやリポジトリは表にだけ出る。
- `docs.pinned`: 必須の資料。`[{ "file": "docs/architecture.md", "title": "全体の構成" }, { "file": "/別のフォルダ/設計書.html", "title": "設計書" }]` のように書く。`file` はプロジェクトからの相対パスか、絶対パス。資料と同じフォルダにある CSS・JS・画像も一緒に配るので、図の入った HTML の資料もそのまま見られる。ふつうは pin.mjs か画面のボタンで書き換える。
- `docs.categories`: 資料のカテゴリを決め直すときに使う。`{ "development": "開発メモ", "notes/2026": "議事録" }` のように、フォルダ（または資料のパス）とカテゴリ名を書く。書かなければ、フォルダ名（adr、design、development など）とファイル名（requirements、status など）から自動で分ける。番号だけ違う同じ資料（requirements_v0.2.md と v0.3 など）は、古い番号に「古い版」と付けて、ふだんは一覧に出さない。
- `activity.files`: ファイルの保存を見張って「いま作業していること」の欄に出す。false で止める。
- `activity.agents`: Claude Code と Codex の作業記録を読み、このプロジェクトでの AI の動き（編集したファイル、実行したコマンドの説明、指示待ちかどうか）を出す。false で止める。
- **連携**（ほかの道具・サービス）: Vercel・Netlify・Supabase・Docker など、プロジェクトのファイルから使っていそうなものを自動で拾って「連携」の画面に出す。足すときは `"integrations": [{ "type": "statuspage"|"http"|"command"|"port"|"activity", ... }]`。コマンドは読み取り専用の許可リストだけ、トークンは環境変数の名前（`DEV_STATUS_` で始まるもの）だけを書く。詳しくは README の「連携」。止めるなら `"integrations": false`。
- 設定を変えたら `stop.sh` → `start.sh` で読み直す。

## 置き場所と安全

- メモ・記録・設定はすべて `<プロジェクト>/.dev-status/` に置く。起動時に `.git/info/exclude` に足すので commit されない（`.gitignore` は書き換えない）。
- メモは `.dev-status/memo/memo.md`。入力して0.8秒で自動保存し、前の版を5分に1つ（最大500個）残す。
- 127.0.0.1 でだけ待ち受ける。メモの書き込みは同じ画面からだけ受け付ける。
- ファイルの保存は名前と時刻だけを見て、中身は読まない。`.` で始まるもの、node_modules などの生成物、git が無視するファイルは数えない。
- AI の動きは `~/.claude*/projects/` と `~/.codex/sessions/` の作業記録から読む。出すのはツールの種類、プロジェクト内のファイル名、Claude Code がコマンドに付けた説明文だけで、指示の文面・AI の返答・コマンドの引数は出さない。
- 読むのは git の状態、gh の PR 一覧、本番サイトの応答、資料のフォルダ、上の作業記録だけ。`.env` などの秘密のファイルは読まない。資料のフォルダの外や、`.` で始まるファイルは配信しない。
- 本番に何かを書き込むことはない。

## 使い終わったら

起動した URL と、止め方（`stop.sh`）をユーザーに伝える。
