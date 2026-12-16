# Android アプリの署名鍵を新しく作る（kagi-release.p12・PASSWORD.txt・key.properties・cert-sha256.txt）。
# 完全に初期状態から始めるとき用。今の鍵があるときは何もしない（先に別の場所へよけること）。
# このあと npm run build:apk で作り直すと、新しい鍵で署名される（利用者はアプリを入れ直す必要がある）。
# 注意: このファイルは UTF-8 (BOM 付き) で保存すること。
param(
    [string]$KeysDir = 'C:\src\kagi-keys',
    [string]$FlutterDir = 'C:\src\kagi',
    [string]$Keytool = 'C:\src\jdk\bin\keytool.exe'
)

$ErrorActionPreference = 'Stop'
$Store = Join-Path $KeysDir 'kagi-release.p12'
$Props = Join-Path $FlutterDir 'android\key.properties'

if (Test-Path $Store) { throw "すでに鍵があります: $Store（作り直すときは、先に kagi-keys フォルダを別の場所へよけてください）" }
if (Test-Path $Props) { throw "すでにあります: $Props（先に別の場所へよけてください）" }
if (-not (Test-Path $Keytool)) { throw "keytool が見つかりません: $Keytool（JDK を入れて -Keytool で場所を指定してください）" }

$alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
$rng = [Security.Cryptography.RandomNumberGenerator]::Create()
$bytes = New-Object byte[] 32; $rng.GetBytes($bytes)
$pass = -join ($bytes | ForEach-Object { $alphabet[$_ % $alphabet.Length] })

New-Item -ItemType Directory -Force $KeysDir | Out-Null
$ErrorActionPreference = 'Continue'
& $Keytool -genkeypair -keystore $Store -storetype PKCS12 -storepass $pass -keypass $pass -alias kagi -keyalg RSA -keysize 3072 -validity 10000 -dname 'CN=Kagi' 2>&1 | Out-Null
$code = $LASTEXITCODE
$list = & $Keytool -list -v -keystore $Store -storetype PKCS12 -storepass $pass 2>&1 | Out-String
$ErrorActionPreference = 'Stop'
if ($code -ne 0 -or -not (Test-Path $Store)) { throw '鍵を作れませんでした' }
$m = [regex]::Match($list, 'SHA256:\s*([0-9A-F:]{95})')
if (-not $m.Success) { throw '証明書の指紋を読めませんでした' }
$digest = $m.Groups[1].Value.Replace(':', '').ToLowerInvariant()

$utf8 = New-Object Text.UTF8Encoding $true
[IO.File]::WriteAllText((Join-Path $KeysDir 'PASSWORD.txt'), "Kagi の Android 署名鍵（kagi-release.p12）のパスワード`r`n$pass`r`n`r`n別名（alias）: kagi`r`n作成日: $(Get-Date -Format 'yyyy-MM-dd')`r`n", $utf8)
[IO.File]::WriteAllText((Join-Path $KeysDir 'cert-sha256.txt'), $digest, (New-Object Text.UTF8Encoding $false))
$storePath = $Store.Replace('\', '/')
[IO.File]::WriteAllText($Props, "storeFile=$storePath`r`nstoreType=PKCS12`r`nkeyAlias=kagi`r`nstorePassword=$pass`r`nkeyPassword=$pass`r`n", (New-Object Text.UTF8Encoding $false))

Write-Host "新しい鍵を作りました: $Store" -ForegroundColor Green
Write-Host "パスワードの控え: $(Join-Path $KeysDir 'PASSWORD.txt')"
Write-Host "Flutter の設定: $Props"
Write-Host ''
Write-Host '次に npm run build:apk を実行して、新しい鍵でアプリを作り直してください。'
