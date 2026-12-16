# Oracle Cloud の仮想マシンが取れるまで oci-launch.js を動かし続ける（Windows のタスク「Kagi Oracle Launcher」）。
#
#   .\oci-launch-task.ps1 install     登録してすぐ動かす
#   .\oci-launch-task.ps1 uninstall   登録をやめて止める
#   .\oci-launch-task.ps1 status      今の様子を見る
#
# サインイン・スリープからの復帰・画面ロックの解除・ネットワークにつながったとき、と 5 分ごとに起こす。
# すでに動いていれば何もしない（二重には動かない）。取れたら oci-launch.js が自分でこの登録を消す。
# Oracle の画面を開いておく必要はない（API キー ~/.oci/config で直接やりとりする）。
# 注意: このファイルは UTF-8 (BOM 付き) で保存すること。
param(
    [Parameter(Position = 0)]
    [ValidateSet('install', 'uninstall', 'status')]
    [string]$Command = 'status'
)

$ErrorActionPreference = 'Stop'
$TaskName = 'Kagi Oracle Launcher'
$Vbs = Join-Path $PSScriptRoot 'oci-launch.vbs'
$Script = Join-Path $PSScriptRoot 'oci-launch.js'
$StatusFile = Join-Path $PSScriptRoot 'oci-launch-status.json'
$ResultFile = Join-Path $PSScriptRoot 'oci-launch-result.json'
$OldStartup = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup\kagi-oracle-launcher.vbs'

function Get-Launchers {
    Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($Script) }
}

function New-EventTrigger($xml) {
    $t = Get-CimClass -Namespace Root/Microsoft/Windows/TaskScheduler -ClassName MSFT_TaskEventTrigger | New-CimInstance -ClientOnly
    $t.Enabled = $true
    $t.Subscription = $xml
    $t
}

function Show-Status {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($task) { Write-Host "登録: あり（$($task.State)）" -ForegroundColor Green } else { Write-Host '登録: なし' -ForegroundColor Yellow }
    $p = @(Get-Launchers)
    if ($p.Count) { Write-Host "動作: 動いている（PID $($p.ProcessId -join ', ')）" -ForegroundColor Green } else { Write-Host '動作: 止まっている' -ForegroundColor Yellow }
    if (Test-Path $ResultFile) { Write-Host '結果: 仮想マシンは作成済み' -ForegroundColor Green; Get-Content $ResultFile -Encoding UTF8 }
    elseif (Test-Path $StatusFile) { Get-Content $StatusFile -Raw -Encoding UTF8 | ConvertFrom-Json | Format-List updated, round, result, tries, triesPerMinute }
}

switch ($Command) {
    'install' {
        if (Test-Path $ResultFile) { Write-Host '仮想マシンはもう作成済みなので登録しません。'; return }
        if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false }

        $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "`"$Vbs`"" -WorkingDirectory $PSScriptRoot
        $triggers = @(
            (New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME),
            (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5)),
            (New-EventTrigger '<QueryList><Query Id="0" Path="System"><Select Path="System">*[System[Provider[@Name=''Microsoft-Windows-Power-Troubleshooter''] and EventID=1]]</Select></Query></QueryList>'),
            (New-EventTrigger '<QueryList><Query Id="0" Path="System"><Select Path="System">*[System[Provider[@Name=''Microsoft-Windows-Kernel-Power''] and EventID=507]]</Select></Query></QueryList>'),
            (New-EventTrigger '<QueryList><Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"><Select Path="Microsoft-Windows-NetworkProfile/Operational">*[System[EventID=10000]]</Select></Query></QueryList>')
        )
        $unlock = Get-CimClass -Namespace Root/Microsoft/Windows/TaskScheduler -ClassName MSFT_TaskSessionStateChangeTrigger | New-CimInstance -ClientOnly
        $unlock.Enabled = $true
        $unlock.StateChange = 8
        $unlock.UserId = "$env:USERDOMAIN\$env:USERNAME"
        $triggers += $unlock

        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
            -ExecutionTimeLimit (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName $TaskName -Description 'Oracle Cloud の無料枠の仮想マシンが取れるまで空きを見張る（取れたら自動で消える）' `
            -Action $action -Trigger $triggers -Settings $settings -RunLevel Limited | Out-Null

        if (Test-Path $OldStartup) { Remove-Item $OldStartup -Force }
        Start-ScheduledTask -TaskName $TaskName
        Start-Sleep -Seconds 3
        Write-Host '登録しました。' -ForegroundColor Green
        Show-Status
    }
    'uninstall' {
        if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false }
        if (Test-Path $OldStartup) { Remove-Item $OldStartup -Force }
        Get-Launchers | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
        Write-Host '登録をやめて止めました。' -ForegroundColor Green
    }
    'status' { Show-Status }
}
