param([ValidateSet('Install','Check','Test','Force','Remove','Menu','Reports')][string]$Mode='Install')
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.Encoding]::UTF8
$source=$PSScriptRoot
$root=Join-Path $env:ProgramFiles 'Zapret2AdaptiveSuite'
$adaptive=Join-Path $root 'Adaptive'
$bundle=Join-Path $root 'Zapret2'
$exe=Join-Path $bundle 'bin\winws2.exe'
$active=Join-Path $bundle 'runtime\service.txt'
$image='"'+$exe+'" @"'+$active+'"'
$receiptPath=Join-Path $root 'InstallReceipt.json'
$userRoot=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Zapret2AdaptiveSuite'
$userPackage=Join-Path $userRoot 'Package'
$psExe=Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$controller=Join-Path $adaptive 'Controller.ps1'
$taskNames=@('Zapret2Suite-AutoProfile','Zapret2Suite-Recovery')
$gate=$null;$held=$false;$bundleGate=$null;$bundleHeld=$false;$createdRoot=$false;$createdService=$false;$createdTasks=@();$createdLinks=@();$receipt=$null
function Say($message){Write-Output ('['+(Get-Date -Format 'HH:mm:ss')+'] '+$message)}
function Hash($p){(Get-FileHash -LiteralPath $p -Algorithm SHA256 -ErrorAction Stop).Hash}
function NoLink($p){$i=Get-Item -LiteralPath $p -Force -ErrorAction Stop;if($i.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "Reparse point not allowed: $p"}}
function TreeFiles($p){NoLink $p;foreach($i in Get-ChildItem -LiteralPath $p -Force -ErrorAction Stop){if($i.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "Linked item: $($i.FullName)"};if($i.PSIsContainer){TreeFiles $i.FullName}else{$i.FullName}}}
function ParseScript($p){$tok=$null;$err=$null;[void][System.Management.Automation.Language.Parser]::ParseFile($p,[ref]$tok,[ref]$err);if(@($err).Count){throw ('PowerShell syntax error: '+$p+' '+$err[0].Message)}}
function ReadJson($p){NoLink $p;Get-Content -LiteralPath $p -Raw -Encoding UTF8|ConvertFrom-Json}
function SaveReceipt($status){
    $receipt.Status=$status;$receipt.UpdatedUtc=[DateTime]::UtcNow.ToString('o')
    $temp=Join-Path $root ('receipt-'+[guid]::NewGuid().ToString('N')+'.tmp')
    [IO.File]::WriteAllText($temp,($receipt|ConvertTo-Json -Depth 6),[Text.UTF8Encoding]::new($false))
    try{if(Test-Path -LiteralPath $receiptPath){NoLink $receiptPath;[IO.File]::Replace($temp,$receiptPath,[NullString]::Value)}else{[IO.File]::Move($temp,$receiptPath)}}finally{if([IO.File]::Exists($temp)){[IO.File]::Delete($temp)}}
}
function ValidateRelative([string]$rel){
    if([string]::IsNullOrWhiteSpace($rel) -or [IO.Path]::IsPathRooted($rel) -or $rel -match '[:/]' -or @($rel.Split('\')|Where-Object {$_ -in @('','.','..')}).Count){throw 'Unsafe manifest path'}
    $rel
}
function VerifyPackage([string]$dir){
    NoLink $dir;$mf=ReadJson (Join-Path $dir 'PackageManifest.json')
    if($mf.Schema -ne 1 -or $mf.Product -ne 'Zapret2AdaptiveSuite' -or @($mf.Files).Count -lt 100 -or @($mf.Files).Count -gt 1000){throw 'Package manifest invalid'}
    $seen=@{}
    foreach($f in $mf.Files){$rel=ValidateRelative $f.Path;if($seen.ContainsKey($rel) -or $f.Hash -notmatch '^[A-Fa-f0-9]{64}$'){throw 'Duplicate or invalid hash'};$seen[$rel]=$true;$p=Join-Path $dir $rel;NoLink $p;if(!(Test-Path -LiteralPath $p -PathType Leaf) -or (Hash $p) -ne $f.Hash){throw "Package hash mismatch: $rel"}}
    $actual=@(TreeFiles $dir|ForEach-Object {$_.Substring($dir.Length+1)}|Where-Object {$_ -ne 'PackageManifest.json'})
    if($actual.Count -ne $seen.Count -or @($actual|Where-Object {!$seen.ContainsKey($_)}).Count){throw 'Unexpected package files'}
    foreach($f in @('Install.ps1','Launcher.exe','Adaptive\Prepare.ps1','Adaptive\Controller.ps1','Zapret2\bin\winws2.exe','Zapret2\bin\WinDivert64.sys','Zapret2\service.bat')){if(!$seen.ContainsKey($f)){throw "Required file missing: $f"}}
    foreach($f in @('Install.ps1','Adaptive\Prepare.ps1','Adaptive\Controller.ps1')){ParseScript (Join-Path $dir $f)}
    $mf
}
function CreateProtected([string]$path){
    if(Test-Path -LiteralPath $path){throw "Directory exists: $path"}
    NoLink (Split-Path -Parent $path)
    $acl=New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true,$false)
    $admins=[Security.Principal.SecurityIdentifier]::new('S-1-5-32-544');$system=[Security.Principal.SecurityIdentifier]::new('S-1-5-18');$users=[Security.Principal.SecurityIdentifier]::new('S-1-5-32-545')
    $acl.SetOwner($admins)
    foreach($sid in @($admins,$system)){$acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))}
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($users,'ReadAndExecute','ContainerInherit,ObjectInherit','None','Allow'))
    [void][IO.Directory]::CreateDirectory($path,$acl)
    AssertProtected $path
}
function AssertProtected($path){
    NoLink $path;$acl=Get-Acl -LiteralPath $path
    if(!$acl.AreAccessRulesProtected -or $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne 'S-1-5-32-544'){throw 'Protected root ACL invalid'}
    $mask=[Security.AccessControl.FileSystemRights]::Write -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
    foreach($r in $acl.Access){if($r.AccessControlType -eq 'Allow' -and ($r.FileSystemRights -band $mask) -and $r.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -notin @('S-1-5-18','S-1-5-32-544')){throw 'Unsafe ACL'}}
}
function CopyPackage($dir,$to,$mf){
    foreach($f in $mf.Files){$rel=ValidateRelative $f.Path;$p=Join-Path $to $rel;$parent=Split-Path -Parent $p;[void][IO.Directory]::CreateDirectory($parent);[IO.File]::Copy((Join-Path $dir $rel),$p,$false);if((Hash $p) -ne $f.Hash){throw "Copy hash mismatch: $rel"}}
    [IO.File]::Copy((Join-Path $dir 'PackageManifest.json'),(Join-Path $to 'PackageManifest.json'),$false)
    if((Hash (Join-Path $dir 'PackageManifest.json')) -ne (Hash (Join-Path $to 'PackageManifest.json'))){throw 'Manifest copy mismatch'}
    $null=VerifyPackage $to
}
function InvokeChild($script,$arg,[int]$timeout=300){
    $psi=New-Object Diagnostics.ProcessStartInfo;$psi.FileName=$psExe;$psi.Arguments='-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "'+$script+'" '+$arg
    $psi.WorkingDirectory=Split-Path -Parent $script;$psi.UseShellExecute=$false;$psi.CreateNoWindow=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
    $proc=[Diagnostics.Process]::Start($psi)
    try{$out=$proc.StandardOutput.ReadToEndAsync();$err=$proc.StandardError.ReadToEndAsync();if(!$proc.WaitForExit($timeout*1000)){if($arg -ne '-Mode Force'){try{$proc.Kill();[void]$proc.WaitForExit(3000)}catch{}};throw "Child timed out; inspect active transaction before retry: $script"};if(!$out.Wait(2000) -or !$err.Wait(2000)){throw 'Child output unavailable'};if($out.Result){Write-Output $out.Result.TrimEnd()};if($proc.ExitCode -ne 0){throw ('Child exit '+$proc.ExitCode+': '+$err.Result.Trim())}}
    finally{$proc.Dispose()}
}
function PrepareAt($where){
    $a=Join-Path $where 'Adaptive';$z=Join-Path $where 'Zapret2'
    foreach($p in @((Join-Path $a 'Profiles'),(Join-Path $a 'Reports'),(Join-Path $z 'runtime'))){[void][IO.Directory]::CreateDirectory($p)}
    $lock=Join-Path $z 'runtime\engine-operation.lock';if(!(Test-Path -LiteralPath $lock)){[IO.File]::WriteAllBytes($lock,[byte[]]@())}
    InvokeChild (Join-Path $a 'Prepare.ps1') '' 300
    InvokeChild (Join-Path $a 'Controller.ps1') '-Mode PackageTest' 90
    $m=ReadJson (Join-Path $a 'Manifest.json')
    if(@($m.Profiles).Count -ne 24 -or (Hash (Join-Path $a 'Manifest.json')) -ne (Get-Content -LiteralPath (Join-Path $a 'Manifest.sha256') -Raw).Trim()){throw 'Generated profile manifest invalid'}
}
function TaskArgs($modeName){'-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "'+$controller+'" -Mode '+$modeName}
function OwnedTask($name){
    $t=Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
    if(!$t){return $null}
    $kind=if($name -eq $taskNames[0]){'Run'}else{'Recover'}
    if(@($t.Actions).Count -ne 1 -or $t.Actions[0].Execute -ne $psExe -or $t.Actions[0].Arguments -ne (TaskArgs $kind) -or $t.Principal.UserId -notin @('SYSTEM','NT AUTHORITY\SYSTEM','S-1-5-18')){throw "Task ownership mismatch: $name"}
    $t
}
function ServiceSnapshot{Get-CimInstance Win32_Service -Filter "Name='winws2'" -ErrorAction Stop}
function OwnedService{
    $s=ServiceSnapshot
    if($s -and ($s.PathName -ne $image -or $s.StartName -ne 'LocalSystem')){throw 'A different winws2 service is installed'}
    $s
}
function VerifyInstalled{
    AssertProtected $root
    $r=ReadJson $receiptPath
    if($r.Product -ne 'Zapret2AdaptiveSuite' -or $r.Root -ne $root -or $r.Status -ne 'Installed'){throw 'No committed suite installation'}
    $s=OwnedService
    if(!$s -or $s.State -ne 'Running' -or $s.StartMode -ne 'Auto'){throw 'Service is not running automatically'}
    Say ('SERVICE='+$s.State+' / '+$s.StartMode)
    foreach($name in $taskNames){
        $t=OwnedTask $name;if(!$t -or !$t.Settings.Enabled){throw "Task missing or disabled: $name"}
        $x=[xml](Export-ScheduledTask -TaskName $name -TaskPath '\')
        $ns=New-Object Xml.XmlNamespaceManager($x.NameTable);$ns.AddNamespace('t',$x.DocumentElement.NamespaceURI)
        $interval=$x.SelectSingleNode('//t:TimeTrigger/t:Repetition/t:Interval',$ns)
        $duration=$x.SelectSingleNode('//t:TimeTrigger/t:Repetition/t:Duration',$ns)
        $boot=$x.SelectSingleNode('//t:BootTrigger/t:Delay',$ns)
        $minutes=if($name -eq $taskNames[0]){15}else{2};$delay=if($name -eq $taskNames[0]){'PT20S'}else{'PT10S'}
        if(!$interval -or $interval.InnerText -ne ('PT'+$minutes+'M') -or $duration -or !$boot -or $boot.InnerText -ne $delay -or $t.Settings.MultipleInstances -ne 'IgnoreNew'){throw "Task schedule mismatch: $name"}
        Say ($name+' '+$t.State+' interval='+$interval.InnerText)
    }
    Say ('REPORTS='+$adaptive)
}
function AddTask($name,$modeName,$minutes,$delay){
    $action=New-ScheduledTaskAction -Execute $psExe -Argument (TaskArgs $modeName) -WorkingDirectory $adaptive
    $principal=New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $settings=New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $boot=New-ScheduledTaskTrigger -AtStartup;$boot.Delay=$delay
    $repeat=New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes $minutes)
    $null=Register-ScheduledTask -TaskName $name -TaskPath '\' -Action $action -Principal $principal -Settings $settings -Trigger @($boot,$repeat) -Description 'Zapret2 Adaptive Suite: local network health and recovery'
    $script:createdTasks+=@($name)
    $null=OwnedTask $name
}
function LinkSpecs{
    $desk=[Environment]::GetFolderPath('DesktopDirectory')
    $menu=[Environment]::GetFolderPath('Programs')
    $launch=Join-Path $root 'Launcher.exe'
    @([pscustomobject]@{Path=(Join-Path $desk 'Zapret2 - Rescan Network.lnk');Args='--force';Target=$launch;Icon='shell32.dll,14'},[pscustomobject]@{Path=(Join-Path $desk 'Zapret2 - Management and Updates.lnk');Args='--menu';Target=$launch;Icon='shell32.dll,21'},[pscustomobject]@{Path=(Join-Path $desk 'Zapret2 - Diagnostic Reports.lnk');Args='"'+$adaptive+'"';Target=(Join-Path $env:WINDIR 'explorer.exe');Icon='shell32.dll,4'},[pscustomobject]@{Path=(Join-Path $menu 'Zapret2 Adaptive Suite.lnk');Args='';Target=$launch;Icon='shell32.dll,14'})
}
function AddLinks{
    $ws=New-Object -ComObject WScript.Shell
    foreach($x in LinkSpecs){if(Test-Path -LiteralPath $x.Path){throw "Shortcut already exists: $($x.Path)"}}
    foreach($x in LinkSpecs){
        $l=$ws.CreateShortcut($x.Path);$l.TargetPath=$x.Target;$l.Arguments=$x.Args;$l.WorkingDirectory=$root;$l.IconLocation=(Join-Path $env:WINDIR ('System32\'+$x.Icon));$l.Description='Zapret2 Adaptive Suite';$l.Save();$script:createdLinks+=@($x.Path)
        $v=$ws.CreateShortcut($x.Path);if($v.TargetPath -ne $x.Target -or $v.Arguments -ne $x.Args){throw 'Shortcut verification failed'}
    }
}
function RemoveOwnedLinks{
    $ws=New-Object -ComObject WScript.Shell
    foreach($x in LinkSpecs){if(Test-Path -LiteralPath $x.Path){$l=$ws.CreateShortcut($x.Path);if($l.TargetPath -eq $x.Target -and $l.Arguments -eq $x.Args -and $l.Description -eq 'Zapret2 Adaptive Suite'){Remove-Item -LiteralPath $x.Path -Force}else{Say "Unrelated shortcut preserved: $($x.Path)"}}}
}
function RemoveService{
    $s=OwnedService;if(!$s){return}
    $c=Get-Service winws2
    if($c.Status -ne 'Stopped'){$c.Stop();$c.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(30))}
    $s=OwnedService;$r=Invoke-CimMethod -InputObject $s -MethodName Delete -ErrorAction Stop
    if($r.ReturnValue -ne 0){throw ('Service deletion failed: '+$r.ReturnValue)}
    $c.Dispose()
    for($i=0;$i -lt 20 -and (ServiceSnapshot);$i++){Start-Sleep -Milliseconds 250}
    if(ServiceSnapshot){throw 'Service removal not verified'}
}
function LockBundle{
    $h=[Security.Cryptography.SHA256]::Create();try{$key=[BitConverter]::ToString($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($bundle.ToUpperInvariant()))).Replace('-','')}finally{$h.Dispose()}
    $script:bundleGate=[Threading.Mutex]::new($false,'Global\Zapret2Next-Bundle-'+$key)
    try{$script:bundleHeld=$bundleGate.WaitOne(0)}catch [Threading.AbandonedMutexException]{$script:bundleHeld=$true}
    if(!$bundleHeld){throw 'Adaptive scan or vendor operation is active. No changes made.'}
}
try{
    if(![Environment]::Is64BitProcess -or $PSVersionTable.PSVersion.Major -ne 5 -or [Environment]::OSVersion.Version.Build -lt 19041){throw 'Windows 10/11 x64 and Windows PowerShell 5.1 required'}
    $id=[Security.Principal.WindowsIdentity]::GetCurrent();if(!([Security.Principal.WindowsPrincipal]::new($id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))){throw 'Administrative consent required'}
    if($id.User.Value -eq 'S-1-5-18'){throw 'Run the visible installer from your own Windows account, not SYSTEM'}
    $computer=Get-CimInstance Win32_ComputerSystem
    if($computer.PartOfDomain){throw 'Domain-joined device: installation not permitted by this package'}
    if($Mode -in @('Install','Remove') -and (!$computer.UserName -or $computer.UserName -ine $id.Name)){throw 'Use the logged-on Windows account and its normal UAC consent; alternate administrator profile is not supported'}
    if($Mode -eq 'Install' -and ([IO.Path]::GetPathRoot($root) -ne 'C:\' -or [IO.Path]::GetPathRoot($userRoot) -ne 'C:\')){throw 'This release requires the Windows and user directories on C:'}
    if($Mode -eq 'Check'){
        if(Test-Path -LiteralPath $receiptPath){VerifyInstalled}else{$mf=VerifyPackage $source;Say ('PACKAGE_FILES='+@($mf.Files).Count);if(ServiceSnapshot){Say 'Existing service detected; fresh install will not overwrite it'}}
        Say 'RESULT=CHECK_COMPLETE';exit 0
    }
    if($Mode -eq 'Menu' -or $Mode -eq 'Reports' -or $Mode -eq 'Force'){
        VerifyInstalled
        if($Mode -eq 'Menu'){Start-Process -FilePath (Join-Path $bundle 'service.bat') -WorkingDirectory $bundle;Say 'RESULT=MENU_OPENED'}
        elseif($Mode -eq 'Reports'){Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ArgumentList ('"'+$adaptive+'"');Say 'RESULT=REPORTS_OPENED'}
        else{InvokeChild $controller '-Mode Force' 900;Say 'RESULT=SCAN_COMMAND_COMPLETED; see LatestReport.json'}
        exit 0
    }
    $gate=[Threading.Mutex]::new($false,'Global\Zapret2AdaptiveSuite-Setup')
    try{$held=$gate.WaitOne(0)}catch [Threading.AbandonedMutexException]{$held=$true}
    if(!$held){throw 'Another setup operation is active'}
    if($Mode -eq 'Test'){
        $mf=VerifyPackage $source;$qa=Join-Path $env:ProgramFiles ('Zapret2Suite-QA-'+[guid]::NewGuid().ToString('N'))
        CreateProtected $qa
        try{CopyPackage $source $qa $mf;PrepareAt $qa;Say 'RESULT=PACKAGE_DRY_RUN_PASS; live service and reboot NOT tested'}
        finally{NoLink $qa;if($qa -notlike (Join-Path $env:ProgramFiles 'Zapret2Suite-QA-*')){throw 'QA cleanup guard'};[void]@(TreeFiles $qa);Remove-Item -LiteralPath $qa -Recurse -Force}
        exit 0
    }
    if($Mode -eq 'Remove'){
        AssertProtected $root;$receipt=ReadJson $receiptPath
        if($receipt.Product -ne 'Zapret2AdaptiveSuite' -or $receipt.Root -ne $root -or $receipt.UserSid -ne $id.User.Value){throw 'Installation receipt ownership mismatch'}
        LockBundle
        if(Test-Path -LiteralPath (Join-Path $adaptive 'Recovery.json')){throw 'Recovery is pending; no removal performed'}
        foreach($name in $taskNames){$t=OwnedTask $name;if($t -and $t.State -eq 'Running'){throw 'Scheduled task is still running'}}
        $null=OwnedService
        SaveReceipt 'Removing'
        foreach($name in $taskNames){if(OwnedTask $name){Disable-ScheduledTask -TaskName $name -TaskPath '\'|Out-Null;Unregister-ScheduledTask -TaskName $name -TaskPath '\' -Confirm:$false}}
        RemoveService;RemoveOwnedLinks;SaveReceipt 'Uninstalled'
        Say 'RESULT=UNINSTALLED; files and reports retained; unrelated WinDivert drivers not stopped';exit 0
    }
    if(Test-Path -LiteralPath $root){AssertProtected $root;$r=ReadJson $receiptPath;if($r.Status -eq 'Installed'){VerifyInstalled;Say 'RESULT=ALREADY_INSTALLED';exit 0};throw 'Previous or incomplete suite directory exists; use Remove or archive after reviewing the receipt'}
    $mf=VerifyPackage $source;Say ('PACKAGE_VERIFIED='+@($mf.Files).Count)
    if(ServiceSnapshot){throw 'EXISTING_WINWS2_SERVICE: this installer does not overwrite or migrate an existing independent installation'}
    if(@(Get-CimInstance Win32_Process -Filter "Name='winws2.exe' OR Name='winws.exe'").Count -or @(Get-CimInstance Win32_SystemDriver -Filter "Name LIKE 'WinDivert%'"|Where-Object State -ne 'Stopped').Count){throw 'Another packet engine or WinDivert driver is active'}
    if(@(Get-ScheduledTask|Where-Object {$_.TaskName -like 'Zapret2-AutoProfile*' -or $_.TaskName -like 'Zapret2Suite-*' -or $_.TaskName -like 'Zapret2Next-Telegram-*'}).Count){throw 'Existing Zapret2 scheduled tasks detected'}
    foreach($x in LinkSpecs){if(Test-Path -LiteralPath $x.Path){throw "Existing shortcut: $($x.Path)"}}
    if(Test-Path -LiteralPath $userRoot){NoLink $userRoot;if(!(Test-Path -LiteralPath $userPackage)){throw 'Unexpected existing user directory'};$null=VerifyPackage $userPackage;if((Hash (Join-Path $userPackage 'PackageManifest.json')) -ne (Hash (Join-Path $source 'PackageManifest.json'))){throw 'Different user package exists'}}else{[void][IO.Directory]::CreateDirectory($userPackage);CopyPackage $source $userPackage $mf}
    CreateProtected $root;$createdRoot=$true
    $receipt=[pscustomobject]@{Product='Zapret2AdaptiveSuite';Version='2.4-portable';Root=$root;UserSid=$id.User.Value;UserPackage=$userPackage;Status='Installing';UpdatedUtc=[DateTime]::UtcNow.ToString('o')}
    SaveReceipt 'Installing'
    # Receipt is not a package file; copy/verify the payload before adding generated state.
    foreach($f in $mf.Files){$rel=ValidateRelative $f.Path;$p=Join-Path $root $rel;[void][IO.Directory]::CreateDirectory((Split-Path -Parent $p));[IO.File]::Copy((Join-Path $source $rel),$p,$false);if((Hash $p) -ne $f.Hash){throw "Installed file mismatch: $rel"}}
    [IO.File]::Copy((Join-Path $source 'PackageManifest.json'),(Join-Path $root 'PackageManifest.json'),$false)
    Say 'Preparing and validating 24 profiles at the final installation path'
    PrepareAt $root
    $m=ReadJson (Join-Path $adaptive 'Manifest.json');$profile=@($m.Profiles|Where-Object Name -eq 'general');if($profile.Count -ne 1){throw 'Initial profile unavailable'}
    $config=Join-Path (Join-Path $adaptive 'Profiles') $profile[0].File
    if((Hash $config) -ne $profile[0].Hash){throw 'Initial profile hash mismatch'}
    [IO.File]::Copy($config,$active,$false)
    if(ServiceSnapshot){throw 'Service appeared during preparation'}
    Say 'Registering the background Windows service'
    $null=New-Service -Name winws2 -BinaryPathName $image -DisplayName 'Zapret 2 NEXT (Adaptive Suite)' -Description 'Zapret2 Adaptive Suite service' -StartupType Manual
    $createdService=$true
    Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\winws2' -Name Zapret2NextStrategy -Value 'general' -Type String
    $s=OwnedService;if(!$s){throw 'Service registration not verified'}
    $sc=Get-Service winws2;$sc.Start();$sc.WaitForStatus('Running',[TimeSpan]::FromSeconds(30));$sc.Dispose()
    Start-Sleep -Seconds 3;if((OwnedService).State -ne 'Running'){throw 'Service failed after startup'}
    & "$env:WINDIR\System32\sc.exe" failure winws2 reset= 86400 actions= restart/5000/restart/15000/restart/60000 | Out-Null
    if($LASTEXITCODE -ne 0){throw 'Service recovery configuration failed'}
    Set-Service winws2 -StartupType Automatic
    AddTask $taskNames[1] Recover 2 'PT10S';AddTask $taskNames[0] Run 15 'PT20S'
    AddLinks
    SaveReceipt 'Installed';VerifyInstalled
    Say 'INSTALLATION_VERIFIED; first network scan requested'
    try{Start-ScheduledTask -TaskName $taskNames[0] -TaskPath '\'}catch{Say ('FIRST_SCAN_NOT_STARTED='+$_.Exception.Message);Say 'RESULT=INSTALLED_SCAN_PENDING';exit 0}
    Say 'RESULT=INSTALLED; HTTPS and application availability depend on network; inspect reports'
    exit 0
}catch{
    Say ('ERROR='+$_.Exception.Message)
    if($createdRoot){
        $rollbackErrors=@()
        foreach($name in $createdTasks){try{if(OwnedTask $name){Disable-ScheduledTask -TaskName $name -TaskPath '\'|Out-Null;Unregister-ScheduledTask -TaskName $name -TaskPath '\' -Confirm:$false}}catch{$rollbackErrors+=@($_.Exception.Message)}}
        foreach($p in $createdLinks){try{if(Test-Path -LiteralPath $p){Remove-Item -LiteralPath $p -Force}}catch{$rollbackErrors+=@($_.Exception.Message)}}
        if($createdService){try{RemoveService}catch{$rollbackErrors+=@($_.Exception.Message)}}
        if($receipt){try{SaveReceipt $(if($rollbackErrors.Count){'RollbackPartial'}else{'RolledBack'})}catch{$rollbackErrors+=@($_.Exception.Message)}}
        Say ('ROLLBACK_ERRORS='+$rollbackErrors.Count);foreach($e in $rollbackErrors){Say $e}
    }
    Say 'RESULT=FAILED_OR_BLOCKED';exit 1
}finally{
    if($bundleGate){if($bundleHeld){$bundleGate.ReleaseMutex()};$bundleGate.Dispose()}
    if($gate){if($held){$gate.ReleaseMutex()};$gate.Dispose()}
    Write-Output 'MEGASCRIPT_COMPLETE'
}
