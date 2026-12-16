# iPhone 版（/app）と share-sw.js に署名する。初回は署名鍵を作る。
# 鍵はこの Windows アカウントでしか開けない形（DPAPI）で %LOCALAPPDATA%\Kagi\signing に置く。
#   -Apk <build> [-MinBuild <build>]: Android アプリの配布情報（kagi-apk.json）に署名する（build-apk.ps1 が呼ぶ）
param(
    [string]$Apk = '',
    [string]$MinBuild = ''
)

$ErrorActionPreference = 'Stop'
$ServerDir = Split-Path $PSScriptRoot -Parent
$KeyDir    = Join-Path $env:LOCALAPPDATA 'Kagi\signing'
$KeyFile   = Join-Path $KeyDir 'app-sign.key'
$PubFile   = Join-Path $KeyDir 'app-sign.pub.json'
$Tool      = Join-Path $PSScriptRoot 'sign-release.js'

function Save-Protected([string]$text, [string]$path) {
    $secure = ConvertTo-SecureString $text -AsPlainText -Force
    ConvertFrom-SecureString $secure | Set-Content -Path $path -Encoding ascii
}
function Read-Protected([string]$path) {
    $secure = (Get-Content $path -Raw).Trim() | ConvertTo-SecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

if (-not (Test-Path $KeyFile)) {
    New-Item -ItemType Directory -Force $KeyDir | Out-Null
    $pair = (& node $Tool keygen) | ConvertFrom-Json
    Save-Protected $pair.privatePem $KeyFile
    ($pair.publicJwk | ConvertTo-Json -Compress) | Set-Content -Path $PubFile -Encoding ascii
    Write-Host '署名鍵を作りました。' -ForegroundColor Yellow
}

$env:KAGI_SIGN_KEY = Read-Protected $KeyFile
try {
    if ($Apk) {
        if ($MinBuild) { & node $Tool apk $Apk $MinBuild } else { & node $Tool apk $Apk }
    } else {
        & node $Tool sign
    }
    if ($LASTEXITCODE -ne 0) { throw '署名に失敗しました' }
} finally {
    Remove-Item Env:\KAGI_SIGN_KEY -ErrorAction SilentlyContinue
}
