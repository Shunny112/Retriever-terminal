# Retriever [Beta]

**English** · [日本語](#japanese)

Retriever is a Mac app that shows the current state of the project you are working on: git, GitHub, production, docs and notes, on one screen that updates by itself. It also has a built-in terminal, so you can watch the project and run commands side by side in the same window. Everything stays on your own Mac.

**You do not need any AI tool to use it.** Install the app, choose a project folder, and it works. Retriever looks at the project and writes its own settings the first time. If you also use Claude Code or Codex, it shows what the AI is doing as well, and you can open it by asking the AI.

> **This is a beta.** It works, but it is still changing. Layout and settings may change, and some parts may not work yet. Please report problems in Issues.

## What you see

| Section | Contents |
|---|---|
| Now | Whether you are working or idle, the last saved file and which AI changed it, what your AI tools (Claude Code, Codex, Copilot CLI, Cursor, Gemini CLI, Grok and more) are doing, and a 12-hour activity strip |
| Pinned docs | Design docs and handover notes you must read, pinned to the top. Files outside the project folder are allowed |
| Notes | A note that saves as you type. Earlier versions can be restored |
| Local work | Branch, uncommitted changes (lines per file), unpushed commits, recent commits |
| Production | Whether each site responds, the deployed version, Cloudflare Access status, response-time chart |
| GitHub | Open PRs with CI results, recently merged PRs, recent commits, Actions runs and releases on the default branch. Without PRs (direct pushes), commits per day replace merges per day |
| Docs | `.md` and `.html` files grouped by category, with search |

In the Mac app you can open projects in tabs, split a tab left/right or up/down, and float a pane.

**Terminal.** Any pane can be a terminal. Press ⌘J (or the terminal button at the top right of the site) to open your usual shell next to the current pane, already in that project's folder. Choose "Open terminal" in a new tab to start one in your home folder. The terminal runs inside the app (xterm.js, bundled); keystrokes and output never pass through the site's server. Drop files or images onto a terminal, or paste an image with ⌘V, to type their paths (images are saved as PNG in a temporary folder; nothing is run). Images printed with `imgcat` (iTerm2 format) or sixel show inline. ⌘F finds text and ⌘K clears the terminal. You can pick the accent color, background tint and font, and hide the sidebar.

## Install the Mac app

Run this one line in Terminal. It downloads the source from GitHub, builds the app on your Mac, puts it in Applications and opens it. It does not go through the App Store. Because the app is built on your own Mac, macOS does not show the "unidentified developer" warning.

```sh
curl -fsSL https://raw.githubusercontent.com/Shunny112/Retriever-terminal/main/app/get.sh | sh
```

You need the Command Line Tools (a window offers to install them if they are missing; run the line again afterwards) and Node.js 20 or later. For the GitHub section you also need `gh`, signed in with `gh auth login`. From v1.2.0 the app updates itself: it checks GitHub releases one minute after launch and every 6 hours, rebuilds the new version in the background, and asks you to relaunch. You can also choose Retriever → Check for Updates…. If you installed v1.1.0 or earlier, run the same line once more to get this.

| Action | Keys |
|---|---|
| New tab (project list) | ⌘T |
| Split right / down | ⌘D / ⇧⌘D |
| Open a terminal on the right | ⌘J |
| Hide or show the sidebar | ⌘B |
| Search everything | ⌘K |
| Settings | ⌘, |
| Guide | ⌘? |

## Install the Windows app (beta)

Run this one line in PowerShell. It downloads the source from GitHub, builds the app on your PC, adds it to the Start menu and opens it. Because the app is built on your own PC, Windows does not show the "unknown publisher" (SmartScreen) warning.

```powershell
irm https://raw.githubusercontent.com/Shunny112/Retriever-terminal/main/win/get.ps1 | iex
```

You need Windows 10 or 11 and Node.js 20 or later (`winget install OpenJS.NodeJS.LTS`). Install git too (`winget install Git.Git`) so Retriever can find the top folder of each project, and `gh` for the GitHub section. The app is installed under `%LOCALAPPDATA%\Programs\Retriever` and updates itself the same way as the Mac app. The terminal opens PowerShell by default; you can choose another shell in Settings. The Windows app is newer than the Mac app and has had less testing, so please report problems in Issues.

| Action | Keys |
|---|---|
| New tab (project list) | Ctrl+Shift+T |
| Split right / down | Ctrl+Shift+D / Ctrl+Shift+E |
| Open a terminal on the right | Ctrl+Shift+J |
| Choose a project / open a folder | Ctrl+Shift+P / Ctrl+Shift+O |
| Zoom or restore a pane | Ctrl+Shift+Enter |
| Close a pane | Ctrl+Shift+W |
| Settings | Ctrl+, |
| Guide | F1 |

The same items are in the ≡ menu at the top right of the window.

## Use it from Claude Code / Codex (optional)

```sh
git clone https://github.com/Shunny112/Retriever-terminal.git
cd Retriever-terminal
sh install.sh
```

Then, in your project folder, ask Claude Code or Codex to "open the status site". This also lets you use Retriever in a browser on Linux. Without the app or AI, run `sh ~/.agents/skills/dev-status-site/scripts/start.sh` in the project folder. A browser opens.

## Language

The interface is in Japanese by default. To switch to English, open Settings (⌘,) in the Mac app, or click the color circle at the top right of the site, and choose **English** under **言語**. Only the interface changes. Documents, notes and project data stay as they are. The full guide ([GUIDE.md](GUIDE.md)) is written in Japanese.

## Privacy and safety

- The site listens on 127.0.0.1 only. Nothing is sent anywhere.
- It only reads: git status, `gh` PR lists, production responses, your docs folder, Claude Code / Codex / GitHub Copilot CLI / Cursor session logs (tool names, file names and command descriptions only; never your prompts or the AI's replies), and the process list (to tell which AI is running in the project and which one changed a file; command arguments are never shown).
- File activity is tracked by name and time only. Contents are not read.
- The screen does not call any AI, so it uses no tokens while you look at it.
- Notes and logs stay in `<project>/.dev-status/` and are never committed.

## Requirements

- macOS 13 or later, or Windows 10 / 11 (beta), for the app. The site also runs in a browser on Linux
- Node.js 20 or later, git, and `gh` for the GitHub section

---

<a id="japanese"></a>

# Retriever【ベータ版】（日本語）

[English](#retriever-beta) · **日本語**

いま開発しているプロジェクトの状況（git・GitHub・本番・資料・メモ）を、自分のパソコンの中だけで1画面にまとめて見るための Mac アプリです。ターミナルも入っているので、状況を見ながら、同じ窓の隣でコマンドを打てます。

**AI の道具が無くても使えます。** アプリを入れて、プロジェクトのフォルダを選ぶだけです。初めてのプロジェクトでは、Retriever が中身を見て設定を自分で作ります。Claude Code や Codex を使っていれば、AI が今していることも画面に出て、AI に「状況サイトを開いて」と頼んで開くこともできます。

> **ベータ版です。** 使えますが、まだ作っている途中です。見た目や設定の書き方が変わったり、うまく動かない所があったりします。気づいたことは Issues で知らせてください。

いま作業しているプロジェクトの状況を、自分のパソコンの中だけで開ける画面にまとめます。画面は自動で更新されます。Mac アプリでは、プロジェクトをタブで並べ、1つのタブを左右・上下に分けて同時に見られます。

**ターミナルも使えます。** どの面もターミナルにできます。⌘J（またはサイトの右上の「ターミナル」ボタン）で、いま見ている面の右に、そのプロジェクトのフォルダでいつものシェルが開きます。状況の画面とターミナルを同じ窓に並べて、見ながら作業できます。くわしくは「[Mac アプリ](#mac-アプリベータ)」を見てください。

操作・設定・困ったときの直し方は、[使い方（GUIDE.md）](GUIDE.md)にまとめてあります。アプリとサイトの中では、⌘K の「使い方を見る」で開けます。

Mac アプリは、ターミナルで次の1行を実行すると入ります（App Store は通しません）。くわしくは「[Mac アプリ](#mac-アプリベータ)」を見てください。

```sh
curl -fsSL https://raw.githubusercontent.com/Shunny112/Retriever-terminal/main/app/get.sh | sh
```

**表示言語**　Mac は「設定」（⌘,）の「言語」、ブラウザは右上の色の丸から「言語」を開き、「日本語」または「English」を選びます。初回の案内からも変更できます。メモや資料の内容は変わりません。

画面に出るもの:

| 欄 | 中身 |
|---|---|
| いま作業していること | 作業中か、手が止まっているか。最後に保存したファイルと、それを書き換えた AI。Claude Code・Codex・Copilot CLI・Cursor・Gemini CLI・Grok などが今やっていること、直近12時間の動きの帯 |
| 必須の資料 | 設計書や引き継ぎなど「これだけは必ず見る」資料を、概要のいちばん上に固定します。プロジェクトの外のフォルダにある資料も指定できます |
| メモ | 書くと自動で保存されます。前の版に戻すこともできます |
| 手元の作業 | 作業中のブランチ、まだコミットしていない変更（ファイルごとの行数つき）、まだ push していないコミット、最近のコミット |
| 本番の状態 | 本番サイトが応答しているか、動いている版、Cloudflare Access の有無 |
| グラフ | 本番の応答時間（1時間〜7日）、1日ごとにマージした PR の数（30日。PR が無いときは、1日ごとのコミットの数） |
| GitHub | オープンの PR と CI の結果、最近マージしたもの、既定ブランチの最近のコミット・Actions の実行・リリース。PR を使わず直接 push する運用でも状態が分かります |
| 変化の記録 | コミット、PR、リリース、Actions の失敗、本番の版の変化を時刻つきで残します |
| 連携 | Claude Code・Codex・Cloudflare 以外の道具やサービス（GitHub・Vercel・Netlify・Supabase・Fly.io・npm・Docker の障害情報、docker のコンテナ、自分の API、手元のポート、Aider などの動き）。AI を使わず、読み取りだけで集めます |
| 資料 | docs/ などの .md と .html を、カテゴリ（要件、設計、意思決定の記録など）に分けて一覧にします。検索でき、番号の古い版は隠せます。ファイルを直すと、すぐに読み直します |

## 必要なもの

- Node.js 20 以上（macOS・Windows・Linux。Windows ではアプリでも使えます。「[Windows アプリ](#windows-アプリベータ)」を見てください）
- git
- GitHub の欄を出すなら `gh`（`gh auth login` 済み）

## 入れ方

GitHub から取ってくる場合:

```sh
git clone https://github.com/Shunny112/Retriever-terminal.git
cd Retriever-terminal
sh install.sh
```

zip で受け取った場合は、展開したフォルダで次を実行します。Claude Code と Codex の両方にスキルを入れます。

```sh
sh install.sh
```

入る場所:
- Claude Code: `~/.claude/skills/dev-status-site`。`CLAUDE_CONFIG_DIR` を設定していれば、その下の `skills/` に入ります。
- Codex: `~/.codex/skills/dev-status-site`（`CODEX_HOME` を設定していれば、その下）と、新しい Codex が読む `~/.agents/skills/dev-status-site` の両方に入ります。
- `~/.claude-*` のような別のアカウントのフォルダにすでに入っていれば、そこも新しい版に置き換えます。
- 入れたあとは Claude Code / Codex を開き直します。

## Mac アプリ（ベータ）

### 入れ方（App Store を通さない）

ターミナルで次の1行を実行すると、GitHub から取ってきて、自分のパソコンでアプリを組み立て、「アプリケーション」フォルダに入れて開きます。自分のパソコンで組み立てるので、「開発元を確認できない」の警告は出ません。

```sh
curl -fsSL https://raw.githubusercontent.com/Shunny112/Retriever-terminal/main/app/get.sh | sh
```

- 要るもの: Command Line Tools（無ければ、実行したときに入れる窓が出ます。入れ終わったら、もう一度同じ1行を実行します）と Node.js 20 以上
- はじめて開くと、Dock に置いておくかを聞きます。「Dock に追加」を押すと、閉じたあとも Dock から開けます。あとからでも「Retriever」メニューの「Dock に追加」で置けます。
- 新しい版にしたいときも、同じ1行を実行します。


ブラウザの代わりに、Mac のアプリ「Retriever」として開けます。Dock から開け、開くと前に開いていたタブと面を戻し、それぞれのプロジェクトのサイトを起動して出します。本番や GitHub へのリンクは、いつものブラウザで開きます。ウィンドウを閉じても、お知らせと自動の更新は裏で続きます。

アプリでは、1つの窓にプロジェクトをタブで並べ、1つのタブを左右・上下に分けて同時に見られます。中のサイトは暗い色と等幅の文字になります。窓を透かすかどうかは「表示」メニューの「窓を透かす」で切り替えられます（初めは透かしません）。

| 操作 | キー |
|---|---|
| 新しいタブ（プロジェクトの一覧が出る） | ⌘T |
| 右に分ける ／ 下に分ける | ⌘D ／ ⇧⌘D |
| ターミナルを右に開く | ⌘J |
| 左の一覧をしまう・出す | ⌘B（上の帯のいちばん左のボタンでも） |
| 設定（窓の透かし・ターミナルの文字の大きさなど） | ⌘, |
| 次の面 ／ 前の面 | ⌘] ／ ⌘[ |
| 面を広げる・戻す | ⇧⌘↩ |
| 面を閉じる ／ タブを閉じる | ⌘W ／ ⇧⌘W |
| タブを移る | ⌘1〜⌘9、⇧⌘] ／ ⇧⌘[ |

面の上で右クリックすると、左・上にも分ける、面を浮かせる（小さな窓にして前に出しておく）などの操作が出ます。開いていたタブと面は、次に開いたときに戻ります。

面をターミナルにすることもできます。面の見出しのターミナルの印、右クリックの「ターミナルを右に開く」、⌘J、サイトの右上の「ターミナル」ボタンのどれかで、その面の右に、そのプロジェクトのフォルダでいつものシェルが開きます。新しい面の一覧の「ターミナルを開く」からはホームのフォルダで開きます。シェルはアプリが動かし、文字の表示にはアプリに同梱した xterm.js（MIT ライセンス、`app/term/vendor/`）を使います。キーの入力と出力はアプリの中だけでやり取りし、サイトのサーバーは通りません。面を閉じるとシェルも終わります。

ターミナルの面にファイルや画像をドロップするか、クリップボードの画像を ⌘V で貼ると、その場所が入力に入ります（画像は一時フォルダに PNG で保存します。Enter は押されません）。Claude Code や Codex に画像を渡すときに使えます。`imgcat` などで出した画像（iTerm2 の形式と sixel）はターミナルの中に表示され、⌘F で探す、⌘K で表示を消す、もできます。

Xcode（または Command Line Tools）が入っていれば、このリポジトリのフォルダで次を実行すると、組み立てて「アプリケーション」フォルダに入れます。

```sh
sh app/build.sh --install
```

- Node.js（20 以上）が要ります。
- スキルをまだ入れていなくても、アプリが中に持っているスキルを最初に入れます。
- 「Developer ID Application」の証明書があれば、それで署名します。さらに `NOTARY_PROFILE=<名前> sh app/build.sh` とすると Apple の公証を通し、ほかの人に配れる形（`app/dist/Retriever-mac.zip`）になります。

## Windows アプリ（ベータ）

PowerShell で次の1行を実行すると、GitHub から取ってきて、自分のパソコンでアプリを組み立て、スタートメニューに置いて開きます。自分のパソコンで組み立てるので、「発行元を確認できない」（SmartScreen）の警告は出ません。

```powershell
irm https://raw.githubusercontent.com/Shunny112/Retriever-terminal/main/win/get.ps1 | iex
```

- 要るもの: Windows 10 または 11、Node.js 20 以上（`winget install OpenJS.NodeJS.LTS`）。git（`winget install Git.Git`）も入れておくと、プロジェクトの一番上のフォルダを見分けられます。GitHub の欄には `gh` が要ります
- 入る場所は `%LOCALAPPDATA%\Programs\Retriever` です。Mac アプリと同じく、自分で新しい版にします
- ターミナルは初めは PowerShell で開きます。設定でほかのシェルにも変えられます
- Mac アプリより新しく、まだ試した数が少ない版です。うまく動かない所があれば Issues で知らせてください

| 操作 | キー |
|---|---|
| 新しいタブ（プロジェクトの一覧が出る） | Ctrl+Shift+T |
| 右に分ける ／ 下に分ける | Ctrl+Shift+D ／ Ctrl+Shift+E |
| ターミナルを右に開く | Ctrl+Shift+J |
| プロジェクトを選ぶ ／ フォルダを選んで開く | Ctrl+Shift+P ／ Ctrl+Shift+O |
| 面を広げる・戻す | Ctrl+Shift+Enter |
| 面を閉じる | Ctrl+Shift+W |
| 設定 | Ctrl+, |
| 使い方 | F1 |

同じ操作は、窓の右上の「≡」のメニューにもあります。

## 使い方

**Mac アプリ**：アプリを開いて、新しいタブ（⌘T）の一覧から「フォルダを選ぶ」でプロジェクトのフォルダを選びます。AI は要りません。初めてのプロジェクトでは、Retriever が中身（git、README、docs/）を見て、設定 `.dev-status/config.json` を作ります。必須の資料は、画面の「☆ 必須にする」で足せます。

**Claude Code ／ Codex から**（使っている人だけ）：プロジェクトのフォルダで Claude Code か Codex を開き、次のように頼みます。

> 状況サイトを開いて

このときは、AI がプロジェクトの中身を見て設定を作り、必須にする資料（設計書、構成、引き継ぎなど）をどれにするかを聞いてきます。あとから画面の「☆ 必須にする」で足すこともできます。そのあとサイトを起動して、URL を教えてくれます（例: http://127.0.0.1:8160/）。

AI を使わずに、自分のターミナルから直接起動することもできます。プロジェクトのフォルダに移ってから、次をそのまま貼り付けて実行します。起動するとブラウザが開きます。

```sh
sh ~/.agents/skills/dev-status-site/scripts/start.sh
```

止めるときは次を実行します。

```sh
sh ~/.agents/skills/dev-status-site/scripts/stop.sh
```

プロジェクトのフォルダに移らずに、場所を後ろに付けて起動することもできます（例: `sh ~/.agents/skills/dev-status-site/scripts/start.sh ~/Documents/my-app`）。`install.sh` はどの環境でも `~/.agents/skills` に入れるので、このコマンドは Claude Code だけ・Codex だけを使っている人でも同じです。

プロジェクトを切り替えるときは、画面の上の「プロジェクト」から選びます。止まっているプロジェクトは、選ぶとその場で起動します。一度起動したプロジェクトが一覧に載ります（一覧は `~/.dev-status/projects.json`）。最近 Claude Code・Codex で作業したフォルダも候補に出るので、選ぶだけで追加できます。

ブラウザで見ているときは、右上の「ターミナル」ボタンで、そのプロジェクトのフォルダをターミナルのアプリ（ターミナル・iTerm・Ghostty・Warp・Rex のうち入っているもの）で開きます。▾ で使うアプリを選べます。Mac 以外では、そのフォルダに移る `cd` のコマンドをコピーします。

設定を直したいときは、`.dev-status/config.json` を書き換えて、止めてから起動し直します。書き方は SKILL.md の「設定」にあります。

## 連携（いろいろな道具を1画面に）

左の「連携」に、ほかの道具やサービスの状況を集めます。AI のトークンは使いません。プロジェクトのファイル（`vercel.json`、`wrangler.toml`、`netlify.toml`、`supabase/`、`fly.toml`、`Dockerfile`、`package-lock.json`、`.aider*` など）を見て、使っていそうなものを**自動で**出します（「自動」の印）。止めたいときは設定に `"integrations": false`（自動も止める）か `"autoIntegrations": false`（自動だけ止める）と書きます。

足したいものは `.dev-status/config.json` の `"integrations"` に書きます。種類は5つです。

| type | 見るもの | 書き方の例 |
|---|---|---|
| `statuspage` | Atlassian Statuspage 形式の公開の障害情報 | `{"type":"statuspage","preset":"vercel"}`（preset: github・cloudflare・vercel・netlify・npm・supabase・fly・docker。ほかは `"url":"https://status.example.com"`） |
| `http` | 任意の HTTPS の API（JSON の中の値を取り出せる） | `{"type":"http","name":"自社API","url":"https://api.example.com/health","tokenEnv":"DEV_STATUS_MY_API","okWhen":{"path":"status","equals":"ok"},"rows":[{"label":"版","path":"version"}],"summaryPath":"version"}` |
| `command` | 手元のコマンド（読み取り専用の許可リストだけ） | `{"type":"command","name":"コンテナ","cmd":["docker","ps","--format","{{.Names}}  {{.Status}}"],"parse":"count"}` |
| `port` | 手元のポートが待ち受けているか | `{"type":"port","name":"開発サーバー","port":3000}` |
| `activity` | ファイル・フォルダの最後の更新（記録を残す道具が、最近動いたか） | `{"type":"activity","name":"Aider","paths":[".aider.chat.history.md"]}` |

- **秘密の値**: トークンは設定に書かず、環境変数の**名前**だけを `tokenEnv` に書きます。名前は `DEV_STATUS_` で始まるものだけ使えます（設定の書き換えで、ほかの秘密を外に送らせないため。使うときは `export DEV_STATUS_MY_API=…` のように、この名前で用意します）。値は画面にも記録にも出ません。さらに、送ってよい宛先は**自分のパソコンの** `~/.dev-status/trusted-hosts.json` に `{ "DEV_STATUS_MY_API": ["api.example.com"] }` のように書いたものだけです（プロジェクトの設定を書き換えられても、ここに無い宛先にはトークンを送りません）。https の宛先にだけ送り、転送（リダイレクト）は追いません。
- **コマンドの安全**: `docker ps`、`gh run list`、`vercel ls`、`kubectl get` など、読み取りだけのものに限ります。許可リストに無いコマンドや、読み取りの引数（`--json`、`--format`、`-n` など）以外が付いたもの（`--exec`、名前を足す・消す、ファイルに書く、など）は動かさず、画面に理由を出します。`cwd` と `paths` はプロジェクトの中だけです。実行ファイルは、PATH のうちプロジェクトの外にあるものだけから探します。許可リストは `scripts/integrations.mjs` の `READ_ONLY` にあります。
- **間隔**: 初めは60秒ごと。`"intervals": {"tools": 120}` で全体を、各項目の `"interval": 300`（秒）で個別に変えられます。
- **知らせ**: 状態が変わると「変化の記録」に残ります（Mac の通知は出しません）。
- 入っていないコマンド（自動で拾った docker など）は、画面に出しません。

## 新しい版にする

**Mac アプリも自動で更新されます（v1.2.0 から）。** 起動して1分後と6時間ごとに GitHub のリリースを確かめ、新しい版があれば裏で組み立て直して「アプリケーション」フォルダのものを入れ替え、「開き直しますか」と聞きます。開き直しても、タブと面は戻ります。メニューの「Retriever → 新しい版を確かめる…」で今すぐ確かめられます。v1.1.0 までのアプリを使っている人は、入れたときの1行を一度だけもう一度実行してください。

**スキルとサイトも自動で更新されます。** サイトを起動したときと6時間ごとに、GitHub に新しい「リリース」が出ていないかを確かめます。出ていれば自動でダウンロードして入れ直し、サイトも新しい版に入れ替わります（開いている画面も自動で読み直します）。

- 取りに行くのは、リリースが付いた版だけです。作業途中で main に push されただけの版は届きません。
- 画面の下の帯の版（例: `v1.0.0`）を押すと、いまの版と最新の版を見たり、「自動で更新する」をオフにしたり、今すぐ確かめたりできます。
- `v1.0.0` より前の版を使っている人は、自動の更新が入っていません。一度だけ手で新しくしてください。GitHub から入れた人はそのフォルダで、zip の人は新しい zip を展開したフォルダで、次を実行します。

```sh
git pull
sh install.sh
sh ~/.agents/skills/dev-status-site/scripts/stop.sh
sh ~/.agents/skills/dev-status-site/scripts/start.sh
```

（zip の人は `git pull` の行はいりません。止める・起動するは、プロジェクトのフォルダで実行します。）

## 配る版を決める（作っている人向け）

使っている人に届けたい版ができたら、このリポジトリのフォルダで次を実行します。版の番号は前より大きくします（例: 直しだけなら 1.0.1、機能を足したら 1.1.0）。

```sh
sh release.sh 1.1.0 "変えたことの短い説明"
```

`VERSION` を書き換えてコミットし、main と `v1.1.0` の印（タグ）を push して、GitHub にリリースを作ります。GitHub のコマンド `gh` にログインしている必要があります。使っている人のサイトは、6時間以内（起動したときにも）にこの版になります。

## 知っておいてほしいこと

- **データの置き場所**: メモ・記録・設定は、そのプロジェクトの `.dev-status/` に置かれます。git の除外設定（`.git/info/exclude`）に自動で足すので、commit されません。
- **開ける人**: このパソコンからしか開けません（127.0.0.1）。
- **トークン**: サイト自体は AI を使わないので、トークンを消費しません。
- **AI の動き**: Claude Code・Codex・GitHub Copilot CLI・Cursor がパソコンに残す作業記録を読んで出します。作業記録を読めない AI（Gemini CLI・Grok CLI・Grok Bot・Aider・OpenCode など）は、プロセスの一覧から「このフォルダで動いているか」を出します。AI はアイコンで示し、アイコンはパソコンに入っているアプリや VS Code の拡張機能から取り出します。指示の文面や AI の返答、コマンドの引数は画面に出しません。止めたいときは設定に `"activity": { "agents": false }` と書きます。
- **書き換えた AI**: ファイルの保存を見つけると、次の順にどの AI が書き換えたかを決めて「最近保存したファイル」に出します。① 作業記録にそのファイルの編集がある ② 保存の直後にそのファイルを開いているプロセスが、AI か AI の動かしたコマンド ③ そのときこのフォルダで AI が動いていた（「たぶん」と出す）。どれでもなければ人かエディタの保存とみなします。②と③は macOS と Linux だけで動きます。Mac アプリ（Swift 版）にはまだ入っていません。
- **書き込み**: 本番や GitHub に書き込むことはありません。読み取りだけです。
- **自動の更新**: GitHub（api.github.com と codeload.github.com）に、最新のリリースを問い合わせてダウンロードします。送るのは問い合わせだけで、プロジェクトの中身や個人の情報は送りません。
- **安全**: 他のサイトからは、このサイトの中身を読むこともメモを書き換えることもできません。資料は資料のフォルダの中だけを見せます。
- **ポート**: 8160 が使われていれば 8161、8162…と空いている番号を使います。プロジェクトごとに別のサイトを同時に動かせます。
