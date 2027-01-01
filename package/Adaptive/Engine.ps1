# Единый движок Zapret2 Adaptive Suite.
# Установщик и контроллер подключают только этот файл: константы, работа с файлами,
# служба, задания, сеть, проверки, оценка и сборка стратегий описаны ОДИН раз.
# Подключение файла не имеет побочных эффектов.

$SuiteProduct='Zapret2AdaptiveSuite'
$SuiteVersion='3.1.1'
$SuiteRepository='literarum/auto-zapret2'
$SuiteIpsetUrl='https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/main/.service/ipset-service.txt'
$SuiteDefaultProfile='general'
$SuiteTasks=@(
    [pscustomobject]@{Name='Zapret2Suite-Recovery';Mode='Recover';Minutes=5;Delay='PT10S';OnNetwork=$false},
    [pscustomobject]@{Name='Zapret2Suite-AutoProfile';Mode='Run';Minutes=15;Delay='PT20S';OnNetwork=$true},
    [pscustomobject]@{Name='Zapret2Suite-Maintenance';Mode='Maintain';Minutes=1440;Delay='PT10M';OnNetwork=$false}
)
$SuiteProgramFiles=[Environment]::GetFolderPath('ProgramFiles')
$SuiteSystem=[Environment]::SystemDirectory
$SuitePowerShell=[IO.Path]::Combine($SuiteSystem,'WindowsPowerShell\v1.0\powershell.exe')
$SuiteCurl=[IO.Path]::Combine($SuiteSystem,'curl.exe')
$SuiteServiceKey='HKLM:\SYSTEM\CurrentControlSet\Services\winws2'
$SuiteUninstallKey='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Zapret2AdaptiveSuite'
# Файлы, которые пользователь законно меняет через меню Zapret2.
$SuiteMutable='^Zapret2\\(lists\\|runtime\\|utils\\[^\\]+\.(mode|ports|enabled)$)'

# ---------- Сообщения ----------
$SuiteErrors=@{
    PLATFORM=@('Эта версия Windows не поддерживается','Нужна 64-разрядная Windows 10 (1809 или новее) или Windows 11.')
    ARM=@('Компьютер на процессоре ARM','Сетевой драйвер WinDivert существует только для процессоров Intel и AMD.')
    ADMIN=@('Нужны права администратора','Запустите Launcher.exe и нажмите «Да» в запросе Windows.')
    BFE=@('Отключена служба фильтрации Windows','Включите службу «Служба базовой фильтрации» (BFE) и повторите.')
    CURL=@('В Windows нет компонента curl','Установите обновления Windows и повторите.')
    DISK=@('Мало места на системном диске','Освободите не менее 200 МБ и повторите.')
    BUSY=@('Сейчас выполняется другая операция','Дождитесь её завершения (подбор занимает до 5 минут) и повторите.')
    PACKAGE_DAMAGED=@('Комплект повреждён или распакован не полностью','Распакуйте архив заново целиком и запустите Launcher.exe из распакованной папки.')
    PACKAGE_MISSING=@('В комплекте не хватает файла','Распакуйте архив заново. Если файл снова пропал, его изолировал антивирус: посмотрите журнал защиты Windows.')
    CONFLICT=@('Не удалось остановить другую программу обхода','Закройте её и повторите.')
    FILES_BUSY=@('Файлы установленной версии заняты','Закройте окна меню Zapret2 и папку с отчётами, затем повторите.')
    SERVICE_START=@('Служба не запустилась','Чаще всего драйвер WinDivert блокирует антивирус или античит. Посмотрите журнал защиты Windows.')
    SERVICE_STOP=@('Служба не остановилась','Перезагрузите компьютер и повторите.')
    SERVICE_FOREIGN=@('Службой winws2 управляет другая программа','Нажмите «Исправить», чтобы переустановить комплект.')
    FOREIGN_ENGINE=@('Запущена другая копия winws','Закройте её: две копии мешают друг другу.')
    NOT_INSTALLED=@('Комплект ещё не установлен','Нажмите «Установить».')
    INSTALL_DAMAGED=@('Установка повреждена','Нажмите «Исправить». Ваши списки и настройки сохранятся.')
    PROFILES=@('Не удалось подготовить стратегии','Возможно, антивирус заблокировал winws2.exe. Посмотрите журнал защиты Windows.')
    NETWORK_CHANGED=@('Во время проверки изменилась сеть','Прежняя стратегия возвращена. Подбор повторится автоматически.')
    UPDATE_NET=@('Не удалось связаться с GitHub','Проверьте интернет и повторите. Установленная версия продолжает работать.')
    UPDATE_DAMAGED=@('Загруженное обновление не прошло проверку','Ничего не изменено. Повторите позже.')
    OFF=@('Выключено','Нажмите «Включить».')
}
function Fail([string]$Code,[string]$Detail=''){throw [InvalidOperationException]::new($(if($Detail){$Code+': '+$Detail}else{$Code}))}
function Explain([string]$Message){
    if($Message -cmatch '^([A-Z_]+)(?:: (.*))?$' -and $SuiteErrors.ContainsKey($Matches[1])){
        $code=$Matches[1];$detail=[string]$Matches[2]
        return [pscustomobject]@{Code=$code;Title=$SuiteErrors[$code][0];Advice=$SuiteErrors[$code][1];Detail=$detail}
    }
    [pscustomobject]@{Code='UNEXPECTED';Title='Произошла непредвиденная ошибка';Advice='Подробности записаны в журнале: «Ещё» → «Журнал».';Detail=$Message}
}
# Протокол Launcher: строки с @ управляют окном, остальные попадают в журнал.
function Say([string]$Text){Write-Host ('['+(Get-Date -Format 'HH:mm:ss')+'] '+$Text)}
function Step([int]$Index,[int]$Total,[string]$Text){Write-Host ('@STEP {0}/{1} {2}' -f $Index,$Total,$Text)}
function Tell([string]$Key,$Value){Write-Host ('@SET '+$Key+'='+([string]$Value -replace '[\r\n]+',' '))}

# ---------- Пути ----------
function Get-SuitePaths([string]$Root){
    $z=Join-Path $Root 'Zapret2';$a=Join-Path $Root 'Adaptive'
    [pscustomobject]@{
        Root=$Root;Bundle=$z;Adaptive=$a
        Exe=(Join-Path $z 'bin\winws2.exe');Active=(Join-Path $z 'runtime\service.txt')
        Image=('"'+(Join-Path $z 'bin\winws2.exe')+'" @"'+(Join-Path $z 'runtime\service.txt')+'"')
        Lock=(Join-Path $z 'runtime\engine-operation.lock')
        Controller=(Join-Path $a 'Controller.ps1');Launcher=(Join-Path $Root 'Launcher.exe')
        Receipt=(Join-Path $Root 'InstallReceipt.json');Package=(Join-Path $Root 'PackageManifest.json')
        Saved=(Join-Path $Root 'Saved');Profiles=(Join-Path $a 'Profiles');Manifest=(Join-Path $a 'Manifest.json')
        State=(Join-Path $a 'State.json');Maintenance=(Join-Path $a 'Maintenance.json');Report=(Join-Path $a 'LatestReport.json');FullReport=(Join-Path $a 'LastFullReport.json')
        Log=(Join-Path $a 'Controller.log');Journal=(Join-Path $a 'Recovery.json');Backup=(Join-Path $a 'OriginalConfig.bin');Spare=(Join-Path $a 'Repair.zip')
    }
}

# ---------- Файлы ----------
# Порядок не зависит от языка Windows: задания работают от SYSTEM, окно - от пользователя.
function Get-Ordinal($Items){$a=[string[]]@($Items|Where-Object {$_});[Array]::Sort($a,[StringComparer]::OrdinalIgnoreCase);$a}
function Get-TextHash([string]$Text){Get-BytesHash ([Text.Encoding]::UTF8.GetBytes($Text))}
function Get-BytesHash([byte[]]$Bytes){
    $h=[Security.Cryptography.SHA256]::Create()
    try{[BitConverter]::ToString($h.ComputeHash($Bytes)).Replace('-','')}finally{$h.Dispose()}
}
function Get-Sha([string]$Path){(Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash}
function Assert-NoLink([string]$Path){
    $i=Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if($i.Attributes -band [IO.FileAttributes]::ReparsePoint){Fail 'INSTALL_DAMAGED' ('ссылка вместо файла: '+$Path)}
}
function Get-TreeFiles([string]$Path){
    Assert-NoLink $Path
    foreach($i in Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop){
        if($i.Attributes -band [IO.FileAttributes]::ReparsePoint){continue}
        if($i.PSIsContainer){Get-TreeFiles $i.FullName}else{$i.FullName}
    }
}
# Запись через временный файл со сбросом на диск: после отключения питания
# остаётся либо старая, либо новая версия, но не обрывок.
function Write-Atomic([string]$Path,[byte[]]$Bytes){
    $temp=$Path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try{
        $fs=[IO.FileStream]::new($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try{$fs.Write($Bytes,0,$Bytes.Length);$fs.Flush($true)}finally{$fs.Dispose()}
        for($try=1;;$try++){
            try{
                if([IO.File]::Exists($Path)){Assert-NoLink $Path;[IO.File]::Replace($temp,$Path,[NullString]::Value,$true)}else{[IO.File]::Move($temp,$Path)}
                break
            }catch{if($try -ge 10){throw};Start-Sleep -Milliseconds 100}
        }
    }finally{if([IO.File]::Exists($temp)){[IO.File]::Delete($temp)}}
}
function Write-Json([string]$Path,$Object){Write-Atomic $Path ([Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $Object -Depth 12)))}
function Read-Json([string]$Path){Assert-NoLink $Path;[IO.File]::ReadAllText($Path)|ConvertFrom-Json}
# Повреждённый отчёт или состояние не должны останавливать контроллер.
function Read-JsonOrNull([string]$Path){if(![IO.File]::Exists($Path)){return $null};try{Read-Json $Path}catch{$null}}
function Remove-Tree([string]$Path){
    if(!(Test-Path -LiteralPath $Path)){return}
    $i=Get-Item -LiteralPath $Path -Force
    if($i.PSIsContainer){
        # Ссылку удаляем саму, её содержимое не трогаем.
        if(!($i.Attributes -band [IO.FileAttributes]::ReparsePoint)){foreach($c in Get-ChildItem -LiteralPath $Path -Force){Remove-Tree $c.FullName}}
        [IO.Directory]::Delete($Path,$false)
    }else{
        if($i.Attributes -band [IO.FileAttributes]::ReadOnly){$i.Attributes=[IO.FileAttributes]::Normal}
        [IO.File]::Delete($Path)
    }
}
function New-ProtectedDirectory([string]$Path){
    if(Test-Path -LiteralPath $Path){Fail 'FILES_BUSY' $Path}
    $acl=New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true,$false)
    $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
    foreach($r in @(@('S-1-5-32-544','FullControl'),@('S-1-5-18','FullControl'),@('S-1-5-32-545','ReadAndExecute'))){
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new($r[0]),$r[1],'ContainerInherit,ObjectInherit','None','Allow'))
    }
    [void][IO.Directory]::CreateDirectory($Path,$acl)
    if(!(Test-Protected $Path)){Fail 'INSTALL_DAMAGED' 'права папки'}
}
function Test-Protected([string]$Path){
    try{
        Assert-NoLink $Path;$acl=Get-Acl -LiteralPath $Path
        if(!$acl.AreAccessRulesProtected -or $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne 'S-1-5-32-544'){return $false}
        $mask=[Security.AccessControl.FileSystemRights]'Write,Delete,DeleteSubdirectoriesAndFiles,ChangePermissions,TakeOwnership'
        foreach($r in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])){
            if($r.AccessControlType -eq 'Allow' -and ($r.FileSystemRights -band $mask) -and $r.IdentityReference.Value -notin @('S-1-5-18','S-1-5-32-544')){return $false}
        }
        $true
    }catch{$false}
}

# ---------- Комплект ----------
function Test-RelativePath([string]$Path){
    !([string]::IsNullOrWhiteSpace($Path) -or $Path -match '[:/*?"<>|]' -or $Path.StartsWith('\') -or @($Path.Split('\')|Where-Object {$_ -in @('','.','..')}).Count)
}
# -Installed: списки и настройки пользователя могут отличаться от исходных.
function Read-Package([string]$Root,[switch]$Installed){
    $path=Join-Path $Root 'PackageManifest.json'
    if(![IO.File]::Exists($path)){Fail 'PACKAGE_MISSING' 'PackageManifest.json'}
    try{$m=Read-Json $path}catch{Fail 'PACKAGE_DAMAGED' 'PackageManifest.json'}
    if($m.Schema -ne 1 -or $m.Product -ne $SuiteProduct -or @($m.Files).Count -lt 50){Fail 'PACKAGE_DAMAGED' 'PackageManifest.json'}
    $seen=@{}
    foreach($f in $m.Files){
        if(!(Test-RelativePath $f.Path) -or $seen.ContainsKey($f.Path) -or $f.Hash -notmatch '^[A-Fa-f0-9]{64}$'){Fail 'PACKAGE_DAMAGED' 'PackageManifest.json'}
        $seen[$f.Path]=$true;$p=Join-Path $Root $f.Path
        $mutable=$Installed -and $f.Path -match $SuiteMutable
        if(![IO.File]::Exists($p)){if($mutable){continue};Fail 'PACKAGE_MISSING' $f.Path}
        if(!$mutable -and (Get-Sha $p) -ne $f.Hash){Fail 'PACKAGE_DAMAGED' $f.Path}
    }
    foreach($r in @('Install.ps1','Launcher.exe','Adaptive\Engine.ps1','Adaptive\Controller.ps1','Zapret2\bin\winws2.exe','Zapret2\bin\WinDivert64.sys')){if(!$seen.ContainsKey($r)){Fail 'PACKAGE_DAMAGED' $r}}
    $m
}
# Копируем содержимое, а не файл: метка «скачано из интернета» не переносится,
# иначе Windows запретит запуск сценариев в заданиях. Хеш считается от тех же байтов.
function Copy-Package([string]$From,[string]$To,$Package,[switch]$Installed){
    foreach($f in $Package.Files){
        $src=Join-Path $From $f.Path;$dst=Join-Path $To $f.Path
        $mutable=$Installed -and $f.Path -match $SuiteMutable
        if($mutable -and ![IO.File]::Exists($src)){continue}
        $bytes=[IO.File]::ReadAllBytes($src)
        if(!$mutable -and (Get-BytesHash $bytes) -ne $f.Hash){Fail 'PACKAGE_DAMAGED' $f.Path}
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $dst))
        [IO.File]::WriteAllBytes($dst,$bytes)
    }
    [IO.File]::WriteAllBytes((Join-Path $To 'PackageManifest.json'),[IO.File]::ReadAllBytes((Join-Path $From 'PackageManifest.json')))
}
# Запасная копия комплекта внутри установки: из неё восстанавливаются повреждённые файлы.
function Save-Spare($P){
    Add-Type -AssemblyName System.IO.Compression
    $fs=[IO.File]::Create($P.Spare);$z=[IO.Compression.ZipArchive]::new($fs,[IO.Compression.ZipArchiveMode]::Create)
    try{
        foreach($f in (Read-Json $P.Package).Files){
            $x=Join-Path $P.Root $f.Path;if(![IO.File]::Exists($x)){continue}
            $b=[IO.File]::ReadAllBytes($x)
            if((Get-BytesHash $b) -ne $f.Hash){continue}
            $s=$z.CreateEntry($f.Path,[IO.Compression.CompressionLevel]::Fastest).Open();try{$s.Write($b,0,$b.Length)}finally{$s.Dispose()}
        }
    }finally{$z.Dispose();$fs.Dispose()}
}
function Get-DamagedFiles($P){
    foreach($f in (Read-Json $P.Package).Files){
        $x=Join-Path $P.Root $f.Path
        # Отсутствие файла настройки - тоже настройка, его не возвращаем. Списки нужны всегда.
        if($f.Path -match $SuiteMutable -and $f.Path -notlike 'Zapret2\lists\*'){continue}
        if(![IO.File]::Exists($x) -or ($f.Path -notmatch $SuiteMutable -and (Get-Sha $x) -ne $f.Hash)){$f}
    }
}
function Restore-Files($P,$Files){
    if(![IO.File]::Exists($P.Spare)){Fail 'INSTALL_DAMAGED' (@($Files)[0].Path)}
    Add-Type -AssemblyName System.IO.Compression
    $fs=[IO.File]::OpenRead($P.Spare);$z=$null
    try{
        $z=[IO.Compression.ZipArchive]::new($fs,[IO.Compression.ZipArchiveMode]::Read)
        foreach($f in $Files){
            $e=$z.GetEntry($f.Path);if(!$e){if($f.Path -match $SuiteMutable){continue};Fail 'INSTALL_DAMAGED' $f.Path}
            $ms=New-Object IO.MemoryStream;$s=$e.Open();try{$s.CopyTo($ms)}finally{$s.Dispose()}
            $b=$ms.ToArray();if((Get-BytesHash $b) -ne $f.Hash){Fail 'INSTALL_DAMAGED' $f.Path}
            $x=Join-Path $P.Root $f.Path;[void][IO.Directory]::CreateDirectory((Split-Path -Parent $x));Write-Atomic $x $b
        }
    }finally{if($z){$z.Dispose()};$fs.Dispose()}
}
# Пользовательские изменения: всё изменяемое, что отличается от исходного комплекта.
function Get-UserFiles([string]$Root){
    $known=@{};$m=Read-JsonOrNull (Join-Path $Root 'PackageManifest.json')
    if($m){foreach($f in $m.Files){$known[$f.Path]=$f.Hash}}
    foreach($dir in @('Zapret2\lists','Zapret2\utils')){
        $full=Join-Path $Root $dir
        if(![IO.Directory]::Exists($full)){continue}
        foreach($p in Get-TreeFiles $full){
            $rel=$p.Substring($Root.Length+1)
            if($rel -match '\.(tmp|lock|download|backup|enabled)$' -or $rel -notmatch $SuiteMutable){continue}
            if(!$known.ContainsKey($rel) -or (Get-Sha $p) -ne $known[$rel]){$rel}
        }
    }
    foreach($f in @('Adaptive\State.json','Adaptive\Maintenance.json')){if([IO.File]::Exists((Join-Path $Root $f))){$f}}
}
function Copy-UserFiles([string]$From,[string]$To){
    foreach($rel in @(Get-UserFiles $From)){
        $dst=Join-Path $To $rel;[void][IO.Directory]::CreateDirectory((Split-Path -Parent $dst))
        [IO.File]::WriteAllBytes($dst,[IO.File]::ReadAllBytes((Join-Path $From $rel)));$rel
    }
}

# ---------- Блокировки ----------
function Enter-Gate([string]$Name,[int]$Seconds=0){
    $m=[Threading.Mutex]::new($false,$Name);$ok=$false
    try{$ok=$m.WaitOne($Seconds*1000)}catch [Threading.AbandonedMutexException]{$ok=$true}
    if($ok){return $m}
    $m.Dispose();$null
}
function Exit-Gate($Gate){if($Gate){try{$Gate.ReleaseMutex()}catch{};$Gate.Dispose()}}
# Тот же мьютекс, что использует меню Zapret2.
function Get-BundleGateName($P){'Global\Zapret2Next-Bundle-'+(Get-TextHash $P.Bundle.ToUpperInvariant())}

# ---------- Служба ----------
function Get-SuiteService{Get-CimInstance Win32_Service -Filter "Name='winws2'" -ErrorAction Stop}
function Test-OwnService($Service,$P){[bool]($Service -and $Service.PathName -ieq $P.Image -and $Service.StartName -eq 'LocalSystem')}
# Похоже ли имя, путь или команда на другую программу обхода (наша папка не считается).
function Test-ForeignText([string]$Text,[string]$Root){
    if($Root -and $Text.IndexOf($Root.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase) -ge 0){return $false}
    $Text -match '(^|[^a-z])(winws\d?|ciadpi)([^a-z]|$)|goodbyedpi|byedpi|spoofdpi|zapret|запрет'
}
function Get-Engines{@(Get-CimInstance Win32_Process -Filter "Name='winws2.exe' OR Name='winws.exe'" -ErrorAction Stop)}
function Get-OwnService($P){
    $s=Get-SuiteService
    if(!$s){return $null}
    if(!(Test-OwnService $s $P)){Fail 'SERVICE_FOREIGN' $s.PathName}
    $s
}
function Assert-NoForeignEngine($P){
    $f=@(Get-Engines|Where-Object {$_.ExecutablePath -and $_.ExecutablePath -ine $P.Exe})
    if($f.Count){Fail 'FOREIGN_ENGINE' $f[0].ExecutablePath}
}
# Процесс исчезает чуть позже, чем служба сообщает «остановлена»: ждём оба события.
function Stop-SuiteService($P){
    $s=Get-OwnService $P;if(!$s){return}
    $c=Get-Service winws2
    try{
        for($i=0;$i -lt 40 -and $c.Status -in @('StartPending','PausePending','ContinuePending');$i++){Start-Sleep -Milliseconds 250;$c.Refresh()}
        if($c.Status -notin @('Stopped','StopPending')){$c.Stop()}
        try{$c.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(20))}catch{}
    }finally{$c.Dispose()}
    for($i=0;$i -lt 60;$i++){
        $left=@(Get-Engines|Where-Object {$_.ExecutablePath -ieq $P.Exe})
        if(!$left.Count -and (Get-SuiteService).State -eq 'Stopped'){return}
        if($i -eq 40){foreach($e in $left){Stop-Process -Id $e.ProcessId -Force -ErrorAction SilentlyContinue}}
        Start-Sleep -Milliseconds 200
    }
    Fail 'SERVICE_STOP'
}
# Сразу после остановки Windows иногда отказывает в запуске (выгружается драйвер,
# сбой загрузки DLL). Это проходит само, поэтому пробуем трижды.
function Start-SuiteService($P){
    if(!(Get-OwnService $P)){Fail 'NOT_INSTALLED'}
    $why=''
    foreach($try in 1..3){
        if($try -gt 1){Start-Sleep -Seconds ($try*2-2)}
        $c=Get-Service winws2
        try{
            for($i=0;$i -lt 40 -and $c.Status -eq 'StopPending';$i++){Start-Sleep -Milliseconds 250;$c.Refresh()}
            if($c.Status -notin @('Running','StartPending')){$c.Start()}
            $c.WaitForStatus('Running',[TimeSpan]::FromSeconds(30))
        }catch{$why=$_.Exception.GetBaseException().Message;continue}finally{$c.Dispose()}
        Start-Sleep -Milliseconds 1200
        $s=Get-OwnService $P
        if($s.State -eq 'Running' -and $s.ProcessId){return}
        $why='код '+$s.ExitCode+'/'+$s.ServiceSpecificExitCode
    }
    Fail 'SERVICE_START' $why
}
function Register-SuiteService($P,[string]$Strategy){
    $s=Get-SuiteService
    if(!$s){
        # После удаления имя службы может освободиться не сразу.
        for($try=1;;$try++){
            try{$null=New-Service -Name winws2 -BinaryPathName $P.Image -DisplayName 'Zapret 2 NEXT (Adaptive Suite)' -Description 'Zapret2 Adaptive Suite' -StartupType Manual -ErrorAction Stop;break}
            catch{if($try -ge 10){throw};Start-Sleep -Seconds 1}
        }
    }elseif(!(Test-OwnService $s $P)){Fail 'SERVICE_FOREIGN' $s.PathName}
    Set-ItemProperty -LiteralPath $SuiteServiceKey -Name Zapret2NextStrategy -Value $Strategy -Type String
    $sc=Join-Path $SuiteSystem 'sc.exe'
    & $sc failure winws2 reset= 86400 actions= restart/5000/restart/15000/restart/60000 | Out-Null
    & $sc failureflag winws2 1 | Out-Null
    # При загрузке Windows служба стартует сразу после службы фильтрации, нужной драйверу.
    & $sc config winws2 depend= BFE | Out-Null
}
function Set-SuiteServiceStart([string]$Type){Set-Service -Name winws2 -StartupType $Type -ErrorAction Stop}
function Remove-SuiteService($P){
    $s=Get-OwnService $P;if(!$s){return}
    Stop-SuiteService $P
    $r=Invoke-CimMethod -InputObject $s -MethodName Delete -ErrorAction Stop
    if($r.ReturnValue -notin @(0,16)){Fail 'SERVICE_STOP' ('код '+$r.ReturnValue)}
}
function Get-DriverPath($Driver){([string]$Driver.PathName).Trim('"') -replace '^\\(\?\?|\\\?)\\',''}
# Останавливается только драйвер из указанной папки; иначе его файл нельзя заменить.
function Stop-SuiteDriver([string]$Folder){
    $prefix=$Folder.TrimEnd('\')+'\'
    foreach($d in @(Get-CimInstance Win32_SystemDriver -Filter "Name LIKE 'WinDivert%'" -ErrorAction Stop)){
        if(!(Get-DriverPath $d).StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){continue}
        $sc=Join-Path $SuiteSystem 'sc.exe'
        & $sc stop $d.Name | Out-Null
        for($i=0;$i -lt 50;$i++){
            $now=Get-CimInstance Win32_SystemDriver -Filter ("Name='"+$d.Name+"'")
            if(!$now -or $now.State -eq 'Stopped'){break};Start-Sleep -Milliseconds 200
        }
        & $sc delete $d.Name | Out-Null
    }
    # Код завершения sc.exe здесь не ошибка: драйвер мог выгрузиться сам.
    $global:LASTEXITCODE=0
}
function Get-Strategy{try{[string](Get-ItemProperty -LiteralPath $SuiteServiceKey -Name Zapret2NextStrategy -ErrorAction Stop).Zapret2NextStrategy}catch{''}}
function Set-ActiveConfig($P,[byte[]]$Bytes,[string]$Strategy){
    Stop-SuiteService $P
    Write-Atomic $P.Active $Bytes
    Set-ItemProperty -LiteralPath $SuiteServiceKey -Name Zapret2NextStrategy -Value $Strategy -Type String
    Start-SuiteService $P
}

# ---------- Задания ----------
function Get-TaskArguments($P,[string]$Mode){'-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "'+$P.Controller+'" -Mode '+$Mode}
# Имя системной учётной записи зависит от языка Windows («SYSTEM», «СИСТЕМА»), её SID - нет.
function Test-SystemTask($Task){
    if($Task.Principal.UserId -eq 'S-1-5-18'){return $true}
    try{if(([Security.Principal.NTAccount]::new([string]$Task.Principal.UserId)).Translate([Security.Principal.SecurityIdentifier]).Value -eq 'S-1-5-18'){return $true}}catch{}
    try{([xml](Export-ScheduledTask -TaskName $Task.TaskName -TaskPath $Task.TaskPath -ErrorAction Stop)).Task.Principals.Principal.UserId -eq 'S-1-5-18'}catch{$false}
}
function Get-OwnTask($P,$Spec){
    $t=Get-ScheduledTask -TaskName $Spec.Name -TaskPath '\' -ErrorAction SilentlyContinue
    if($t -and @($t.Actions).Count -eq 1 -and $t.Actions[0].Execute -ieq $SuitePowerShell -and $t.Actions[0].Arguments -ieq (Get-TaskArguments $P $Spec.Mode) -and (Test-SystemTask $t)){$t}
}
function Get-BrokenTasks($P){foreach($x in $SuiteTasks){$t=Get-OwnTask $P $x;if(!$t -or !$t.Settings.Enabled){$x}}}
function Register-SuiteTasks($P,$Tasks=$SuiteTasks){
    foreach($x in $Tasks){
        $action=New-ScheduledTaskAction -Execute $SuitePowerShell -Argument (Get-TaskArguments $P $x.Mode) -WorkingDirectory $SuiteSystem
        $principal=New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
        $settings=New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        $boot=New-ScheduledTaskTrigger -AtStartup;$boot.Delay=$x.Delay
        $repeat=New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes($x.Minutes) -RepetitionInterval (New-TimeSpan -Minutes $x.Minutes)
        $triggers=@($boot,$repeat)
        if($x.OnNetwork){
            # Событие 10000: Windows подключилась к сети. Реагируем сразу, не ждём 15 минут.
            try{
                $class=Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler -ErrorAction Stop
                $e=New-CimInstance -CimClass $class -ClientOnly
                $e.Enabled=$true;$e.Delay='PT15S'
                $e.Subscription='<QueryList><Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"><Select Path="Microsoft-Windows-NetworkProfile/Operational">*[System[EventID=10000]]</Select></Query></QueryList>'
                $triggers+=@($e)
            }catch{Say 'Запуск по смене сети недоступен; останется проверка каждые 15 минут'}
        }
        $null=Register-ScheduledTask -TaskName $x.Name -TaskPath '\' -Action $action -Principal $principal -Settings $settings -Trigger $triggers -Description 'Zapret2 Adaptive Suite' -Force -ErrorAction Stop
        if(!(Get-OwnTask $P $x)){Fail 'INSTALL_DAMAGED' $x.Name}
    }
}
function Set-SuiteTasks([bool]$Enabled){
    foreach($x in $SuiteTasks){
        if(!(Get-ScheduledTask -TaskName $x.Name -TaskPath '\' -ErrorAction SilentlyContinue)){continue}
        if($Enabled){$null=Enable-ScheduledTask -TaskName $x.Name -TaskPath '\'}
        else{
            $null=Disable-ScheduledTask -TaskName $x.Name -TaskPath '\'
            # Задание, которое само ставит обновление, не должно остановить себя.
            if($x.Name -eq $env:ZAPRET2_SUITE_TASK){continue}
            Stop-ScheduledTask -TaskName $x.Name -TaskPath '\' -ErrorAction SilentlyContinue}
    }
}
function Remove-SuiteTasks{
    Set-SuiteTasks $false
    foreach($x in $SuiteTasks){Unregister-ScheduledTask -TaskName $x.Name -TaskPath '\' -Confirm:$false -ErrorAction SilentlyContinue}
}

# ---------- Сеть ----------
# Ключ строится только по сетям с выходом в интернет: включение WSL, Hyper-V
# или изменение метрики не считается сменой сети.
function Get-NetworkKeyFrom($Routes,$Profiles,$Dns){
    $idx=@($Routes|Select-Object -ExpandProperty InterfaceIndex|Sort-Object -Unique)
    $rows=@($Profiles|Where-Object {$idx -contains $_.InterfaceIndex}|ForEach-Object {'P:'+$_.Name})
    $rows+=@($Routes|ForEach-Object {'R:'+$_.NextHop})
    $rows+=@($Dns|Where-Object {$idx -contains $_.InterfaceIndex}|ForEach-Object {$_.ServerAddresses}|Where-Object {$_ -and $_ -notmatch '^fe80:|^fec0:'}|ForEach-Object {'D:'+$_})
    Get-TextHash (@(Get-Ordinal @($rows|Select-Object -Unique)) -join '|')
}
function Get-NetworkKey{
    $routes=@(foreach($d in @('0.0.0.0/0','::/0')){Get-NetRoute -DestinationPrefix $d -ErrorAction SilentlyContinue})
    if(!$routes.Count){return $null}
    Get-NetworkKeyFrom $routes @(Get-NetConnectionProfile -ErrorAction SilentlyContinue) @(Get-DnsClientServerAddress -ErrorAction SilentlyContinue)
}

# ---------- Проверка сайтов ----------
function Get-Targets($P){
    $json=[IO.File]::ReadAllText((Join-Path $P.Bundle 'utils\compatibility-targets.json'))|ConvertFrom-Json
    $t=@($json|ForEach-Object {
        $u=[Uri]$_.url
        if($u.Scheme -ne 'https' -or $u.UserInfo -or $u.Query -or $u.Fragment -or $_.name -notmatch '^[A-Za-z0-9]+$'){Fail 'PACKAGE_DAMAGED' 'compatibility-targets.json'}
        [pscustomobject]@{Name=$_.name;Url=$u.AbsoluteUri;Mandatory=[bool]$_.mandatory;Control=$false;Strict=($_.name -in @('DiscordMain','YouTubeWeb'))}
    })
    $t+@([pscustomobject]@{Name='Microsoft';Url='https://www.microsoft.com/';Mandatory=$false;Control=$true;Strict=$true},[pscustomobject]@{Name='Example';Url='https://example.com/';Mandatory=$false;Control=$true;Strict=$true})
}
function Convert-Probe($Target,[int]$Code,[string]$Text){
    $v=@(0,0,0,0);$http=0;$valid=$false
    if($Text.Trim() -match '^(\d{3}) (\d+(?:\.\d+)?) (\d+(?:\.\d+)?) (\d+(?:\.\d+)?) (\d+(?:\.\d+)?)$'){
        $http=[int]$Matches[1];$v=@(2..5|ForEach-Object {[int]([double]::Parse($Matches[$_],[Globalization.CultureInfo]::InvariantCulture)*1000)});$valid=$true
    }
    $limit=if($Target.Strict){400}else{500}
    $ok=$valid -and $Code -eq 0 -and $http -ge 200 -and $http -lt $limit -and $http -notin @(407,451)
    $status=if($ok){'OK'}elseif($Code -eq 6){'DNS_ERROR'}elseif($Code -eq 7){'CONNECT_ERROR'}elseif($Code -eq 28){'TIMEOUT'}elseif($Code -in @(35,56)){'TLS_ERROR'}elseif($Code -eq 60){'CERTIFICATE_ERROR'}elseif(!$valid){'INVALID_OUTPUT'}elseif($Code -eq 0){'HTTP_REJECTED'}else{'FAILED'}
    [pscustomobject]@{Name=$Target.Name;OK=$ok;Http=$http;Exit=$Code;Status=$status;DnsMs=$v[0];TcpMs=$v[1];TlsMs=$v[2];Ms=$v[3]}
}
function Invoke-Probes($Targets){
    $jobs=@()
    try{
        foreach($t in $Targets){
            $si=New-Object Diagnostics.ProcessStartInfo
            $si.FileName=$SuiteCurl
            $si.Arguments='-q --noproxy "*" --silent --head --http1.1 --connect-timeout 3 --max-time 6 --output NUL --write-out "%{http_code} %{time_namelookup} %{time_connect} %{time_appconnect} %{time_total}" "'+$t.Url+'"'
            $si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardOutput=$true
            $p=[Diagnostics.Process]::Start($si)
            $jobs+=@([pscustomobject]@{Target=$t;Process=$p;Out=$p.StandardOutput.ReadToEndAsync()})
        }
        $clock=[Diagnostics.Stopwatch]::StartNew()
        foreach($j in $jobs){
            $left=[int][Math]::Max(0,10000-$clock.ElapsedMilliseconds)
            if($j.Process.WaitForExit($left) -and $j.Out.Wait(500)){Convert-Probe $j.Target $j.Process.ExitCode $j.Out.Result}
            else{Convert-Probe $j.Target 28 ''}
        }
    }finally{foreach($j in $jobs){try{if(!$j.Process.HasExited){$j.Process.Kill()}}catch{};$j.Process.Dispose()}}
}

# Часть блокировок пропускает первые 16-20 КБ и замораживает соединение: сайт «отвечает»,
# но не открывается. Поэтому для главных страниц дочитываем до 64 КБ.
function Test-Transfer($Targets){
    $jobs=@();$goal=65536
    try{
        foreach($t in $Targets){
            $si=New-Object Diagnostics.ProcessStartInfo
            $si.FileName=$SuiteCurl;$si.Arguments='-q --noproxy "*" --silent --http1.1 --connect-timeout 3 --max-time 8 --output - "'+$t.Url+'"'
            $si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardOutput=$true
            $jobs+=@([pscustomobject]@{Name=$t.Name;Process=[Diagnostics.Process]::Start($si)})
        }
        $clock=[Diagnostics.Stopwatch]::StartNew();$buffer=New-Object byte[] 16384
        foreach($j in $jobs){
            $total=0;$ended=$false;$stream=$j.Process.StandardOutput.BaseStream
            while($total -lt $goal){
                $read=$stream.ReadAsync($buffer,0,$buffer.Length)
                if(!$read.Wait([int][Math]::Max(1,9000-$clock.ElapsedMilliseconds))){break}
                if(!$read.Result){$ended=$true;break};$total+=$read.Result
            }
            # Короткая страница - не обрыв, если curl сам завершился без ошибки.
            $ok=$total -ge $goal -or ($ended -and $j.Process.WaitForExit(1000) -and $j.Process.ExitCode -eq 0)
            [pscustomobject]@{Name=$j.Name;OK=$ok;Bytes=$total}
        }
    }finally{foreach($j in $jobs){try{if(!$j.Process.HasExited){$j.Process.Kill()}}catch{};$j.Process.Dispose()}}
}
function Measure-Targets($Targets){
    $rows=@(Invoke-Probes $Targets)
    $deep=@($Targets|Where-Object {$t=$_;$t.Strict -and !$t.Control -and @($rows|Where-Object {$_.Name -eq $t.Name -and $_.OK}).Count})
    if($deep.Count){foreach($x in @(Test-Transfer $deep)){if(!$x.OK){$r=@($rows|Where-Object Name -eq $x.Name)[0];$r.OK=$false;$r.Status='STALLED'}}}
    $rows
}

# ---------- Обновления ----------
function ConvertTo-Version([string]$Text){if($Text -match '(\d+)\.(\d+)(?:\.(\d+))?'){[version]::new([int]$Matches[1],[int]$Matches[2],[int]('0'+$Matches[3]))}else{[version]'0.0.0'}}
# Последний выпуск на GitHub или $null. Хеш берётся из того же ответа GitHub по HTTPS.
function Read-Release($Json,[string]$Prefix=('https://github.com/'+$SuiteRepository+'/releases/download/')){
    if(!$Json -or $Json.draft -or $Json.prerelease -or [string]$Json.tag_name -notmatch '^v?\d+\.\d+\.\d+$'){return $null}
    $a=@($Json.assets|Where-Object {$_.name -like 'Zapret2_Adaptive_Suite*.zip' -and ([string]$_.browser_download_url).StartsWith($Prefix,[StringComparison]::Ordinal) -and $_.digest -match '^sha256:[0-9a-f]{64}$'})
    if($a.Count -ne 1 -or $a[0].size -gt 100MB){return $null}
    [pscustomobject]@{Version=(ConvertTo-Version $Json.tag_name).ToString();Url=$a[0].browser_download_url;Hash=$a[0].digest.Substring(7).ToUpperInvariant()}
}
function Enable-Tls{[Net.ServicePointManager]::SecurityProtocol=[Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12}
function Get-Release([string]$Feed){
    if($Feed){return (Read-Release (Read-Json $Feed) 'file:///')}
    Enable-Tls
    try{$j=Invoke-RestMethod -UseBasicParsing -TimeoutSec 20 -Uri ('https://api.github.com/repos/'+$SuiteRepository+'/releases/latest') -Headers @{'User-Agent'='Zapret2AdaptiveSuite'}}
    catch{if($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404){return $null};Fail 'UPDATE_NET' $_.Exception.Message}
    Read-Release $j
}

# ---------- Оценка (чистые функции, покрыты тестами) ----------
function Get-Names($Rows){@($Rows|Where-Object {$_}|Select-Object -ExpandProperty Name)}
function Test-Contains($Have,$Need){foreach($n in @($Need)){if($n -and @($Have) -notcontains $n){return $false}};$true}
function Get-Score([string]$Name,$Rows,$Targets){
    $good=@(Get-Names @($Rows|Where-Object OK))
    $must=@(Get-Names @($Targets|Where-Object Mandatory))
    $goal=@(Get-Names @($Targets|Where-Object {!$_.Control}))
    $mg=@($must|Where-Object {$good -contains $_})
    $avg=if($good.Count){[int](@($Rows|Where-Object OK)|Measure-Object Ms -Average).Average}else{999999}
    [pscustomobject]@{
        Name=$Name;Passed=$good.Count;Total=@($Rows).Count;Good=$good;AverageMs=$avg
        MandatoryGood=$mg;MandatoryTotal=$must.Count
        Online=($good.Count -gt 0)
        Healthy=($mg.Count -eq $must.Count);Full=(Test-Contains $good $goal)
        Checks=@($Rows)
    }
}
# 1 - A лучше, -1 - хуже, 0 - равны. Скорость не повод рвать соединения.
function Compare-Score($A,$B){
    foreach($p in @(@([int]$A.Online,[int]$B.Online),@(@($A.MandatoryGood).Count,@($B.MandatoryGood).Count),@([int]$A.Passed,[int]$B.Passed))){
        if($p[0] -gt $p[1]){return 1};if($p[0] -lt $p[1]){return -1}
    }
    0
}
# Кандидаты, которые действительно лучше текущей стратегии, лучшие первыми.
function Select-Candidates($Scores,$Original){
    @($Scores|Where-Object {$_ -and $_.Online -and $_.Name -ne $Original.Name -and (Compare-Score $_ $Original) -gt 0}|
        Sort-Object @{Expression={@($_.MandatoryGood).Count};Descending=$true},@{Expression='Passed';Descending=$true},@{Expression='AverageMs';Descending=$false})
}
# Сайты, для которых DNS не ответил ни разу: сменой стратегии это не лечится.
function Get-DnsBlocked($Scores){
    $sets=@($Scores|Where-Object {$_});if($sets.Count -lt 2){return}
    foreach($n in @(Get-Names $sets[0].Checks)){
        if(!@($sets|Where-Object {@($_.Checks|Where-Object {$_.Name -eq $n -and $_.Status -eq 'DNS_ERROR'}).Count -eq 0}).Count){$n}
    }
}
# Что делать: Keep - ничего, Recheck - подождать, Recall - вернуть стратегию,
# которая уже работала в этой сети, Scan - подбирать заново.
function Get-Decision($Entry,$Score,[string]$Current,[string[]]$Known,[datetime]$Now){
    if(!$Score.Online){return 'Offline'}
    if(!$Entry){if($Score.Healthy){return 'Keep'};return 'Scan'}
    $age=if($Entry.LastScanUtc){($Now-(ConvertTo-Utc $Entry.LastScanUtc)).TotalHours}else{[double]::MaxValue}
    if($age -lt 0){$age=[double]::MaxValue}
    $streak=[Math]::Min([int]$Entry.Streak,8)
    if(Test-Contains $Score.Good $Entry.Required){
        if($Score.Full){return 'Keep'}
        # Работает не всё: ищем лучшее, но всё реже (1, 2, 4, 7 дней).
        if($Score.Healthy){$wait=[Math]::Min(24*[Math]::Pow(2,$streak),168)}else{$wait=[Math]::Min([Math]::Pow(2,$streak),24)}
        if($age -ge $wait){return 'Scan'};return 'Keep'
    }
    if($Entry.Profile -and $Entry.Profile -ne $Current -and $Known -contains $Entry.Profile){return 'Recall'}
    if([int]$Entry.Failures -lt 1){return 'Recheck'}
    if($age -ge [Math]::Min([Math]::Pow(2,$streak),24)){return 'Scan'}
    'Recheck'
}
function ConvertTo-Utc($Value){
    if($Value -is [datetime]){return $Value.ToUniversalTime()}
    [datetime]::Parse([string]$Value,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
}
function Read-State([string]$Path){
    $s=Read-JsonOrNull $Path
    if($s -and $s.Schema -eq 3){return ,@($s.Networks|Where-Object {$_ -and $_.Key})}
    ,@()
}
function Update-State($Networks,$Entry){
    $now=[DateTime]::UtcNow.ToString('o');$Entry.SeenUtc=$now
    ,@(@($Entry)+@($Networks|Where-Object {$_ -and $_.Key -ne $Entry.Key})|Select-Object -First 30)
}
function New-Entry([string]$Key){[pscustomobject]@{Key=$Key;Profile='';Required=@();Passed=0;Failures=0;Streak=0;LastScanUtc=[DateTime]::UtcNow.ToString('o');SeenUtc=''}}

# ---------- Сборка стратегий ----------
function Get-ProfileNames($P){
    Get-Ordinal @(Get-ChildItem -LiteralPath (Join-Path $P.Bundle 'presets') -File -Filter '*.txt.in'|ForEach-Object {$_.Name -replace '\.txt\.in$',''}|
        Where-Object {$_ -match '^[A-Za-z0-9 _-]+$' -and $_ -notin @('_base','_profiles','NEXT AGGRESSIVE','VOICE')})
}
# Изменился режим игр, голоса, портов или набор стратегий - профили пересобираются сами.
function Get-SettingsKey($P){
    $utils=Join-Path $P.Bundle 'utils'
    $files=@(Get-ChildItem -LiteralPath $utils -File|Where-Object {$_.Extension -in @('.mode','.ports')}|Select-Object -ExpandProperty FullName)
    $files+=@(Get-TreeFiles (Join-Path $P.Bundle 'presets'))
    $fakes=Join-Path $P.Bundle 'lists\fakes';if([IO.Directory]::Exists($fakes)){$files+=@(Get-TreeFiles $fakes)}
    $files+=@((Join-Path $utils 'render-config.ps1'),$P.Exe)
    $ipset=Join-Path $P.Bundle 'lists\ipset-all.txt'
    $has=[IO.File]::Exists($ipset) -and ([IO.FileInfo]$ipset).Length -gt 0
    Get-TextHash ($SuiteVersion+'|'+$P.Bundle+'|'+$has+'|'+((@(Get-Ordinal $files)|ForEach-Object {$_+'='+(Get-Sha $_)}) -join '|'))
}
function Test-DryRun($P,[string]$Config){
    for($try=1;$try -le 3;$try++){
        $si=New-Object Diagnostics.ProcessStartInfo
        $si.FileName=$P.Exe;$si.Arguments='@"'+$Config+'"';$si.WorkingDirectory=Split-Path -Parent $P.Exe
        $si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
        $x=[Diagnostics.Process]::Start($si)
        try{
            $out=$x.StandardOutput.ReadToEndAsync();$err=$x.StandardError.ReadToEndAsync()
            if(!$x.WaitForExit(30000)){$x.Kill();return 'таймаут'}
            $null=$out.Wait(2000);$null=$err.Wait(2000)
            if($x.ExitCode -eq 0 -and $out.Result -match '(?m)^command line parameters verified\s*$'){return ''}
            # 0xC0000142: временный сбой загрузки DLL в Windows, остальное повторять незачем.
            if($x.ExitCode -ne -1073741502){return ('код '+$x.ExitCode+' '+($err.Result.Trim() -split '\r?\n')[-1])}
        }finally{$x.Dispose()}
        Start-Sleep -Milliseconds 300
    }
    'сбой загрузки DLL'
}
# -Strict (полный тест): любая отвергнутая стратегия - ошибка. В обычной работе
# она пропускается, остальные продолжают работать.
function Build-Profiles($P,[switch]$Strict,[scriptblock]$OnProgress){
    $key=Get-SettingsKey $P
    $mode=Join-Path $P.Bundle 'utils\ipset_filter.mode'
    $ipset=if([IO.File]::Exists($mode) -and [IO.File]::ReadAllText($mode).Trim() -eq 'none'){'none'}else{'loaded'}
    $next=$P.Profiles+'.new';Remove-Tree $next;[void][IO.Directory]::CreateDirectory($next)
    $names=@(Get-ProfileNames $P);$rows=@();$i=0
    $log=$env:ZAPRET_LOG_DISABLED;$env:ZAPRET_LOG_DISABLED='1'
    try{
        foreach($name in $names){
            $i++;if($OnProgress){& $OnProgress $i $names.Count $name}
            $file='{0:D2}.txt' -f $i;$out=Join-Path $next $file;$dry=$out+'.dry'
            try{
                & (Join-Path $P.Bundle 'utils\render-config.ps1') -Preset $name -Output $out -ValidationOutput $dry -IPSetMode $ipset|Out-Null
                $why=Test-DryRun $P $dry
            }catch{$why=$_.Exception.Message}
            if([IO.File]::Exists($dry)){[IO.File]::Delete($dry)}
            if($why){
                if([IO.File]::Exists($out)){[IO.File]::Delete($out)}
                if($Strict){Fail 'PROFILES' ($name+': '+$why)}
                Say ('Стратегия пропущена: '+$name+' ('+$why+')');continue
            }
            $rows+=@([pscustomobject]@{Name=$name;File=$file;Hash=(Get-Sha $out)})
        }
    }finally{$env:ZAPRET_LOG_DISABLED=$log}
    if(!@($rows|Where-Object Name -eq $SuiteDefaultProfile).Count){Fail 'PROFILES' $SuiteDefaultProfile}
    Remove-Tree $P.Profiles;[IO.Directory]::Move($next,$P.Profiles)
    $m=[pscustomobject]@{Schema=3;Version=$SuiteVersion;Settings=$key;EngineHash=(Get-Sha $P.Exe);CreatedUtc=[DateTime]::UtcNow.ToString('o');Profiles=$rows}
    Write-Json $P.Manifest $m
    $m
}
function Get-Profiles($P,[scriptblock]$OnProgress){
    $m=Read-JsonOrNull $P.Manifest
    if($m -and $m.Schema -eq 3 -and $m.Settings -eq (Get-SettingsKey $P) -and @($m.Profiles).Count){
        $ok=$true
        foreach($x in $m.Profiles){$f=Join-Path $P.Profiles $x.File;if(![IO.File]::Exists($f) -or (Get-Sha $f) -ne $x.Hash){$ok=$false;break}}
        if($ok){return $m}
    }
    Build-Profiles $P -OnProgress $OnProgress
}
