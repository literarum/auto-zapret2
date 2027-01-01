param([ValidateSet('Run','Recover','SelfTest','Audit','Force','PackageTest')][string]$Mode='Run')
$ErrorActionPreference='Stop'
$base=$PSScriptRoot
$root=Join-Path (Split-Path -Parent $base) 'Zapret2'
$manifestPath=Join-Path $base 'Manifest.json'
$active=Join-Path $root 'runtime\service.txt'
$exe=Join-Path $root 'bin\winws2.exe'
$reg='HKLM:\SYSTEM\CurrentControlSet\Services\winws2'
$journal=Join-Path $base 'Recovery.json'
$backup=Join-Path $base 'OriginalConfig.bin'
$statePath=Join-Path $base 'State.json'
$reportPath=Join-Path $base 'LatestReport.json'
$logPath=Join-Path $base 'Controller.log'
$curl='C:\Windows\System32\curl.exe'
$gate=$null;$taken=$false;$fileLock=$null;$transaction=$false
$report=[ordered]@{Version='2.4-portable';MeasurementScope='HTTPS_REACHABILITY_ONLY';StartedUtc=[DateTime]::UtcNow.ToString('o');Mode=$Mode;Result='RUNNING';Stage='PRECHECK';Original=$null;Winner=$null;ProfilesTotal=0;ProfilesCompleted=0;Baseline=$null;WithoutZapret=$null;Results=@();Rollback='NOT_NEEDED'}
function Hash($p){(Get-FileHash -LiteralPath $p -Algorithm SHA256 -ErrorAction Stop).Hash}
function NoLink([string]$p){
    $i=Get-Item -LiteralPath $p -Force -ErrorAction Stop
    if($i.Attributes -band [IO.FileAttributes]::ReparsePoint){throw ('LINKED_PATH:'+ $p)}
}
function BytesAtomic([string]$p,[byte[]]$bytes){
    $parent=Split-Path -Parent $p;NoLink $parent
    $temp=Join-Path $parent ('.adaptive-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try{
        [IO.File]::WriteAllBytes($temp,$bytes)
        if(Test-Path -LiteralPath $p){NoLink $p;[IO.File]::Replace($temp,$p,[NullString]::Value)}else{[IO.File]::Move($temp,$p)}
    }finally{if([IO.File]::Exists($temp)){[IO.File]::Delete($temp)}}
}
function JsonAtomic($p,$obj){BytesAtomic $p ([Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $obj -Depth 12)))}
function ReadJson($p){Get-Content -LiteralPath $p -Raw -Encoding UTF8|ConvertFrom-Json}
function Log([string]$s){
    if((Test-Path -LiteralPath $logPath) -and (Get-Item -LiteralPath $logPath).Length -gt 1048576){[IO.File]::Copy($logPath,$logPath+'.old',$true);[IO.File]::WriteAllText($logPath,'')}
    $line=[DateTime]::UtcNow.ToString('o')+' '+$s
    [IO.File]::AppendAllText($logPath,$line+[Environment]::NewLine,[Text.UTF8Encoding]::new($false))
    Write-Host $line
}
function Publish([string]$stage){$report.Stage=$stage;$report.UpdatedUtc=[DateTime]::UtcNow.ToString('o');JsonAtomic $reportPath $report;Log $stage}
function Key([string]$text){
    $h=[Security.Cryptography.SHA256]::Create()
    try{[BitConverter]::ToString($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))).Replace('-','')}finally{$h.Dispose()}
}
function NetworkKey{
    $profiles=@(Get-NetConnectionProfile -ErrorAction Stop)
    if(!$profiles.Count -or @($profiles|Where-Object NetworkCategory -eq 'DomainAuthenticated').Count){throw 'NO_PERSONAL_NETWORK_OR_DOMAIN_NETWORK'}
    $routes=@(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 -ErrorAction Stop)
    if(!$routes.Count){throw 'NO_IPV4_DEFAULT_ROUTE'}
    $items=@($profiles|Sort-Object InterfaceIndex|ForEach-Object {"P:$($_.InterfaceIndex):$($_.Name):$($_.NetworkCategory)"})
    $items+=@($routes|Sort-Object InterfaceIndex,NextHop,RouteMetric|ForEach-Object {"R:$($_.InterfaceIndex):$($_.NextHop):$($_.RouteMetric)"})
    $indices=[uint32[]]@(@($profiles.InterfaceIndex)+@($routes.InterfaceIndex)|Sort-Object -Unique)
    $dns=@(Get-DnsClientServerAddress -InterfaceIndex $indices -ErrorAction Stop)
    $items+=@(DnsFingerprintRows $dns)
    Key ($items -join '|')
}
function DnsFingerprintRows($rows){
    @($rows|Sort-Object InterfaceIndex,AddressFamily|ForEach-Object {"D:$($_.InterfaceIndex):$($_.AddressFamily):$(@($_.ServerAddresses) -join ',')"})
}
function SameNetwork([string]$key){if((NetworkKey) -ne $key){throw 'NETWORK_CHANGED_DURING_SCAN'}}
function ServiceOwner{
    $s=Get-CimInstance Win32_Service -Filter "Name='winws2'" -ErrorAction Stop
    if(!$s -or $s.PathName -ne ('"'+$exe+'" @"'+$active+'"') -or $s.StartMode -ne 'Auto' -or $s.StartName -ne 'LocalSystem'){throw 'SERVICE_OWNERSHIP_OR_MODE_CHANGED'}
    $engines=@(Get-CimInstance Win32_Process -Filter "Name='winws2.exe' OR Name='winws.exe'" -ErrorAction Stop)
    if(@($engines|Where-Object {$_.ProcessId -ne $s.ProcessId -or $_.ExecutablePath -ne $exe}).Count){throw 'UNOWNED_ENGINE_PROCESS'}
    if($s.State -eq 'Running' -and ($engines.Count -ne 1 -or !$s.ProcessId)){throw 'SERVICE_PROCESS_MISMATCH'}
    $s
}
function StopOwned{
    $s=ServiceOwner
    if($s.State -eq 'Stopped'){return}
    if($s.State -ne 'Running'){throw 'SERVICE_TRANSITION_IN_PROGRESS'}
    $sc=Get-Service -Name winws2
    $sc.Stop();$sc.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(15))
    Start-Sleep -Milliseconds 300
    if((ServiceOwner).State -ne 'Stopped'){throw 'STOP_UNVERIFIED'}
}
function StartOwned{
    if((Hash $exe) -ne $manifest.EngineHash){throw 'ENGINE_CHANGED'}
    $s=ServiceOwner
    if($s.State -eq 'Stopped'){$sc=Get-Service -Name winws2;$sc.Start();$sc.WaitForStatus('Running',[TimeSpan]::FromSeconds(20))}
    elseif($s.State -ne 'Running'){throw 'SERVICE_TRANSITION_IN_PROGRESS'}
    Start-Sleep -Milliseconds 1200
    if((ServiceOwner).State -ne 'Running'){throw 'START_UNVERIFIED'}
}
function AssertInputs{
    foreach($p in @((Split-Path -Parent $root),$root,(Join-Path $root 'bin'),(Join-Path $root 'runtime'),$base,(Join-Path $base 'Profiles'))){NoLink $p}
    foreach($n in @('presets','lua','lists','utils','bin\fake','bin\windivert.filter')){NoLink (Join-Path $root $n)}
    if((Hash $exe) -ne $manifest.EngineHash){throw 'ENGINE_CHANGED_REVALIDATION_REQUIRED'}
    $names=@(Get-ChildItem -LiteralPath (Join-Path $root 'presets') -File -Filter '*.txt.in'|ForEach-Object {$_.Name -replace '\.txt\.in$',''}|Where-Object {$_ -notin @('_base','_profiles','VOICE','NEXT AGGRESSIVE')}|Sort-Object)
    if(($names -join '|') -ne (@($manifest.Profiles.Name|Sort-Object) -join '|')){throw 'PRESET_CATALOGUE_CHANGED_REVALIDATION_REQUIRED'}
    foreach($item in $manifest.Inputs){
        $p=Join-Path $root $item.Relative
        NoLink $p
        # Host and IP lists are data used by the existing service; their ordinary content updates are allowed.
        if($item.Relative -notlike 'lists\*' -and (Hash $p) -ne $item.Hash){throw ('BUNDLE_INPUT_CHANGED:'+ $item.Relative)}
    }
    foreach($item in $manifest.Profiles){
        $p=Join-Path (Join-Path $base 'Profiles') $item.File;NoLink $p
        if((Hash $p) -ne $item.Hash){throw 'PROFILE_HASH_MISMATCH'}
    }
}
function DecodeCurl($target,[int]$code,[string]$out){
    $http=0;$dns=0;$tcp=0;$tls=0;$ms=0;$valid=$false
    if($out.Trim() -match '^(\d{3}) ([0-9]+(?:\.[0-9]+)?) ([0-9]+(?:\.[0-9]+)?) ([0-9]+(?:\.[0-9]+)?) ([0-9]+(?:\.[0-9]+)?)$'){
        $g=@($Matches[1],$Matches[2],$Matches[3],$Matches[4],$Matches[5])
        $http=[int]$g[0];$vals=@($g[1..4]|ForEach-Object {[int]([double]::Parse($_,[Globalization.CultureInfo]::InvariantCulture)*1000)})
        $dns=$vals[0];$tcp=$vals[1];$tls=$vals[2];$ms=$vals[3];$valid=$true
    }
    $reach=$valid -and $code -eq 0 -and $http -ge 100 -and $http -le 599
    $accepted=$reach -and $http -ge 200 -and $http -lt 400
    $ok=$reach -and $http -ge 200 -and $http -lt 500 -and $http -notin @(407,451) -and (!$target.Strict -or $http -lt 400)
    $status=if($ok){'HTTP_RESPONSE'}elseif($code -eq 6){'DNS_ERROR'}elseif($code -eq 35){'TLS_ERROR'}elseif($code -eq 60){'CERTIFICATE_ERROR'}elseif($code -eq 7){'CONNECT_ERROR'}elseif($code -eq 28){'TIMEOUT'}elseif(!$valid){'INVALID_OUTPUT'}elseif($reach){'HTTP_REJECTED'}else{'FAILED'}
    [pscustomobject]@{Name=$target.Name;OK=$ok;Http=$http;Ms=$ms;Exit=$code;Status=$status;Reachable=$reach;HttpAccepted=$accepted;DnsMs=$dns;TcpMs=$tcp;TlsMs=$tls}
}
function ProbeAll{
    $jobs=New-Object 'System.Collections.Generic.List[object]'
    $rows=New-Object 'System.Collections.Generic.List[object]'
    $clock=[Diagnostics.Stopwatch]::StartNew()
    try{
        foreach($t in $manifest.Targets){
            $p=$null
            try{
                $si=New-Object Diagnostics.ProcessStartInfo
                $si.FileName=$curl;$si.Arguments='-q --noproxy "*" --silent --show-error --head --http1.1 --max-time 5 --connect-timeout 3 --output NUL --write-out "%{http_code} %{time_namelookup} %{time_connect} %{time_appconnect} %{time_total}" "'+$t.Url+'"'
                $si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
                $started=[long]$clock.ElapsedMilliseconds;$p=[Diagnostics.Process]::Start($si)
                $jobs.Add([pscustomobject]@{Target=$t;Process=$p;Out=$p.StandardOutput.ReadToEndAsync();Err=$p.StandardError.ReadToEndAsync();DeadlineMs=$started+10000})
            }catch{if($p){try{if(!$p.HasExited){$p.Kill()}}catch{};$p.Dispose()};$rows.Add([pscustomobject]@{Name=$t.Name;OK=$false;Http=0;Ms=0;Exit=-1;Status='SPAWN_ERROR'})}
        }
        foreach($j in $jobs){
            $p=$j.Process;$code=-1;$http=0;$ms=0;$ok=$false;$status='ERROR'
            try{
                $remaining=[int][Math]::Max(0,$j.DeadlineMs-$clock.ElapsedMilliseconds)
                if(!$p.HasExited -and !$p.WaitForExit($remaining)){ $p.Kill();$status='WALL_TIMEOUT' }
                elseif($j.Out.Wait(300) -and $j.Err.Wait(300)){
                    $row=DecodeCurl $j.Target $p.ExitCode $j.Out.Result
                    $rows.Add($row);continue
                }else{$status='OUTPUT_TIMEOUT'}
            }catch{$status='PROCESS_ERROR'}
            $rows.Add([pscustomobject]@{Name=$j.Target.Name;OK=$ok;Http=$http;Ms=$ms;Exit=$code;Status=$status})
        }
    }finally{foreach($j in $jobs){try{if(!$j.Process.HasExited){$j.Process.Kill()}}catch{};$j.Process.Dispose()}}
    if($rows.Count -ne $manifest.Targets.Count -or @($rows.Name|Sort-Object -Unique).Count -ne $manifest.Targets.Count){throw 'INCOMPLETE_PROBE_SET'}
    $rows.ToArray()
}
function Successful($rows){@($rows|Where-Object OK|Select-Object -ExpandProperty Name)}
function AllPresent($names,$required){foreach($name in @($required)){if($names -notcontains $name){return $false}};return $true}
function Score($name,$rows,$required,$current){
    $good=@(Successful $rows)
    $must=@($manifest.Targets|Where-Object Mandatory|Select-Object -ExpandProperty Name)
    $controls=@($manifest.Targets|Where-Object Control|Select-Object -ExpandProperty Name)
    $controlCount=@($good|Where-Object {$controls -contains $_}).Count
    $eligible=$controlCount -gt 0 -and (AllPresent $good $must) -and (AllPresent $good $required)
    $avg=if($good.Count){[int](($rows|Where-Object OK|Measure-Object Ms -Average).Average)}else{999999}
    [pscustomobject]@{Name=$name;Passed=$good.Count;Total=$rows.Count;Eligible=$eligible;Current=($name -eq $current);AverageMs=$avg;Good=$good;Checks=@($rows)}
}
function GetDnsLimits($sets){
    if(@($sets).Count -lt 26){return}
    foreach($name in @($manifest.Targets|Where-Object Mandatory|Select-Object -ExpandProperty Name)){
        $allDns=$true
        foreach($set in $sets){
            $hit=@($set.Checks|Where-Object Name -eq $name)
            if($hit.Count -ne 1 -or $hit[0].OK -or $hit[0].Status -ne 'DNS_ERROR'){$allDns=$false;break}
        }
        if($allDns){$name}
    }
}
function CandidateEligible($score,$required,$dns){
    if(!(AllPresent @($score.Good) $required)){return $false}
    $controls=@($manifest.Targets|Where-Object Control|Select-Object -ExpandProperty Name)
    if(!@($score.Good|Where-Object {$controls -contains $_}).Count){return $false}
    foreach($name in @($manifest.Targets|Where-Object Mandatory|Select-Object -ExpandProperty Name)){
        if($score.Good -contains $name){continue}
        if($dns -notcontains $name){return $false}
        $hit=@($score.Checks|Where-Object Name -eq $name)
        if($hit.Count -ne 1 -or $hit[0].Status -ne 'DNS_ERROR' -or $hit[0].OK){return $false}
    }
    return $true
}
function KnownActive($j){
    $h=Hash $active
    if($h -ne $j.Hash -and $h -notin @($manifest.Profiles.Hash)){throw 'EXTERNAL_CONFIG_CHANGE_RECOVERY_BLOCKED'}
    $meta=(Get-ItemProperty -LiteralPath $reg -Name Zapret2NextStrategy -ErrorAction Stop).Zapret2NextStrategy
    if($meta -ne $j.Strategy -and $meta -notin @($manifest.Profiles.Name)){throw 'EXTERNAL_METADATA_CHANGE'}
}
function RestoreOriginal{
    $j=ReadJson $journal
    if($j.Schema -ne 1 -or $j.Root -ne $root -or !$j.WasRunning -or $j.Hash -notmatch '^[A-F0-9]{64}$' -or (Hash $backup) -ne $j.Hash){throw 'RECOVERY_JOURNAL_INVALID'}
    if((Hash $exe) -ne $manifest.EngineHash){throw 'RECOVERY_ENGINE_CHANGED'}
    KnownActive $j
    StopOwned
    BytesAtomic $active ([IO.File]::ReadAllBytes($backup))
    Set-ItemProperty -LiteralPath $reg -Name Zapret2NextStrategy -Value ([string]$j.Strategy)
    StartOwned
    if((Hash $active) -ne $j.Hash){throw 'RESTORE_HASH_FAILED'}
    Remove-Item -LiteralPath $journal -Force
    Remove-Item -LiteralPath $backup -Force
    $script:transaction=$false
    $report.Rollback='VERIFIED'
    Log 'ROLLBACK_VERIFIED'
}
function SwitchProfile($profile,$key,$j){
    SameNetwork $key;KnownActive $j
    $path=Join-Path (Join-Path $base 'Profiles') $profile.File
    if((Hash $path) -ne $profile.Hash){throw 'PROFILE_CHANGED'}
    StopOwned
    BytesAtomic $active ([IO.File]::ReadAllBytes($path))
    Set-ItemProperty -LiteralPath $reg -Name Zapret2NextStrategy -Value ([string]$profile.Name)
    StartOwned
    if((Hash $active) -ne $profile.Hash){throw 'ACTIVE_CONFIG_HASH_MISMATCH'}
    SameNetwork $key
}
function StateWrite($network,$names,$scanUtc,$failures,$outcome,$dns=@()){
    JsonAtomic $statePath ([pscustomobject]@{Network=$network;ConfigHash=(Hash $active);LastNames=@($names);LastScanUtc=$scanUtc;Failures=$failures;Outcome=$outcome;DnsLimited=@($dns)})
}
try{
    if(![Environment]::Is64BitOperatingSystem -or $PSVersionTable.PSVersion.Major -ne 5){throw 'UNSUPPORTED_PLATFORM'}
    if($Mode -ne 'PackageTest'){
        $expected=Join-Path $env:ProgramFiles 'Zapret2AdaptiveSuite\Adaptive'
        if($base -ne $expected){throw 'UNEXPECTED_INSTALL_ROOT'}
        $installRoot=Split-Path -Parent $base
        NoLink $installRoot
        $receiptPath=Join-Path $installRoot 'InstallReceipt.json';NoLink $receiptPath
        $receipt=ReadJson $receiptPath
        if($receipt.Product -ne 'Zapret2AdaptiveSuite' -or $receipt.Root -ne $installRoot -or $receipt.Status -ne 'Installed'){throw 'INSTALL_NOT_COMMITTED'}
        $acl=Get-Acl -LiteralPath $installRoot
        if(!$acl.AreAccessRulesProtected -or $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne 'S-1-5-32-544'){throw 'INSTALL_ACL_INVALID'}
        $writeMask=[Security.AccessControl.FileSystemRights]::Write -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
        foreach($rule in $acl.Access){if($rule.AccessControlType -eq 'Allow' -and ($rule.FileSystemRights -band $writeMask) -and $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -notin @('S-1-5-18','S-1-5-32-544')){throw 'INSTALL_ROOT_USER_WRITABLE'}}
    }
    NoLink $base;NoLink $manifestPath
    $hashFile=Join-Path $base 'Manifest.sha256';NoLink $hashFile
    $expectedHash=(Get-Content -LiteralPath $hashFile -Raw).Trim()
    if($expectedHash -notmatch '^[A-F0-9]{64}$' -or (Hash $manifestPath) -ne $expectedHash){throw 'MANIFEST_CHANGED'}
    $manifest=ReadJson $manifestPath
    if($manifest.Schema -ne 1 -or $manifest.Root -ne $root -or $manifest.Profiles.Count -ne 24 -or $manifest.Targets.Count -ne 10){throw 'MANIFEST_SCHEMA_INVALID'}
    if($Mode -in @('SelfTest','PackageTest')){
        $mock=@($manifest.Targets|ForEach-Object {[pscustomobject]@{Name=$_.Name;OK=$true;Ms=100}})
        if(!(Score 'A' $mock @('Microsoft') 'A').Eligible){throw 'POSITIVE_FIXTURE_FAIL'}
        ($mock|Where-Object Name -eq 'DiscordMain').OK=$false
        if((Score 'A' $mock @('Microsoft') 'A').Eligible){throw 'MANDATORY_FIXTURE_FAIL'}
        ($mock|Where-Object Name -eq 'DiscordMain').OK=$true
        ($mock|Where-Object Name -eq 'Microsoft').OK=$false
        if((Score 'A' $mock @('Microsoft') 'A').Eligible){throw 'REGRESSION_FIXTURE_FAIL'}
        $mockDns=@($manifest.Targets|ForEach-Object {[pscustomobject]@{Name=$_.Name;OK=$true;Ms=100;Status='HTTP_RESPONSE'}})
        $missing=$mockDns|Where-Object Name -eq 'YouTubeWeb';$missing.OK=$false;$missing.Status='DNS_ERROR'
        $sc=Score 'A' $mockDns @('Microsoft') 'A'
        if((CandidateEligible $sc @('Microsoft') @()) -or !(CandidateEligible $sc @('Microsoft') @('YouTubeWeb'))){throw 'DNS_LIMIT_FIXTURE_FAIL'}
        $missing.Status='TLS_ERROR';$sc=Score 'A' $mockDns @('Microsoft') 'A'
        if(CandidateEligible $sc @('Microsoft') @('YouTubeWeb')){throw 'NON_DNS_FAILURE_FIXTURE_FAIL'}
        $missing.Status='DNS_ERROR';$sc=Score 'A' $mockDns @('Microsoft') 'A'
        if(CandidateEligible $sc @('YouTubeWeb') @('YouTubeWeb')){throw 'DNS_REGRESSION_FIXTURE_FAIL'}
        $sets=@(1..26|ForEach-Object {[pscustomobject]@{Checks=$mockDns}})
        if(@(GetDnsLimits $sets).Count -ne 1 -or @(GetDnsLimits $sets)[0] -ne 'YouTubeWeb'){throw 'UNIVERSAL_DNS_FIXTURE_FAIL'}
        $t=[pscustomobject]@{Name='fixture';Strict=$false}
        $a=DecodeCurl $t 0 '403 0.01 0.02 0.03 0.04'
        if(!$a.OK -or !$a.Reachable -or $a.HttpAccepted -or $a.TlsMs -ne 30){throw 'HTTP_FIXTURE_FAILED'}
        $a=DecodeCurl $t 35 '000 0.01 0.02 0.00 0.04'
        if($a.OK -or $a.Status -ne 'TLS_ERROR' -or $a.TcpMs -ne 20){throw 'TLS_FIXTURE_FAILED'}
        $a=DecodeCurl $t 60 '000 0.01 0.02 0.00 0.04'
        if($a.Status -ne 'CERTIFICATE_ERROR'){throw 'CERT_FIXTURE_FAILED'}
        $a=DecodeCurl $t 0 '200 malformed'
        if($a.OK -or $a.Status -ne 'INVALID_OUTPUT'){throw 'MALFORMED_FIXTURE_FAILED'}
        $d1=[pscustomobject]@{InterfaceIndex=6;AddressFamily=2;ServerAddresses=@('192.168.0.1')}
        $d2=[pscustomobject]@{InterfaceIndex=6;AddressFamily=2;ServerAddresses=@('1.1.1.1')}
        if((Key (@(DnsFingerprintRows @($d1)) -join '|')) -eq (Key (@(DnsFingerprintRows @($d2)) -join '|'))){throw 'DNS_KEY_FIXTURE_FAILED'}
        AssertInputs
        if($Mode -eq 'SelfTest'){$null=ServiceOwner;$null=NetworkKey}
        Write-Output 'SELFTEST_PASS';return
    }
    if($Mode -eq 'Audit'){
        AssertInputs;$s=ServiceOwner;if($s.State -ne 'Running'){throw 'SERVICE_NOT_READY'}
        $net=NetworkKey;$rows=@(ProbeAll);SameNetwork $net
        if((ServiceOwner).ProcessId -ne $s.ProcessId){throw 'SERVICE_CHANGED_DURING_AUDIT'}
        [pscustomobject]@{Version='2.4-portable';Scope='HTTPS_REACHABILITY_ONLY';Total=$rows.Count;Passed=@($rows|Where-Object OK).Count;Rows=$rows}|ConvertTo-Json -Depth 6 -Compress
        return
    }
    if($Mode -eq 'Recover' -and !(Test-Path -LiteralPath $journal)){return}
    $gate=[Threading.Mutex]::new($false,'Global\Zapret2Next-Bundle-'+(Key $root.ToUpperInvariant()))
    try{$taken=$gate.WaitOne(0)}catch [Threading.AbandonedMutexException]{$taken=$true}
    if(!$taken){Write-Output 'BUSY_NO_CHANGE';return}
    foreach($p in @((Split-Path -Parent $root),$root,(Join-Path $root 'runtime'),$active)){NoLink $p}
    $lockPath=Join-Path $root 'runtime\engine-operation.lock';NoLink $lockPath
    $fileLock=[IO.File]::Open($lockPath,'Open','ReadWrite','None')
    if(Test-Path -LiteralPath $journal){
        Publish 'RECOVERY_STARTED'
        RestoreOriginal
        $report.Result='RECOVERED';Publish 'COMPLETE';return
    }
    if($Mode -eq 'Recover'){return}
    AssertInputs
    $s=ServiceOwner
    if($s.State -eq 'Stopped'){StartOwned}
    elseif($s.State -ne 'Running'){throw 'SERVICE_NOT_READY'}
    $net=NetworkKey
    $current=(Get-ItemProperty -LiteralPath $reg -Name Zapret2NextStrategy).Zapret2NextStrategy
    if($current -notin @($manifest.Profiles.Name)){throw 'CURRENT_STRATEGY_UNKNOWN'}
    $report.Original=$current;$report.ProfilesTotal=$manifest.Profiles.Count
    $previous=$null;if(Test-Path -LiteralPath $reportPath){$previous=ReadJson $reportPath}
    Publish 'BASELINE_CURRENT'
    $baseline=@(ProbeAll);SameNetwork $net
    $report.Baseline=Score $current $baseline @() $current
    $good=@(Successful $baseline)
    $controls=@($manifest.Targets|Where-Object Control|Select-Object -ExpandProperty Name)
    if(!@($good|Where-Object {$controls -contains $_}).Count){$report.Result='NO_CONTROL_CONNECTIVITY';Publish 'NO_CHANGE';return}
    $state=$null
    if(Test-Path -LiteralPath $statePath){$state=ReadJson $statePath}
    $scan=$true;$fails=0;$lastScan=$null;$reuse=$false
    if($Mode -ne 'Force' -and $state -and $state.Network -eq $net -and $state.ConfigHash -eq (Hash $active) -and $state.Outcome -eq 'NO_ELIGIBLE' -and $previous -and $previous.Result -eq 'NO_ELIGIBLE_ROLLBACK' -and $previous.Version -in @('2.0','2.1') -and !$previous.VerificationAttempts -and $previous.Rollback -eq 'VERIFIED' -and $previous.Original -eq $current -and $previous.ProfilesCompleted -eq 24 -and @($previous.Results).Count -eq 24 -and $state.LastScanUtc){
        $age=([DateTime]::UtcNow-[DateTime]::Parse([string]$state.LastScanUtc).ToUniversalTime()).TotalMinutes
        $names=@($previous.Results.Name|Sort-Object)
        $knownNames=@($manifest.Profiles.Name|Sort-Object)
        $previousDns=@(GetDnsLimits (@($report.Baseline,$previous.Baseline,$previous.WithoutZapret)+@($previous.Results)))
        if($age -ge 0 -and $age -lt 30 -and ($names -join '|') -eq ($knownNames -join '|') -and $previousDns.Count){$reuse=$true}
    }
    if($Mode -ne 'Force' -and !$reuse -and $state -and $state.Network -eq $net -and $state.ConfigHash -eq (Hash $active)){
        $lastScan=$state.LastScanUtc
        if($lastScan){$age=([DateTime]::UtcNow-[DateTime]::Parse([string]$lastScan).ToUniversalTime()).TotalHours}else{$age=999}
        $healthy=CandidateEligible $report.Baseline @($state.LastNames) @($state.DnsLimited|Where-Object {$_})
        if($healthy -and $age -lt $(if($report.Baseline.Passed -eq 10){24}else{1})){$scan=$false}
        elseif(!$healthy -and $age -lt 24){
            $fails=[int]$state.Failures+1
            if($state.Outcome -eq 'NO_ELIGIBLE' -and $age -lt 1){$scan=$false}
            elseif($state.Outcome -ne 'NO_ELIGIBLE' -and $fails -lt 2){$scan=$false}
        }
        if(!$scan){StateWrite $net $state.LastNames $lastScan $fails $state.Outcome @($state.DnsLimited|Where-Object {$_});$report.Result=if($healthy){'HEALTHY_NO_SWITCH'}else{'DEGRADED_RECHECK_PENDING'};Publish 'COMPLETE';return}
    }
    NoLink $active
    $originalHash=Hash $active
    if(Test-Path -LiteralPath $backup){Remove-Item -LiteralPath $backup -Force}
    BytesAtomic $backup ([IO.File]::ReadAllBytes($active))
    if((Hash $backup) -ne $originalHash){throw 'BACKUP_VERIFY_FAILED'}
    $j=[pscustomobject]@{Schema=1;Root=$root;Hash=$originalHash;Strategy=$current;WasRunning=$true;StartedUtc=[DateTime]::UtcNow.ToString('o')}
    JsonAtomic $journal $j;$transaction=$true
    if($reuse){
        $report.ReusedFullScan=$true
        $report.WithoutZapret=$previous.WithoutZapret
        $report.Results=@($previous.Results);$report.ProfilesCompleted=24
        $required=@(@($good)+@($previous.Baseline.Good)+@($previous.WithoutZapret.Good)|Sort-Object -Unique)
        Publish 'REUSING_VERIFIED_FULL_SCAN'
    }else{
    Publish 'BASELINE_WITHOUT_ZAPRET'
    StopOwned
    $without=@(ProbeAll);SameNetwork $net
    $report.WithoutZapret=Score 'OFF' $without @() $current
    $required=@(@($good)+@(Successful $without)|Sort-Object -Unique)
    StartOwned
    foreach($profile in $manifest.Profiles){
        Publish ('TESTING '+$profile.Name)
        SwitchProfile $profile $net $j
        $rows=@(ProbeAll);SameNetwork $net
        $score=Score $profile.Name $rows $required $current
        $report.Results+=@($score);$report.ProfilesCompleted++
        Log ("SCORE {0} {1}/{2} eligible={3}" -f $score.Name,$score.Passed,$score.Total,$score.Eligible)
        JsonAtomic $reportPath $report
    }
    }
    $originalTest=$report.Results|Where-Object Name -eq $current|Select-Object -First 1
    if(!$originalTest){throw 'ORIGINAL_PROFILE_TEST_MISSING'}
    $required=@(@($required)+@($originalTest.Good)|Sort-Object -Unique)
    $dnsSets=@($report.Baseline,$report.WithoutZapret)+@($report.Results)
    if($reuse){$dnsSets+=@($previous.Baseline)}
    $dnsLimits=@(GetDnsLimits $dnsSets)
    $report.DnsLimited=$dnsLimits
    $ranked=@($report.Results|Where-Object {CandidateEligible $_ $required @()}|Sort-Object @{Expression='Passed';Descending=$true},@{Expression='Current';Descending=$true},@{Expression='AverageMs';Descending=$false})
    $selection='STRICT'
    if(!$ranked.Count -and $dnsLimits.Count){
        $baselineMax=[Math]::Max([int]$originalTest.Passed,[Math]::Max([int]$report.Baseline.Passed,[int]$report.WithoutZapret.Passed))
        $ranked=@($report.Results|Where-Object {$_.Passed -gt $baselineMax -and (CandidateEligible $_ $required $dnsLimits)}|Sort-Object @{Expression='Passed';Descending=$true},@{Expression='Current';Descending=$true},@{Expression='AverageMs';Descending=$false})
        if($ranked.Count){$selection='DNS_LIMITED'}
    }
    $report.SelectionPolicy=$selection
    $allowedDns=if($selection -eq 'DNS_LIMITED'){@($dnsLimits)}else{@()}
    $winner=$null;$verified=$null;$report.VerificationAttempts=@()
    foreach($candidate in ($ranked|Select-Object -First 3)){
        Publish ('VERIFYING '+$candidate.Name)
        $profile=$manifest.Profiles|Where-Object Name -eq $candidate.Name|Select-Object -First 1
        SwitchProfile $profile $net $j
        $first=Score $candidate.Name @(ProbeAll) $required $current;SameNetwork $net
        Start-Sleep -Seconds 3
        $second=Score $candidate.Name @(ProbeAll) $required $current;SameNetwork $net
        $accepted=(CandidateEligible $first $required $allowedDns) -and (CandidateEligible $second $required $allowedDns) -and (AllPresent $first.Good $candidate.Good) -and (AllPresent $second.Good $candidate.Good)
        $report.VerificationAttempts+=@([pscustomobject]@{Name=$candidate.Name;Accepted=$accepted;Required=@($required);Expected=@($candidate.Good);First=$first;Second=$second})
        Log ('VERIFY_RESULT '+$candidate.Name+' '+$first.Passed+'/'+$second.Passed+' accepted='+$accepted);JsonAtomic $reportPath $report
        if($accepted){$winner=$candidate;$verified=@($first,$second);break}
    }
    $stamp=[DateTime]::UtcNow.ToString('o')
    if($winner){
        if((ServiceOwner).State -ne 'Running'){throw 'WINNER_NOT_RUNNING'}
        $report.Winner=$winner.Name;$report.Verification=$verified
        Remove-Item -LiteralPath $journal -Force;$transaction=$false
        Remove-Item -LiteralPath $backup -Force
        if($verified[0].Eligible -and $verified[1].Eligible){StateWrite $net $winner.Good $stamp 0 'SELECTED';$report.Result=if($verified[0].Passed -eq 10 -and $verified[1].Passed -eq 10){'HTTPS_FULL_PASS'}else{'PARTIAL_HTTPS_SELECTED'}}else{StateWrite $net $winner.Good $stamp 0 'PARTIAL_SELECTED' $dnsLimits;$report.Result='PARTIAL_DNS_LIMITED'};Publish 'COMPLETE'
    }else{
        RestoreOriginal
        StateWrite $net $good $stamp 0 'NO_ELIGIBLE'
        $report.Result='NO_ELIGIBLE_ROLLBACK';Publish 'COMPLETE'
    }
    JsonAtomic (Join-Path $base 'LastFullReport.json') $report
}catch{
    $report.Result='FAILED';$report.Error=$_.Exception.Message
    if($transaction -and (Test-Path -LiteralPath $journal)){
        try{RestoreOriginal;$report.Result='FAILED_ROLLBACK_VERIFIED'}catch{$report.Rollback='FAILED';$report.RecoveryError=$_.Exception.Message}
    }
    if($taken){try{Publish 'FAILED'}catch{}}
    Write-Error -Message $report.Error -ErrorAction Continue
    exit 1
}finally{
    if($fileLock){$fileLock.Dispose()}
    if($gate){if($taken){$gate.ReleaseMutex()};$gate.Dispose()}
    Write-Output 'MEGASCRIPT_COMPLETE'
}
