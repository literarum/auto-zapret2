# Сквозной тест на НАСТОЯЩЕЙ Windows: реально ставит службу, драйвер и задания, затем удаляет.
# Только для одноразовых машин (CI). На рабочем компьютере не запускать.
param([Parameter(Mandatory)][string]$Package,[Parameter(Mandatory)][ValidateSet('basic','upgrade','scan','rollback','foreign')][string]$Scenario)
$ErrorActionPreference='Continue'
if($env:GITHUB_ACTIONS -ne 'true'){throw 'Только для CI'}
$ps="$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$root="$env:ProgramFiles\Zapret2AdaptiveSuite";$script:bad=0;$script:out=@();$repo="$(Split-Path -Parent $PSScriptRoot)\package"   # без метки «из интернета»
function Run([string]$Mode,[string[]]$Extra=@(),[string]$From=$Package){
    Write-Host "::group::$Mode $Extra";$t=[Diagnostics.Stopwatch]::StartNew()
    # Вывод печатается по мере поступления: по времени строк видно, что ход работы не копится до конца.
    $script:out=@();$script:stamps=@()
    & $ps -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$From\Install.ps1" -Mode $Mode @Extra 2>&1|ForEach-Object {
        $script:out+=@("$_");if("$_" -like '@STEP*'){$script:stamps+=@($t.ElapsedMilliseconds)};Write-Host "$_"
        if("$_" -match 'Не удалось вернуть|не полностью:|не перенесены|UNEXPECTED|не запустилась'){$script:bad++;Write-Host "::error::FAIL неожиданное сообщение: $_"}
    };$script:code=$LASTEXITCODE
    Write-Host "exit=$code time=$([int]$t.Elapsed.TotalSeconds)s";Write-Host '::endgroup::'
}
function Check([string]$Name,$Ok){if($Ok){Write-Host "ok   $Name"}else{$script:bad++;Write-Host "::error::FAIL $Name"}}
function Has([string]$Text){[bool]@($script:out|Where-Object {$_.Contains($Text)}).Count}
function Svc{Get-CimInstance Win32_Service -Filter "Name='winws2'"}
function Driver{@(Get-CimInstance Win32_SystemDriver -Filter "Name LIKE 'WinDivert%'"|Where-Object State -eq 'Running').Count}

# Метка «из интернета» на всех файлах: так выглядит обычная загрузка из браузера.
Get-ChildItem -LiteralPath $Package -Recurse -File|ForEach-Object {Set-Content -LiteralPath $_.FullName -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"}
Set-Content -LiteralPath "$Package\desktop.ini" -Value 'x'

function Show-Checks{
    $r=Get-Content "$root\Adaptive\LatestReport.json" -Raw -Encoding UTF8|ConvertFrom-Json
    Write-Host "result=$($r.Result) $($r.Strategy) $($r.Passed)/$($r.Total)";$r.Baseline.Checks|Format-Table Name,OK,Http,Exit,Status,DnsMs,TcpMs,TlsMs,Ms -AutoSize|Out-String -Width 160|Write-Host
}
Write-Host '::group::raw curl, no zapret'
foreach($u in 'https://example.com/','https://discord.com/','https://www.youtube.com/','https://www.microsoft.com/'){& curl.exe -q --noproxy '*' -sS --head --http1.1 --max-time 6 -o NUL -w "$u %{http_code} %{time_total}`n" $u}
& curl.exe --version;Write-Host '::endgroup::'

switch($Scenario){
'basic'{
    Run Status;Check 'status: not installed' ($code -eq 0 -and (Has 'installed=0') -and (Has 'primary=Install'))
    Check 'cyrillic output intact' (Has 'Не установлено')
    Run Check;Check 'package check, extra desktop.ini tolerated' ($code -eq 0)
    Run Test;Check 'dry run of all strategies' ($code -eq 0 -and (Has 'стратегий: 24'))
    Check 'QA folder removed' (!(Test-Path "$env:ProgramFiles\Zapret2Suite-QA-*"))

    Run Install;Check 'clean install' ($code -eq 0 -and (Has '@DONE'))
    Show-Checks
    $s=Svc;Check 'service running and automatic' ($s.State -eq 'Running' -and $s.StartMode -eq 'Auto')
    Check 'driver loaded' (Driver)
    Check 'no internet mark in installed scripts' (!(Get-Item "$root\Adaptive\Controller.ps1" -Stream Zone.Identifier -ErrorAction SilentlyContinue))
    Check 'network trigger' ((Export-ScheduledTask Zapret2Suite-AutoProfile) -match 'EventID=10000')
    Check 'report written' (Test-Path "$root\Adaptive\LatestReport.json")
    Check 'apps list entry' (Test-Path HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Zapret2AdaptiveSuite)
    Check 'start menu shortcut' (Test-Path "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Zapret2.lnk")
    Run Status;Check 'status: on' ((Has 'color=green') -and (Has 'primary=Disable'))
    $r=Start-Process "$root\Launcher.exe" '--self-test' -Wait -PassThru;Check 'launcher self-test' ($r.ExitCode -eq 0)

    # Задание SYSTEM реально выполняется
    $before=(Get-Item "$root\Adaptive\LatestReport.json").LastWriteTimeUtc
    Start-ScheduledTask Zapret2Suite-AutoProfile
    for($i=0;$i -lt 60;$i++){Start-Sleep 1;if((Get-ScheduledTask Zapret2Suite-AutoProfile).State -eq 'Ready' -and (Get-Item "$root\Adaptive\LatestReport.json").LastWriteTimeUtc -gt $before){break}}
    Check 'SYSTEM task ran' ((Get-ScheduledTaskInfo Zapret2Suite-AutoProfile).LastTaskResult -eq 0 -and (Get-Item "$root\Adaptive\LatestReport.json").LastWriteTimeUtc -gt $before)
    Get-Content "$root\Adaptive\Controller.log" -Encoding UTF8 -Tail 12

    Run Disable;Check 'off' ($code -eq 0 -and (Svc).State -eq 'Stopped' -and (Svc).StartMode -eq 'Disabled')
    Run Status;Check 'status: off' (Has 'primary=Enable')
    Run Enable;Check 'on again' ($code -eq 0 -and (Svc).State -eq 'Running')
    # Удаление из окна установленной копии: Windows не даёт стереть запущенный файл
    $ui=Start-Process "$root\Launcher.exe" -PassThru;Start-Sleep 6
    Run Remove @('-HostPid',"$($ui.Id)") $root;Check 'window survived removal' (!$ui.HasExited)
    Check 'removed' ($code -eq 0 -and !(Svc) -and !(Get-ScheduledTask Zapret2Suite-* -ErrorAction SilentlyContinue))
    $ui.Kill();for($i=0;$i -lt 20 -and (Test-Path "$env:WINDIR\Temp\Zapret2Suite-*");$i++){Start-Sleep 1}
    Check 'moved launcher cleaned up' (!(Test-Path "$env:WINDIR\Temp\Zapret2Suite-*"))
    Check 'driver unloaded' (!(Driver))
    Check 'only Saved and receipt remain' ((@(Get-ChildItem $root|Select-Object -ExpandProperty Name) -join ',') -eq 'Saved,InstallReceipt.json')
    Check 'no leftovers' (!(Test-Path "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Zapret2.lnk") -and !(Test-Path HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Zapret2AdaptiveSuite))

    Run Install;Check 'reinstall after removal' ($code -eq 0 -and (Svc).State -eq 'Running')
}
'upgrade'{
    Write-Host '::group::legacy 2.4 install state'
    # 2.4 не ставится на сервер без интерактивного входа; воспроизводим её след: папка, квитанция, служба.
    . "$repo\Adaptive\Engine.ps1"
    New-ProtectedDirectory $root;Copy-Item "$repo\*" $root -Recurse
    [void](New-Item "$root\Zapret2\runtime" -ItemType Directory -Force)
    Set-Content "$root\InstallReceipt.json" (@{Product='Zapret2AdaptiveSuite';Version='2.4-portable';Root=$root;UserSid='x';UserPackage='x';Status='Installed'}|ConvertTo-Json)
    Add-Content "$root\Zapret2\lists\list-general-user.txt" "`r`nmy-site.example"
    Set-Content "$root\Zapret2\utils\game_filter.mode" 'tcp'
    & "$root\Zapret2\utils\render-config.ps1" -Preset ALT -Output "$root\Zapret2\runtime\service.txt"|Out-Null
    $null=New-Service winws2 -BinaryPathName "`"$root\Zapret2\bin\winws2.exe`" @`"$root\Zapret2\runtime\service.txt`"" -StartupType Automatic
    Set-ItemProperty HKLM:\SYSTEM\CurrentControlSet\Services\winws2 -Name Zapret2NextStrategy -Value ALT
    Start-Service winws2;Start-Sleep 2;Write-Host "old service: $((Svc).State)";Write-Host '::endgroup::'
    Run Install;Check 'upgrade from 2.4' ($code -eq 0)
    Check 'user list survived' ((Get-Content "$root\Zapret2\lists\list-general-user.txt" -Raw) -match 'my-site\.example')
    Check 'user mode survived' ((Get-Content "$root\Zapret2\utils\game_filter.mode" -Raw).Trim() -eq 'tcp')
    Check 'mode is in generated config' ((Get-Content "$root\Zapret2\runtime\service.txt" -Raw) -match '# Game filter: tcp')
    Run Remove;Check 'remove after upgrade' ($code -eq 0)
}
'scan'{
    Run Install;Check 'clean install' ($code -eq 0 -and (Has '@DONE'))
    # Раньше смена настройки навсегда останавливала контроллер
    Set-Content "$root\Zapret2\utils\game_filter.mode" 'all'
    & $ps -NoProfile -ExecutionPolicy Bypass -File "$root\Adaptive\Controller.ps1" -Mode Run;Check 'settings change accepted' ($LASTEXITCODE -eq 0)
    Check 'new settings active' ((Get-Content "$root\Zapret2\runtime\service.txt" -Raw) -match '# Game filter: all')

    # Прерванный подбор: пробный профиль + журнал
    . "$root\Adaptive\Engine.ps1";$P=Get-SuitePaths $root;$orig=Get-Strategy;$h=Get-Sha $P.Active
    Write-Atomic $P.Backup ([IO.File]::ReadAllBytes($P.Active));Write-Json $P.Journal ([pscustomobject]@{Schema=1;Hash=$h;Strategy=$orig})
    $other=@((Read-Json $P.Manifest).Profiles|Where-Object Name -ne $orig)[0];Set-ActiveConfig $P ([IO.File]::ReadAllBytes("$($P.Profiles)\$($other.File)")) $other.Name
    & $ps -NoProfile -ExecutionPolicy Bypass -File $P.Controller -Mode Recover
    Check 'interrupted scan recovered' ((Get-Strategy) -eq $orig -and (Get-Sha $P.Active) -eq $h -and !(Test-Path $P.Journal) -and (Svc).State -eq 'Running')
    # Служба пропала
    Stop-Service winws2;& sc.exe delete winws2|Out-Null
    & $ps -NoProfile -ExecutionPolicy Bypass -File $P.Controller -Mode Recover;Check 'missing service healed' ((Svc).State -eq 'Running')

    Run Force;Check 'full scan' ($code -eq 0 -and (Test-Path $P.FullReport))
    Check 'progress is live' ($stamps.Count -gt 20 -and ($stamps[-1]-$stamps[0]) -gt 20000)
    $full=Read-Json $P.FullReport;Check 'all strategies measured' (@($full.Results).Count -eq 24);Write-Host "result=$($full.Result) strategy=$($full.Strategy) $($full.Passed)/$($full.Total)"
    Check 'service alive after scan' ((Svc).State -eq 'Running' -and !(Test-Path $P.Journal))
}
'rollback'{
    Run Install;Check 'clean install' ($code -eq 0 -and (Has '@DONE'))
    Set-Content "$root\Zapret2\utils\game_filter.mode" 'all'
    $ui=Start-Process "$root\Launcher.exe" -PassThru;Start-Sleep 6
    Run Install @('-HostPid',"$($ui.Id)") $root;Check 'repair from open installed window' (!$ui.HasExited -and (Test-Path "$root\Launcher.exe") -and $code -eq 0 -and (Svc).State -eq 'Running')
    Check 'settings survive repair' ((Get-Content "$root\Zapret2\utils\game_filter.mode" -Raw).Trim() -eq 'all')

    $ui.Kill()

    # Сбой посреди обновления: испорченный файл в новом комплекте -> старая версия продолжает работать
    $broken="$env:RUNNER_TEMP\broken";Copy-Item $Package $broken -Recurse
    Set-Content "$broken\Zapret2\presets\general.txt.in" '[TCP_HTTP]';. "$repo\Adaptive\Engine.ps1"
    $m=Read-Json "$broken\PackageManifest.json";@($m.Files|Where-Object Path -eq 'Zapret2\presets\general.txt.in')[0].Hash=Get-Sha "$broken\Zapret2\presets\general.txt.in";Write-Json "$broken\PackageManifest.json" $m
    Run Install @() $broken;Check 'failed update reported' ($code -eq 1 -and (Has '@FAIL PROFILES'))
    Check 'previous version restored' ((Svc).State -eq 'Running' -and !(Test-Path "$root.old") -and (Get-ScheduledTask Zapret2Suite-AutoProfile).State -ne 'Disabled')
    Run Check;Check 'restored version intact' ($code -eq 0)
    Set-Content "$broken\Zapret2\bin\winws2.exe" 'x';Run Install @() $broken;Check 'damaged package refused' (Has '@FAIL PACKAGE_DAMAGED')
}
'foreign'{
    # Чужая служба: отказ без согласия, отключение с согласием, возврат при удалении
    $foreign="$env:RUNNER_TEMP\foreign";Copy-Item "$repo\Zapret2" $foreign -Recurse
    & "$foreign\utils\render-config.ps1" -Preset general -Output "$foreign\runtime\service.txt"|Out-Null
    $img="`"$foreign\bin\winws2.exe`" @`"$foreign\runtime\service.txt`"";$null=New-Service winws2 -BinaryPathName $img -StartupType Automatic;Start-Service winws2
    Run Install;Check 'conflict needs consent' ((Has '@FAIL CONFLICT') -and (Has '@SET conflict=') -and (Svc).State -eq 'Running' -and (Svc).PathName -eq $img)
    Run Install @('-TakeOver');Check 'takeover' ($code -eq 0 -and (Svc).PathName -like "*$root*" -and (Svc).State -eq 'Running')
    Run Remove;Check 'foreign service returned' ((Svc).PathName -eq $img -and (Svc).State -eq 'Running')
    Stop-Service winws2;& sc.exe delete winws2|Out-Null
}
}
Write-Host "failed=$bad";if($bad){exit 1};exit 0
