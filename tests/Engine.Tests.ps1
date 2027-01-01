# Тесты чистой логики. Запуск: powershell -File tests\Engine.Tests.ps1 (Windows) или pwsh (любая ОС).
$ErrorActionPreference='Stop'
. ([IO.Path]::Combine((Split-Path -Parent $PSScriptRoot),'package','Adaptive','Engine.ps1'))
$script:n=0;$script:bad=0
function Check([string]$Name,$Got,$Want){$script:n++;if([string]$Got -cne [string]$Want){$script:bad++;Write-Host "FAIL $Name`: got [$Got], want [$Want]"}}
function Throws([string]$Name,[scriptblock]$Do,[string]$Code){$m='';try{& $Do}catch{$m=$_.Exception.Message};Check $Name ($m -split ':')[0] $Code}
function T($Name,$Mandatory,$Control,$Strict=$false){[pscustomobject]@{Name=$Name;Mandatory=$Mandatory;Control=$Control;Strict=$Strict}}
$targets=@((T 'A' $true $false),(T 'B' $true $false),(T 'C' $false $false),(T 'X' $false $true),(T 'Y' $false $true))
function S([string]$Name,[string]$Good,[string]$Dns='',[int]$Ms=100){
    Get-Score $Name @($targets|ForEach-Object {[pscustomobject]@{Name=$_.Name;OK=$Good.Contains($_.Name);Ms=$Ms;Status=$(if($Good.Contains($_.Name)){'OK'}elseif($Dns.Contains($_.Name)){'DNS_ERROR'}else{'TLS_ERROR'})}}) $targets
}
# Оценка
$s=S 'p' 'ABCXY';Check 'full' "$($s.Full)$($s.Healthy)$($s.Passed)" 'TrueTrue5'
$s=S 'p' 'ABCX';Check 'control optional' "$($s.Full)$($s.Healthy)" 'TrueTrue'
$s=S 'p' 'ABXY';Check 'optional missing' "$($s.Full)$($s.Healthy)" 'FalseTrue'
$s=S 'p' 'ACXY';Check 'mandatory missing' "$($s.Full)$($s.Healthy)" 'FalseFalse'
$s=S 'p' '';Check 'offline' $s.Online 'False'
Check 'mandatory beats count' (Compare-Score (S 'a' 'AB') (S 'b' 'ACXY')) 1
Check 'equal' (Compare-Score (S 'a' 'AB' '' 1) (S 'b' 'AB' '' 900)) 0
# Выбор
Check 'speed alone never switches' @(Select-Candidates @((S 'fast' 'AXY' '' 1)) (S 'cur' 'AXY' '' 900)).Count 0
Check 'partial improvement accepted' (Select-Candidates @((S 'w' 'XY'),(S 'p' 'AXY')) (S 'cur' 'XY'))[0].Name 'p'
Check 'ranking' (@(Select-Candidates @((S 'one' 'ACXY'),(S 'slow' 'ABXY' '' 500),(S 'quick' 'ABXY' '' 50)) (S 'cur' 'XY')|ForEach-Object {$_.Name}) -join ',') 'quick,slow,one'
Check 'empty scores' @(Select-Candidates @() (S 'cur' 'XY')).Count 0
# DNS
Check 'dns blocked' (@(Get-DnsBlocked @((S 'a' 'BCXY' 'A'),(S 'b' 'CXY' 'A'))) -join ',') 'A'
Check 'dns not blocked' @(Get-DnsBlocked @((S 'a' 'BCXY' 'A'),(S 'b' 'ABCXY'))).Count 0
# Решение
$now=[datetime]::new(2026,1,10,0,0,0,[DateTimeKind]::Utc);$known=@('cur','good')
function E([double]$Hours,[string]$Profile='cur',$Required=@('A','B'),[int]$Failures=0,[int]$Streak=0){[pscustomobject]@{Key='k';Profile=$Profile;Required=$Required;Failures=$Failures;Streak=$Streak;LastScanUtc=$now.AddHours(-$Hours).ToString('o')}}
function D($Entry,$Score){Get-Decision $Entry $Score 'cur' $known $now}
Check 'new network works' (D $null (S 'cur' 'ABCXY')) 'Keep'
Check 'new network broken' (D $null (S 'cur' 'XY')) 'Scan'
Check 'no internet' (D $null (S 'cur' '')) 'Offline'
Check 'perfect never rescans' (D (E 9999) (S 'cur' 'ABCXY')) 'Keep'
Check 'optional down 1h: no rescan' (D (E 2) (S 'cur' 'ABXY')) 'Keep'
Check 'optional down 1 day' (D (E 25) (S 'cur' 'ABXY')) 'Scan'
Check 'optional down backoff' (D (E 25 'cur' @('A','B') 0 1) (S 'cur' 'ABXY')) 'Keep'
Check 'first failure waits' (D (E 50) (S 'cur' 'AXY')) 'Recheck'
Check 'second failure scans' (D (E 50 'cur' @('A','B') 1) (S 'cur' 'AXY')) 'Scan'
Check 'fresh scan not repeated' (D (E 0.5 'cur' @('A','B') 1) (S 'cur' 'AXY')) 'Recheck'
Check 'recall remembered' (D (E 50 'good') (S 'cur' 'AXY')) 'Recall'
Check 'recall needs existing' (D (E 50 'gone') (S 'cur' 'AXY')) 'Recheck'
Check 'hopeless backoff 4h' (D (E 3 'cur' @() 0 2) (S 'cur' 'XY')) 'Keep'
Check 'hopeless retry' (D (E 5 'cur' @() 0 2) (S 'cur' 'XY')) 'Scan'
Check 'clock moved back' (D (E -5 'cur' @() 0 2) (S 'cur' 'XY')) 'Scan'
# curl
$t=T 'z' $false $false;$st=T 'z' $false $false $true
$r=Convert-Probe $t 0 '403 0.01 0.02 0.03 0.04';Check 'loose 403' "$($r.OK) $($r.TlsMs)" 'True 30'
Check 'strict 403' (Convert-Probe $st 0 '403 0.01 0.02 0.03 0.04').Status 'HTTP_REJECTED'
Check '451' (Convert-Probe $t 0 '451 0.01 0.02 0.03 0.04').OK 'False'
Check 'tls' (Convert-Probe $t 35 '000 0.01 0.02 0.00 0.04').Status 'TLS_ERROR'
Check 'dns' (Convert-Probe $t 6 '000 0.0 0.0 0.0 0.0').Status 'DNS_ERROR'
Check 'garbage' (Convert-Probe $t 0 '200 x').Status 'INVALID_OUTPUT'
Check 'timeout' (Convert-Probe $t 28 '').Status 'TIMEOUT'
# Ключ сети: посторонние адаптеры не меняют, DNS и шлюз меняют
function Rt($i,$h){[pscustomobject]@{InterfaceIndex=$i;NextHop=$h}};function N($i,$n){[pscustomobject]@{InterfaceIndex=$i;Name=$n}};function Q($i,$a){[pscustomobject]@{InterfaceIndex=$i;ServerAddresses=$a}}
$k=Get-NetworkKeyFrom @((Rt 5 '192.168.0.1')) @((N 5 'Home')) @((Q 5 @('1.1.1.1','8.8.8.8')))
Check 'key: wsl adapter, dns order, new index' (Get-NetworkKeyFrom @((Rt 9 '192.168.0.1')) @((N 9 'Home'),(N 7 'vEthernet')) @((Q 9 @('8.8.8.8','1.1.1.1')),(Q 7 @('9.9.9.9')))) $k
Check 'key: dns' ((Get-NetworkKeyFrom @((Rt 5 '192.168.0.1')) @((N 5 'Home')) @((Q 5 @('9.9.9.9')))) -eq $k) 'False'
Check 'key: gateway' ((Get-NetworkKeyFrom @((Rt 5 '10.0.0.1')) @((N 5 'Home')) @((Q 5 @('1.1.1.1','8.8.8.8')))) -eq $k) 'False'
# Пути, сообщения, изменяемые файлы
foreach($p in @('..\a','a\..\b','C:\a','\a','a/b','a:b','','a\\b')){Check "path $p" (Test-RelativePath $p) 'False'}
Check 'path ok' (Test-RelativePath 'Zapret2\bin\winws2.exe') 'True'
Throws 'fail code' {Fail 'BUSY' 'x'} 'BUSY'
Check 'explain detail' (Explain 'PACKAGE_DAMAGED: a|b').Detail 'a|b'
Check 'explain unknown' (Explain 'boom').Code 'UNEXPECTED'
foreach($m in 'Zapret2\lists\list-general-user.txt','Zapret2\utils\game_filter.mode','Zapret2\utils\game_tcp.ports','Zapret2\lists\fakes\a.bin'){Check "mutable $m" ($m -match $SuiteMutable) 'True'}
foreach($m in 'Zapret2\utils\menu.ps1','Zapret2\bin\winws2.exe','Adaptive\Engine.ps1','Zapret2\utils\x\y.mode'){Check "pinned $m" ($m -match $SuiteMutable) 'False'}
# Все коды Fail в исходниках имеют понятное сообщение
foreach($f in 'Install.ps1','Adaptive/Engine.ps1','Adaptive/Controller.ps1'){
    $text=[IO.File]::ReadAllText([IO.Path]::Combine((Split-Path -Parent $PSScriptRoot),'package',$f))
    foreach($m in [regex]::Matches($text,"Fail '([A-Z_]+)'")){Check ('message '+$m.Groups[1].Value) $SuiteErrors.ContainsKey($m.Groups[1].Value) 'True'}
}
# Обновления: принимается только выпуск нашего репозитория с SHA-256 от GitHub
foreach($x in @(@('v3.10.2','3.10.2'),@('2.4-portable','2.4.0'),@('','0.0.0'))){Check "version $($x[0])" (ConvertTo-Version $x[0]) $x[1]}
Check 'version order' ((ConvertTo-Version '3.10.0') -gt (ConvertTo-Version '3.9.9')) 'True'
function Rel($Tag,$Url,$Digest,$Draft=$false,$Count=1){[pscustomobject]@{tag_name=$Tag;draft=$Draft;prerelease=$false;assets=@(1..$Count|ForEach-Object {[pscustomobject]@{name='Zapret2.zip';browser_download_url=$Url;digest=$Digest;size=1000}})}}
$good='https://github.com/'+$SuiteRepository+'/releases/download/v9.0.0/a.zip';$sha='sha256:'+('a'*64)
Check 'release ok' (Read-Release (Rel 'v9.0.0' $good $sha)).Version '9.0.0'
Check 'release other host' ($null -eq (Read-Release (Rel 'v9.0.0' 'https://evil.example/a.zip' $sha))) 'True'
Check 'release no digest' ($null -eq (Read-Release (Rel 'v9.0.0' $good $null))) 'True'
Check 'release draft' ($null -eq (Read-Release (Rel 'v9.0.0' $good $sha $true))) 'True'
Check 'release bad tag' ($null -eq (Read-Release (Rel 'latest' $good $sha))) 'True'
Check 'release ambiguous' ($null -eq (Read-Release (Rel 'v9.0.0' $good $sha $false 2))) 'True'
# Замороженная загрузка: сайт отвечает, но страница обрывается на 16 КБ
$port=Get-Random -Minimum 20000 -Maximum 40000
$server=[PowerShell]::Create().AddScript({param($port)
    $l=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$port);$l.Start();$open=@()
    foreach($i in 1..3){
        $c=$l.AcceptTcpClient();$open+=$c;$s=$c.GetStream();$b=New-Object byte[] 4096;$n=$s.Read($b,0,4096);$q=[Text.Encoding]::ASCII.GetString($b,0,$n)
        $len=if($q -match '/short'){500}else{200000};$send=if($q -match '/stall'){16000}else{$len}
        $h=[Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: $len`r`nConnection: close`r`n`r`n")
        try{$s.Write($h,0,$h.Length);$s.Write((New-Object byte[] $send),0,$send);$s.Flush()}catch{}
        if($q -notmatch '/stall'){$c.Client.Shutdown('Send')}
    }
    Start-Sleep 12
}).AddArgument($port);$null=$server.BeginInvoke();Start-Sleep 1
if(!$env:WINDIR){$SuiteCurl='curl'}
$got=@(Test-Transfer @('big','short','stall'|ForEach-Object {[pscustomobject]@{Name=$_;Url="http://127.0.0.1:$port/$_"}}))
Check 'transfer' (($got|ForEach-Object {$_.Name+'='+$_.OK}) -join ',') 'big=True,short=True,stall=False'
# Русская Windows: системная учётная запись называется «СИСТЕМА»
$P=[pscustomobject]@{Controller='C:\Suite\Adaptive\Controller.ps1'};$sid='S-1-5-18'
function Get-ScheduledTask{[CmdletBinding()]param($TaskName,$TaskPath)[pscustomobject]@{TaskName=$TaskName;TaskPath='\';Principal=[pscustomobject]@{UserId='СИСТЕМА'};Actions=@([pscustomobject]@{Execute=$SuitePowerShell;Arguments=(Get-TaskArguments $P 'Run')})}}
function Export-ScheduledTask{[CmdletBinding()]param($TaskName,$TaskPath)"<?xml version=`"1.0`"?><Task xmlns=`"http://schemas.microsoft.com/windows/2004/02/mit/task`"><Principals><Principal id=`"Author`"><UserId>$sid</UserId></Principal></Principals></Task>"}
Check 'localized SYSTEM accepted' ($null -ne (Get-OwnTask $P $SuiteTasks[1])) 'True'
$sid='S-1-5-21-1-2-3-500';Check 'other account refused' ($null -eq (Get-OwnTask $P $SuiteTasks[1])) 'True'
Remove-Item Function:Get-ScheduledTask,Function:Export-ScheduledTask
# Другие программы обхода
foreach($x in 'C:\x\winws.exe --wf','zapret','GoodbyeDPI','D:\Запрет\general.bat','"C:\a\winws2.exe" @x','ciadpi.exe -p 1'){Check "foreign $x" (Test-ForeignText $x 'C:\Suite') 'True'}
foreach($x in '"C:\Suite\Zapret2\bin\winws2.exe" @x','C:\Program Files\Discord\Update.exe','OneDrive','showinwsx.exe'){Check "not foreign $x" (Test-ForeignText $x 'C:\Suite') 'False'}
# Пользователя не отправляют «исправлять» и искать внутренние файлы
foreach($k in $SuiteErrors.Keys){Check "plain words $k" (($SuiteErrors[$k] -join ' ') -match '(?i)исправ|распак|Launcher|комплект|winws|служб[ауы] winws') 'False'}
# Состояние и атомарная запись
$tmp=Join-Path ([IO.Path]::GetTempPath()) ('z2-'+[guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($tmp)
try{
    $f=Join-Path $tmp 'State.json'
    $list=Read-State $f;Check 'no state' @($list).Count 0
    $list=Update-State $list (New-Entry 'k1');Write-Json $f ([pscustomobject]@{Schema=3;Networks=$list})
    $list=Read-State $f;Check 'one network' "$(@($list).Count) $($list[0].Key)" '1 k1'
    $list=Update-State $list (New-Entry 'k2');$list=Update-State $list (New-Entry 'k1');Check 'no duplicates' (@($list|ForEach-Object {$_.Key}) -join ',') 'k1,k2'
    foreach($i in 1..40){$list=Update-State $list (New-Entry "n$i")};Check 'bounded' @($list).Count 30
    [IO.File]::WriteAllText($f,'{"Schema":3,"Netw');$list=Read-State $f;Check 'torn state ignored' @($list).Count 0
    Write-Atomic $f ([byte[]](1,2,3));Check 'atomic replace' ([IO.File]::ReadAllBytes($f).Length) 3
    Check 'no temp left' @(Get-ChildItem $tmp).Count 1
    [void][IO.Directory]::CreateDirectory((Join-Path $tmp 'd'));Remove-Tree $tmp;Check 'tree removed' (Test-Path $tmp) 'False'
}finally{if(Test-Path $tmp){Remove-Item $tmp -Recurse -Force}}
Write-Host "checks=$n failed=$bad"
if($bad){exit 1}
