# Web 版（iPhone 用）の署名鍵を新しく作り、アプリに埋め込む公開鍵（share-sw.js と Flutter の web\index.html）も書き換える。
# 完全に初期状態から始めるとき用。今の鍵があるときは何もしない（先に別の場所へよけること）。
# このあと npm run build:web で作り直すと、新しい鍵で署名される。
# 注意: このファイルは UTF-8 (BOM 付き) で保存すること。
param(
    [string]$KeyDir = (Join-Path $env:LOCALAPPDATA 'Kagi\signing'),
    [string]$ServerDir = (Split-Path $PSScriptRoot -Parent),
    [string]$FlutterDir = 'C:\src\kagi'
)

$ErrorActionPreference = 'Stop'
$KeyFile = Join-Path $KeyDir 'app-sign.key'
$PubFile = Join-Path $KeyDir 'app-sign.pub.json'
$Targets = @((Join-Path $ServerDir 'public\share-sw.js'), (Join-Path $FlutterDir 'web\index.html'))

if (Test-Path $KeyFile) { throw "すでに鍵があります: $KeyFile（作り直すときは、先に signing フォルダを別の場所へよけてください）" }
foreach ($t in $Targets) { if (-not (Test-Path $t)) { throw "見つかりません: $t" } }

$pair = (& node (Join-Path $PSScriptRoot 'sign-release.js') keygen) | ConvertFrom-Json
$jwk = $pair.publicJwk | ConvertTo-Json -Compress

New-Item -ItemType Directory -Force $KeyDir | Out-Null
ConvertFrom-SecureString (ConvertTo-SecureString $pair.privatePem -AsPlainText -Force) | Set-Content -Path $KeyFile -Encoding ascii
$jwk | Set-Content -Path $PubFile -Encoding ascii
Write-Host "新しい鍵を作りました: $KeyDir" -ForegroundColor Green

foreach ($t in $Targets) {
    $text = [IO.File]::ReadAllText($t)
    $re = [regex]'SIGN_KEY = \{[^}]*\};'
    if ($re.Matches($text).Count -ne 1) { throw "埋め込みの場所が見つかりません: $t" }
    $text = $re.Replace($text, { param($m) "SIGN_KEY = $jwk;" })
    [IO.File]::WriteAllText($t, $text, (New-Object Text.UTF8Encoding $false))
    Write-Host "公開鍵を書き換えました: $t" -ForegroundColor Green
}
Write-Host ''
Write-Host '次に npm run build:web を実行して、新しい鍵で Web 版を作り直してください。'
