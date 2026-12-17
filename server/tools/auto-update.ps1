# Kagi の点検と更新を自動で行う（パソコンの定期タスクから週に 1 回。動いていなかった分は次に起動したときに動く）。
#
#   .\tools\auto-update.ps1                 点検して、必要なら本番まで更新する
#   .\tools\auto-update.ps1 -CheckOnly      点検だけ（作り直しも本番への反映もしない）
#   .\tools\auto-update.ps1 -Deploy         変更が無くても本番へ出す
#   .\tools\auto-update.ps1 -InstallTask    定期タスクを登録する
#   .\tools\auto-update.ps1 -RemoveTask     定期タスクを外す
#
# 署名の鍵と SSH の鍵はこのパソコンの外に出さない設計なので、この仕事はクラウドではなくパソコンで行う。
# 検査に 1 つでも失敗したら、その時点で止めて本番には触らず、通知を出す。
# 外へ送るのは GitHub（fushimin1892/kagi。公開なので、鍵や設定を入れない）と OSV（部品の名前と版だけ）と、本番の仮想マシンだけ。
# 記録には結果だけを書く（利用者の情報はそもそもパソコンに無い）。
# 注意: このファイルは UTF-8 (BOM 付き) で保存すること。
param(
    [switch]$CheckOnly,
    [switch]$Deploy,
    [switch]$InstallTask,
    [switch]$RemoveTask
)

$ErrorActionPreference = 'Stop'

$TaskName  = 'Kagi Auto Update'
$ServerDir = Split-Path $PSScriptRoot -Parent
$RepoDir   = Split-Path $ServerDir -Parent
$AppSrc    = Join-Path $RepoDir 'flutter_app'   # アプリのソースの正本（サーバーと同じリポジトリ）
$AppDir    = 'C:\src\kagi'                        # 作る場所。日本語の入ったパスでは Android 版を作れないので、ここへ写してから作る
$Site      = 'https://videoplz.duckdns.org'
$Host_     = 'videoplz.duckdns.org'
$StateDir  = Join-Path $env:LOCALAPPDATA 'Kagi'
$LogFile   = Join-Path $StateDir 'auto-update.log'
$StateFile = Join-Path $StateDir 'last-deployed.txt'
$GitUser   = @('-c', 'user.name=fushimin1892', '-c', 'user.email=208667471+fushimin1892@users.noreply.github.com')

if ($InstallTask) {
    $self = $MyInvocation.MyCommand.Path
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$self`""
    # 署名の鍵はこの Windows アカウントでしか開けないので、サインインしている間に動かす
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At 10:00
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RunOnlyIfNetworkAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 3)
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
    Write-Host "定期タスク「$TaskName」を登録しました（毎週日曜 10:00。動けなかった分は次に動ける時に実行）"
    return
}
if ($RemoveTask) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "定期タスク「$TaskName」を外しました"
    return
}

New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
# アプリの結合テストが使う、検証用サーバーの場所
$env:KAGI_SERVER_DIR = $ServerDir

function Say([string]$text) {
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $text
    Write-Host $line
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
}

function Notify([string]$title, [string]$text) {
    try {
        [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
        $nodes = $xml.GetElementsByTagName('text')
        [void]$nodes.Item(0).AppendChild($xml.CreateTextNode($title))
        [void]$nodes.Item(1).AppendChild($xml.CreateTextNode($text))
        $toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('Kagi').Show($toast)
    } catch {}
}

# 外部コマンドを実行し、失敗したら止める。出力は表示せず、最後の数行だけ失敗の説明に使う。
# 出力はパイプではなくファイルで受ける（検査が開いたブラウザなどが残っても、待ち続けない）。
# 決めた時間で終わらなければ、子のプロセスごと止めて失敗にする
function Run([string]$what, [string]$dir, [string]$exe, [string[]]$arguments, [int]$minutes = 30) {
    Say "開始: $what"
    $out = [IO.Path]::GetTempFileName()
    $err = [IO.Path]::GetTempFileName()
    $argLine = ($arguments | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '(\\*)"', '$1$1\"') + '"' } else { $_ }
    }) -join ' '
    try {
        $p = Start-Process -FilePath $exe -ArgumentList $argLine -WorkingDirectory $dir -NoNewWindow -PassThru `
            -RedirectStandardOutput $out -RedirectStandardError $err
        $null = $p.Handle   # 終了コードを後で読めるようにする
        if (-not $p.WaitForExit($minutes * 60000)) {
            & taskkill.exe /PID $p.Id /T /F 2>&1 | Out-Null
            throw "$what が $minutes 分で終わらないので止めました"
        }
        $p.WaitForExit()
        $code = $p.ExitCode
        $output = @(Get-Content $out -Encoding UTF8) + @(Get-Content $err -Encoding UTF8)
    } finally {
        Remove-Item $out, $err -Force -ErrorAction SilentlyContinue
    }
    if ($code -ne 0) {
        $tail = ($output | Select-Object -Last 6) -join ' / '
        throw "$what に失敗しました（終了コード $code）: $tail"
    }
    return $output
}

function Commit-All([string]$dir, [string]$message) {
    $status = Run 'Git の状態を確かめる' $dir 'git' @('status', '--porcelain')
    if (-not $status) { return $false }
    [void](Run 'Git に記録する' $dir 'git' @('add', '-A'))
    [void](Run 'Git に記録する' $dir 'git' ($GitUser + @('commit', '-q', '-m', $message)))
    return $true
}

function Assert-Clean([string]$dir, [string]$name) {
    $status = Run "$name の未保存の変更を確かめる" $dir 'git' @('status', '--porcelain')
    if ($status) { throw "$name に未保存の変更があります。作業中のものを本番へ出さないよう止めました" }
}

# アプリのソースを、正本（flutter_app）から作る場所へ写す。作る場所にしかないもの（署名の設定など）は消さない。
# 作る場所の Git は手元の控えとしてだけ使い、GitHub へは送らない
function Copy-AppSource {
    Assert-Clean $AppDir 'アプリを作る場所'
    Say '開始: アプリのソースを作る場所へ写す'
    & robocopy.exe $AppSrc $AppDir /E /XD .git build .dart_tool ephemeral /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "アプリのソースを写せませんでした（robocopy $LASTEXITCODE）" }
    [void](Commit-All $AppDir '正本（kagi の flutter_app）に合わせる')
}

$mutex = New-Object System.Threading.Mutex($false, 'Global\KagiAutoUpdate')
if (-not $mutex.WaitOne(0)) { Write-Host 'すでに動いています'; return }

try {
    Say '=== 点検を始めます'

    # 1. 手元を GitHub の最新にそろえる。作業中の変更があれば止める
    Assert-Clean $RepoDir 'プログラムとアプリ'
    [void](Run 'プログラムを最新にする' $RepoDir 'git' @('pull', '--ff-only', 'origin', 'main'))

    # 2. 部品の点検（OSV へは名前と版だけ）
    [void](Run 'サーバーの開発用の部品を新しくする' $ServerDir 'npm.cmd' @('update'))
    $deps = Run '部品の点検' $ServerDir 'node' @('tools/deps-check.js', '--print')
    $appFlagged = @($deps | Where-Object { $_ -match '^- アプリ' })
    $serverFlagged = @($deps | Where-Object { $_ -match '^- サーバー' })
    foreach ($line in @($appFlagged + $serverFlagged)) { Say "部品の問題: $line" }
    if ($serverFlagged.Count -gt 0) {
        [void](Run 'サーバーの部品を新しくする' $ServerDir 'npm.cmd' @('audit', 'fix'))
    }

    # 3. アプリの部品に問題があれば、新しくして作り直す（署名はこのパソコンの鍵で行われる）
    $rebuilt = $false
    if ($appFlagged.Count -gt 0 -and -not $CheckOnly) {
        Copy-AppSource
        [void](Run 'アプリの部品を新しくする' $AppDir 'flutter.bat' @('pub', 'upgrade'))
        [void](Run 'アプリのテスト' $AppDir 'flutter.bat' @('test'))
        # 新しくした部品の一覧を正本へ戻す（GitHub へは下の 5 でまとめて送る）
        foreach ($name in 'pubspec.yaml', 'pubspec.lock') { Copy-Item (Join-Path $AppDir $name) (Join-Path $AppSrc $name) -Force }
        [void](Commit-All $AppDir '部品を新しくする（守りの問題の対応）')
        [void](Run 'ブラウザ版を作り直して署名する' $ServerDir 'npm.cmd' @('run', 'build:web'))
        [void](Run 'Android 版を作り直して署名する' $ServerDir 'npm.cmd' @('run', 'build:apk:security'))
        [void](Run 'アプリを実際のブラウザで確かめる' $ServerDir 'npm.cmd' @('run', 'check:app'))
        $rebuilt = $true
    }

    # 4. 検査。1 つでも失敗したら本番には触らない
    [void](Run 'サーバーの検査' $ServerDir 'npm.cmd' @('test'))
    [void](Run '中身が見えないことの検査' $ServerDir 'npm.cmd' @('run', 'audit'))
    [void](Run '改ざんの見張りの検査' $ServerDir 'npm.cmd' @('run', 'check:guard') 10)

    if ($CheckOnly) {
        [void](Run '検査の出力を片付ける' $RepoDir 'git' @('checkout', '--', 'server/package-lock.json'))
        Say '=== 点検だけ終わりました'
        return
    }

    # 5. 変更を記録する。本番に出す前に GitHub へ送り、出したものが必ず GitHub に残るようにする
    [void](Commit-All $RepoDir "自動更新: 部品を新しくする`n`nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>")
    [void](Run 'プログラムとアプリを GitHub へ送る' $RepoDir 'git' @('push', 'origin', 'main'))

    # 6. 前に本番へ出したときから変わっていれば、本番へ出す
    $head = (Run '今の版を確かめる' $RepoDir 'git' @('rev-parse', 'HEAD') | Select-Object -First 1).Trim()
    $last = if (Test-Path $StateFile) { (Get-Content $StateFile -Raw).Trim() } else { '' }
    if ($head -ne $last -or $rebuilt -or $Deploy) {
        $ip = (Resolve-DnsName -Name $Host_ -Type A -ErrorAction Stop | Where-Object { $_.IPAddress } | Select-Object -First 1).IPAddress
        if (-not $ip) { throw '仮想マシンの IP を確かめられませんでした' }
        $deployScript = Join-Path $ServerDir 'deploy\oracle\deploy-to-cloud.ps1'
        [void](Run '本番へ出す' $ServerDir 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $deployScript, '-Target', "ubuntu@$ip"))

        # 7. 本番が動いていて、配っているアプリの署名の情報が手元と同じかを確かめる
        $health = Invoke-RestMethod -Uri "$Site/api/health" -TimeoutSec 30
        if (-not $health.ok) { throw '本番の状態の確認に失敗しました' }
        $remote = Invoke-WebRequest -UseBasicParsing -Uri "$Site/app/release.json" -TimeoutSec 30
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $remoteHash = [BitConverter]::ToString($sha.ComputeHash($remote.RawContentStream.ToArray()))
        $localHash = [BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes((Join-Path $ServerDir 'public\app\release.json'))))
        if ($remoteHash -ne $localHash) { throw '本番のアプリの署名の情報が手元と違います' }

        Set-Content -Path $StateFile -Value $head -Encoding ASCII
        Say "本番へ出しました: $($head.Substring(0, 7))"
        if ($rebuilt) {
            Notify 'Kagi を更新しました' 'iPhone のアプリ（試し版）は入れ直しが必要です。Android は開くと更新を案内します。'
        }
    } else {
        Say '変更が無いので、本番には触りません'
    }
    Say '=== 終わりました'
} catch {
    Say "失敗: $($_.Exception.Message)"
    Notify 'Kagi の自動更新が止まりました' '本番には影響していないか、前の版に戻っています。記録: %LOCALAPPDATA%\Kagi\auto-update.log'
    exit 1
} finally {
    $mutex.ReleaseMutex()
}
