# Сквозной тест на НАСТОЯЩЕЙ Windows: реально ставит службу, драйвер и задания, затем удаляет.
# Только для одноразовых машин (CI). На рабочем компьютере не запускать.
param([Parameter(Mandatory)][string]$Package,[Parameter(Mandatory)][ValidateSet('basic','upgrade','scan','rollback','foreign','update','heal','setup')][string]$Scenario)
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

    # Ежедневное обслуживание: свежий список адресов ставится без перезапуска службы
    $servicePid=(Svc).ProcessId;Start-ScheduledTask Zapret2Suite-Maintenance
    for($i=0;$i -lt 60;$i++){Start-Sleep 1;if((Get-ScheduledTask Zapret2Suite-Maintenance).State -eq 'Ready' -and (Test-Path "$root\Adaptive\Maintenance.json")){break}}
    $m=Get-Content "$root\Adaptive\Maintenance.json" -Raw|ConvertFrom-Json;Write-Host $m
    Check 'address list refreshed' ($m.IpsetUtc -and $m.IpsetHash -eq (Get-FileHash "$root\Zapret2\lists\ipset-all.txt").Hash -and (Svc).ProcessId -eq $servicePid)
    Run Check;Check 'installation intact after refresh' ($code -eq 0)
    Run AutoOff;Run Status;Check 'auto refresh off' (Has 'auto=0');Run AutoOn;Run Status;Check 'auto refresh on' (Has 'auto=1')
    & "$PSScriptRoot\Launcher.Ui.ps1" -Package $root -Expect 'Включено' -Dark:([Environment]::OSVersion.Version.Build -gt 25000);if($LASTEXITCODE){$script:bad++}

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
    $ui.Kill();for($i=0;$i -lt 75 -and (Test-Path "$env:WINDIR\Temp\Zapret2Suite-*");$i++){Start-Sleep 1}
    Write-Host "cleanup took $i s";if($i -ge 75){
        Get-ChildItem "$env:WINDIR\Temp\Zapret2Suite-*" -Recurse|Format-List FullName,CreationTime|Out-String|Write-Host
        Get-CimInstance Win32_Process|Where-Object {$_.Name -in 'powershell.exe','Launcher.exe','WerFault.exe'}|Format-List ProcessId,ParentProcessId,CreationDate,CommandLine|Out-String -Width 3000|Write-Host
        try{Remove-Item "$env:WINDIR\Temp\Zapret2Suite-*" -Recurse -Force -ErrorAction Stop;Write-Host 'manual removal works'}catch{Write-Host "manual: $($_.Exception.Message)"}
    }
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
    Run Disable;Run Install @() $broken;Check 'failed update keeps protection off' ($code -eq 1 -and (Svc).State -eq 'Stopped' -and (Svc).StartMode -eq 'Disabled' -and (Get-ScheduledTask Zapret2Suite-AutoProfile).State -eq 'Disabled')
    Run Install;Check 'repair keeps protection off' ($code -eq 0 -and (Svc).State -eq 'Stopped' -and (Svc).StartMode -eq 'Disabled' -and (Get-ScheduledTask Zapret2Suite-AutoProfile).State -eq 'Disabled')
    Run Status;Check 'status still off' (Has 'primary=Enable');Run Enable;Check 'enable after repair' ($code -eq 0 -and (Svc).State -eq 'Running')
    Set-Content "$broken\Zapret2\bin\winws2.exe" 'x';Run Install @() $broken;Check 'damaged package refused' (Has '@FAIL PACKAGE_DAMAGED')
}
'update'{
    # Новый выпуск собирается тут же; ответ GitHub подменяется файлом
    $src="$env:RUNNER_TEMP\next";New-Item $src -ItemType Directory|Out-Null;foreach($d in 'package','build','src'){Copy-Item "$(Split-Path -Parent $PSScriptRoot)\$d" $src -Recurse}
    $e="$src\package\Adaptive\Engine.ps1";$t=[IO.File]::ReadAllText($e) -replace "SuiteVersion='[\d.]+'","SuiteVersion='3.99.0'";[IO.File]::WriteAllText($e,$t,[Text.UTF8Encoding]::new($true))
    $zip="$env:RUNNER_TEMP\Zapret2.zip";& "$src\build\Build.ps1" -SkipLauncher -Zip $zip
    $feed="$env:RUNNER_TEMP\feed.json"
    function Feed([string]$File,[string]$Hash){[IO.File]::WriteAllText($feed,(@{tag_name='v3.99.0';draft=$false;prerelease=$false;assets=@(@{name='Zapret2.zip';browser_download_url=([uri]$File).AbsoluteUri;digest=('sha256:'+$Hash.ToLower());size=(Get-Item $File).Length})}|ConvertTo-Json -Depth 5))}
    Run Install;Check 'clean install' ($code -eq 0)
    Run Update @() $root;Check 'real GitHub answers, nothing newer' ($code -eq 0 -and (Has 'последняя версия'))
    Feed $zip ('0'*64);Run Update @('-Feed',$feed) $root;Check 'wrong hash refused' ($code -eq 1 -and (Has '@FAIL UPDATE_DAMAGED') -and (Svc).State -eq 'Running')
    # Архив, который пытается писать за пределы своей папки
    Add-Type -AssemblyName System.IO.Compression,System.IO.Compression.FileSystem
    $inner="$env:RUNNER_TEMP\inner.zip";$z=[IO.Compression.ZipFile]::Open($inner,'Create');$w=[IO.StreamWriter]::new($z.CreateEntry('x/../../../evil.txt').Open());$w.Write('x');$w.Dispose();$z.Dispose()
    Set-Content "$env:RUNNER_TEMP\evil.cs" 'class E{static void Main(){}}';& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" -nologo "-out:$env:RUNNER_TEMP\evil.exe" "-resource:$inner,package" "$env:RUNNER_TEMP\evil.cs"|Out-Null
    $evil="$env:RUNNER_TEMP\evil.zip";$z=[IO.Compression.ZipFile]::Open($evil,'Create');$null=[IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z,"$env:RUNNER_TEMP\evil.exe",'Zapret2.exe');$z.Dispose()
    Feed $evil (Get-FileHash $evil).Hash;Run Update @('-Feed',$feed) $root;Check 'path traversal refused' ($code -eq 1 -and (Has '@FAIL UPDATE_DAMAGED') -and !(Test-Path "$env:ProgramFiles\evil.txt"))
    Add-Content "$root\Zapret2\lists\list-general-user.txt" "`r`nmy-site.example";Run Disable
    Feed $zip (Get-FileHash $zip).Hash;$ui=Start-Process "$root\Launcher.exe" -PassThru;Start-Sleep 6
    Run Update @('-Feed',$feed,'-HostPid',"$($ui.Id)") $root;Check 'update from open window' ($code -eq 0 -and (Has 'Обновлено до версии 3.99.0') -and !$ui.HasExited)
    $ui.Kill();$r=Get-Content "$root\InstallReceipt.json" -Raw|ConvertFrom-Json
    Check 'new version, still off' ($r.Version -eq '3.99.0' -and !$r.Enabled -and (Svc).State -eq 'Stopped' -and (Svc).StartMode -eq 'Disabled')
    Check 'user list survived update' ((Get-Content "$root\Zapret2\lists\list-general-user.txt" -Raw) -match 'my-site\.example')
    Check 'no update leftovers' (!(Test-Path "$root.*"))
    Run Enable @() $root;Check 'enable after update' ($code -eq 0 -and (Svc).State -eq 'Running')
    Run Status;Check 'older package does not offer downgrade' (!(Has 'update=1'))

    # То же самое без участия пользователя: обновление ставит само задание SYSTEM
    Run Remove @() $root;Run Install;. "$repo\Adaptive\Engine.ps1";$P=Get-SuitePaths $root
    $a=(Get-ScheduledTask Zapret2Suite-Maintenance).Actions[0];$a.Arguments+=' -Feed "'+$feed+'"';$null=Set-ScheduledTask Zapret2Suite-Maintenance -Action $a
    function Version{(Get-Content "$root\InstallReceipt.json" -Raw -ErrorAction SilentlyContinue|ConvertFrom-Json).Version}
    $ui=Start-Process "$root\Launcher.exe" -PassThru;Start-Sleep 4;Start-ScheduledTask Zapret2Suite-Maintenance;Start-Sleep 3
    for($i=0;$i -lt 60 -and (Get-ScheduledTask Zapret2Suite-Maintenance).State -eq 'Running';$i++){Start-Sleep 1}
    Check 'open window postpones update' ((Version) -eq $SuiteVersion -and !$ui.HasExited);$ui.Kill();Start-Sleep 1
    Start-ScheduledTask Zapret2Suite-Maintenance
    for($i=0;$i -lt 150;$i++){Start-Sleep 1;if((Get-Content $P.Log -Encoding UTF8 -ErrorAction SilentlyContinue) -match 'Обновление (не )?установлено'){break}}
    Get-Content $P.Log -Encoding UTF8 -Tail 15
    Check 'updated by itself' ((Version) -eq '3.99.0' -and (Svc).State -eq 'Running' -and !@(Get-BrokenTasks $P).Count -and !(Test-Path "$root.*"))
}
'setup'{
    # Путь пользователя: скачал Zapret2.zip, открыл единственный файл - дальше всё само
    Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.IO.Compression.FileSystem
    $zip="$env:RUNNER_TEMP\Zapret2.zip";& "$(Split-Path -Parent $PSScriptRoot)\build\Build.ps1" -SkipLauncher -Zip $zip
    $dl="$env:RUNNER_TEMP\Загрузки (1)";[IO.Compression.ZipFile]::ExtractToDirectory($zip,$dl)
    Check 'archive holds one file' ((@(Get-ChildItem $dl -Recurse|ForEach-Object {$_.Name}) -join ',') -eq 'Zapret2.exe');Write-Host "size: $((Get-Item $zip).Length)"
    Set-Content "$dl\Zapret2.exe" -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"
    function Wait-Window($Process,[string]$Title,[int]$Seconds=90){
        $seen=@()
        for($i=0;$i -lt $Seconds*2;$i++){
            Start-Sleep -Milliseconds 500;$Process.Refresh();if($Process.HasExited){break};if($Process.MainWindowHandle -eq [IntPtr]::Zero){continue}
            $names=@([Windows.Automation.AutomationElement]::FromHandle($Process.MainWindowHandle).FindAll('Descendants',[Windows.Automation.Condition]::TrueCondition)|ForEach-Object {$_.Current.Name}|Where-Object {$_});$t=$names -join ' | '
            if($t -ne $seen[-1]){$seen+=@($t);Write-Host "  window: $t"};if($names -contains $Title){break}
        }
        $script:seen=$seen;$seen[-1] -like "*$Title*"
    }
    # Проводник для скачанного файла спросил бы «Запустить?»; в CI отвечать некому, поэтому без оболочки
    function Open-Setup2{$i=New-Object Diagnostics.ProcessStartInfo "$dl\Zapret2.exe";$i.UseShellExecute=$false;[Diagnostics.Process]::Start($i)}
    function Close($Process){$null=$Process.CloseMainWindow();$Process.WaitForExit(20000)}
    # След прошлой оборванной попытки не должен ничего менять
    . "$repo\Adaptive\Engine.ps1";New-ProtectedDirectory $root;Set-Content "$root\InstallReceipt.json" (@{Product=$SuiteProduct;Version='3.1.0';Root=$root;Status='Installing';Replaced=@()}|ConvertTo-Json)
    $ui=Open-Setup2;Check 'installs without a single click' ((Wait-Window $ui 'Включено') -and (Svc).State -eq 'Running' -and (Svc).PathName -like "*$root*")
    Check 'no scary words' (!@($seen|Where-Object {$_ -match 'справ|ошибк|поврежд|Не получилось|не заверш'}).Count)
    Check 'closes and cleans up' ((Close $ui) -and !(Test-Path "$env:ProgramFiles\Zapret2Setup-*"))
    # Повторный запуск ничего не переустанавливает
    $was=(Get-Content "$root\InstallReceipt.json" -Raw|ConvertFrom-Json).UpdatedUtc;$ui=Open-Setup2
    Check 'second run just shows state' ((Wait-Window $ui 'Включено') -and (Get-Content "$root\InstallReceipt.json" -Raw|ConvertFrom-Json).UpdatedUtc -eq $was);$null=Close $ui
    # Ярлык при остановленной службе: программа чинит себя без вопросов
    $null=Disable-ScheduledTask Zapret2Suite-Recovery;$null=Disable-ScheduledTask Zapret2Suite-AutoProfile;Stop-Service winws2 -Force;& sc.exe delete winws2|Out-Null
    $ui=Start-Process "$root\Launcher.exe" -PassThru;Check 'installed window heals itself' ((Wait-Window $ui 'Включено') -and (Svc).State -eq 'Running');$null=Close $ui
    # Идёт фоновое обновление: окно ждёт, а не показывает ошибку
    $mutex=[Threading.Mutex]::new($true,'Global\Zapret2AdaptiveSuite-Setup');$ui=Start-Process "$root\Launcher.exe" -PassThru
    Check 'busy window waits' (Wait-Window $ui 'Настраиваю…' 30);$mutex.ReleaseMutex();$mutex.Dispose();Check 'then shows state by itself' (Wait-Window $ui 'Включено' 40);$null=Close $ui
}
'heal'{
    Run Install;Check 'clean install' ($code -eq 0);. "$repo\Adaptive\Engine.ps1";$P=Get-SuitePaths $root
    Check 'starts with Windows' ((Svc).StartMode -eq 'Auto' -and !@($SuiteTasks|Where-Object {(Export-ScheduledTask $_.Name) -notmatch '<BootTrigger>'}).Count)
    function Wait-Healthy([string]$Task){
        Start-ScheduledTask $Task
        for($i=0;$i -lt 90;$i++){Start-Sleep 1;if((Get-ScheduledTask $Task -ErrorAction SilentlyContinue).State -eq 'Ready' -and (Svc).State -eq 'Running' -and !@(Get-BrokenTasks $P).Count -and !@(Get-DamagedFiles $P).Count){return $true}}
        Write-Host "service=$((Svc).State) tasks=$(@(Get-BrokenTasks $P).Count) files=$(@(Get-DamagedFiles $P).Count)";Get-Content $P.Log -Encoding UTF8 -Tail 15|Write-Host;$false
    }
    # Сломано сразу всё: файлы, список, служба и два задания из трёх
    Stop-Service winws2 -Force;& sc.exe stop WinDivert|Out-Null;Start-Sleep 2
    Remove-Item $P.Exe,"$root\Zapret2\lists\list-google.txt" -Force;$lua=@((Read-Json $P.Package).Files|Where-Object Path -like '*.lua')[0].Path;Set-Content "$root\$lua" 'x'
    Set-Service winws2 -StartupType Disabled;Unregister-ScheduledTask Zapret2Suite-AutoProfile -Confirm:$false;$null=Disable-ScheduledTask Zapret2Suite-Maintenance
    Check 'recovery task repairs everything' (Wait-Healthy Zapret2Suite-Recovery);Check 'automatic start restored' ((Svc).StartMode -eq 'Auto')
    Unregister-ScheduledTask Zapret2Suite-Recovery -Confirm:$false;& sc.exe delete winws2|Out-Null;Stop-Service winws2 -Force -ErrorAction SilentlyContinue
    Check 'second task repairs the first and the service' (Wait-Healthy Zapret2Suite-AutoProfile)
    # «Исправить» из окна при повреждённом файле
    Set-Content "$root\$lua" 'x';Run Install @() $root;Check 'repair restores damaged file' ($code -eq 0 -and !@(Get-DamagedFiles $P).Count -and (Svc).State -eq 'Running')
    Run Disable;Start-ScheduledTask Zapret2Suite-Recovery -ErrorAction SilentlyContinue;Start-Sleep 5;Check 'self-check respects Off' ((Svc).State -eq 'Stopped' -and (Svc).StartMode -eq 'Disabled')
}
'foreign'{
    # Чужая служба winws2, служба zapret, переносной winws.exe, задание и автозапуск трёх видов
    $foreign="$env:RUNNER_TEMP\foreign";Copy-Item "$repo\Zapret2" $foreign -Recurse
    & "$foreign\utils\render-config.ps1" -Preset general -Output "$foreign\runtime\service.txt"|Out-Null
    $img="`"$foreign\bin\winws2.exe`" @`"$foreign\runtime\service.txt`"";$null=New-Service winws2 -BinaryPathName $img -StartupType Automatic;Start-Service winws2
    $null=New-Service zapret -BinaryPathName "$env:WINDIR\System32\svchost.exe -k zapret" -StartupType Automatic
    Copy-Item "$env:WINDIR\System32\PING.EXE" "$env:RUNNER_TEMP\winws.exe";$portable=Start-Process "$env:RUNNER_TEMP\winws.exe" '-t 127.0.0.1' -PassThru -WindowStyle Hidden
    $null=Register-ScheduledTask 'My bypass' -Action (New-ScheduledTaskAction -Execute 'cmd.exe' -Argument '/c C:\zapret-discord-youtube\general.bat') -Trigger (New-ScheduledTaskTrigger -AtLogOn)
    $run='HKCU:\Software\Microsoft\Windows\CurrentVersion';if(!(Test-Path "$run\Run")){$null=New-Item "$run\Run" -Force}
    Set-ItemProperty "$run\Run" 'Bypass [1]' 'C:\GoodbyeDPI\goodbyedpi.exe -9';Set-ItemProperty "$run\Run" 'Innocent' 'C:\Windows\notepad.exe'
    $startup=[Environment]::GetFolderPath('Startup');$null=New-Item $startup -ItemType Directory -Force;Set-Content "$startup\go.cmd" 'start C:\tools\winws.exe --wf-tcp=443';Set-Content "$startup\other.cmd" 'echo hi'
    function Off([string]$Kind,[string]$Name){$k=(Get-Item "$run\Explorer\StartupApproved\$Kind" -ErrorAction SilentlyContinue);$b=if($k){$k.GetValue($Name)};[bool]($b -and ($b[0] -band 1))}
    function Old-Gone{$portable.HasExited -and (Get-CimInstance Win32_Service -Filter "Name='zapret'").StartMode -eq 'Disabled' -and (Get-ScheduledTask 'My bypass').State -eq 'Disabled' -and (Off Run 'Bypass [1]') -and (Off StartupFolder 'go.cmd')}

    # Сбой установки возвращает прежнюю программу
    $broken="$env:RUNNER_TEMP\broken";Copy-Item $Package $broken -Recurse;. "$repo\Adaptive\Engine.ps1"
    $e="$broken\Adaptive\Engine.ps1";[IO.File]::WriteAllText($e,[IO.File]::ReadAllText($e).Replace("if(!(Get-OwnTask `$P `$x)){Fail","if(`$true){Fail"),[Text.UTF8Encoding]::new($true))
    $m=Read-Json "$broken\PackageManifest.json";@($m.Files|Where-Object Path -eq 'Adaptive\Engine.ps1')[0].Hash=Get-Sha $e;Write-Json "$broken\PackageManifest.json" $m
    Run Install @() $broken;Check 'failed install gives everything back' ($code -eq 1 -and (Svc).PathName -eq $img -and (Svc).State -eq 'Running' -and !(Off Run 'Bypass [1]') -and !(Off StartupFolder 'go.cmd') -and (Get-ScheduledTask 'My bypass').State -ne 'Disabled' -and !(Get-ScheduledTask Zapret2Suite-* -ErrorAction SilentlyContinue))

    Run Install;Check 'clean install over old programs, no questions' ($code -eq 0 -and (Svc).PathName -like "*$root*" -and (Svc).State -eq 'Running')
    Check 'old programs stopped and out of autostart' (Old-Gone)
    Check 'unrelated autostart untouched' (!(Off Run 'Innocent') -and !(Off StartupFolder 'other.cmd'))
    $d=@(Get-CimInstance Win32_SystemDriver -Filter "Name LIKE 'WinDivert%'"|Where-Object State -eq 'Running');Write-Host "drivers: $($d.PathName)";Check 'only our driver is loaded' ($d.Count -eq 1 -and $d[0].PathName -like "*$root*")
    Write-Host "task user: $(([xml](Export-ScheduledTask Zapret2Suite-Recovery)).Task.Principals.Principal.UserId)"
    Run Remove;Check 'removal gives them back' ((Svc).PathName -eq $img -and (Svc).State -eq 'Running' -and !(Off Run 'Bypass [1]') -and (Get-ScheduledTask 'My bypass').State -ne 'Disabled')
    Stop-Service winws2;& sc.exe delete winws2|Out-Null
}
}
Write-Host "failed=$bad";if($bad){exit 1};exit 0
