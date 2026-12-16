# 署名鍵と設定を、合言葉つきの 1 ファイルに書き出す／戻す（別の PC でも戻せる）。
#
#   .\keys.ps1 export                 書き出す（既定の保存先: secure-app\backups\kagi-keys-日時.kagikey）
#   .\keys.ps1 export -Out E:\        USB メモリなどへ直接書き出す
#   .\keys.ps1 import <ファイル>       戻す（すでにある鍵は上書きしない。上書きするときは -Force）
#
# 入るもの: Web 版の署名鍵（秘密鍵・公開鍵）、Android の署名鍵（kagi-release.p12・PASSWORD.txt・key.properties）、config.json、
#           仮想マシンの SSH 鍵（~\.ssh\kagi-oracle）、Oracle の API キー（~\.oci）
# 合言葉を忘れると開けない。合言葉はファイルと別の場所に控えること。
# 注意: このファイルは UTF-8 (BOM 付き) で保存すること。
param(
    [Parameter(Position = 0, Mandatory = $true)][ValidateSet('export', 'import')][string]$Command,
    [Parameter(Position = 1)][string]$File = '',
    [string]$Out = '',
    [switch]$Force,
    [string]$KagiHome = (Join-Path $env:LOCALAPPDATA 'Kagi'),
    [string]$AndroidKeys = 'C:\src\kagi-keys',
    [string]$FlutterDir = 'C:\src\kagi',
    [string]$SshDir = (Join-Path $env:USERPROFILE '.ssh'),
    [string]$OciDir = (Join-Path $env:USERPROFILE '.oci')
)

$ErrorActionPreference = 'Stop'
$Vault = Join-Path $PSScriptRoot 'tools\keys-vault.js'
$SignDir = Join-Path $KagiHome 'signing'
$KeyProps = Join-Path $FlutterDir 'android\key.properties'

function Read-Pass([switch]$Twice) {
    if ($env:KAGI_VAULT_PASS) { return $env:KAGI_VAULT_PASS }
    $plain = { param($s) [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)) }
    $a = & $plain (Read-Host '合言葉（12 文字以上）' -AsSecureString)
    if ($Twice) {
        $b = & $plain (Read-Host 'もう一度' -AsSecureString)
        if ($a -ne $b) { throw '合言葉が一致しません' }
    }
    if ($a.Length -lt 12) { throw '合言葉は 12 文字以上にしてください' }
    return $a
}
function Unprotect([string]$path) {
    $secure = (Get-Content $path -Raw).Trim() | ConvertTo-SecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}
function Protect([string]$text, [string]$path) {
    $secure = ConvertTo-SecureString $text -AsPlainText -Force
    ConvertFrom-SecureString $secure | Set-Content -Path $path -Encoding ascii
}
function Read-Text([string]$path) { if (Test-Path $path) { [Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) } else { $null } }
function Write-New([string]$path, [byte[]]$bytes) {
    if ((Test-Path $path) -and -not $Force) { Write-Host "そのまま（すでにある）: $path" -ForegroundColor Yellow; return $false }
    New-Item -ItemType Directory -Force (Split-Path $path -Parent) | Out-Null
    [IO.File]::WriteAllBytes($path, $bytes)
    Write-Host "戻しました: $path" -ForegroundColor Green
    return $true
}

$tmp = Join-Path $env:TEMP ("kagi-keys-" + [guid]::NewGuid().ToString('N') + '.json')
try {
    if ($Command -eq 'export') {
        $p12 = Join-Path $AndroidKeys 'kagi-release.p12'
        foreach ($need in (Join-Path $SignDir 'app-sign.key'), (Join-Path $SignDir 'app-sign.pub.json'), $p12) {
            if (-not (Test-Path $need)) { throw "見つかりません: $need" }
        }
        $payload = [ordered]@{
            createdAt        = (Get-Date).ToString('s')
            webPrivatePem    = Unprotect (Join-Path $SignDir 'app-sign.key')
            webPublicJwk     = Read-Text (Join-Path $SignDir 'app-sign.pub.json')
            androidP12       = [Convert]::ToBase64String([IO.File]::ReadAllBytes($p12))
            androidPassword  = Read-Text (Join-Path $AndroidKeys 'PASSWORD.txt')
            keyProperties    = Read-Text $KeyProps
            config           = Read-Text (Join-Path $KagiHome 'config.json')
            sshPrivate       = Read-Text (Join-Path $SshDir 'kagi-oracle')
            sshPublic        = Read-Text (Join-Path $SshDir 'kagi-oracle.pub')
            ociConfig        = Read-Text (Join-Path $OciDir 'config')
            ociKey           = Read-Text (Join-Path $OciDir 'oci_api_key.pem')
            ociPublic        = Read-Text (Join-Path $OciDir 'oci_api_key_public.pem')
        }
        [IO.File]::WriteAllText($tmp, ($payload | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
        $env:KAGI_VAULT_PASS = Read-Pass -Twice
        $dest = if ($Out) { $Out } else { Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'secure-app\backups' }
        if (Test-Path $dest -PathType Container) { $dest = Join-Path $dest ("kagi-keys-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.kagikey') }
        & node $Vault encrypt $tmp $dest
        if ($LASTEXITCODE -ne 0) { throw '書き出せませんでした' }
        Write-Host "書き出しました: $dest" -ForegroundColor Green
        Write-Host '合言葉はこのファイルと別の場所に控えてください。合言葉を忘れると開けません。'
    } else {
        if (-not $File -or -not (Test-Path $File)) { throw '戻すファイル（.kagikey）を指定してください' }
        $env:KAGI_VAULT_PASS = Read-Pass
        & node $Vault decrypt $File $tmp
        if ($LASTEXITCODE -ne 0) { throw '開けませんでした' }
        $p = [IO.File]::ReadAllText($tmp) | ConvertFrom-Json
        $priv = Join-Path $SignDir 'app-sign.key'
        if ((Test-Path $priv) -and -not $Force) { Write-Host "そのまま（すでにある）: $priv" -ForegroundColor Yellow }
        else { New-Item -ItemType Directory -Force $SignDir | Out-Null; Protect $p.webPrivatePem $priv; Write-Host "戻しました: $priv（この Windows アカウント用に保護）" -ForegroundColor Green }
        [void](Write-New (Join-Path $SignDir 'app-sign.pub.json') ([Convert]::FromBase64String($p.webPublicJwk)))
        [void](Write-New (Join-Path $AndroidKeys 'kagi-release.p12') ([Convert]::FromBase64String($p.androidP12)))
        if ($p.androidPassword) { [void](Write-New (Join-Path $AndroidKeys 'PASSWORD.txt') ([Convert]::FromBase64String($p.androidPassword))) }
        if ($p.keyProperties) { [void](Write-New $KeyProps ([Convert]::FromBase64String($p.keyProperties))) }
        if ($p.config) { [void](Write-New (Join-Path $KagiHome 'config.json') ([Convert]::FromBase64String($p.config))) }
        if ($p.sshPrivate) { [void](Write-New (Join-Path $SshDir 'kagi-oracle') ([Convert]::FromBase64String($p.sshPrivate))) }
        if ($p.sshPublic) { [void](Write-New (Join-Path $SshDir 'kagi-oracle.pub') ([Convert]::FromBase64String($p.sshPublic))) }
        if ($p.ociConfig) { [void](Write-New (Join-Path $OciDir 'config') ([Convert]::FromBase64String($p.ociConfig))) }
        if ($p.ociKey) { [void](Write-New (Join-Path $OciDir 'oci_api_key.pem') ([Convert]::FromBase64String($p.ociKey))) }
        if ($p.ociPublic) { [void](Write-New (Join-Path $OciDir 'oci_api_key_public.pem') ([Convert]::FromBase64String($p.ociPublic))) }
    }
} finally {
    if (Test-Path $tmp) { Remove-Item $tmp -Force }
    Remove-Item Env:KAGI_VAULT_PASS -ErrorAction SilentlyContinue
}
