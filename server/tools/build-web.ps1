# ブラウザ版アプリ（iPhone のホーム画面アプリ）を作って、サーバーの public\app に置く。
#
#   .\tools\build-web.ps1
#
# Flutter のプロジェクト（既定 C:\src\kagi）を一時フォルダに写してからビルドする。
# そのままビルドすると、VS Code の Java 拡張が build フォルダを掴んでいて失敗することがあるため。
#
# 注意: このファイルは UTF-8 (BOM 付き) で保存すること。

param(
    [string]$Project = 'C:\src\kagi'
)

$ErrorActionPreference = 'Stop'

$ServerDir = Split-Path $PSScriptRoot -Parent
$Target    = Join-Path $ServerDir 'public\app'
$Work      = Join-Path $env:TEMP 'kagi-web-build'

Write-Host 'Flutter のプロジェクトを写しています…'
if (Test-Path $Work) { Remove-Item $Work -Recurse -Force }
New-Item -ItemType Directory -Path $Work | Out-Null
foreach ($name in 'lib', 'web', 'assets', 'pubspec.yaml', 'pubspec.lock', 'analysis_options.yaml') {
    $src = Join-Path $Project $name
    if (Test-Path $src) { Copy-Item $src -Destination $Work -Recurse }
}

# 月に 1 回の部品の点検（tools/deps-check.js）で使う、アプリの部品の一覧を写しておく
$Deps = Join-Path $ServerDir 'deps'
New-Item -ItemType Directory -Force -Path $Deps | Out-Null
Copy-Item (Join-Path $Project 'pubspec.lock') -Destination (Join-Path $Deps 'app-pubspec.lock') -Force

Write-Host 'ビルドしています（1〜2 分）…'
Push-Location $Work
try {
    # 描画エンジンもサーバーから配る（外部の CDN を使わない）
    # --wasm: 対応するブラウザ（Chrome / Edge / Firefox / Safari 18.2 以降）は WebAssembly 版で速く起動する。
    # 対応しないブラウザは同じビルドに入っている JavaScript 版へ自動で切り替わる
    # flutter は案内を stderr に出す。PowerShell 5.1 はそれをエラー扱いするので、ここだけ止めない
    # -O2: 既定の -O4 は型の確かめを省くため、WebAssembly 版でログインと PIN の解除が止まった（2026-10-09）
    $ErrorActionPreference = 'Continue'
    & flutter build web --release --wasm -O2 --base-href /app/ --no-web-resources-cdn --pwa-strategy=none 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($code -ne 0) { throw 'flutter build web に失敗しました' }
} finally {
    Pop-Location
}

Write-Host '署名と圧縮をしています…'
$Stage = Join-Path $env:TEMP 'kagi-web-stage'
if (Test-Path $Stage) { Remove-Item $Stage -Recurse -Force }
New-Item -ItemType Directory -Path $Stage | Out-Null
Copy-Item (Join-Path $Work 'build\web') -Destination (Join-Path $Stage 'app') -Recurse
Copy-Item (Join-Path $ServerDir 'public\share-sw.js') -Destination $Stage
Remove-Item $Work -Recurse -Force
Get-ChildItem (Join-Path $Stage 'app') -Recurse -Filter '*.symbols' | Remove-Item -Force
Remove-Item (Join-Path $Stage 'app\flutter_service_worker.js') -Force -ErrorAction SilentlyContinue

$env:KAGI_PUBLIC_DIR = $Stage
try { & (Join-Path $PSScriptRoot 'sign.ps1') } finally { Remove-Item Env:\KAGI_PUBLIC_DIR -ErrorAction SilentlyContinue }
& node (Join-Path $PSScriptRoot 'precompress.js') (Join-Path $Stage 'app')
if ($LASTEXITCODE -ne 0) { throw '圧縮に失敗しました' }

Write-Host 'サーバーに置いています…'
robocopy (Join-Path $Stage 'app') $Target /MIR /R:3 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw 'public\app に置けませんでした' }
Remove-Item $Stage -Recurse -Force

Write-Host ''
Write-Host '置きました。サーバーの /app/ で開けます。' -ForegroundColor Green
