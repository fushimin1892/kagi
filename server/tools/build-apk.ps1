# Android アプリ（APK）を作って、サーバーの配布場所（public\kagi.apk）に置く。
#   powershell -ExecutionPolicy Bypass -File tools\build-apk.ps1
# 接続先は固定し、コードは難読化する。署名が本番の鍵と一致しなければ置かない。
#   -Security: 安全のための更新として出す（これより古いアプリには、更新を強く求める）
param([switch]$Security)

$ErrorActionPreference = 'Stop'
$ServerDir = Split-Path $PSScriptRoot -Parent
$Source    = 'C:\src\kagi'
$Work      = 'C:\src\kagi-build'
$Server    = 'https://videoplz.duckdns.org'
$Symbols   = Join-Path $env:LOCALAPPDATA 'Kagi\symbols'
$Signer    = 'C:\src\android-sdk\build-tools\36.0.0\apksigner.bat'
$CertHead  = '47fb9d8e45878d91'
$CertFile  = 'C:\src\kagi-keys\cert-sha256.txt'
if (Test-Path $CertFile) { $CertHead = (Get-Content $CertFile -Raw).Trim() }

Write-Host 'Flutter のプロジェクトを写しています…'
robocopy $Source $Work /MIR /XD build .dart_tool .git /NFL /NDL /NJH /NJS /NP | Out-Null

# この APK の番号（作った時刻）。アプリの「更新を確認」が、配布中の kagi-apk.json の番号と比べる
$Build = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()

Write-Host 'APK を作っています（2 分ほど）…'
Push-Location $Work
$ErrorActionPreference = 'Continue'
try {
    & flutter build apk --release --obfuscate "--split-debug-info=$Symbols" "--dart-define=KAGI_SERVER=$Server" "--dart-define=KAGI_BUILD=$Build" 2>&1 |
        ForEach-Object { "$_" } | Select-Object -Last 2
    $code = $LASTEXITCODE
} finally { Pop-Location; $ErrorActionPreference = 'Stop' }
if ($code -ne 0) { throw 'flutter build apk に失敗しました' }

$apk = Join-Path $Work 'build\app\outputs\flutter-apk\app-release.apk'
$env:JAVA_HOME = 'C:\src\jdk'
$cert = & $Signer verify --print-certs $apk | Select-String 'SHA-256'
if ("$cert" -notmatch $CertHead) { throw "署名が本番の鍵と違います: $cert" }

Copy-Item $apk (Join-Path $ServerDir 'public\kagi.apk') -Force
# 配布情報（版・SHA-256・大きさ）に署名する。アプリは署名と SHA-256 が合う APK だけを入れる
if ($Security) {
    & (Join-Path $PSScriptRoot 'sign.ps1') -Apk "$Build" -MinBuild "$Build"
} else {
    & (Join-Path $PSScriptRoot 'sign.ps1') -Apk "$Build"
}
New-Item -ItemType Directory -Force (Join-Path $Source 'build\app\outputs\flutter-apk') | Out-Null
Copy-Item $apk (Join-Path $Source 'build\app\outputs\flutter-apk\app-release.apk') -Force
$mb = [Math]::Round((Get-Item $apk).Length / 1MB, 1)
Write-Host ''
Write-Host "置きました: public\kagi.apk（$mb MB、署名 OK）" -ForegroundColor Green
