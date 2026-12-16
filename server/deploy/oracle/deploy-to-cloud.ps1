# パソコンで作り直したアプリ（build-web / build-apk）や、直したサーバーのプログラムを、
# Oracle Cloud の仮想マシンへ送って入れ替える（データには触れない）。
#
#   .\deploy\oracle\deploy-to-cloud.ps1 -Target ubuntu@<仮想マシンの IP>
#
#   -KeyFile で SSH の秘密鍵を指定できる（既定: ~\.ssh\kagi-oracle）
#
# アプリの署名はパソコンで済ませてから送る（署名の秘密鍵はパソコンにだけある）。
# 仮想マシン側で起動を確かめ、動かなければ前のプログラムに自動で戻す。
# 注意: このファイルは UTF-8 (BOM 付き) で保存すること。
param(
    [Parameter(Mandatory = $true)][string]$Target,
    [string]$KeyFile = (Join-Path $env:USERPROFILE '.ssh\kagi-oracle')
)

$ErrorActionPreference = 'Stop'

$ServerDir = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$Stage = Join-Path $env:TEMP 'kagi-update'
$Bundle = Join-Path $env:TEMP 'kagi-update.tar.gz'

# 署名と違うアプリを出すと、サーバーが止まり、端末のデータが消える。出す前に必ず確かめる
& node.exe (Join-Path $ServerDir 'tools\verify-release.js')
if ($LASTEXITCODE -ne 0) { throw 'アプリが署名と違うので、本番に出すのを止めました' }

Write-Host 'プログラムをまとめています…'
if (Test-Path $Stage) { Remove-Item $Stage -Recurse -Force }
robocopy $ServerDir (Join-Path $Stage 'server') /MIR /XD node_modules .git /XF kagi-home.txt oci-launch.log oci-launch.log.old oci-launch-status.json oci-launch-result.json oci-launch.lock /R:2 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw 'プログラムを写せませんでした' }
if (Get-ChildItem $Stage -Recurse -Filter '*.key') { throw '秘密鍵が入りそうになったので止めました' }
if (Test-Path $Bundle) { Remove-Item $Bundle -Force }
& "$env:SystemRoot\System32\tar.exe" -czf $Bundle -C $Stage server
if ($LASTEXITCODE -ne 0) { throw 'まとめられませんでした' }
Remove-Item $Stage -Recurse -Force

# 知らない相手へ鍵とプログラムを送らない（仮想マシンを作り直したときだけ、手で ssh して登録し直す）
$ssh = @('-i', $KeyFile, '-o', 'StrictHostKeyChecking=yes')
Write-Host "仮想マシン（$Target）に送っています…"
& scp.exe @ssh $Bundle "${Target}:kagi-update.tar.gz"
if ($LASTEXITCODE -ne 0) { throw '送れませんでした（IP・ユーザー名・鍵を確認してください）' }
Remove-Item $Bundle -Force

# Windows PowerShell 5.1 は外部コマンドへ渡す文字列の " を正しく渡せないので、" を使わない（パスに空白は無い）
$remote = 'f=$HOME/kagi-update.tar.gz; d=$(mktemp -d); tar -xzf $f -C $d server/deploy/oracle/install.sh && sudo bash $d/server/deploy/oracle/install.sh $f; s=$?; rm -rf $d $f; exit $s'
# tar の警告など ssh の標準エラーの出力で止まらないようにする（成否は終了コードで見る）
$ErrorActionPreference = 'Continue'
& ssh.exe @ssh $Target $remote
if ($LASTEXITCODE -ne 0) { throw "仮想マシンでの入れ替えに失敗しました（終了コード $LASTEXITCODE）" }
Write-Host '入れ替えました。'
