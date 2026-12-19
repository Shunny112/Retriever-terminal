# Retriever の Windows アプリを、このパソコンで組み立てて入れる。get.ps1（インストールの1行）と、アプリの自動の更新から呼ぶ。
# このパソコンで組み立てるので、Windows の「発行元を確認できない」警告（SmartScreen）は出ない。
# 入れる場所: %LOCALAPPDATA%\Programs\Retriever\app-<版>\Retriever.exe（スタートメニューにも置く）
# 要るもの: Node.js 20 以上（npm も一緒に入る）。git があると、プロジェクトの一番上のフォルダを見分けられる
param([switch]$NoLaunch)
$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot
$Root = Split-Path $Here -Parent
$Ver = (Get-Content (Join-Path $Root 'VERSION') -Raw).Trim()

function Fail($msg) { Write-Host $msg -ForegroundColor Red; exit 1 }
if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Fail 'Node.js がありません。PowerShell で「winget install OpenJS.NodeJS.LTS」を実行してから、もう一度試してください。 / Node.js is missing. Run: winget install OpenJS.NodeJS.LTS' }
if (-not (Get-Command npm -ErrorAction SilentlyContinue)) { Fail 'npm がありません。Node.js を入れ直してください。 / npm is missing. Reinstall Node.js.' }
$NodeMajor = [int](& node -p "process.versions.node.split('.')[0]")
if ($NodeMajor -lt 20) { Fail "Node.js が古いです（$NodeMajor）。20 以上を入れてください。 / Node.js 20 or later is required." }
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Write-Host '注意: git が見つかりません。「winget install Git.Git」で入れておくと、GitHub の欄なども使えます。 / Note: git is missing (winget install Git.Git).' -ForegroundColor Yellow }

$Arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
$Out = Join-Path ([IO.Path]::GetTempPath()) ('retriever-build-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

Push-Location $Here
try {
  Write-Host "Retriever $Ver を組み立てています（はじめては数分かかります）… / Building Retriever $Ver…"
  & npm ci --no-audit --no-fund --loglevel=error
  if ($LASTEXITCODE -ne 0) { Fail 'npm ci に失敗しました。ネットにつながっているか確かめてください。 / npm ci failed.' }
  & node pack.mjs --out $Out --arch $Arch --platform win32
  if ($LASTEXITCODE -ne 0) { Fail '組み立てに失敗しました。 / Packaging failed.' }
} finally { Pop-Location }

$Built = Get-ChildItem $Out -Directory | Select-Object -First 1
if (-not $Built -or -not (Test-Path (Join-Path $Built.FullName 'Retriever.exe'))) { Fail '組み立てたアプリが見つかりません。 / Built app not found.' }

$Base = Join-Path $env:LOCALAPPDATA 'Programs\Retriever'
New-Item -ItemType Directory -Force -Path $Base | Out-Null
# 同じ版のフォルダがあって動いている（消せない）ときは、別の名前で入れる
$Dest = Join-Path $Base "app-$Ver"
if (Test-Path $Dest) {
  try { Remove-Item $Dest -Recurse -Force -ErrorAction Stop } catch { $Dest = "$Dest-" + (Get-Date -Format 'yyyyMMddHHmmss') }
}
Copy-Item $Built.FullName $Dest -Recurse
Remove-Item $Out -Recurse -Force -ErrorAction SilentlyContinue
$Exe = Join-Path $Dest 'Retriever.exe'
Set-Content -Path (Join-Path $Base 'current.txt') -Value $Exe -Encoding UTF8

# スタートメニューに置く（通知を「Retriever」の名前で出すのにも使う）
Start-Process -FilePath $Exe -ArgumentList '--install-shortcut' -Wait

# 前の版を片づける。いま動いている版（自動の更新の途中など）は消さない
$Running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path } | ForEach-Object { $_.Path })
Get-ChildItem $Base -Directory -Filter 'app-*' | Where-Object { $_.FullName -ne $Dest } | ForEach-Object {
  $dir = $_.FullName
  if (-not ($Running | Where-Object { $_ -like "$dir\*" })) { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host "入れました: $Exe / Installed." -ForegroundColor Green
if (-not $NoLaunch) { Start-Process -FilePath $Exe }
