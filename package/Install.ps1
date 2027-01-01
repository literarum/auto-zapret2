param(
    [ValidateSet('Status','Install','Check','Test','Force','Update','AutoOn','AutoOff','Enable','Disable','Remove','Menu','Reports')][string]$Mode='Status',
    [switch]$TakeOver,      # согласие временно отключить другую программу обхода
    [string]$Feed='',       # только для тестов: ответ GitHub из файла
    [int]$HostPid=0         # процесс Launcher, который нельзя закрывать
)
$ErrorActionPreference='Stop'
try{[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)}catch{}
if(!(Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Adaptive\Engine.ps1'))){
    Write-Host '@FAIL PACKAGE_MISSING|Комплект распакован не полностью|Распакуйте архив целиком и запустите Launcher.exe из распакованной папки.';exit 1
}
. (Join-Path $PSScriptRoot 'Adaptive\Engine.ps1')
$source=$PSScriptRoot
$root=Join-Path $SuiteProgramFiles $SuiteProduct
$old=$root+'.old'
$P=Get-SuitePaths $root
$setup=$null;$gate=$null;$aside=''

function Assert-Platform{
    $os=[Environment]::OSVersion.Version
    if(![Environment]::Is64BitProcess -or $PSVersionTable.PSVersion.Major -ne 5 -or $os.Major -lt 10 -or $os.Build -lt 17763){Fail 'PLATFORM' ($os.ToString()+', PowerShell '+$PSVersionTable.PSVersion)}
    $id=[Security.Principal.WindowsIdentity]::GetCurrent()
    if(!([Security.Principal.WindowsPrincipal]::new($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){Fail 'ADMIN'}
    # 64-разрядный процесс бывает и на ARM (эмуляция), драйвер там не загрузится.
    if(@(Get-CimInstance Win32_Processor)[0].Architecture -eq 12){Fail 'ARM'}
}
function Assert-Ready{
    if((Get-CimInstance Win32_ComputerSystem).PartOfDomain){Fail 'DOMAIN'}
    if(![IO.File]::Exists($SuiteCurl)){Fail 'CURL'}
    $bfe=Get-Service BFE -ErrorAction SilentlyContinue
    if(!$bfe -or $bfe.Status -ne 'Running'){Fail 'BFE'}
    if(([IO.DriveInfo]::new([IO.Path]::GetPathRoot($root))).AvailableFreeSpace -lt 200MB){Fail 'DISK'}
}
function Get-Receipt([string]$Path=$root){
    if(!(Test-Path -LiteralPath $Path) -or !(Test-Protected $Path)){return $null}
    $r=Read-JsonOrNull (Join-Path $Path 'InstallReceipt.json')
    if($r -and $r.Product -eq $SuiteProduct){$r}
}
function Save-Receipt($Receipt,[string]$Status){$Receipt.Status=$Status;$Receipt.UpdatedUtc=[DateTime]::UtcNow.ToString('o');Write-Json $P.Receipt $Receipt}

# ---------- Другие программы обхода ----------
function Get-Conflicts{
    $prefix=$root+'\'
    # Имя winws2 нужно нам самим, поэтому чужая служба мешает даже остановленной.
    $services=@(Get-CimInstance Win32_Service|Where-Object {$_.Name -in @('winws2','winws1','winws','zapret','zapret2','GoodbyeDPI') -and !(Test-OwnService $_ $P) -and ($_.Name -eq 'winws2' -or $_.State -ne 'Stopped' -or $_.StartMode -eq 'Auto')})
    $processes=@(Get-CimInstance Win32_Process -Filter "Name='winws2.exe' OR Name='winws.exe' OR Name='goodbyedpi.exe'"|Where-Object {!$_.ExecutablePath -or !$_.ExecutablePath.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)})
    $tasks=@(Get-ScheduledTask|Where-Object {$_.TaskName -like 'Zapret2-AutoProfile*' -and $_.State -ne 'Disabled'})
    [pscustomobject]@{Services=$services;Processes=$processes;Tasks=$tasks;Names=@(@($services|ForEach-Object {'служба '+$_.Name})+@($processes|ForEach-Object {'программа '+$_.Name})+@($tasks|ForEach-Object {'задание '+$_.TaskName})|Select-Object -Unique)}
}
# Всё, что отключаем, сначала записываем в квитанцию: удаление вернёт как было.
function Disable-Conflicts($Conflicts,$Receipt){
    $sc=Join-Path $SuiteSystem 'sc.exe'
    $Receipt.Replaced=@(@($Receipt.Replaced|Where-Object {$_.Kind})+
        @($Conflicts.Tasks|ForEach-Object {[pscustomobject]@{Kind='Task';Name=$_.TaskName;Path=$_.TaskPath}})+
        @($Conflicts.Services|ForEach-Object {[pscustomobject]@{Kind='Service';Name=$_.Name;PathName=$_.PathName;DisplayName=$_.DisplayName;StartMode=$_.StartMode;Running=($_.State -ne 'Stopped');Strategy=$(if($_.Name -eq 'winws2'){Get-Strategy}else{''})}}))
    Save-Receipt $Receipt $Receipt.Status
    foreach($t in $Conflicts.Tasks){$null=Disable-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath;Stop-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -ErrorAction SilentlyContinue}
    foreach($s in $Conflicts.Services){
        Say ('Отключаю службу '+$s.Name)
        Stop-Service -Name $s.Name -Force -ErrorAction SilentlyContinue
        if($s.Name -eq 'winws2'){& $sc delete winws2|Out-Null}else{Set-Service -Name $s.Name -StartupType Disabled}
    }
    foreach($x in $Conflicts.Processes){Stop-Process -Id $x.ProcessId -Force -ErrorAction SilentlyContinue}
    for($i=0;$i -lt 25 -and (Get-Conflicts).Names.Count;$i++){Start-Sleep -Milliseconds 400}
    $left=@((Get-Conflicts).Names);if($left.Count){Fail 'CONFLICT' ($left -join ', ')}
}
function Restore-Replaced($Receipt){
    foreach($x in @($Receipt.Replaced|Where-Object {$_.Kind})){
        try{
            if($x.Kind -eq 'Task'){$null=Enable-ScheduledTask -TaskName $x.Name -TaskPath $x.Path;continue}
            $start=@{Auto='Automatic';Manual='Manual'}[[string]$x.StartMode];if(!$start){$start='Disabled'}
            if($x.Name -eq 'winws2'){
                for($i=0;$i -lt 20 -and (Get-SuiteService);$i++){Start-Sleep -Milliseconds 500}
                $null=New-Service -Name winws2 -BinaryPathName $x.PathName -DisplayName $x.DisplayName -StartupType $start
                if($x.Strategy){Set-ItemProperty -LiteralPath $SuiteServiceKey -Name Zapret2NextStrategy -Value $x.Strategy -Type String}
            }else{Set-Service -Name $x.Name -StartupType $start}
            if($x.Running){Start-Service -Name $x.Name}
            Say ('Возвращена служба '+$x.Name)
        }catch{Say ('Не удалось вернуть '+$x.Name+': '+$_.Exception.Message)}
    }
}

# ---------- Ярлыки и список программ ----------
function Get-LinkPaths{
    @((Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'Zapret2.lnk'),(Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'Zapret2.lnk'))
}
function Remove-Links{
    $ws=New-Object -ComObject WScript.Shell
    foreach($d in @('CommonDesktopDirectory','CommonPrograms','DesktopDirectory','Programs')){
        $dir=[Environment]::GetFolderPath($d);if(!$dir -or ![IO.Directory]::Exists($dir)){continue}
        foreach($f in Get-ChildItem -LiteralPath $dir -Filter 'Zapret2*.lnk' -File -ErrorAction SilentlyContinue){
            try{$l=$ws.CreateShortcut($f.FullName);if(($l.TargetPath+' '+$l.Arguments) -like ('*'+$root+'\*')){[IO.File]::Delete($f.FullName)}}catch{}
        }
    }
}
function Add-Integration{
    Remove-Links
    $ws=New-Object -ComObject WScript.Shell
    foreach($f in Get-LinkPaths){
        $l=$ws.CreateShortcut($f);$l.TargetPath=$P.Launcher;$l.WorkingDirectory=$SuiteSystem
        $l.IconLocation=$P.Launcher+',0';$l.Description='Zapret2 Adaptive Suite';$l.Save()
    }
    $null=New-Item -Path $SuiteUninstallKey -Force
    foreach($v in @(@('DisplayName','Zapret2 Adaptive Suite'),@('DisplayVersion',$SuiteVersion),@('Publisher','Zapret2 Adaptive Suite'),@('InstallLocation',$root),@('DisplayIcon',$P.Launcher),@('UninstallString','"'+$P.Launcher+'" --uninstall'))){
        $null=New-ItemProperty -LiteralPath $SuiteUninstallKey -Name $v[0] -Value $v[1] -PropertyType String -Force
    }
    foreach($v in @(@('NoModify',1),@('NoRepair',1),@('EstimatedSize',22000))){$null=New-ItemProperty -LiteralPath $SuiteUninstallKey -Name $v[0] -Value $v[1] -PropertyType DWord -Force}
}

# ---------- Остановка и удаление файлов ----------
function Get-RootTasks{@(Get-ScheduledTask -ErrorAction SilentlyContinue|Where-Object {$_.TaskName -like 'Zapret2Next-Telegram-*' -and @($_.Actions).Count -and [string]$_.Actions[0].Execute -like ($root+'\*')})}
# Launcher.exe нельзя удалить, пока он открыт, но можно переместить.
function Move-HostLauncher{
    if(!$HostPid){return}
    $h=Get-CimInstance Win32_Process -Filter ('ProcessId='+$HostPid)
    if(!$h -or $h.ExecutablePath -ine $P.Launcher){return}
    $dir=Join-Path $env:SystemRoot ('Temp\Zapret2Suite-'+[guid]::NewGuid().ToString('N'));New-ProtectedDirectory $dir
    $script:aside=Join-Path $dir 'Launcher.exe';[IO.File]::Move($P.Launcher,$aside)
    $clean="Wait-Process -Id $HostPid -Timeout 86400 -ErrorAction SilentlyContinue;Start-Sleep 1;Remove-Item -LiteralPath '$($dir -replace "'","''")' -Recurse -Force"
    Start-Process -FilePath $SuitePowerShell -WindowStyle Hidden -WorkingDirectory $SuiteSystem -ArgumentList ('-NoProfile -NonInteractive -EncodedCommand '+[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($clean)))
}
function Stop-Everything{
    Set-SuiteTasks $false
    $tg=@(Get-RootTasks);foreach($t in $tg){Stop-ScheduledTask -TaskName $t.TaskName -TaskPath '\' -ErrorAction SilentlyContinue}
    $script:gate=Enter-Gate (Get-BundleGateName $P) 30;if(!$gate){Fail 'BUSY'}
    if(Test-OwnService (Get-SuiteService) $P){Stop-SuiteService $P}
    foreach($x in @(Get-CimInstance Win32_Process|Where-Object {$_.ExecutablePath -and $_.ExecutablePath -like ($root+'\*') -and $_.ProcessId -ne $HostPid})){Stop-Process -Id $x.ProcessId -Force -ErrorAction SilentlyContinue}
    Stop-SuiteDriver $root
}
function Move-Directory([string]$From,[string]$To){
    for($i=1;;$i++){try{[IO.Directory]::Move($From,$To);return}catch{if($i -ge 12){Fail 'FILES_BUSY' $_.Exception.GetBaseException().Message};Start-Sleep -Milliseconds 500}}
}
function Move-TelegramData([string]$From,[string]$To){
    $a=Join-Path $From 'Zapret2\runtime\telegram';$b=Join-Path $To 'Zapret2\runtime\telegram'
    if([IO.Directory]::Exists($a) -and ![IO.Directory]::Exists($b)){try{Assert-NoLink $a;[void][IO.Directory]::CreateDirectory((Split-Path -Parent $b));[IO.Directory]::Move($a,$b)}catch{Say 'Настройки Telegram-прокси не перенесены'}}
}

# ---------- Установка, обновление и исправление - один и тот же путь ----------
function Install-Suite{
    $total=6;$stage=$null;$previous=$null;$moved=$false;$fresh=$false;$active=$false;$off=$false;$receipt=$null;$script:source=$source
    Step 1 $total 'Проверяю комплект'
    Assert-Ready
    # Прошлая установка оборвалась (например, выключили питание) - вернуть рабочую копию.
    if(Test-Path -LiteralPath $old){
        $now=Get-Receipt
        if($now -and $now.Status -eq 'Installed'){try{Remove-Tree $old}catch{Fail 'FILES_BUSY' $old}}
        elseif(Get-Receipt $old){Say 'Прошлая установка была прервана, восстанавливаю';Stop-Everything;Exit-Gate $gate;$script:gate=$null;Remove-Tree $root;Move-Directory $old $root;try{if(Test-OwnService (Get-SuiteService) $P){Start-SuiteService $P;Set-SuiteTasks $true}}catch{Say $_.Exception.Message}}
        else{Move-Directory $old ($root+'.unknown-'+[guid]::NewGuid().ToString('N').Substring(0,8))}
    }
    $inside=$source -ieq $root
    $package=Read-Package $source -Installed:$inside
    Say ('Файлов проверено: '+@($package.Files).Count)
    $conflicts=Get-Conflicts
    if($conflicts.Names.Count -and !$TakeOver){Tell 'conflict' ($conflicts.Names -join ', ');Fail 'CONFLICT' ($conflicts.Names -join ', ')}
    try{
        Step 2 $total 'Готовлю место'
        if($inside){
            $stage=$root+'.stage-'+[guid]::NewGuid().ToString('N').Substring(0,8);New-ProtectedDirectory $stage
            Copy-Package $root $stage $package -Installed;$script:source=$stage
        }
        $previous=Get-Receipt;$active=[bool]($previous -and $previous.Status -eq 'Installed');$off=$active -and $previous.Enabled -eq $false
        if(Test-Path -LiteralPath $root){
            $moved=$true;Stop-Everything
            Move-HostLauncher
            if($previous){Move-Directory $root $old}
            else{$moved=$false;Move-Directory $root ($root+'.unknown-'+[guid]::NewGuid().ToString('N').Substring(0,8))}
        }
        if(!$gate){$script:gate=Enter-Gate (Get-BundleGateName $P) 10;if(!$gate){Fail 'BUSY'}}

        Step 3 $total 'Копирую файлы'
        New-ProtectedDirectory $root;$fresh=$true
        $replaced=@(if($previous){$previous.Replaced|Where-Object {$_.Kind}})
        $receipt=[pscustomobject]@{Product=$SuiteProduct;Version=$SuiteVersion;Root=$root;Status='Installing';Enabled=!$off;AutoUpdate=!($previous -and $previous.AutoUpdate -eq $false);Replaced=$replaced;UpdatedUtc=''}
        Save-Receipt $receipt 'Installing'
        Copy-Package $source $root $package -Installed:$inside
        foreach($d in @((Split-Path -Parent $P.Active))){[void][IO.Directory]::CreateDirectory($d)}
        if($previous){
            $keep=if([IO.Directory]::Exists((Join-Path $old 'Saved'))){Join-Path $old 'Saved'}else{$old}
            $n=@(Copy-UserFiles $keep $root).Count;if($n){Say ('Сохранено ваших настроек и списков: '+$n)}
        }

        $manifest=Build-Profiles $P -OnProgress {param($i,$n,$name) Step 4 $total ('Готовлю стратегии: '+$i+' из '+$n)}
        Say ('Готово стратегий: '+@($manifest.Profiles).Count)

        Step 5 $total $(if($off){'Регистрирую службу'}else{'Включаю защиту'})
        if($conflicts.Names.Count){Disable-Conflicts $conflicts $receipt}
        # Если обновление застало подбор, берём исходную стратегию, а не пробную.
        $j=Read-JsonOrNull (Join-Path $old 'Adaptive\Recovery.json');$name=if($j){[string]$j.Strategy}else{Get-Strategy}
        $first=@(@($manifest.Profiles|Where-Object Name -eq $name)+@($manifest.Profiles|Where-Object Name -eq $SuiteDefaultProfile))[0]
        [IO.File]::WriteAllBytes($P.Active,[IO.File]::ReadAllBytes((Join-Path $P.Profiles $first.File)))
        Register-SuiteService $P $first.Name
        # Защиту, которую пользователь выключил, обновление не включает.
        if($off){Set-SuiteServiceStart Disabled}else{Start-SuiteService $P;Set-SuiteServiceStart Automatic}
        Register-SuiteTasks $P;if($off){Set-SuiteTasks $false}
        Add-Integration
        Save-Receipt $receipt 'Installed'
    }catch{
        $reason=$_.Exception.Message
        Say 'Возвращаю всё как было'
        try{
            if($fresh){
                # Новый экземпляр ещё не принят: убираем только то, что создали сами.
                $own=Test-OwnService (Get-SuiteService) $P
                if($own -and $active){Stop-SuiteService $P}elseif($own){Remove-SuiteService $P}
                if(!$active){Remove-SuiteTasks;Remove-Links;Remove-Item -LiteralPath $SuiteUninstallKey -Recurse -Force -ErrorAction SilentlyContinue}
                Stop-SuiteDriver $root
                Remove-Tree $root
            }
            if($moved){
                if([IO.Directory]::Exists($old)){Move-Directory $old $root}
                $launcher=Join-Path $root 'Launcher.exe'
                if($aside -and ![IO.File]::Exists($launcher)){[IO.File]::WriteAllBytes($launcher,[IO.File]::ReadAllBytes($aside))}
                if($active){
                    # Прежняя версия может не знать заданий новой.
                    $text=[IO.File]::ReadAllText($P.Controller)
                    foreach($x in $SuiteTasks){if(!$text.Contains("'"+$x.Mode+"'")){Unregister-ScheduledTask -TaskName $x.Name -TaskPath '\' -Confirm:$false -ErrorAction SilentlyContinue}}
                    if($off){Set-SuiteTasks $false}
                }
                if($active -and $previous.Enabled -ne $false){
                    if(Test-OwnService (Get-SuiteService) $P){Start-SuiteService $P};Set-SuiteTasks $true
                    foreach($t in Get-RootTasks){Start-ScheduledTask -TaskName $t.TaskName -TaskPath '\' -ErrorAction SilentlyContinue}
                }
            }
            if($receipt -and $conflicts.Names.Count){$receipt.Replaced=@($receipt.Replaced|Where-Object {$_.Kind}|Select-Object -Skip $replaced.Count);Restore-Replaced $receipt}
        }catch{Say ('Откат выполнен не полностью: '+$_.Exception.Message)}
        throw [InvalidOperationException]::new($reason)
    }finally{if($stage){try{Remove-Tree $stage}catch{}}}

    # Дальше установка уже принята: эти шаги её не отменяют.
    Step 6 $total 'Завершаю'
    if($previous){
        Move-TelegramData $(if([IO.Directory]::Exists((Join-Path $old 'Saved'))){Join-Path $old 'Saved'}else{$old}) $root
        foreach($t in Get-RootTasks){Start-ScheduledTask -TaskName $t.TaskName -TaskPath '\' -ErrorAction SilentlyContinue}
        try{Remove-Tree $old}catch{Say 'Прежняя версия будет удалена при следующей установке'}
    }
    Assert-Installed
    Exit-Gate $gate;$script:gate=$null
    if($off){return}
    # Первый подбор - сразу на глазах у пользователя. Его неудача не отменяет установку.
    Step 1 1 'Проверяю доступность сайтов'
    Invoke-Controller 'Run'
}
function Assert-Installed{
    $r=Get-Receipt;if(!$r -or $r.Status -ne 'Installed'){Fail 'NOT_INSTALLED'}
    $s=Get-OwnService $P
    if($r.Enabled -eq $false){return $r}
    if(!$s){Fail 'INSTALL_DAMAGED' 'нет службы'}
    if($s.State -ne 'Running' -or $s.StartMode -ne 'Auto'){Fail 'SERVICE_START' ($s.State+', '+$s.StartMode)}
    foreach($x in $SuiteTasks){$t=Get-OwnTask $P $x;if(!$t -or !$t.Settings.Enabled){Fail 'INSTALL_DAMAGED' $x.Name}}
}
function Invoke-Controller([string]$ControllerMode){
    # Вывод контроллера идёт в окно построчно, поэтому виден ход подбора.
    & $SuitePowerShell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $P.Controller -Mode $ControllerMode|ForEach-Object {Write-Host $_}
    $script:controllerExit=$LASTEXITCODE
}
function Expand-Package([string]$Zip,[string]$To){
    Add-Type -AssemblyName System.IO.Compression
    $fs=[IO.File]::OpenRead($Zip);$z=$null
    try{
        $z=[IO.Compression.ZipArchive]::new($fs,[IO.Compression.ZipArchiveMode]::Read);$sum=0
        foreach($e in $z.Entries){
            if($e.FullName.EndsWith('/')){continue}
            # Первый уровень - папка комплекта. Путь проверяется: архив не должен писать за её пределы.
            $rel=($e.FullName -split '/',2)[1];if($rel){$rel=$rel.Replace('/','\')}
            $sum+=$e.Length;if(!(Test-RelativePath $rel) -or $sum -gt 300MB){Fail 'UPDATE_DAMAGED' $e.FullName}
            $dst=Join-Path $To $rel;[void][IO.Directory]::CreateDirectory((Split-Path -Parent $dst))
            $in=$e.Open();$out=[IO.File]::Create($dst);try{$in.CopyTo($out)}finally{$out.Dispose();$in.Dispose()}
        }
    }finally{if($z){$z.Dispose()};$fs.Dispose()}
}
# Возвращает текст итога. Саму установку выполняет новый комплект тем же общим путём.
function Update-Suite{
    $r=Get-Receipt;if(!$r -or $r.Status -ne 'Installed'){Fail 'NOT_INSTALLED'}
    Step 1 1 'Проверяю обновления'
    $release=if($Feed){Read-Release (Read-Json $Feed) 'file:///'}else{Get-Release}
    if(!$release -or [version]$release.Version -le (ConvertTo-Version $r.Version)){return 'Установлена последняя версия'}
    $dir=$root+'.update-'+[guid]::NewGuid().ToString('N').Substring(0,8);New-ProtectedDirectory $dir
    try{
        Step 1 1 ('Скачиваю версию '+$release.Version)
        $zip=Join-Path $dir 'update.zip';$new=Join-Path $dir 'package'
        Enable-Tls;try{[Net.WebClient]::new().DownloadFile($release.Url,$zip)}catch{Fail 'UPDATE_NET' $_.Exception.GetBaseException().Message}
        if((Get-Sha $zip) -ne $release.Hash){Fail 'UPDATE_DAMAGED' 'SHA-256'}
        [void][IO.Directory]::CreateDirectory($new);Expand-Package $zip $new
        if((ConvertTo-Version (Read-Package $new).Version) -ne [version]$release.Version){Fail 'UPDATE_DAMAGED' 'версия'}
        & $SuitePowerShell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $new 'Install.ps1') -Mode Install -HostPid $HostPid|ForEach-Object {Write-Host $_}
        if($LASTEXITCODE){$script:exit=1;return ''}
        'Обновлено до версии '+$release.Version
    }finally{try{Remove-Tree $dir}catch{}}
}
function Set-AutoUpdate([bool]$On){
    $r=Get-Receipt;if(!$r -or $r.Status -ne 'Installed'){Fail 'NOT_INSTALLED'}
    $r|Add-Member AutoUpdate $On -Force;Save-Receipt $r 'Installed'
}
function Remove-Suite{
    $r=Get-Receipt;if(!$r -or $r.Status -eq 'Uninstalled'){Fail 'NOT_INSTALLED'}
    Step 1 3 'Останавливаю защиту';Stop-Everything
    Save-Receipt $r 'Removing'
    Remove-SuiteTasks
    foreach($t in Get-RootTasks){Unregister-ScheduledTask -TaskName $t.TaskName -TaskPath '\' -Confirm:$false -ErrorAction SilentlyContinue}
    if(Test-OwnService (Get-SuiteService) $P){Remove-SuiteService $P}
    Step 2 3 'Удаляю файлы'
    Remove-Links;Remove-Item -LiteralPath $SuiteUninstallKey -Recurse -Force -ErrorAction SilentlyContinue
    if(![IO.Directory]::Exists($P.Saved)){
        [void][IO.Directory]::CreateDirectory($P.Saved);$null=@(Copy-UserFiles $root $P.Saved);Move-TelegramData $root $P.Saved
        foreach($f in @('LatestReport.json','LastFullReport.json','Controller.log')){$x=Join-Path $P.Adaptive $f;if([IO.File]::Exists($x)){[IO.File]::Copy($x,(Join-Path $P.Saved $f),$true)}}
    }
    Move-HostLauncher
    $left=0
    foreach($i in Get-ChildItem -LiteralPath $root -Force){if($i.Name -notin @('Saved','InstallReceipt.json')){try{Remove-Tree $i.FullName}catch{$left++}}}
    Step 3 3 'Возвращаю прежние программы'
    Restore-Replaced $r;$r.Replaced=@()
    Save-Receipt $r 'Uninstalled'
    if($left){Say 'Часть файлов занята; они исчезнут при следующей установке'}
}
function Set-Enabled([bool]$On){
    $r=Get-Receipt;if(!$r -or $r.Status -ne 'Installed'){Fail 'NOT_INSTALLED'}
    if(!(Get-OwnService $P)){Fail 'INSTALL_DAMAGED' 'нет службы'}
    if($On){
        Assert-NoForeignEngine $P
        Set-SuiteServiceStart Automatic;Start-SuiteService $P
        $r|Add-Member Enabled $true -Force;Save-Receipt $r 'Installed';Set-SuiteTasks $true
        Start-ScheduledTask -TaskName 'Zapret2Suite-AutoProfile' -TaskPath '\' -ErrorAction SilentlyContinue
    }else{
        $r|Add-Member Enabled $false -Force;Save-Receipt $r 'Installed';Set-SuiteTasks $false
        $script:gate=Enter-Gate (Get-BundleGateName $P) 30;if(!$gate){Fail 'BUSY'}
        # Прерванный подбор мог оставить пробную стратегию; журнал вернёт исходную при включении.
        Set-SuiteServiceStart Disabled;Stop-SuiteService $P
    }
}
# Одно место, где решается, что видит пользователь.
function Show-Status{
    $r=Get-Receipt;$color='gray';$primary='Install';$text='Установить';$title='Не установлено';$detail='Одно нажатие: установка, подбор стратегии и автозапуск.'
    if($r -and $r.Status -eq 'Uninstalled'){$detail='Ваши списки и настройки сохранены и вернутся после установки.'}
    elseif($r -and $r.Status -ne 'Installed'){$color='orange';$title='Установка не завершена';$detail='Нажмите «Исправить», чтобы закончить.';$text='Исправить'}
    elseif($r){
        $s=Get-SuiteService;$report=Read-JsonOrNull $P.Report
        if(!(Test-OwnService $s $P)){$color='red';$title='Требуется исправление';$detail='Служба отсутствует или заменена другой программой.';$text='Исправить'}
        elseif($r.Enabled -eq $false){$title='Защита выключена';$detail='Сайты открываются напрямую.';$primary='Enable';$text='Включить'}
        elseif($s.State -ne 'Running'){$color='red';$title='Защита остановлена';$detail=$SuiteErrors.SERVICE_START[1];$text='Исправить'}
        else{
            $color='green';$title='Защита включена';$primary='Disable';$text='Выключить';$detail='Первая проверка сети ещё не завершена.'
            if($report){
                $count='Отвечают {0} из {1} сайтов' -f $report.Passed,$report.Total
                switch([string]$report.Result){
                    'HEALTHY'{$detail=$count+'. Всё в порядке.'}
                    'PARTIAL'{$detail=$count+'. Ищу вариант лучше в фоне.'}
                    'DEGRADED_RECHECK'{$color='orange';$detail=$count+'. Перепроверю через несколько минут.'}
                    'NOT_FOUND'{$color='orange';$title='Сайты не открываются';$detail='Ни одна стратегия не помогла в этой сети. Повторю позже автоматически.'}
                    'OFFLINE'{$color='orange';$title='Нет интернета';$detail='Проверю снова, когда появится подключение.'}
                    'INTERRUPTED'{$detail='Сеть изменилась во время проверки. Повторю автоматически.'}
                    'FAILED'{$color='orange';$x=Explain ([string]$report.Error);$title=$x.Title;$detail=$x.Advice}
                    'RUNNING'{$detail='Идёт подбор стратегии.'}
                }
                if(@($report.DnsBlocked|Where-Object {$_}).Count){$detail+=' DNS не находит часть сайтов: смените DNS в меню Zapret2.'}
            }
            Tell 'strategy' (Get-Strategy)
            if($report -and @($report.Checks|Where-Object {$_.Name}).Count){
                $bad=@($report.Checks|Where-Object {$_.Name -and !$_.OK}|ForEach-Object {$_.Name})
                foreach($x in @(@('YouTube','YouTube*'),@('Discord','Discord*'))){Tell $x[0] ([int](@($bad|Where-Object {$_ -like $x[1]}).Count -eq 0))}
            }
        }
        $have=ConvertTo-Version $r.Version;$mine=ConvertTo-Version $SuiteVersion
        # Старый комплект не предлагает «обновить» более новую установку.
        if($mine -gt $have -or ($mine -eq $have -and $source -ine $root -and (Read-JsonOrNull $P.Package).CreatedUtc -ne (Read-JsonOrNull (Join-Path $source 'PackageManifest.json')).CreatedUtc)){Tell 'update' '1'}
        $m=Read-JsonOrNull $P.Maintenance
        if($m -and $m.Release -and (ConvertTo-Version $m.Release) -gt $have -and (ConvertTo-Version $m.Release) -gt $mine){Tell 'release' $m.Release}
        Tell 'auto' ([int]($r.AutoUpdate -ne $false));Tell 'version' $r.Version
    }
    Tell 'installed' ([int][bool]($r -and $r.Status -eq 'Installed'))
    Tell 'removable' ([int][bool]($r -and $r.Status -ne 'Uninstalled'))
    Tell 'color' $color;Tell 'title' $title;Tell 'detail' $detail;Tell 'primary' $primary;Tell 'primaryText' $text
}

$exit=0;$done='';$controllerExit=0
try{
    Assert-Platform
    if($Mode -in @('Install','Remove','Enable','Disable','Test','AutoOn','AutoOff')){$setup=Enter-Gate 'Global\Zapret2AdaptiveSuite-Setup';if(!$setup){Fail 'BUSY'}}
    switch($Mode){
        'Status'{Show-Status}
        'Install'{Install-Suite;$done='Установлено'}
        'Remove'{Remove-Suite;$done='Удалено. Списки и отчёты сохранены'}
        'Enable'{Set-Enabled $true;$done='Защита включена'}
        'Disable'{Set-Enabled $false;$done='Защита выключена'}
        'Update'{$done=Update-Suite}
        'AutoOn'{Set-AutoUpdate $true;$done='Списки обновляются автоматически'}
        'AutoOff'{Set-AutoUpdate $false;$done='Автообновление списков выключено'}
        'Force'{Assert-Installed;Invoke-Controller 'Force';if($controllerExit){$exit=1}else{$done='Подбор завершён'}}
        'Check'{
            $r=Get-Receipt
            if($r -and $r.Status -eq 'Installed'){Say ('Проверено файлов: '+@((Read-Package $root -Installed).Files).Count);Assert-Installed;$done='Установка исправна'}
            else{Say ('Проверено файлов: '+@((Read-Package $source).Files).Count);$done='Комплект исправен'}
        }
        'Test'{
            # Полная репетиция в отдельной папке: без службы, заданий и изменений в системе.
            $inside=$source -ieq $root;$package=Read-Package $source -Installed:$inside
            $qa=Join-Path $SuiteProgramFiles ('Zapret2Suite-QA-'+[guid]::NewGuid().ToString('N'));New-ProtectedDirectory $qa
            try{
                Copy-Package $source $qa $package -Installed:$inside
                $q=Get-SuitePaths $qa
                $m=Build-Profiles $q -Strict -OnProgress {param($i,$n,$name) Step $i $n ('Проверяю стратегию '+$name)}
                $done='Тест пройден, стратегий: '+@($m.Profiles).Count
            }finally{Remove-Tree $qa}
        }
        'Menu'{Assert-Installed;Start-Process -FilePath (Join-Path $P.Bundle 'service.bat') -WorkingDirectory $SuiteSystem;$done='Меню открыто'}
        'Reports'{
            $dir=if([IO.Directory]::Exists($P.Adaptive)){$P.Adaptive}elseif([IO.Directory]::Exists($P.Saved)){$P.Saved}else{Fail 'NOT_INSTALLED'}
            Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList ('"'+$dir+'"');$done='Отчёты открыты'
        }
    }
    if($done){Write-Host ('@DONE '+$done)}
}catch{
    $exit=1;$x=Explain $_.Exception.Message
    Write-Host ('@FAIL '+$x.Code+'|'+$x.Title+'|'+$x.Advice)
    if($x.Detail){Say $x.Detail}
    if($x.Code -eq 'UNEXPECTED'){Say $_.ScriptStackTrace}
}finally{Exit-Gate $gate;Exit-Gate $setup}
exit $exit
