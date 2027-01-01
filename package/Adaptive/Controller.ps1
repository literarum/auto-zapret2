param([ValidateSet('Run','Recover','Force','Audit','Maintain')][string]$Mode='Run',[string]$Feed='')
# Run     - проверить сайты и при необходимости подобрать стратегию (быстро: до первой полностью рабочей)
# Force   - полный перебор всех стратегий по команде пользователя
# Recover - завершить прерванный подбор и поднять службу, если она пропала
# Maintain - раз в день: свежий список IP-адресов и установка новой версии
# Audit   - только проверить сайты, ничего не меняя
$ErrorActionPreference='Stop'
try{[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)}catch{}
. (Join-Path $PSScriptRoot 'Engine.ps1')
$P=Get-SuitePaths (Split-Path -Parent $PSScriptRoot)
$gate=$null;$lock=$null;$journal=$null;$owner=$false;$exit=0
$report=[ordered]@{Version=$SuiteVersion;Scope='HTTPS_REACHABILITY_ONLY';Mode=$Mode;Result='RUNNING';Stage='START';StartedUtc=[DateTime]::UtcNow.ToString('o');UpdatedUtc=$null;Original=$null;Strategy=$null;Passed=0;Total=0;MandatoryGood=0;MandatoryTotal=0;DnsBlocked=@();Baseline=$null;WithoutZapret=$null;Results=@();Verification=@();Rollback='NOT_NEEDED';Error=$null}

function Write-Log([string]$Text){
    if([IO.File]::Exists($P.Log) -and ([IO.FileInfo]$P.Log).Length -gt 1MB){[IO.File]::Copy($P.Log,$P.Log+'.old',$true);[IO.File]::WriteAllText($P.Log,'')}
    [IO.File]::AppendAllText($P.Log,([DateTime]::UtcNow.ToString('o')+' '+$Text+[Environment]::NewLine),[Text.UTF8Encoding]::new($false))
    Say $Text
}
function Publish([string]$Stage){$report.Stage=$Stage;$report.UpdatedUtc=[DateTime]::UtcNow.ToString('o');Write-Json $P.Report $report}
function Set-Outcome($Score,[string]$Result){
    $report.Result=$Result;$report.Strategy=Get-Strategy
    if($Score){$report.Passed=$Score.Passed;$report.Total=$Score.Total;$report.MandatoryGood=@($Score.MandatoryGood).Count;$report.MandatoryTotal=$Score.MandatoryTotal}
}
function Measure-Sites([string]$Name){Get-Score $Name @(Measure-Targets $targets) $targets}
function Assert-SameNetwork{if((Get-NetworkKey) -ne $net){Fail 'NETWORK_CHANGED'}}

# --- Транзакция: исходная конфигурация возвращается при любом сбое ---
function Start-Transaction{
    $bytes=[IO.File]::ReadAllBytes($P.Active)
    Write-Atomic $P.Backup $bytes
    $script:journal=[pscustomobject]@{Schema=1;Hash=(Get-BytesHash $bytes);Strategy=(Get-Strategy);StartedUtc=[DateTime]::UtcNow.ToString('o')}
    Write-Json $P.Journal $journal
}
function Complete-Transaction{foreach($f in @($P.Journal,$P.Backup)){if([IO.File]::Exists($f)){[IO.File]::Delete($f)}};$script:journal=$null}
function Undo-Transaction{
    $j=Read-JsonOrNull $P.Journal
    if($j -and [IO.File]::Exists($P.Backup) -and (Get-Sha $P.Backup) -eq $j.Hash){
        Set-ActiveConfig $P ([IO.File]::ReadAllBytes($P.Backup)) ([string]$j.Strategy)
    }else{
        # Журнал повреждён: надёжная исходная точка - стандартная стратегия.
        Use-Profile (@($manifest.Profiles|Where-Object Name -eq $SuiteDefaultProfile)[0])
    }
    Complete-Transaction;$report.Rollback='VERIFIED';Write-Log 'Исходная стратегия возвращена'
}
function Use-Profile($Profile){
    $f=Join-Path $P.Profiles $Profile.File;$b=[IO.File]::ReadAllBytes($f)
    if((Get-BytesHash $b) -ne $Profile.Hash){Fail 'INSTALL_DAMAGED' $Profile.File}
    Set-ActiveConfig $P $b $Profile.Name
}
# Служба существует, включена и работает на конфигурации из текущих настроек.
function Repair-Service{
    Assert-NoForeignEngine $P
    $s=Get-SuiteService;$name=Get-Strategy
    $profile=@($manifest.Profiles|Where-Object Name -eq $name)|Select-Object -First 1
    if(!$profile){$profile=@($manifest.Profiles|Where-Object Name -eq $SuiteDefaultProfile)[0]}
    if(!$s){Write-Log 'Служба отсутствовала, регистрирую заново';Register-SuiteService $P $profile.Name}
    $s=Get-OwnService $P
    if($s.StartMode -ne 'Auto'){Set-SuiteServiceStart Automatic}
    if(![IO.File]::Exists($P.Active) -or (Get-Sha $P.Active) -ne $profile.Hash){Write-Log ('Применяю текущие настройки: '+$profile.Name);Use-Profile $profile}
    elseif($s.State -ne 'Running'){Write-Log 'Служба не работала, запускаю';Start-SuiteService $P}
}
function Update-Data{
    $m=Read-JsonOrNull $P.Maintenance
    if(!$m -or $m.Schema -ne 2){$m=[pscustomobject]@{Schema=2;IpsetHash='';IpsetUtc='';Release='';Tries=0}}
    $list=Join-Path $P.Bundle 'lists\ipset-all.txt';$temp=$P.Maintenance+'.ipset'
    $shipped=[string]@((Read-Json $P.Package).Files|Where-Object Path -eq 'Zapret2\lists\ipset-all.txt')[0].Hash
    $now=if([IO.File]::Exists($list)){Get-Sha $list}else{''}
    $due=!$m.IpsetUtc -or ([DateTime]::UtcNow-(ConvertTo-Utc $m.IpsetUtc)).TotalDays -ge 7
    # Список, который пользователь правил сам, не трогаем.
    if($due -and $now -in @($shipped,[string]$m.IpsetHash,'')){
        try{
            Enable-Tls;Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 -Uri $SuiteIpsetUrl -OutFile $temp
            # Проверку формата, защиту от урезанного списка и атомарную замену делает сборка Zapret2.
            & $SuitePowerShell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $P.Bundle 'utils\update-ipset.ps1') -SourcePath $temp|Out-Null
            if($LASTEXITCODE){throw 'список отклонён проверкой'}
            # winws2 сам перечитывает изменённый список, перезапуск не нужен.
            $m.IpsetHash=Get-Sha $list;$m.IpsetUtc=[DateTime]::UtcNow.ToString('o');Write-Log 'Список адресов обновлён'
        }catch{Write-Log ('Список адресов не обновлён: '+$_.Exception.Message)}
        finally{if([IO.File]::Exists($temp)){[IO.File]::Delete($temp)}}
    }
    $new=''
    try{$r=Get-Release $Feed;if($r -and [version]$r.Version -gt (ConvertTo-Version $receipt.Version)){$new=$r.Version}}catch{Write-Log 'Новая версия: проверка не удалась';$new=$m.Release}
    if($new -ne $m.Release){$m.Release=$new;$m.Tries=0}
    # Открытое окно не закрываем: обновимся в следующий раз. Неудачный выпуск пробуем три раза.
    $open=@(Get-CimInstance Win32_Process -Filter "Name='Launcher.exe'"|Where-Object {$_.ExecutablePath -ieq $P.Launcher}).Count
    $go=$new -and !$open -and $m.Tries -lt 3
    if($go){$m.Tries=[int]$m.Tries+1}
    Write-Json $P.Maintenance $m
    if($go){
        Write-Log ('Ставлю версию '+$new)
        $env:ZAPRET2_SUITE_TASK='Zapret2Suite-Maintenance'
        $more=@(if($Feed){'-Feed';$Feed})
        & $SuitePowerShell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $P.Root 'Install.ps1') -Mode Update @more|ForEach-Object {Write-Host $_}
        Write-Log $(if($LASTEXITCODE){'Обновление не установлено, работает прежняя версия'}else{'Обновление установлено'})
    }
}
# Одна проверка кандидата. Незапустившаяся стратегия не срывает весь подбор.
function Test-Profile($Profile){
    Assert-SameNetwork
    try{Use-Profile $Profile;$script:startFailures=0}
    catch{
        $script:startFailures++;Write-Log ($Profile.Name+': не запустилась ('+$_.Exception.Message+')')
        if($script:startFailures -ge 3){throw}
        return $null
    }
    $r=Measure-Sites $Profile.Name;Assert-SameNetwork
    Write-Log ('{0}: {1}/{2}, обязательных {3}/{4}' -f $Profile.Name,$r.Passed,$r.Total,@($r.MandatoryGood).Count,$r.MandatoryTotal)
    $r
}
function Confirm-Profile($Candidate,$Original){
    $profile=@($manifest.Profiles|Where-Object Name -eq $Candidate.Name)[0]
    if((Get-Strategy) -ne $profile.Name -or (Get-Sha $P.Active) -ne $profile.Hash){Use-Profile $profile}
    $worst=$null
    foreach($n in 1..2){
        Start-Sleep -Seconds 2;$r=Measure-Sites $Candidate.Name;Assert-SameNetwork
        if(!$worst -or (Compare-Score $r $worst) -lt 0){$worst=$r}
    }
    $ok=(Test-Contains $worst.Good $Candidate.MandatoryGood) -and (Compare-Score $worst $Original) -gt 0
    $report.Verification+=@([pscustomobject]@{Name=$Candidate.Name;Accepted=$ok;Worst=$worst})
    Write-Log ($Candidate.Name+$(if($ok){': подтверждена'}else{': нестабильна'}))
    if($ok){$worst}
}

try{
    if(!(Test-Protected $P.Root)){Fail 'INSTALL_DAMAGED' 'права папки'}
    $receipt=Read-JsonOrNull $P.Receipt
    if(!$receipt -or $receipt.Product -ne $SuiteProduct -or $receipt.Status -ne 'Installed'){Fail 'NOT_INSTALLED'}
    if($receipt.Enabled -eq $false){if($Mode -in @('Recover','Maintain')){exit 0};Fail 'OFF'}
    if($Mode -eq 'Maintain'){if($receipt.AutoUpdate -ne $false){Update-Data};exit 0}
    $targets=@(Get-Targets $P)
    if($Mode -eq 'Audit'){Get-Score (Get-Strategy) @(Measure-Targets $targets) $targets|ConvertTo-Json -Depth 6;exit 0}
    if($Mode -eq 'Recover' -and ![IO.File]::Exists($P.Journal)){
        # Обычный случай: ничего не делать и не занимать блокировку.
        $s=Get-SuiteService
        if((Test-OwnService $s $P) -and $s.State -eq 'Running' -and $s.StartMode -eq 'Auto' -and !@(Get-BrokenTasks $P).Count){exit 0}
    }
    $gate=Enter-Gate (Get-BundleGateName $P) $(if($Mode -eq 'Force'){15}else{0})
    if(!$gate){if($Mode -eq 'Force'){Fail 'BUSY'};exit 0}
    try{$lock=[IO.File]::Open($P.Lock,'OpenOrCreate','ReadWrite','None')}catch [IO.IOException]{if($Mode -eq 'Force'){Fail 'BUSY'};exit 0}
    $owner=$true
    # Пока ждали блокировку, пользователь мог выключить или удалить комплект.
    $receipt=Read-JsonOrNull $P.Receipt;if(!$receipt -or $receipt.Status -ne 'Installed' -or $receipt.Enabled -eq $false){exit 0}
    # Самопроверка: файлы, задания, затем служба и её настройки.
    $broken=@(Get-DamagedFiles $P)
    if($broken.Count){
        Write-Log ('Восстанавливаю файлы: '+(@($broken|ForEach-Object {$_.Path}) -join ', '))
        if(Test-OwnService (Get-SuiteService) $P){Stop-SuiteService $P}
        Restore-Files $P $broken
    }
    $broken=@(Get-BrokenTasks $P);if($broken.Count){Write-Log ('Восстанавливаю задания: '+(@($broken|ForEach-Object {$_.Name}) -join ', '));Register-SuiteTasks $P $broken}
    $manifest=Get-Profiles $P {param($i,$n,$name) Step $i $n ('Обновляю стратегии под ваши настройки: '+$name)}
    if([IO.File]::Exists($P.Journal)){
        Write-Log 'Прошлый подбор был прерван';Undo-Transaction
        if($Mode -eq 'Recover'){Set-Outcome $null 'RECOVERED';Publish 'DONE';exit 0}
    }
    Repair-Service
    if($Mode -eq 'Recover'){exit 0}

    $known=@($manifest.Profiles.Name);$current=Get-Strategy
    $report.Original=$current;$report.Strategy=$current
    $net=Get-NetworkKey
    if(!$net){Set-Outcome $null 'OFFLINE';Publish 'DONE';Write-Log 'Нет подключения к сети';exit 0}
    Step 1 1 'Проверяю доступность сайтов'
    $base=Measure-Sites $current
    if(!$base.Healthy -or !$base.Online){Start-Sleep -Seconds 4;$again=Measure-Sites $current;if((Compare-Score $again $base) -gt 0){$base=$again}}
    Assert-SameNetwork
    $report.Baseline=$base
    $state=Read-State $P.State
    $entry=@($state|Where-Object Key -eq $net)|Select-Object -First 1
    $decision=Get-Decision $entry $base $current $known ([DateTime]::UtcNow)
    if(!$entry){$entry=New-Entry $net}
    if($decision -eq 'Offline' -and ($Mode -eq 'Force' -or [int]$entry.Failures -ge 1)){
        # Не отвечает ничего. Либо нет интернета, либо сама стратегия ломает связь:
        # различить можно только на секунду выключив обход.
        Stop-SuiteService $P;$off=Measure-Sites 'OFF';Start-SuiteService $P
        if($off.Online){$decision='Scan'}
    }
    if($Mode -eq 'Force' -and $decision -ne 'Offline'){$decision='Scan'}
    Write-Log ('Сейчас {0}: {1}/{2}, решение {3}' -f $current,$base.Passed,$base.Total,$decision)
    if($decision -eq 'Offline'){
        $entry.Failures=[int]$entry.Failures+1
        Write-Json $P.State ([pscustomobject]@{Schema=3;Networks=(Update-State $state $entry)})
        Set-Outcome $base 'OFFLINE';Publish 'DONE';exit 0
    }

    if($decision -eq 'Recall'){
        Publish 'RECALL';Start-Transaction
        $r=Test-Profile (@($manifest.Profiles|Where-Object Name -eq $entry.Profile)[0])
        if($r -and (Compare-Score $r $base) -gt 0 -and (Test-Contains $r.Good $entry.Required)){
            Complete-Transaction;$base=$r;$decision='Keep';Write-Log 'Вернул стратегию, которая уже работала в этой сети'
        }else{Undo-Transaction;$decision='Scan'}
    }
    if($decision -in @('Keep','Recheck')){
        if($decision -eq 'Recheck'){$entry.Failures=[int]$entry.Failures+1}
        else{
            $entry.Failures=0;$entry.Profile=Get-Strategy;$entry.Passed=$base.Passed
            $entry.Required=@(@($entry.Required)+@($base.MandatoryGood)|Where-Object {$_}|Sort-Object -Unique)
            if($base.Full){$entry.Streak=0}
        }
        Write-Json $P.State ([pscustomobject]@{Schema=3;Networks=(Update-State $state $entry)})
        Set-Outcome $base $(if($decision -eq 'Recheck'){'DEGRADED_RECHECK'}elseif($base.Full){'HEALTHY'}else{'PARTIAL'})
        Publish 'DONE';exit 0
    }

    # --- Подбор ---
    $full=$Mode -eq 'Force';$startFailures=0;$scores=@();$early=$null;$original=$base
    Start-Transaction
    if($full){
        Step 1 1 'Проверяю сеть без обхода';Publish 'WITHOUT_ZAPRET'
        Stop-SuiteService $P;$report.WithoutZapret=Measure-Sites 'OFF';Assert-SameNetwork;Start-SuiteService $P
    }
    # Сначала стратегии, которые уже выручали в других сетях.
    $popular=@($state|ForEach-Object {$_.Profile}|Where-Object {$_}|Group-Object|Sort-Object Count -Descending|ForEach-Object {$_.Name})
    $order=@(@($popular+$known)|Where-Object {$known -contains $_ -and ($full -or $_ -ne $current)}|Select-Object -Unique)
    $i=0
    foreach($name in $order){
        $i++;Step $i $order.Count ('Пробую стратегию '+$name);Publish ('TESTING '+$name)
        $r=Test-Profile (@($manifest.Profiles|Where-Object Name -eq $name)[0])
        if(!$r){continue}
        $scores+=@($r);$report.Results=$scores
        if($name -eq $current -and (Compare-Score $r $original) -gt 0){$original=$r}
        if(!$full -and $r.Full -and $r.Online){$early=Confirm-Profile $r $original;if($early){break}}
    }
    $report.DnsBlocked=@(Get-DnsBlocked (@($base)+@($scores)))
    $winner=$early
    if(!$winner){
        $tried=@($report.Verification|ForEach-Object {$_.Name})
        foreach($c in @(Select-Candidates $scores $original|Where-Object {$tried -notcontains $_.Name}|Select-Object -First 3)){
            Step 1 1 ('Перепроверяю '+$c.Name);Publish ('VERIFYING '+$c.Name)
            $winner=Confirm-Profile $c $original;if($winner){break}
        }
    }
    if($winner){Complete-Transaction;Write-Log ('Выбрана стратегия '+$winner.Name)}
    else{Undo-Transaction;$winner=$original;Write-Log ('Лучше текущей не нашлось: '+$current)}
    $entry.Profile=Get-Strategy;$entry.Required=@($winner.MandatoryGood);$entry.Passed=$winner.Passed
    $entry.Failures=0;$entry.LastScanUtc=[DateTime]::UtcNow.ToString('o')
    $entry.Streak=if($winner.Full){0}else{[int]$entry.Streak+1}
    Write-Json $P.State ([pscustomobject]@{Schema=3;Networks=(Update-State $state $entry)})
    Set-Outcome $winner $(if($winner.Full){'HEALTHY'}elseif(@($winner.MandatoryGood).Count){'PARTIAL'}else{'NOT_FOUND'})
    Publish 'DONE'
    if($full){Write-Json $P.FullReport $report}
}catch{
    $message=$_.Exception.Message;$exit=1
    if($journal){try{Undo-Transaction}catch{$report.Rollback='PENDING: '+$_.Exception.Message}}
    if($message -match '^NETWORK_CHANGED'){$exit=if($Mode -eq 'Force'){1}else{0};$report.Result='INTERRUPTED'}else{$report.Result='FAILED'}
    $report.Error=$message;$report.Strategy=Get-Strategy
    if($owner){try{Write-Log ('Ошибка: '+$message);Publish 'DONE'}catch{}}
    $x=Explain $message;Write-Host ('@FAIL '+$x.Code+'|'+$x.Title+'|'+$x.Advice);if($x.Detail){Say $x.Detail}
}finally{
    if($lock){$lock.Dispose()}
    Exit-Gate $gate
}
exit $exit
