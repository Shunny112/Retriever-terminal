# Retriever の Windows アプリを、GitHub から取ってきて、このパソコンで組み立てて入れる。使い方（PowerShell で1行）:
#   irm https://raw.githubusercontent.com/Shunny112/Retriever-terminal/main/win/get.ps1 | iex
# irm | iex で読むファイルなので、BOM は付けない（UTF-8 として配られる）。
# このパソコンで組み立てるので、Windows の「発行元を確認できない」警告は出ない。
# 要るもの: Node.js 20 以上（winget install OpenJS.NodeJS.LTS）。git もあると便利（winget install Git.Git）
& {
  $ErrorActionPreference = 'Stop'
  $Repo = if ($env:RETRIEVER_REPO) { $env:RETRIEVER_REPO } else { 'Shunny112/Retriever-terminal' }
  $Branch = if ($env:RETRIEVER_BRANCH) { $env:RETRIEVER_BRANCH } else { 'main' }
  if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
    Write-Host 'Node.js がありません。次の1行で入れて、PowerShell を開き直してから、もう一度実行してください。 / Node.js is missing. Install it, reopen PowerShell, and run this again:' -ForegroundColor Red
    Write-Host '  winget install OpenJS.NodeJS.LTS'
    return
  }
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $Tmp = Join-Path ([IO.Path]::GetTempPath()) ('retriever-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
  New-Item -ItemType Directory -Path $Tmp | Out-Null
  try {
    Write-Host 'GitHub から取ってきています… / Downloading from GitHub…'
    $Zip = Join-Path $Tmp 'src.zip'
    Invoke-WebRequest -UseBasicParsing -Uri "https://codeload.github.com/$Repo/zip/refs/heads/$Branch" -OutFile $Zip
    Expand-Archive -Path $Zip -DestinationPath (Join-Path $Tmp 'src')
    $Src = Get-ChildItem (Join-Path $Tmp 'src') -Directory | Select-Object -First 1
    $Build = Join-Path $Src.FullName 'win\build.ps1'
    if (-not (Test-Path $Build)) { Write-Host '取ってきた中身に win\build.ps1 がありません。 / win\build.ps1 is missing.' -ForegroundColor Red; return }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Build
    if ($LASTEXITCODE -eq 0) { Write-Host 'Retriever を開きます。スタートメニューの「Retriever」からも開けます。 / Opening Retriever.' -ForegroundColor Green }
  } finally {
    Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue
  }
}
